;;; md-embed.el --- Show live excerpts of linked blocks -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A standalone block link with an explicit comment remains a normal
;; Markdown link.  Mark only structurally valid sites before rendering.
;; The visual backlink worker resolves their bodies in the same snapshot.
;; No nested rendering, URL fetching or evaluation of the referenced text.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-block)

(declare-function md-backlinks--visit "md-backlinks" (hit))
(declare-function md-block-refresh-backlinks "md-backlinks" ())

(defconst md-embed--marker " <!-- md-embed -->")
(defconst md-embed--regexp
  (concat "\\`\\[[^][\n]+\\](md-block:\\(" md-block--id-regexp "\\))"
          (regexp-quote md-embed--marker) "[ \t]*\\'"))

(defface md-embed-rule
  '((t :inherit font-lock-constant-face))
  "Rule beside the text of a referenced block."
  :group 'md-block)

(defface md-embed-origin
  '((t :inherit shadow :height 0.9))
  "Source attribution for a referenced block."
  :group 'md-block)

(defun md-embed--source-sites (&optional nodes)
  "Find standalone embeds as (ID START MARKER END), reusing NODES."
  (let ((case-fold-search nil))
    (save-excursion
      (goto-char (point-min))
      (when (search-forward md-embed--marker nil t)
        (cl-loop for node in (or nodes (md-syntax-blocks))
                 for text = (plist-get node :text)
                 for start = (plist-get node :begin)
                 when (and (eq (plist-get node :type) 'paragraph)
                           (plist-get node :safe)
                           (<= (plist-get node :end) (+ start (length text) 1))
                           (string-match md-embed--regexp text))
                 collect (list (match-string 1 text) start
                               (+ start (match-end 1) 1)
                               (+ start (length text))))))))

(defun md-embed-positions (nodes)
  "Return the source offsets of confirmed embed links in NODES."
  (mapcar #'cadr (md-embed--source-sites nodes)))

(defun md-embed-prepare-render ()
  "Mark the suffix of each confirmed embed before link markup is removed."
  (pcase-dolist (`(,id ,_ ,marker ,end) (md-embed--source-sites))
    (add-text-properties marker end (list 'md-embed-id id 'display ""))))

(defun md-embed--rendered-sites ()
  "Return (ID START END) for confirmed sites after markup replacement."
  (save-excursion
    (let ((pos (point-min)) sites)
      (while (setq pos (text-property-not-all pos (point-max) 'md-embed-id nil))
        (goto-char pos)
        (push (list (get-text-property pos 'md-embed-id) (pos-bol) (pos-eol)) sites)
        (setq pos (pos-eol)))
      (nreverse sites))))

(defun md-embed--ids ()
  "Collect requested targets from either view, without looking at other notes."
  (save-match-data
    (save-restriction
      (widen)
      (delete-dups
       (mapcar #'car (if (bound-and-true-p md-render-view-mode)
                         (md-embed--rendered-sites)
                       (md-embed--source-sites)))))))

(defun md-embed-plain-text (text)
  "Keep link labels in TEXT, without block addresses or embed markers."
  (md-syntax-unlink-names
   (replace-regexp-in-string
    (concat "\\[\\([^]\n]+\\)\\](md-block:" md-block--id-regexp ")"
            "\\(?:" (regexp-quote md-embed--marker) "\\)?")
    "\\1" text t)))

(defalias 'md-embed--plain #'md-embed-plain-text)

(defun md-embed--snapshot (entries)
  "Extract nonrecursive text for the first block of ordered ENTRIES.
Only strip identity suffixes the source parser confirmed.  A heading or
list item includes its descendants.  Limit long previews to twelve lines."
  (let* ((entry (car entries))
         (node (plist-get entry :node))
         (source (plist-get entry :source))
         (begin (plist-get node :begin))
         (limit (1- (plist-get node :end)))
         (pos (1- begin))
         (end (min limit (+ pos 2400)))
         (lines 0) (line pos) parts)
    (while (and (< lines 12) (< line end)
                (setq line (string-search "\n" source line)))
      (cl-incf line)
      (when (= (cl-incf lines) 12) (setq end (min end line))))
    (cl-loop for item in entries
             for child = (plist-get item :node)
             for start = (1- (plist-get child :begin))
             while (< start end)
             when (plist-get item :id) do
             (let ((text (plist-get child :text)))
               (when (string-match md-syntax-block-id-regexp text)
                 (push (substring source pos (min end (+ start (match-beginning 0)))) parts)
                 (setq pos (min end (+ start (match-end 1) 4))))))
    (push (substring source pos end) parts)
    (list :id (plist-get entry :id) :position begin
          :heading (or (plist-get (plist-get node :heading) :title) "")
          :text (concat (string-trim-right
                         (md-embed--plain (apply #'concat (nreverse parts))))
                        (if (< end limit) " …" "")))))

(defun md-embed--card (block)
  "Format a resolved BLOCK or an explicit error without selecting a fallback."
  (let ((rule (propertize "│" 'face 'md-embed-rule)))
    (if (not (consp block))
        (concat rule "  " (propertize (if (eq block 'duplicate)
                                          "Duplicate block ID" "Missing block ID")
                                      'face 'warning)
                (propertize "   ·   C-c b g" 'face 'shadow))
      (let* ((name (file-name-sans-extension (plist-get block :name)))
             (heading (plist-get block :heading))
             (caption (concat "↗  " name
                              (unless (string-empty-p heading)
                                (concat "   ·   " heading)))))
        (concat rule "  "
                (replace-regexp-in-string "\n" (concat "\n" rule "  ")
                                          (plist-get block :text) t t)
                "\n" rule "  " (propertize caption 'face 'md-embed-origin))))))

(defun md-embed--visit (overlay)
  "Visit the source of OVERLAY, refusing unresolved or stale references."
  (let ((block (overlay-get overlay 'md-embed-block)))
    (unless (consp block)
      (user-error "Unresolved embed; refresh with C-c b g"))
    (md-backlinks--visit block)))

;;;###autoload
(defun md-block-visit-embed ()
  "Visit the source of the rendered block at point."
  (interactive)
  (if-let* ((overlay (cl-find-if (lambda (o) (overlay-get o 'md-embed-id))
                                 (overlays-at (point)))))
      (md-embed--visit overlay)
    (user-error "No rendered embed at point")))

(defun md-embed--click (event)
  "Visit the embedded block clicked in EVENT."
  (interactive "e")
  (let* ((pos (event-start event))
         (text (car (posn-string pos))))
    (select-window (posn-window pos))
    (when-let* ((overlay (and text (get-text-property 0 'md-embed-overlay text)))
                ((eq (overlay-buffer overlay) (current-buffer))))
      (md-embed--visit overlay))))

(defvar-keymap md-embed--map
  :doc "Actions on a read-only block embed."
  "RET" #'md-block-visit-embed
  "<mouse-1>" #'md-embed--click)

(defun md-embed--paint (blocks)
  "Return overlays for the rendered sites using cached BLOCKS."
  (when (and blocks (bound-and-true-p md-render-view-mode))
    (save-restriction
      (widen)
      (cl-loop for (id start end) in (md-embed--rendered-sites)
               for block = (gethash id blocks 'unscanned)
               unless (eq block 'unscanned) collect
               (let ((o (make-overlay start end))
                     (text (md-embed--card block)))
                 (add-text-properties
                  0 (length text)
                  (list 'md-embed-overlay o 'keymap md-embed--map
                        'help-echo (if (consp block) (plist-get block :name)
                                     "Unresolved block reference"))
                  text)
                 (overlay-put o 'md-embed-id id)
                 (overlay-put o 'md-embed-block block)
                 (overlay-put o 'wrap-prefix
                              (concat (propertize "│" 'face 'md-embed-rule) "  "))
                 (overlay-put o 'keymap md-embed--map)
                 ;; A replacement string inherits the original link's face,
                 ;; including the underline across each virtual newline.
                 (overlay-put o 'face '(:inherit default :underline nil))
                 (overlay-put o 'mouse-face 'default)
                 (overlay-put o 'display text)
                 o)))))

;;;###autoload
(defun md-block-insert-embed ()
  "Insert a persistent block reference on an empty paragraph.
Use visual backlinks and rendered view to see the read-only excerpt."
  (interactive)
  (md-block--editable)
  (unless (and (= (pos-bol) (pos-eol))
               (let ((position (point))
                     (text (buffer-substring-no-properties (point-min) (point-max))))
                 (with-temp-buffer
                   (insert text)
                   (goto-char position)
                   (insert "[block](md-block:mb-" (make-string 32 ?0) ")"
                           md-embed--marker)
                   (cl-find position (md-embed--source-sites) :key #'cadr))))
    (user-error "Choose an empty, separate paragraph outside code"))
  (atomic-change-group
    (md-block-insert-link)
    (insert md-embed--marker))
  (if (bound-and-true-p md-block-backlinks-mode)
      (md-block-refresh-backlinks)
    (message "Use C-c b B and C-c C-v to preview the embedded block")))

(provide 'md-embed)
;;; md-embed.el ends here
