;;; md-wiki.el --- Follow and create wiki links -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A [[name]] may come before the thing it names.  Uncreated names are
;; ordinary links that lead nowhere yet: they are counted, listed and
;; completed, and nothing is written until asked.
;;
;; Creating a name adds a heading to one note, `md-store-concept-file',
;; instead of a file per word.  Its persistent identity makes it a block
;; like any other.  Giving it a file of the same name later takes over all
;; links, because files come first.  Creation only edits the draft.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'md-mode)
(require 'md-block)
(require 'md-notes)
(require 'md-store)

;;;; Looking up names

(defun md-wiki--file ()
  "Return the note containing the links of this buffer.
Links elsewhere resolve as if written at the workspace root."
  (condition-case nil
      (md-block--file (or buffer-file-name default-directory))
    (user-error (expand-file-name "scratch.md" (md-block--root)))))

(defun md-wiki--missing-p (target)
  "Return non-nil if TARGET is uncreated or a note that is gone."
  (or (md-store-link-raw-p target)
      (and (file-name-absolute-p target)
           (not (file-exists-p target))
           (not (get-file-buffer target)))))

(defun md-wiki--resolve (name)
  "Return (STORE . TARGET) for a link to NAME in this buffer.
Look through the whole workspace before calling a name uncreated: other
programs may have added its note."
  (let* ((file (md-wiki--file))
         (store (md-store-sync))
         (target (md-store-resolve-name store file name)))
    (when (md-wiki--missing-p target)
      (setq store (md-store-sync t)
            target (md-store-resolve-name store file name)))
    (cons store target)))

;;;; Following links

(defun md-wiki--goto-fragment (fragment)
  "Move to FRAGMENT of a wiki link, a heading path or a block name."
  (when (bound-and-true-p md-render-view-mode) (md-mode-show-source))
  (when (buffer-narrowed-p) (user-error "Widen the note before jumping"))
  (let* ((block (string-prefix-p "^" fragment))
         (title (md-store-link-normalize
                 (string-trim (car (last (split-string fragment "#" t))))))
         (position
          (if block
              (save-excursion
                (goto-char (point-min))
                (let ((case-fold-search t))
                  (when (re-search-forward
                         (concat "\\(?:^\\|[ \t]\\)" (regexp-quote fragment) "[ \t]*$") nil t)
                    (match-beginning 0))))
            (plist-get (seq-find (lambda (node)
                                   (equal title (md-store-link-normalize
                                                 (md-wiki--title node))))
                                 (md-syntax-nodes 'heading))
                       :begin))))
    (if position
        (progn (goto-char position)
               (when block (goto-char (pos-bol))))
      (message "No “%s” in this note" fragment))))

(defun md-wiki--title (node)
  "Return the title of heading NODE without its identity."
  (string-trim (replace-regexp-in-string
                md-syntax-block-id-regexp "" (plist-get node :title))
               nil "[ \t]+#+[ \t]*\\|[ \t]+"))

(defun md-wiki--open-attachment (path)
  "Open the attachment at PATH, relative to this note or the workspace."
  (let ((path (string-remove-prefix "/" path)))
    (if-let* ((file (seq-find #'file-exists-p
                              (list (expand-file-name path)
                                    (expand-file-name path (md-block--root))))))
        (find-file file)
      (user-error "No such attachment: %s" path))))

;;;###autoload
(defun md-wiki-open (content)
  "Follow the wiki link with CONTENT, the text between its brackets.
Offer to create a name that has no note or concept entry yet."
  (pcase-let* ((`(,path ,fragment ,_label) (md-syntax-wiki-parts content))
               (name (md-store-link-name content)))
    (cond
     ((string-empty-p path)
      (md-wiki--goto-fragment (or fragment "")))
     ((string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*://" path) (browse-url path))
     ((not name) (md-wiki--open-attachment path))
     (t
      (let ((target (cdr (md-wiki--resolve name))))
        (cond
         ((not (md-store-link-raw-p target))
          (if (file-name-absolute-p target)
              (md-notes--visit target)
            (md-block-open-link (concat "md-block:" target)))
          (when fragment (md-wiki--goto-fragment fragment)))
         ((y-or-n-p (format "“%s” is not created yet.  Add it to %s? "
                            name md-store-concept-file))
          (md-wiki-create name))
         (t (message "“%s” stays uncreated" name))))))))

;;;; Creating concept entries

(defun md-wiki--concept-buffer ()
  "Return an editable buffer for the concept file, without saving it."
  (let* ((file (md-block--file (expand-file-name md-store-concept-file
                                                 (md-block--root))))
         (buffer (find-file-noselect file)))
    (with-current-buffer buffer
      (when (bound-and-true-p md-render-view-mode) (md-mode-show-source))
      (when (or buffer-read-only (buffer-narrowed-p))
        (user-error "Make %s writable and widen it first" md-store-concept-file))
      (unless (verify-visited-file-modtime buffer)
        (user-error "%s changed on disk; revert it first" md-store-concept-file)))
    buffer))

