;;; md-tag-inline.el --- Navigate and complete Markdown tags -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Only the ancestor prefix is hidden.  Source, clipboard and undo all
;; retain the full path.  Motion touches at most the previous and current
;; prefix; toggling raw markup changes one invisibility category.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-syntax)
(require 'md-tag)

(declare-function md-tag-find "md-database" (path))
(declare-function md-store-cached-tags "md-store" ())

(defvar md-mode--rendered-p)
(defvar md-notes-directory)

(defface md-tag-inline
  '((((class color) (background light)) :foreground "#21665e" :background "#e4f0ec")
    (((class color) (background dark)) :foreground "#9cdfcc" :background "#213c39")
    (t :inherit font-lock-constant-face))
  "Inline tag in a workspace note."
  :group 'md)

(defvar-local md-tag-inline--open nil "Ancestor prefix exposed at point.")
(defvar-local md-tag-inline--local nil "Local occurrence counts keyed by literal path.")
(defvar-local md-tag-inline--edit nil "Single path being edited: hash, end marker and old path.")
(defvar-local md-tag-inline--blocked nil "Non-prose ranges from the latest source pass.")
(defvar-local md-tag-inline--vocabulary nil "Cached combined local and workspace paths.")
(defvar-local md-tag-inline--removed nil "Whether the last deletion affected tag syntax.")
(defvar-local md-tag-inline--watch nil "Watch edits to syntax around possible tags.")

(defun md-tag-inline--at-point ()
  "Return a tag's position at point or immediately before it."
  (cond ((get-char-property (point) 'md-tag-path) (point))
        ((and (> (point) (point-min))
              (get-char-property (1- (point)) 'md-tag-path))
         (1- (point)))))

;;;###autoload
(defun md-tag-open-at-point ()
  "Open the exact tag path at point, including its descendants."
  (interactive)
  (if-let* ((pos (md-tag-inline--at-point))
            (path (get-char-property pos 'md-tag-path)))
      (md-tag-find path)
    (user-error "No tag at point")))

(defun md-tag-inline--click (event)
  "Open the tag selected by mouse EVENT."
  (interactive "e")
  (mouse-set-point event)
  (md-tag-open-at-point))

(defvar-keymap md-tag-inline--map
  "C-c C-o" #'md-tag-open-at-point
  "<mouse-1>" #'md-tag-inline--click)

(defun md-tag-inline-reveal ()
  "Reveal just the focused source tag and refold the previous one."
  (when (or md-tag-inline--local md-tag-inline--open)
    ;; Opening a tag also accepts point just after it.  Revealing does
    ;; not: the following punctuation or task label is outside the tag.
    (let ((prefix (and (not md-mode--rendered-p)
                       (get-char-property (point) 'md-tag-prefix))))
      (unless (eq prefix md-tag-inline--open)
        (when (and md-tag-inline--open (overlay-buffer md-tag-inline--open))
          (overlay-put md-tag-inline--open 'invisible 'md-tag-ancestor))
        (when prefix (overlay-put prefix 'invisible nil))
        (setq md-tag-inline--open prefix)))))

(defun md-tag-inline-visibility (hidden)
  "Follow HIDDEN markup without walking every tag in the buffer."
  (let ((enabled (and md-tag-compact hidden)))
    (if enabled
        (unless (and (listp buffer-invisibility-spec)
                     (memq 'md-tag-ancestor buffer-invisibility-spec))
          (add-to-invisibility-spec 'md-tag-ancestor))
      (remove-from-invisibility-spec 'md-tag-ancestor)))
  (md-tag-inline-reveal))

(defun md-tag-inline-clear ()
  "Discard temporary tag state only in the current buffer."
  (when md-tag-inline--local
    (save-restriction
      (widen)
      (remove-overlays (point-min) (point-max) 'md-tag-decoration t)))
  (setq md-tag-inline--local nil md-tag-inline--open nil md-tag-inline--watch nil
        md-tag-inline--edit nil
        md-tag-inline--blocked nil md-tag-inline--vocabulary nil))

(defun md-tag-inline--invalidate (overlay after &rest _)
  "Disarm a changed OVERLAY AFTER source edits until idle refresh."
  (when (and after (overlay-buffer overlay) buffer-file-name
             (not md-mode--rendered-p))
    (when-let* ((prefix (overlay-get overlay 'md-tag-prefix))
                ((eq (overlay-buffer prefix) (current-buffer))))
      (delete-overlay prefix))
    (delete-overlay overlay)))

(defun md-tag-inline--breadcrumb (path)
  "Format PATH as a breadcrumb for mouse help and completion hints."
  (concat "#" (string-replace "/" " › " path)))

(defun md-tag-inline--add (begin end path)
  "Style one verified PATH between BEGIN and END."
  (let ((tag (make-overlay begin end nil t)))
    (cl-incf (gethash path md-tag-inline--local 0))
    (overlay-put tag 'md-tag-decoration t)
    (overlay-put tag 'md-tag-path path)
    (overlay-put tag 'face 'md-tag-inline)
    (overlay-put tag 'mouse-face 'highlight)
    (overlay-put tag 'keymap md-tag-inline--map)
    (overlay-put tag 'help-echo (md-tag-inline--breadcrumb path))
    (overlay-put tag 'modification-hooks '(md-tag-inline--invalidate))
    (overlay-put tag 'insert-behind-hooks '(md-tag-inline--invalidate))
    (when-let* ((md-tag-compact)
                (stop (md-tag-prefix-end begin path))
                (prefix (make-overlay (1+ begin) stop nil t)))
      (overlay-put prefix 'md-tag-decoration t)
      (overlay-put prefix 'invisible 'md-tag-ancestor)
      (overlay-put tag 'md-tag-prefix prefix))))

(defun md-tag-inline-decorate (spans blocked fields)
  "Decorate active SPANS and cache BLOCKED regions and local FIELDS."
  (setq md-tag-inline--watch t md-tag-inline--blocked blocked
        md-tag-inline--local (make-hash-table :test #'equal))
  (pcase-dolist (`(,begin ,end ,path) (md-tag-occurrences spans))
    (md-tag-inline--add begin end path))
  (dolist (field fields)
    (dolist (path (md-tag-values (cdr (assoc "tags" (plist-get field :fields)))))
      (cl-incf (gethash path md-tag-inline--local 0))))
  (when (zerop (hash-table-count md-tag-inline--local))
    (setq md-tag-inline--local nil))
  (md-tag-inline-reveal))

(defun md-tag-inline--paths ()
  "Return cached paths without rescanning notes on each keystroke."
  (let ((workspace (and (fboundp 'md-store-cached-tags) (md-store-cached-tags))))
    (unless (and md-tag-inline--vocabulary
                 (eq workspace (car md-tag-inline--vocabulary)))
      (let ((local (and md-tag-inline--local (md-tag-expand (hash-table-keys md-tag-inline--local)))))
        (setq md-tag-inline--vocabulary
              (cons workspace (if local
                                  (sort (delete-dups (append local (copy-sequence workspace)))
                                        #'string<)
                                workspace)))))
    (cdr md-tag-inline--vocabulary)))

(defun md-tag-inline--hash-before-p ()
  "Check for a hash before the path ending at point on this line."
  (skip-chars-backward "[:alnum:]_/-" (pos-bol))
  (eq (char-before) ?#))

(defconst md-tag-inline--syntax "[][`<>\\\n~|#:]"
  "Characters that can change the structural context of a tag.")

(defun md-tag-inline--edit-at (beg end)
  "Return bounds and path if BEG to END lies inside a known inline tag."
  (save-excursion
    (goto-char beg)
    (when-let* ((path (get-char-property (1- beg) 'md-tag-path))
                ((md-tag-inline--hash-before-p))
                (start (1- (point)))
                (stop (+ (point) (length path)))
                ((<= end stop)))
      (beginning-of-line)
      (unless (looking-at-p " *tags::")
        (list start (copy-marker stop t) path)))))

(defun md-tag-inline-before-change (beg end pending)
  "Track edits from BEG to END confined to one known path.
If a refresh is already PENDING, never switch to a different tag."
  (setq md-tag-inline--edit
        (when (and md-tag-inline--local buffer-file-name (not md-mode--rendered-p)
                   (not (buffer-narrowed-p)) (> beg (point-min)))
          (if pending
              (and md-tag-inline--edit (< (car md-tag-inline--edit) beg)
                   (<= end (cadr md-tag-inline--edit)) md-tag-inline--edit)
            (md-tag-inline--edit-at beg end))))
  (setq md-tag-inline--removed
        (and (< beg end) md-tag-inline--watch
             (save-excursion
               (save-match-data
                 (goto-char beg)
                 (or (get-char-property beg 'md-tag-path)
                     (re-search-forward md-tag-inline--syntax end t)))))))

(defun md-tag-inline-refresh-edit ()
  "Redisplay a single changed tag, or return nil to request a full pass.
The hash and both boundaries must have survived every edit.  The final
path cannot contain spaces or delimiters that would change Markdown."
  (when-let* ((edit md-tag-inline--edit)
              ((not (buffer-narrowed-p)))
              (beg (car edit)) (end (marker-position (cadr edit))) (old (nth 2 edit))
              ((eq (char-after beg) ?#))
              (path (buffer-substring-no-properties (1+ beg) end))
              ((md-tag-valid-p path)))
    (setq md-tag-inline--edit nil md-tag-inline--vocabulary nil)
    (when (zerop (cl-decf (gethash old md-tag-inline--local)))
      (remhash old md-tag-inline--local))
    (md-tag-inline--add beg end path)
    (md-tag-inline-reveal)
    t))

(defun md-tag-inline-change-p (beg end old)
  "Check if replacing OLD characters at BEG through END may affect tags."
  (save-excursion
    (goto-char beg)
    (or (and (> old 0) md-tag-inline--removed)
        (if md-tag-inline--watch
            (re-search-forward md-tag-inline--syntax end t)
          (search-forward "#" end t))
        (eq (char-after end) ?#)
        (and (> beg (point-min)) (md-tag-inline--hash-before-p)))))

(defun md-tag-prefix-start ()
  "Return the start of a tag prefix in active workspace source."
  (when (and (not md-mode--rendered-p) (not (buffer-narrowed-p))
             buffer-file-name (bound-and-true-p md-notes-directory))
    (save-excursion
      (save-match-data
        (let ((end (point)))
          (when (and (md-tag-inline--hash-before-p)
                     (string-prefix-p (file-name-as-directory (expand-file-name md-notes-directory))
                                      (expand-file-name buffer-file-name))
                     (md-tag-eligible-p (1- (point)))
                     (not (cl-some (lambda (range) (<= (car range) end (cdr range)))
                                   md-tag-inline--blocked))
                     (not (save-excursion
                            (back-to-indentation)
                            (or (looking-at-p "[~`]\\{3,\\}") (>= (current-column) 4))))
                     (cl-some (lambda (span) (<= (car span) (1- (point)) (1- (cdr span))))
                              (md-syntax-inline-spans (pos-bol) (pos-eol))))
            (point)))))))

(defun md-tag-inline--annotation (path)
  "Describe the parent segments of completion candidate PATH."
  (when (string-search "/" path)
    (concat "   " (md-tag-inline--breadcrumb path))))

(defun md-tag-completion-at-point ()
  "Complete Markdown tag paths using only the last prepared vocabulary."
  (when-let* ((start (md-tag-prefix-start))
              (paths (md-tag-inline--paths)))
    (list start (point) paths :exclusive 'no :company-prefix-length 0
          :annotation-function #'md-tag-inline--annotation)))

(defun md-tag-inline--complete ()
  "Complete the current tag by its full path or any segment."
  (interactive)
  (let ((completion-styles '(basic substring))
        (completion-at-point-functions '(md-tag-completion-at-point)))
    (completion-at-point)))

(defvar-keymap md-tag-inline--completion-map
  "TAB" #'md-tag-inline--complete
  "<tab>" #'md-tag-inline--complete)

(defun md-tag-inline-offer ()
  "Offer automatic, non-inserting hints after a hash or path prefix."
  (when-let* ((start (md-tag-prefix-start))
              (paths (md-tag-inline--paths))
              (prefix (buffer-substring-no-properties start (point)))
              (hints (cl-loop for path in paths
                              when (string-search prefix path)
                              collect (md-tag-inline--breadcrumb path) into results
                              and count t into count
                              when (= count 3) return results
                              finally return results)))
    (set-transient-map md-tag-inline--completion-map)
    (let ((message-log-max nil))
      (message "TAB   %s" (string-join hints "     ")))))

(provide 'md-tag-inline)
;;; md-tag-inline.el ends here
