;;; md-embed-edit.el --- Edit an embedded block with a live preview -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The draft is not a visiting buffer.  While typing, only a preview
;; overlay changes in the reading view.  Apply and undo validate the
;; identity, source revision and replacement boundaries before an atomic
;; buffer change.  No host or source file is saved by this module.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-backlinks)
(require 'md-block-ids)
(require 'md-notes)

(declare-function md-mode-show-source "md-mode" ())
(declare-function md-mode-render "md-mode" ())

(defvar-local md-embed-edit--session nil "Source revision and host for this draft.")
(defvar-local md-embed-edit--preview nil "Overlay displaying this draft in its host.")
(defvar-local md-embed-edit--last nil "Latest applied block edit from this host.")
(defvar-local md-embed-edit--draft nil "Draft currently previewed in this host.")

(defun md-embed-edit--resolve (block)
  "Resolve BLOCK against the latest unique identity and source revision."
  (let* ((entry (md-block-resolve (plist-get block :id)))
         (source (plist-get entry :source)))
    (unless (and (equal (plist-get entry :file) (plist-get block :file))
                 (equal (secure-hash 'sha256 source) (plist-get block :digest)))
      (user-error "Source changed; refusing to overwrite the current note"))
    entry))

(defun md-embed-edit--parts (entry)
  "Return the editable body and protected syntax of ENTRY."
  (let* ((node (plist-get entry :node))
         (kind (plist-get node :type))
         (start (plist-get node :begin))
         (first (plist-get node :text))
         (raw (if (eq kind 'paragraph)
                  (string-remove-suffix
                   "\n" (substring (plist-get entry :source)
                                   (1- start) (1- (plist-get node :end))))
                first))
         (prefix (pcase kind
                   ('heading "^#+[ \t]+")
                   ('task (concat "^ *[-*+] +" md-syntax-task-box-regexp))
                   ('item "^ *[-*+] +"))))
    (unless (and (plist-get node :safe)
                 (string-match md-syntax-block-id-regexp first))
      (user-error "This block cannot be edited safely here; visit the original"))
    (let* ((mark (match-beginning 0))
           (suffix (substring first mark))
           (indent (if (and prefix (string-match prefix first)) (match-end 0) 0)))
      (list :start start :raw raw :prefix (substring first 0 indent)
            :suffix suffix :kind kind
            :body (concat (substring first indent mark)
                          (substring raw (length first)))))))

(defun md-embed-edit--replacement (parts body)
  "Place BODY back inside the protected delimiters of PARTS."
  (let ((split (or (string-search "\n" body) (length body))))
    (when (or (string-blank-p (substring body 0 split))
              (string-match-p "\n[ \t]*\\(?:\n\\|\\'\\)\\|<!-- md-block:\\|[\r\0]" body)
              (and (< split (length body)) (not (eq (plist-get parts :kind) 'paragraph))))
      (user-error "Keep one block without ID comments or blank lines"))
    (concat (plist-get parts :prefix) (substring body 0 split)
            (plist-get parts :suffix) (substring body split))))

(defun md-embed-edit--validate (entry parts replacement)
  "Check that REPLACEMENT leaves the same single block as ENTRY and PARTS."
  (let* ((source (plist-get entry :source))
         (start (1- (plist-get parts :start)))
         (size (length (plist-get parts :raw)))
         (candidate (concat (substring source 0 start) replacement
                            (substring source (+ start size))))
         (target (cl-find (plist-get entry :id)
                          (md-block--entries (plist-get entry :file) candidate)
                          :test #'equal :key (lambda (el) (plist-get el :id))))
         (node (plist-get target :node)))
    (unless (and (plist-get node :safe)
                 (= (plist-get node :begin) (1+ start))
                 (eq (plist-get node :type) (plist-get parts :kind))
                 (= (plist-get node :end)
                    (+ (plist-get (plist-get entry :node) :end)
                       (- (length replacement) size))))
      (user-error "Edit changes the block structure; edit the original instead"))
    candidate))

(defun md-embed-edit--apply (block body)
  "Update BLOCK from BODY and return a guarded undo record."
  (let* ((entry (md-embed-edit--resolve block))
         (parts (md-embed-edit--parts entry))
         (replacement (md-embed-edit--replacement parts body))
         (candidate (md-embed-edit--validate entry parts replacement))
         (file (plist-get entry :file))
         (buffer (md-notes--buffer file (plist-get block :digest)))
         (start (plist-get parts :start)))
    (with-current-buffer buffer
      (when (buffer-narrowed-p) (user-error "Widen the source note before editing"))
      (let ((rendered (bound-and-true-p md-render-view-mode)))
        (when rendered (md-mode-show-source))
        (unwind-protect
            (progn
              (md-block--editable)
              (unless (equal (md-block--source) (plist-get entry :source))
                (user-error "Source changed during validation"))
              (undo-boundary)
              (save-excursion
                (atomic-change-group
                  (goto-char start)
                  (delete-region start (+ start (length (plist-get parts :raw))))
                  (insert replacement)
                  (unless (equal candidate (md-block--source))
                    (user-error "An editing hook changed the replacement"))))
              (undo-boundary)
              (when (derived-mode-p 'md-mode) (md-block-ids-refresh)))
          (when rendered (md-mode-render))))
      ;; Use the same coalesced refresh as a save, but do not write a file.
      (md-backlinks--saved))
    (list :file file :id (plist-get block :id)
          :digest (secure-hash 'sha256 candidate) :body (plist-get parts :body))))

(defun md-embed-edit--restore-site (preview)
  "Show again the embed that the draft overlay PREVIEW stands in for."
  (when-let* ((host (overlay-buffer preview)))
    (with-current-buffer host
      (dolist (site (overlays-in (overlay-start preview)
                                 (overlay-end preview)))
        (when-let* ((card (overlay-get site 'md-embed-card)))
          (overlay-put site 'after-string card))))))

(defun md-embed-edit--detach ()
  "Remove any live draft overlay before the host switches views."
  (when (buffer-live-p md-embed-edit--draft)
    (let ((host (current-buffer)))
      (with-current-buffer md-embed-edit--draft
        (when (and md-embed-edit--preview
                   (eq host (overlay-buffer md-embed-edit--preview)))
          (md-embed-edit--restore-site md-embed-edit--preview)
          (delete-overlay md-embed-edit--preview)))))
  (remove-hook 'md-block-backlinks-mode-hook #'md-embed-edit--detach t)
  (remove-hook 'change-major-mode-hook #'md-embed-edit--detach t)
  (remove-hook 'md-block-ids-updated-hook #'md-embed-edit--detach t))

(defun md-embed-edit--cleanup ()
  "Release only this draft's preview and host registration."
  (when md-embed-edit--preview
    (md-embed-edit--restore-site md-embed-edit--preview)
    (delete-overlay md-embed-edit--preview))
  (let ((host (plist-get md-embed-edit--session :host))
        (draft (current-buffer)))
    (when (buffer-live-p host)
      (with-current-buffer host
        (when (eq draft md-embed-edit--draft)
          (md-embed-edit--detach)
          (setq md-embed-edit--draft nil))))))

(defun md-embed-edit--show (&rest _change)
  "Mirror the current draft in the host without parsing or scanning notes."
  (when (and md-embed-edit--preview (overlay-buffer md-embed-edit--preview))
    (let ((block (plist-get md-embed-edit--session :block)))
      (overlay-put md-embed-edit--preview 'after-string
                   (md-embed--card
                    (list :name (plist-get block :name) :heading "Draft"
                          :text (buffer-substring-no-properties
                                 1 (min (point-max) 2401)))
                    (overlay-get md-embed-edit--preview
                                 'md-embed-column))))))

(defun md-embed-edit-cancel ()
  "Close this embedded draft without modifying either note."
  (interactive)
  (unless md-embed-edit--session (user-error "No active embedded draft"))
  (let ((host (plist-get md-embed-edit--session :host)))
    (set-buffer-modified-p nil)
    (quit-window t)
    (when (buffer-live-p host) (pop-to-buffer host))))

(defun md-embed-edit-apply ()
  "Apply the draft to its original note, keeping the change unsaved."
  (interactive)
  (let* ((session md-embed-edit--session)
         (host (plist-get session :host))
         (block (plist-get session :block)))
    (unless (and session (buffer-live-p host)
                 (not (buffer-narrowed-p))
                 (with-current-buffer host
                   (and (equal (md-block--root) (plist-get session :root))
                        (equal buffer-file-name (plist-get session :host-file))
                        (member (plist-get block :id) (md-embed--ids)))))
      (user-error "Host or reference changed; keep this draft or cancel it"))
    (let ((record (md-embed-edit--apply block (buffer-substring-no-properties
                                                (point-min) (point-max)))))
      (with-current-buffer host (setq md-embed-edit--last record)))
    (md-embed-edit-cancel)
    (message (substitute-command-keys
              "Applied to %s (unsaved); \\[md-block-undo-embed-edit] to undo")
             (plist-get block :name))))

(defvar-keymap md-embed-edit-mode-map
  :doc "Keys for a live embedded block draft."
  "C-c C-c" #'md-embed-edit-apply
  "C-c C-k" #'md-embed-edit-cancel)

(define-derived-mode md-embed-edit-mode text-mode "MD Block"
  "Edit one referenced block in a draft with a live preview."
  (setq-local header-line-format "  Edit block     C-c C-c  Apply     C-c C-k  Cancel")
  (setq-local buffer-auto-save-file-name nil)
  (add-hook 'kill-buffer-hook #'md-embed-edit--cleanup nil t)
  (add-hook 'change-major-mode-hook #'md-embed-edit--cleanup nil t))

;;;###autoload
(defun md-block-edit-embed ()
  "Edit the block embedded at point, previewing changes in its host."
  (interactive)
  (when (buffer-live-p md-embed-edit--draft)
    (user-error "An embedded edit is already open for this note"))
  (let* ((site (cl-find-if (lambda (o) (overlay-get o 'md-embed-id))
                           (overlays-at (point))))
         (block (and site (overlay-get site 'md-embed-block))))
    (unless (consp block) (user-error "Place point on a resolved rendered embed"))
    (let* ((host (current-buffer))
           (root (md-block--root))
           (body (plist-get (md-embed-edit--parts (md-embed-edit--resolve block)) :body))
           (draft (generate-new-buffer (format "*Edit %s*" (plist-get block :name))))
           (preview (make-overlay (overlay-start site) (overlay-end site))))
      (overlay-put preview 'priority 200)
      (overlay-put preview 'display "")
      (overlay-put preview 'md-embed-column
                   (or (overlay-get site 'md-embed-column) 0))
      ;; The draft shows in place of the embed until it is painted again.
      (overlay-put site 'after-string nil)
      (overlay-put preview 'face '(:inherit default :underline nil))
      (setq md-embed-edit--draft draft)
      (add-hook 'md-block-backlinks-mode-hook #'md-embed-edit--detach nil t)
      (add-hook 'change-major-mode-hook #'md-embed-edit--detach nil t)
      (add-hook 'md-block-ids-updated-hook #'md-embed-edit--detach nil t)
      (with-current-buffer draft
        (md-embed-edit-mode)
        (setq-local md-notes-directory root
                    md-embed-edit--preview preview
                    md-embed-edit--session
                    (list :host host :root root :host-file (buffer-file-name host)
                          :block block))
        (insert body)
        (goto-char 1)
        (setq buffer-undo-list nil)
        (set-buffer-modified-p nil)
        (add-hook 'after-change-functions #'md-embed-edit--show nil t)
        (md-embed-edit--show))
      (pop-to-buffer draft '((display-buffer-below-selected)
                             (window-height . 9))))))

;;;###autoload
(defun md-block-undo-embed-edit ()
  "Undo the last embedded edit from this host unless its source changed."
  (interactive)
  (unless md-embed-edit--last (user-error "No embedded edit to undo here"))
  (md-embed-edit--apply md-embed-edit--last (plist-get md-embed-edit--last :body))
  (setq md-embed-edit--last nil)
  (message "Restored the source block (unsaved)"))

(provide 'md-embed-edit)
;;; md-embed-edit.el ends here