(defun md-wiki--add-entry (name)
  "Give NAME an entry in the current concept buffer and return its position.
Mark an existing heading of that name instead of adding a second one.
New entries go last, at the level of the topmost existing entries."
  (let* ((key (md-store-link-normalize name))
         (nodes (md-syntax-nodes 'heading))
         (id-p (lambda (node)
                 (string-match-p md-syntax-block-id-regexp
                                 (buffer-substring-no-properties
                                  (plist-get node :begin)
                                  (save-excursion (goto-char (plist-get node :begin))
                                                  (pos-eol))))))
         (old (seq-find (lambda (node)
                          (equal key (md-store-link-normalize (md-wiki--title node))))
                        nodes))
         (comment (concat " <!-- md-block:" (md-block-new-id) " -->")))
    (cond
     ((and old (funcall id-p old)) (plist-get old :begin))
     (old
      (goto-char (plist-get old :begin))
      (goto-char (pos-eol))
      (when (re-search-backward "[ \t]+#+[ \t]*$" (pos-bol) t)
        (goto-char (match-beginning 0)))
      (insert comment)
      (plist-get old :begin))
     (t
      (let ((level (cl-loop for node in nodes
                            when (funcall id-p node)
                            minimize (plist-get node :level))))
        (goto-char (point-max))
        (skip-chars-backward " \t\n")
        (delete-region (point) (point-max))
        (unless (bobp) (insert "\n\n"))
        (let ((begin (point)))
          (insert (make-string (or level 1) ?#) " " name comment "\n\n")
          begin))))))

(defun md-wiki--create (names)
  "Add entries for NAMES to the concept file as one undoable change.
Return its buffer and the position of the last entry."
  (dolist (name names)
    (when (or (string-empty-p (string-trim name))
              (string-match-p "[][|#[:cntrl:]]\\|<!--\\|\\`\\.\\.?/" name)
              (> (string-width name) 100))
      (user-error "Not a usable concept name: %s" name)))
  (let ((buffer (md-wiki--concept-buffer)) position)
    (with-current-buffer buffer
      (undo-boundary)
      (atomic-change-group
        (save-excursion
          (dolist (name names) (setq position (md-wiki--add-entry (string-trim name))))))
      (undo-boundary)
      (md-store-sync)
      (md-wiki--refontify))
    (cons buffer position)))

(defun md-wiki--refontify ()
  "Update the faces of wiki links in open notes after names changed."
  (dolist (pair (md-block--live-notes))
    (with-current-buffer (cdr pair)
      (unless (bound-and-true-p md-render-view-mode)
        (font-lock-flush)))))

(defun md-wiki--name-at-point ()
  "Return the note name of the wiki link at point, or nil."
  (if (derived-mode-p 'md-wiki-list-mode)
      (tabulated-list-get-id)
    (when-let* (((derived-mode-p 'md-mode))
                (content (md-mode-wiki-link-at-point)))
      (md-store-link-name content))))

(defun md-wiki--read-name (prompt)
  "Read an uncreated name with PROMPT, defaulting to the link at point."
  (let ((default (md-wiki--name-at-point)))
    (completing-read (format-prompt prompt default)
                     (mapcar #'car (md-store-unresolved (md-store-sync)))
                     nil nil nil nil default)))

;;;###autoload
(defun md-wiki-create (name)
  "Create the concept entry NAME in `md-store-concept-file' and visit it.
All links to NAME then lead there.  Only the draft changes: save the
file to keep the entry, or undo to drop it."
  (interactive (list (md-wiki--read-name "Create concept")))
  (let ((target (cdr (md-wiki--resolve name))))
    (unless (md-store-link-raw-p target)
      (user-error "“%s” already exists" name)))
  (pcase-let ((`(,buffer . ,position) (md-wiki--create (list name))))
    (pop-to-buffer buffer)
    (goto-char position)
    (forward-line 1)
    (message "Added “%s”; %s is not saved yet" name md-store-concept-file)))

;;;; Uncreated names

(defvar-keymap md-wiki-list-mode-map
  :doc "Keys for the list of uncreated names."
  :parent tabulated-list-mode-map
  "RET" #'md-wiki-mentions
  "m" #'md-wiki-list-mark
  "u" #'md-wiki-list-unmark
  "c" #'md-wiki-list-create)

(define-derived-mode md-wiki-list-mode tabulated-list-mode "MD Uncreated"
  "List names that notes link to but nothing explains yet."
  (setq tabulated-list-padding 2
        tabulated-list-format [("Name" 36 t)
                               ("Links" 7 md-wiki--fewer-p :right-align t)
                               ("Notes" 7 md-wiki--fewer-p :right-align t)]
        tabulated-list-sort-key nil)
  (add-hook 'tabulated-list-revert-hook #'md-wiki--list-update nil t)
  (tabulated-list-init-header))

(defun md-wiki--fewer-p (a b)
  "Sort list entry A before B by the count in the current sort column."
  (let ((column (if (equal (car tabulated-list-sort-key) "Links") 1 2)))
    (< (string-to-number (aref (cadr a) column))
       (string-to-number (aref (cadr b) column)))))

(defun md-wiki--list-update ()
  "Read the uncreated names of the workspace again."
  (setq tabulated-list-entries
        (cl-loop for (name links notes) in (md-store-unresolved (md-store-sync t))
                 collect (list name (vector name (number-to-string links)
                                            (number-to-string notes))))
        mode-line-process (format " %d" (length tabulated-list-entries))))

;;;###autoload
(defun md-wiki-uncreated ()
  "List names that notes link to without a note or concept entry.
Mark names and create their entries together in the concept file."
  (interactive)
  (let* ((root (md-block--root))
         (buffer (md-notes--view-buffer "*MD Uncreated*" 'md-wiki-list-mode)))
    (with-current-buffer buffer
      (md-wiki-list-mode)
      (setq-local md-block-directory root default-directory root)
      (md-wiki--list-update)
      (tabulated-list-print))
    (pop-to-buffer-same-window buffer)
    (message (substitute-command-keys
              "\\<md-wiki-list-mode-map>\\[md-wiki-mentions] Mentions  \
\\[md-wiki-list-mark] Mark  \\[md-wiki-list-create] Create  \
\\[revert-buffer] Refresh"))))

(defun md-wiki-list-mark ()
  "Mark the name on this line for creation."
  (interactive nil md-wiki-list-mode)
  (tabulated-list-put-tag "*" t))

(defun md-wiki-list-unmark ()
  "Remove the mark from the name on this line."
  (interactive nil md-wiki-list-mode)
  (tabulated-list-put-tag " " t))

(defun md-wiki--marked ()
  "Return the marked names in list order."
  (save-excursion
    (goto-char (point-min))
    (cl-loop until (eobp)
             when (and (tabulated-list-get-id) (eq (char-after) ?*))
             collect (tabulated-list-get-id)
             do (forward-line 1))))

(defun md-wiki-list-create ()
  "Create concept entries for the marked names, or the one on this line."
  (interactive nil md-wiki-list-mode)
  (let ((names (or (md-wiki--marked)
                   (list (or (tabulated-list-get-id) (user-error "No name here"))))))
    (when (y-or-n-p (format "Add %s to %s? "
                            (if (cdr names) (format "%d names" (length names))
                              (format "“%s”" (car names)))
                            md-store-concept-file))
      (md-wiki--create names)
      (revert-buffer)
      (message "Added %d to %s, not saved yet" (length names) md-store-concept-file))))

;;;###autoload
(defun md-wiki-mentions (name)
  "Show all links leading to the same place as a link to NAME here."
  (interactive (list (or (md-wiki--name-at-point)
                         (md-wiki--read-name "Mentions of"))))
  (md-notes--results 'mentions (cons name (cdr (md-wiki--resolve name)))))

;;;; Completion

(defvar md-wiki--names nil
  "Cached (GENERATION STORE . NAMES) for completion.")

(defun md-wiki--names ()
  "Return the names to complete, from the last snapshot of the index.
Give a note by its bare name, or its path if several share the name."
  (when-let* ((store (md-store-cached))
              (state (md-store-wiki store)))
    (unless (and (eql (car md-wiki--names) (md-store-generation store))
                 (eq (cadr md-wiki--names) store))
      (let ((names (make-hash-table :test #'equal))
            (table (md-store--link-table store)))
        (maphash (lambda (_ entries)
                   (dolist (entry entries)
                     (puthash (if (cdr entries)
                                  (file-name-sans-extension
                                   (substring (cdr entry) (length (md-store-root store))))
                                (file-name-base (cdr entry)))
                              "  Note" names)))
                 (plist-get table :files))
        (dolist (concept (cdr (plist-get state :names)))
          (unless (gethash (car concept) names)
            (puthash (car concept) "  Concept" names)))
        (maphash (lambda (_ target)
                   (when (and (md-store-link-raw-p target)
                              (not (gethash (substring target 2) names)))
                     (puthash (substring target 2) "  Not created" names)))
                 (plist-get state :targets))
        (setq md-wiki--names (cl-list* (md-store-generation store) store names))))
    (cddr md-wiki--names)))

(defun md-wiki--close (_name status)
  "Close the brackets after completion with STATUS finished."
  (when (eq status 'finished)
    (if (looking-at-p "\\]\\]") (forward-char 2) (insert "]]"))))

(defun md-wiki-completion-at-point ()
  "Complete the name in an unfinished wiki link."
  (when-let* (((not (bound-and-true-p md-render-view-mode)))
              (start (save-excursion
                       (and (search-backward "[[" (pos-bol) t) (+ (point) 2))))
              ((not (string-match-p "[]|#]" (buffer-substring-no-properties
                                             start (point)))))
              (names (md-wiki--names)))
    (list start (point) names :exclusive 'no
          :annotation-function (lambda (name) (gethash name names))
          :exit-function #'md-wiki--close)))

(provide 'md-wiki)
;;; md-wiki.el ends here
