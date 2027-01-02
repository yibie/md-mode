;;; md-board.el --- Markdown references on an optional whiteboard -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Explicitly attach one local workspace to a board.  The document is not
;; trusted to choose the directory, invoke Lisp, or supply paths to visit.
;; All previews come from the effective store, never the drawing's labels.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'md-mode)
(require 'md-notes)
(require 'md-embed)
(require 'md-block)
(require 'md-store)
(require 'md-store-board)
(require 'md-syntax)

(declare-function excali-board-target "excali-board" ())
(declare-function excali-board-open "excali-board" (file))
(declare-function excali-board-set-provider "excali-board-object" (name callbacks))
(declare-function excali-board-object-reference "excali-board-object" (provider space scope key))
(declare-function excali-board-object-selection "excali-board-object" ())
(declare-function excali-board-selection-ids "excali-board-object" ())
(declare-function excali-board-connection "excali-board-object" ())
(declare-function excali-board-connection-current-p "excali-board-object" (revision))
(declare-function excali-board-insert-object "excali-board-object" (ref))
(declare-function excali-board-refresh-objects "excali-board-object" (&optional name))

(defvar-local md-board--root nil)
(defvar-local md-board--space nil)
(defvar-local md-board--timer nil)
(defvar-local md-board--last-relation nil
  "Guarded inverse of this board's last explicit relationship edit.")
(defvar md-board--boards nil)
(defvar md-board-mode)

(defun md-board--require ()
  "Check for the optional native board API at the command boundary."
  (unless (and (require 'excali-board nil t)
               (fboundp 'excali-board-set-provider)
               (fboundp 'excali-board-target))
    (user-error "Whiteboard references need excali-mode with object cards")))

(defun md-board--workspace ()
  "Return the configured canonical local workspace."
  (unless (and md-notes-directory (not (file-remote-p md-notes-directory))
               (file-directory-p md-notes-directory))
    (user-error "Set a local md-notes-directory first"))
  (file-name-as-directory (file-truename md-notes-directory)))

(defun md-board--store (&optional full)
  "Get this board's snapshot with an optional FULL disk check."
  (unless (and md-board-mode md-board--root) (user-error "Enable md-board-mode first"))
  (let ((md-notes-directory md-board--root))
    (unless (equal md-board--root (md-board--workspace))
      (user-error "Board workspace changed on disk"))
    (md-store-sync full)))

(defun md-board--ref (key)
  "Convert indexed KEY to a portable reference in the current workspace."
  (let ((note (file-name-absolute-p key)))
    (when (and note (not (string-prefix-p md-board--root key)))
      (user-error "Note outside the board workspace"))
    (excali-board-object-reference
     "markdown" md-board--space (if note "note" "block")
     (if note (substring key (length md-board--root)) key))))

(defun md-board--key (ref)
  "Return a local index key for REF, or nil for invalid and foreign data."
  (let ((key (alist-get 'key ref))
        (case-fold-search nil))
    (when (and (equal "markdown" (alist-get 'provider ref))
               (equal md-board--space (alist-get 'space ref))
               (stringp key))
      (pcase (alist-get 'scope ref)
        ("note"
         (when (and (string-suffix-p ".md" key)
                    (not (string-match-p
                          "\\`[/~]\\|[:[:cntrl:]\\\\]\\|//\\|\\(?:\\`\\|/\\)\\.\\.?/" key)))
           (concat md-board--root key)))
        ("block" (when (string-match-p
                        (concat "\\`" md-syntax-block-token-regexp "\\'") key)
                   key))))))

(defun md-board--resolve (refs)
  "Batch-resolve REFS to plain summaries, never serialized card content."
  (let* ((keys (mapcar #'md-board--key refs))
         (store (md-board--store))
         (rows (md-store-board-records store (delq nil (copy-sequence keys)))))
    (cl-loop for ref in refs for key in keys
             for row = (gethash key rows)
             when row collect
             (let* ((file (plist-get row :file))
                    (body (plist-get row :label))
                    (title (plist-get row :title))
                    (block (plist-get row :id)))
               (cons ref
                     (list :title (concat (file-name-nondirectory file)
                                          (if block "  ·  Block" "  ·  Note"))
                           :lines (delete-dups
                                   (delq nil
                                         (list (truncate-string-to-width title 70 nil nil "…")
                                               (and body (md-embed-plain-text body)))))))))))

(defun md-board--record (store ref)
  "Require a unique STORE row for REF."
  (let ((key (md-board--key ref)))
    (or (and key (gethash key (md-store-board-records store (list key))))
        (user-error "Reference missing, duplicated or outside this workspace"))))

(defun md-board--visit (ref)
  "Open REF at its current source position after verifying its revision."
  (let* ((md-notes-directory md-board--root)
         (row (md-board--record (md-board--store t) ref))
         (buffer (md-notes-source-buffer row)))
    (pop-to-buffer buffer '((display-buffer-reuse-window display-buffer-pop-up-window)
                            (inhibit-same-window . t)))
    (md-mode-show-source)
    (goto-char (max 1 (plist-get row :position)))))

(defun md-board--refresh-idle (board)
  "Refresh BOARD after a burst of edits, never from redisplay."
  (when (buffer-live-p board)
    (with-current-buffer board
      (setq md-board--timer nil)
      (when md-board-mode
        (condition-case err
            (excali-board-refresh-objects "markdown")
          (user-error (message "Board refresh: %s" (error-message-string err))))))))

(defun md-board--changed (&rest _)
  "Coalesce source changes without consulting the store or filesystem."
  (let ((file buffer-file-name))
    (when file
      (dolist (board md-board--boards)
        (when (buffer-live-p board)
          (with-current-buffer board
            (when (and md-board--root (string-prefix-p md-board--root file)
                       (null md-board--timer))
              (setq md-board--timer
                    (run-with-idle-timer 0.5 nil #'md-board--refresh-idle board)))))))))

(defun md-board--watch ()
  "Watch live Markdown drafts while at least one board is attached."
  (when (and (derived-mode-p 'md-mode) buffer-file-name)
    (dolist (hook '(after-change-functions after-revert-hook after-save-hook
                                           kill-buffer-hook))
      (add-hook hook #'md-board--changed nil t))))

(defun md-board--stop ()
  "Detach only this board's provider and release source hooks when unused."
  (when md-board--timer (cancel-timer md-board--timer))
  (setq md-board--timer nil md-board--root nil md-board--space nil
        md-board--last-relation nil
        md-board--boards (delq (current-buffer) md-board--boards))
  (remove-hook 'kill-buffer-hook #'md-board--stop t)
  (remove-hook 'change-major-mode-hook #'md-board--stop t)
  (unless md-board--boards
    (remove-hook 'md-mode-hook #'md-board--watch)
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (derived-mode-p 'md-mode)
          (dolist (hook '(after-change-functions after-revert-hook after-save-hook
                                                 kill-buffer-hook))
            (remove-hook hook #'md-board--changed t))))))
  (when (and (derived-mode-p 'excali-board-mode)
             (fboundp 'excali-board-set-provider))
    (excali-board-set-provider "markdown" nil)))

(defun md-board--start ()
  "Connect the current board to its explicitly configured source."
  (unless (derived-mode-p 'excali-board-mode) (user-error "Not an excali board"))
  (md-board--require)
  (let ((root (md-board--workspace)))
    (when (and md-board--root (not (equal root md-board--root)))
      (user-error "Board already attached to another workspace"))
    (setq md-board--root root md-board--space (secure-hash 'sha256 root)))
  (unless md-board--boards
    (add-hook 'md-mode-hook #'md-board--watch)
    (dolist (buffer (buffer-list)) (with-current-buffer buffer (md-board--watch))))
  (cl-pushnew (current-buffer) md-board--boards)
  (add-hook 'kill-buffer-hook #'md-board--stop nil t)
  (add-hook 'change-major-mode-hook #'md-board--stop nil t)
  (excali-board-set-provider "markdown" (list :resolve #'md-board--resolve
                                              :visit #'md-board--visit)))

;;;###autoload
(define-minor-mode md-board-mode
  "Connect this excali board to the local Markdown workspace.
Only references to the explicitly selected directory can resolve."
  :lighter " MD" :group 'md
  (if (not md-board-mode) (md-board--stop)
    (unless md-board--root
      (let (ready)
        (unwind-protect
            (progn (md-board--start) (setq ready t))
          (unless ready (setq md-board-mode nil) (md-board--stop)))))))

;;;###autoload
(defun md-board-refresh ()
  "Recheck disk membership and refresh this board without changing layout."
  (interactive)
  (md-board--store t)
  (excali-board-refresh-objects "markdown"))

(defun md-board--attach (board root)
  "Attach BOARD to ROOT, refusing cross-workspace insertion."
  (unless (and (buffer-live-p board)
               (with-current-buffer board (derived-mode-p 'excali-board-mode)))
    (user-error "No live target board"))
  (with-current-buffer board
    (when (and md-board--root (not (equal root md-board--root)))
      (user-error "Target board belongs to a different workspace"))
    (unless md-board-mode
      (let ((md-notes-directory root)) (md-board-mode 1))))
  board)

;;;###autoload
(defun md-board-open (file)
  "Open a saved whiteboard FILE using the configured workspace."
  (interactive "fWhiteboard: ")
  (md-board--require)
  (let ((root (md-board--workspace)))
    (md-board--attach (excali-board-open file) root)))

(defun md-board--capture (board block)
  "Send the current file or BLOCK to BOARD, choosing a target if nil."
  (md-board--require)
  (unless (and (derived-mode-p 'md-mode) buffer-file-name
               (not (file-remote-p buffer-file-name))
               (string-suffix-p ".md" buffer-file-name))
    (user-error "Use a local file-backed Markdown note"))
  (let* ((source (current-buffer))
         (root (md-board--workspace))
         (file (file-truename buffer-file-name))
         (stamp (buffer-chars-modified-tick))
         (pos (point)))
    (unless (string-prefix-p root file) (user-error "Note outside workspace"))
    (let ((target (md-board--attach (or board (excali-board-target)) root)))
      (with-current-buffer source
        (unless (and (= stamp (buffer-chars-modified-tick)) (= pos (point))
                     (equal file (file-truename buffer-file-name)))
          (user-error "Source changed while choosing a board"))
        (atomic-change-group
          (let ((key (if block (md-block-add-id) file)))
            (with-current-buffer target
              (excali-board-insert-object (md-board--ref key))))))
      (pop-to-buffer target))))

;;;###autoload
(defun md-board-add-note (&optional board)
  "Add the current note to BOARD without writing an ID or saving the file."
  (interactive)
  (md-board--capture board nil))

;;;###autoload
(defun md-board-add-block (&optional board)
  "Add the source block at point to BOARD, confirming any new ID first."
  (interactive)
  (md-board--capture board t))

;;;###autoload
(defun md-board-insert-note (file)
  "Insert a Markdown note FILE into this board."
  (interactive (list (read-file-name "Note: " md-board--root nil t)))
  (unless (and md-board-mode (not (file-remote-p file)))
    (user-error "Use a local note on a connected board"))
  (excali-board-insert-object (md-board--ref (file-truename file))))

(defun md-board-add-reference (key &optional board)
  "Send just KEY to BOARD, asking for a board when omitted.
KEY is an indexed absolute note path or existing persistent block ID.
Never infer an ID from a title or position, or create one here."
  (md-board--require)
  (let* ((root (md-board--workspace))
         (target (md-board--attach (or board (excali-board-target)) root)))
    (with-current-buffer target
      (md-board--store t)
      (excali-board-insert-object (md-board--ref key)))
    (pop-to-buffer target)))

(defun md-board--connection ()
  "Get a single directed connection in this workspace without doing I/O."
  (when-let* (((bound-and-true-p md-board-mode))
              ((fboundp 'excali-board-connection))
              (edge (excali-board-connection))
              ((md-board--key (plist-get edge :from)))
              ((md-board--key (plist-get edge :to))))
    edge))

(defun md-board-selection-stamp ()
  "Identify the selected occurrences and their references without I/O."
  (list (excali-board-selection-ids) (excali-board-object-selection)
        (md-board--connection)))

(defun md-board-actions ()
  "Return actions available on this board without querying any documents."
  (let ((refs (excali-board-object-selection))
        (edge (md-board--connection)))
    (append
     (when edge
       (if (plist-get edge :token)
           '(("Rename relation" md-board-rename-relation)
             ("Reverse relation" md-board-reverse-relation)
             ("Remove relation from Markdown" md-board-remove-relation)
             ("Detach arrow only" md-board-detach-relation))
         '(("Create knowledge relation" md-board-write-relation)
           ("Reverse plain arrow" excali-board-reverse-connection))))
     (when (and md-board--last-relation
                (excali-board-connection-current-p
                 (plist-get md-board--last-relation :revision)))
       '(("Undo last relation edit" md-board-undo-relation)))
     (when (and refs (cl-every #'md-board--key refs))
       (pcase (length refs)
         (1 '(("Visit source" excali-board-visit)))
         (2 '(("Draw board connection" excali-board-connect)))))
     '(("Fit board" excali-zoom-to-fit)
       ("Add note" md-board-insert-note)
       ("Refresh references" md-board-refresh)))))

(provide 'md-board)
;;; md-board.el ends here
