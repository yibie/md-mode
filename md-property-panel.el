;;; md-property-panel.el --- Inspect and edit typed properties -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Render immutable snapshots only.  Actions verify the original draft
;; outside the renderer, then refresh the snapshot and widget focus.

;;; Code:

(require 'cl-lib)
(require 'hl-line)
(require 'seq)
(require 'subr-x)
(require 'textui)
(require 'wid-edit)
(require 'md-property)

(declare-function md-mode-source-position "md-mode" ())

(defface md-property-accent
  '((((class color) (background dark)) :foreground "#90dacf" :weight bold)
    (((class color) (background light)) :foreground "#176b68" :weight bold)
    (t :inherit bold))
  "Accent for a property group."
  :group 'md-block)

(defface md-property-field
  '((t :box nil))
  "Keep each part of a property button's own foreground."
  :group 'md-block)

(define-widget 'md-property-panel--field 'push-button
  "A field preserving attributed text without widget framing."
  :button-prefix "" :button-suffix ""
  :value-create (lambda (widget) (insert (widget-value widget))))

(define-widget 'md-property-panel--label 'item
  "An attributed label in the property panel."
  :value-create (lambda (widget) (insert (widget-value widget))))

(defun md-property-panel--model (source &optional target)
  "Collect a fresh panel snapshot for SOURCE and optional TARGET position."
  (unless (buffer-live-p source) (user-error "Source note closed"))
  (with-current-buffer source
    (when (buffer-narrowed-p) (user-error "Widen the source note first"))
    (let* ((file (md-block--file buffer-file-name))
           (store (md-store-sync))
           (text (md-block--source))
           (digest (secure-hash 'sha256 text))
           (pos (md-mode-source-position))
           (rows (with-temp-buffer
                   (insert text)
                   (let ((objects (md-property-local-objects)))
                     (setf (plist-get (car objects) :label) (file-name-base file))
                     objects)))
           (block (seq-find
                   (lambda (r)
                     (let ((start (plist-get r :position)))
                       (and (> start 0) (<= start pos)
                            (or (<= pos (plist-get r :after))
                                (and (eq (plist-get r :kind) 'paragraph)
                                     (< pos (plist-get r :end)))))))
                   (cdr rows)))
           (selected (cond
                      ((eq target 'block) (or block (user-error "No block at source point")))
                      (target (seq-find (lambda (r) (= target (plist-get r :position))) rows))
                      ((plist-get block :fields) block)
                      (t (car rows))))
           (object (append (list :file file :digest digest)
                           selected))
           (schemas (md-property-schemas store)))
      (unless selected (user-error "Property target moved; reopen from the note"))
      (md-store-property-palette store)
      (list :source source :object object
            :root (md-store-root store) :store store :generation (md-store-generation store)
            :cells (md-property-cells object schemas rows)))))

(defun md-property-panel--item (text)
  "Return a native TextUI line showing TEXT."
  (list :type 'md-property-panel--label :format "%v" :value text))

(defun md-property-panel--button (key text)
  "Return a focusable button bound to KEY with label TEXT."
  (list :type 'md-property-panel--field :format "%[%v%]" :value text
        :button-face 'md-property-field
        :mouse-face 'highlight :md-property key :layout (list :focus-id key)
        :action #'md-property-panel--action))

(defun md-property-panel--row (cell width)
  "Render CELL within WIDTH, retaining the full value for editing."
  (let* ((spec (plist-get cell :spec))
         (key (plist-get cell :key))
         (value (plist-get cell :value))
         (origin (plist-get cell :origin))
         (kind (plist-get spec :kind))
         (label (pcase kind ('checkbox (if (equal value "true") "☑" "☐"))
                       ('date "◷") ('number "#") ('choice "◉")
                       ((or 'node 'nodes) "↗") ('multi "≡") (_ "·")))
         (name-width (max 6 (min 14 (/ width 4))))
         (caption (truncate-string-to-width key name-width nil
                                            (unless (display-graphic-p) ?\s) "…"))
         (display (if (and value (memq kind '(node nodes)))
                      (replace-regexp-in-string "\\[\\([^][]+\\)\\]([^()]+)" "\\1"
                                                (md-syntax-unlink-names value))
                    (or value "—")))
         (suffix (pcase origin
                   ('default "   default")
                   ('inherited (concat "   ↑ " (truncate-string-to-width
                                                (plist-get (plist-get cell :from) :label)
                                                12 nil nil "…")))
                   (_ "")))
         (room (max 6 (- width name-width (string-width suffix) 9))))
    (md-property-panel--button
     key (concat "  " (propertize label 'face 'md-property-accent)
                 (if (display-graphic-p) (propertize " " 'display '(space :align-to 6)) "  ")
                 (propertize caption 'face 'font-lock-variable-name-face)
                 (if (display-graphic-p)
                     (propertize " " 'display (list 'space :align-to (+ 7 name-width))) "  ")
                 (propertize (truncate-string-to-width display room nil nil "…")
                             'face (cond ((not (eq origin 'local)) 'shadow)
                                         ((md-property-value-valid-p spec value) 'default)
                                         (t 'error)))
                 (propertize suffix 'face 'shadow)))))

(defun md-property-panel--frame (width)
  "Render a cached field snapshot for WIDTH without store access."
  (let* ((row (plist-get textui-state :object))
         (cells (plist-get textui-state :cells))
         (label (plist-get row :label)))
    (list (list :type :flex :direction :column :gap 0 :children (append
                                                                 (list (md-property-panel--item " ")
                                                                       (md-property-panel--item
                                                                        (propertize (format "  %s   /   Properties" (capitalize (symbol-name (plist-get row :kind))))
                                                                                    'face 'md-property-accent))
                                                                       (md-property-panel--item
                                                                        (propertize (concat "  " (truncate-string-to-width label (max 8 (- width 5)) nil nil "…"))
                                                                                    'face '(:inherit bold :height 1.2)))
                                                                       (md-property-panel--item " "))
                                                                 (when (plist-get row :unsupported)
                                                                   (list (md-property-panel--item (propertize "  Ambiguous source · inspect before editing"
                                                                                                              'face 'warning))))
                                                                 (mapcar (lambda (cell) (md-property-panel--row cell width)) cells)
                                                                 (list (md-property-panel--item " ")
                                                                       (md-property-panel--button 'add (propertize "  +  Add property" 'face 'md-property-accent))
                                                                       (md-property-panel--item " ")
                                                                       (md-property-panel--item (propertize "  TAB next   RET edit" 'face 'shadow))
                                                                       (md-property-panel--item (propertize "  N note     b block" 'face 'shadow))
                                                                       (md-property-panel--item (propertize "  t type     r links" 'face 'shadow))
                                                                       (md-property-panel--item (propertize "  d remove   g refresh" 'face 'shadow))))))))

(defun md-property-panel--reload (position)
  "Rebuild the current panel at POSITION, or locate the source point anew."
  (setq textui-state (md-property-panel--model (plist-get textui-state :source) position))
  (textui-refresh (current-buffer)))

(defun md-property-panel-refresh ()
  "Follow point in the original draft and refresh the panel."
  (interactive)
  (md-property-panel--reload nil))

(defun md-property-panel-note ()
  "Show the note front matter."
  (interactive)
  (md-property-panel--reload 0))

(defun md-property-panel-block ()
  "Inspect the heading or block at point in the original draft."
  (interactive)
  (md-property-panel--reload 'block))

(defun md-property-panel--key ()
  "Return the field at point, not its displayed string."
  (or (when-let* ((widget (widget-at))) (widget-get widget :md-property))
      (user-error "Select a field with TAB")))

(defun md-property-panel-edit (key &optional remove)
  "Edit KEY in the draft, or REMOVE the local value."
  (interactive (list (md-property-panel--key) current-prefix-arg))
  (let* ((row (plist-get textui-state :object))
         (store (plist-get textui-state :store))
         (pos (plist-get row :position)))
    (unless (and (buffer-live-p (plist-get textui-state :source))
                 (eq (plist-get textui-state :source) (get-file-buffer (plist-get row :file))))
      (user-error "Original draft closed or replaced; reopen the panel"))
    (md-store-check store (plist-get textui-state :generation))
    (when (eq key 'add)
      (when remove (user-error "Select a local property to remove"))
      (setq key (completing-read "Property: " (md-store-property-choices store))))
    (md-property-edit row store key remove (plist-get textui-state :cells))
    (md-property-panel--reload pos)
    (message "Updated %s in the draft; save the note to persist" key)))

(defun md-property-panel--action (widget &rest _)
  "Edit the field selected by WIDGET."
  (md-property-panel-edit (widget-get widget :md-property)))

(defun md-property-panel-add ()
  "Add a new field or choose a workspace field."
  (interactive)
  (md-property-panel-edit 'add))

(defun md-property-panel-type ()
  "Select an explicit type without filling missing fields."
  (interactive)
  (md-property-panel-edit
   (if (assoc "类型" (plist-get (plist-get textui-state :object) :fields)) "类型" "type")))

(defun md-property-panel-remove ()
  "Remove the local value at point."
  (interactive)
  (md-property-panel-edit (md-property-panel--key) t))

(defun md-property-panel-relations ()
  "Show incoming and outgoing typed relations as checked source jumps."
  (interactive)
  (let* ((store (md-store-sync))
         (row (plist-get textui-state :object))
         (root (md-store-root store))
         (buffer (md-notes--view-buffer "*MD Property Links*" #'special-mode)))
    (unless (eq store (plist-get textui-state :store)) (user-error "Reopen the panel"))
    (md-store-check store (plist-get textui-state :generation))
    (with-current-buffer buffer
      (special-mode)
      (setq-local default-directory root md-block-directory root)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (md-notes--section "Referenced by" (md-property-relations store row))
        (md-notes--section "References" (md-property-relations store row t))
        (goto-char (point-min))))
    (pop-to-buffer buffer)))

(defvar-keymap md-property-panel--mode-map
  :parent textui-mode-map
  "g" #'md-property-panel-refresh
  "N" #'md-property-panel-note
  "r" #'md-property-panel-relations
  "b" #'md-property-panel-block
  "a" #'md-property-panel-add
  "t" #'md-property-panel-type
  "d" #'md-property-panel-remove
  "TAB" #'widget-forward
  "<backtab>" #'widget-backward
  "RET" #'md-property-panel-edit
  "SPC" #'md-property-panel-edit
  "q" #'quit-window)

(define-derived-mode md-property-panel--mode textui-mode "MD Properties"
  "Inspect the current note or block."
  (setq-local truncate-lines t line-spacing 0.3 buffer-read-only t)
  ;; TextUI pads flex rows to a cell boundary.  A wide font can move just
  ;; that trailing padding into the fringe; field values use ellipses.
  (setq-local fringe-indicator-alist (cons '(truncation nil nil) fringe-indicator-alist))
  (hl-line-mode 1))

(defun md-property-panel--open (source)
  "Show a TextUI panel for the live buffer SOURCE."
  (let* ((model (md-property-panel--model source))
         (buffer (md-notes--view-buffer "*MD Properties*" #'md-property-panel--mode))
         (display-buffer-overriding-action
          '((display-buffer-reuse-window display-buffer-in-side-window)
            (side . right) (slot . 1) (window-width . 0.38))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'md-property-panel--mode) (md-property-panel--mode))
      (setq-local md-block-directory (plist-get model :root)
                  default-directory md-block-directory))
    (textui-open (buffer-name buffer) #'md-property-panel--frame model)
    (when-let* ((window (get-buffer-window buffer)))
      (select-window window)
      (goto-char (point-min))
      (widget-forward 1))
    buffer))

;;;###autoload
(defun md-property-panel (&optional remove)
  "Open a property panel for the note, or a block with fields at point.
With prefix REMOVE, directly remove a local note field as before."
  (interactive "P")
  (if remove
      (call-interactively #'md-notes-set-property)
    (unless (and (derived-mode-p 'md-mode) (not (buffer-narrowed-p)))
      (user-error "Open an unnarrowed Markdown note"))
    (md-block--file buffer-file-name)
    (let ((source (current-buffer)))
      (md-store-request (lambda (_warm) (md-property-panel--open source)) t))))

(provide 'md-property-panel)
;;; md-property-panel.el ends here
