;;; md-notes.el --- Markdown workspace commands and navigation -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Commands use the explicit block directory.  Completion only needs paths;
;; search and relationship views take a snapshot on demand, not while typing.
;; Each jump to an offset checks the original note before moving point.

;;; Code:

(require 'button)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'md-store)
(require 'md-block)
(require 'md-embed)

(declare-function md-mode-show-source "md-mode" ())

(defconst md-notes--commands
  '(("Object   Actions at point" . md-act)
    ("Note     Switch note" . md-notes-switch)
    ("Note     New note" . md-notes-new)
    ("Note     Today's daily note" . md-daily-today)
    ("Note     Daily note of a day" . md-daily-goto)
    ("Note     Recent daily notes" . md-daily-view)
    ("Insert   Link to a day" . md-daily-insert-link)
    ("Note     Search text" . md-notes-search)
    ("Note     Incoming and outgoing links" . md-notes-references)
    ("Note     Properties" . md-property-panel)
    ("Note     Set one note property" . md-notes-set-property)
    ("Note     Refresh property completions" . md-property-refresh-completions)
    ("Note     Check property types" . md-property-check-types)
    ("View     Database" . md-notes-database)
    ("View     Object properties" . md-property-database)
    ("Task     Set priority or date" . md-task-set-field)
    ("Task     TODO list" . md-task-list)
    ("Task     Agenda" . md-task-agenda)
    ("Task     Calendar" . md-task-calendar)
    ("View     Kanban" . md-notes-kanban)
    ("Insert   Saved database view" . md-view-insert)
    ("View     Refresh workspace index" . md-store-refresh)
    ("View     Local graph" . md-notes-graph)
    ("View     Global graph" . md-notes-global-graph)
    ("View     Block graph" . md-notes-block-graph)
    ("View     Render / source" . md-mode-toggle-markup)
    ("Export   Typst source" . md-export-typst)
    ("Export   PDF via Typst" . md-export-typst-pdf)
    ("View     Table of contents" . md-mode-toggle-toc)
    ("Block    Select" . md-block-mark)
    ("Block    Copy without IDs" . md-block-copy)
    ("Block    Move" . md-block-move-to)
    ("Block    Undo cross-note move" . md-block-undo-move)
    ("Block    Jump to block" . md-block-jump)
    ("Link     Names not created yet" . md-wiki-uncreated)
    ("Link     Create concept entry" . md-wiki-create)
    ("Link     Mentions of a name" . md-wiki-mentions)
    ("Link     Link to block" . md-block-insert-link)
    ("Link     Embed a block" . md-block-insert-embed)
    ("Link     Turn a block link into an embed or back" . md-block-toggle-embed)
    ("Link     Copy what is below the linked block" . md-block-copy-children)
    ("Link     Edit embedded source" . md-block-edit-embed)
    ("Link     Undo embedded edit" . md-block-undo-embed-edit)
    ("Link     Toggle visual backlinks" . md-block-backlinks-mode)
    ("Link     Expand backlinks" . md-block-toggle-backlinks)
    ("Link     Refresh references" . md-block-refresh-backlinks)
    ("Insert   Heading" . md-mode-insert-heading)
    ("Insert   Task" . md-mode-insert-todo-item)
    ("Insert   Quote" . md-mode-insert-blockquote)
    ("Insert   Code" . md-mode-insert-code)
    ("Insert   Callout" . md-mode-insert-callout)
    ("Insert   Table" . md-mode-table))
  "Searchable actions for the current note.")

;;;###autoload
(defun md-notes-command-menu ()
  "Choose an editing or navigation action without inserting a slash."
  (interactive)
  (let* ((choices
          (cl-loop for (label . command) in md-notes--commands
                   for key = (where-is-internal command nil t)
                   collect (cons (if key (format "%-38s %s" label (key-description key))
                                   label)
                                 command)))
         (choice (completing-read "Markdown / " choices nil t)))
    (call-interactively (cdr (assoc choice choices)))))

(defun md-notes--paths ()
  "Return relative paths paired with canonical files, including new drafts."
  (let* ((root (md-block--root))
         (live (md-block--live-notes))
         (files (delete-dups (append (md-block--files) (mapcar #'car live)))))
    (cl-loop for file in (sort files #'string<)
             collect (cons (file-relative-name file root) file))))

(defun md-notes--view-buffer (name mode)
  "Reuse a NAME buffer only when it is a generated view of type MODE."
  (let ((buffer (get-buffer name)))
    (if (and buffer (eq (buffer-local-value 'major-mode buffer) mode)
             (not (buffer-file-name buffer)))
        buffer
      (generate-new-buffer name))))

(defvar-local md-notes--saved-header nil
  "Original header while a generated view waits for its first snapshot.")

(defun md-notes--request (callback warm)
  "Request CALLBACK for a generated view, reusing a WARM inventory.
Never replace a populated view with a blank loading screen."
  (when md-notes--saved-header
    (setq header-line-format (car md-notes--saved-header)
          md-notes--saved-header nil))
  (md-store-request
   (lambda (ready)
     (when md-notes--saved-header
       (setq header-line-format (car md-notes--saved-header)
             md-notes--saved-header nil))
     (funcall callback ready))
   warm)
  (when (and (md-store-pending-p) (zerop (buffer-size)))
    (setq md-notes--saved-header (list header-line-format)
          header-line-format
          '(:eval (if (md-store-pending-p)
                      "  Indexing notes in the background…"
                    "  No index available.  Press g to retry.")))))

(defun md-notes--buffer (file &optional digest)
  "Return the buffer visiting FILE, checking optional snapshot DIGEST."
  (setq file (md-block--file file))
  (let ((buffer (or (get-file-buffer file)
                    (and (file-regular-p file) (find-file-noselect file)))))
    (unless (and buffer (verify-visited-file-modtime buffer)
                 (or (null digest)
                     (with-current-buffer buffer
                       (equal digest (secure-hash 'sha256 (md-block--source))))))
      (user-error "Note changed or unavailable; refresh the view: %s" file))
    buffer))

(defun md-notes-source-buffer (row)
  "Return the checked Markdown source buffer of indexed ROW.
Never create a missing note or run file-local code on a board jump."
  (let* ((file (md-block--file (plist-get row :file)))
         (enable-local-variables :safe)
         (enable-local-eval nil)
         (buffer (md-notes--buffer
                  (md-block--file file (file-exists-p file))
                  (plist-get row :digest))))
    (with-current-buffer buffer
      (when (buffer-narrowed-p) (user-error "Widen the note before editing"))
      (unless (derived-mode-p 'md-mode)
        (user-error "Open this note in md-mode first")))
    buffer))

(defun md-notes--visit (file &optional digest position)
  "Open FILE at optional source POSITION after verifying DIGEST."
  (let ((buffer (md-notes--buffer file digest)))
    (when position
      (with-current-buffer buffer
        (when (buffer-narrowed-p) (user-error "Widen the note before jumping"))
        (when (derived-mode-p 'md-mode) (md-mode-show-source))))
    (pop-to-buffer buffer)
    (when position (goto-char position))))

;;;###autoload
(defun md-notes-switch ()
  "Select a note by its relative path, including unsaved notes."
  (interactive)
  (let ((choices (md-notes--paths)))
    (unless choices (user-error (substitute-command-keys
                                 "No notes; use \\[md-notes-new] to start one")))
    (md-notes--visit (cdr (assoc (completing-read "Note: " choices nil t) choices)))))

;;;###autoload
(defun md-notes-new (name)
  "Open a new draft named NAME at the note root without saving it."
  (interactive "sNew note name: ")
  (when (or (string-empty-p (string-trim name))
            (string-match-p "[/\\\\\n\r\0]\\|\\`[ .~#]" name))
    (user-error "Use a plain filename without directories"))
  (let* ((file (expand-file-name (if (string-suffix-p ".md" name) name
                                   (concat name ".md"))
                                 (md-block--root))))
    (when (or (file-exists-p file) (file-symlink-p file) (get-file-buffer file))
      (user-error "Note already exists: %s" name))
    (find-file (md-block--file file))
    (when (and (zerop (buffer-size)) (not (file-exists-p file)))
      (insert "# " (file-name-base file) "\n\n"))))

(defun md-notes--search (query)
  "Return one hit per matching line of literal QUERY in effective note sources."
  (when (or (string-empty-p query) (string-match-p "[\n\r]" query))
    (user-error "Enter a nonempty single-line search"))
  (let ((case-fold-search t) hits)
    (pcase-dolist (`(,file . ,source) (md-block--documents))
      (with-temp-buffer
        (insert source)
        (goto-char 1)
        (let (digest)
          (while (search-forward query nil t)
            (let ((pos (match-beginning 0)))
              (unless digest (setq digest (secure-hash 'sha256 source)))
              (push (list :file file :digest digest :position pos
                          :line (line-number-at-pos pos)
                          :context (md-store-excerpt pos))
                    hits))
            (forward-line 1)))))
    (nreverse hits)))

(defun md-notes--network (&optional full)
  "Resolve active references; with FULL reconcile external changes too."
  (md-store-network (md-store-sync full)))

(defun md-notes--follow-button (button)
  "Visit the checked source location associated with BUTTON."
  (md-notes--visit (button-get button 'md-file) (button-get button 'md-digest)
                   (button-get button 'md-position)))

(defun md-notes--button (label file digest position &optional face)
  "Make LABEL a checked jump to FILE at POSITION with DIGEST and FACE."
  (insert-text-button label 'md-file file 'md-digest digest 'md-position position
                      'action #'md-notes--follow-button 'follow-link t
                      'help-echo file 'face (or face 'link)))

(defvar-local md-notes--query nil
  "Search text, source path or (NAME . TARGET) for this result.")
(defvar-local md-notes--kind nil "Type of note result in this buffer.")

(defvar-keymap md-notes-results-mode-map
  :doc "Keys for Markdown note search results."
  :parent special-mode-map
  "g" #'md-notes-refresh
  "n" #'forward-button
  "p" #'backward-button
  "RET" #'push-button)

(define-derived-mode md-notes-results-mode special-mode "MD Results"
  "Navigate matched lines or incoming and outgoing links."
  (setq-local truncate-lines nil word-wrap t))

(defun md-notes--section (title rows)
  "Insert TITLE and the source buttons in ROWS."
  (insert (propertize (format "  %s   %d\n\n" title (length rows))
                      'face '(:inherit bold :height 1.15)))
  (let* ((labels (cl-loop for row in rows
                          collect (format "%s:%d"
                                          (file-relative-name (plist-get row :file)
                                                              default-directory)
                                          (plist-get row :line))))
         (width (min 34 (or (cl-loop for name in labels maximize (string-width name)) 0))))
    (cl-loop for row in rows for label in labels do
             (insert "    ")
             (let* ((context (plist-get row :context))
                    (plain (if (eq md-notes--kind 'search) context
                             (replace-regexp-in-string
                              "\\[\\([^]]+\\)\\]([^)]*\\.md\\(?:#[^)]*\\)?)"
                              "\\1" context t)))
                    (start (point)))
               (md-notes--button
                (concat label (make-string (max 2 (+ 3 (- width (string-width label)))) ?\s)
                        plain)
                (plist-get row :file) (plist-get row :digest) (plist-get row :position)
                'font-lock-function-name-face)
               (add-face-text-property (+ start (length label)) (point) 'shadow)
               (insert "\n"))))
  (insert "\n"))

(defun md-notes--related (file &optional full)
  "Return reference rows for FILE, reconciling disk changes when FULL."
  (md-store-relations (md-store-sync full) file))

(defun md-notes-refresh (&optional warm)
  "Rebuild current results, reusing the file list when WARM."
  (interactive)
  (if (eq md-notes--kind 'search)
      (md-notes--refresh-now warm)
    (md-notes--request #'md-notes--refresh-now warm)))

(defun md-notes--refresh-now (warm)
  "Redraw the view, using the existing directory inventory if WARM."
  (let ((inhibit-read-only t)
        (rows (pcase md-notes--kind
                ('search (md-notes--search md-notes--query))
                ('mentions (md-store-mentions-of (md-store-sync (not warm))
                                                 (cdr md-notes--query)))
                (_ (md-notes--related md-notes--query (not warm))))))
    (erase-buffer)
    (insert "\n  " (propertize (pcase md-notes--kind
                                 ('search md-notes--query)
                                 ('mentions (car md-notes--query))
                                 (_ (file-relative-name md-notes--query (md-block--root))))
                               'face 'bold) "\n\n")
    (pcase md-notes--kind
      ('search (md-notes--section "Matches" rows))
      ('mentions (md-notes--section "Mentions" rows))
      (_ (md-notes--section "Incoming" (car rows))
         (md-notes--section "Outgoing" (cadr rows))))
    (goto-char (point-min))
    (when-let* ((first (next-button (point-min)))) (goto-char (button-start first)))
    (setq header-line-format "  RET  Visit     n / p  Navigate     g  Refresh     q  Close")
    (set-buffer-modified-p nil)))

(defun md-notes--results (kind query)
  "Open a result view for KIND and QUERY."
  (let* ((root (md-block--root))
         (buffer (md-notes--view-buffer
                  (pcase kind
                    ('search "*MD Search*")
                    ('mentions "*MD Mentions*")
                    (_ "*MD References*"))
                  'md-notes-results-mode)))
    (with-current-buffer buffer
      (md-notes-results-mode)
      (setq-local md-notes-directory root default-directory root
                  md-notes--kind kind md-notes--query query)
      (md-notes-refresh t))
    (pop-to-buffer-same-window buffer)))

;;;###autoload
(defun md-notes-search (query)
  "Search for literal QUERY in notes and unsaved drafts."
  (interactive "sFind in notes: ")
  (md-notes--results 'search query))

;;;###autoload
(defun md-notes-references ()
  "Show incoming links to this note and destinations of its outgoing links."
  (interactive)
  (md-notes--results 'references (md-block--file buffer-file-name)))

(provide 'md-notes)
;;; md-notes.el ends here
