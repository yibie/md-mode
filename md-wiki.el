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
(require 'md-embed)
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

(defvar md-wiki-create-functions nil
  "Functions that may start the note of a name that is not created yet.
Each is called with the name when its link is followed and returns
non-nil after starting the note; the concept file is then not offered.")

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
         ((run-hook-with-args-until-success 'md-wiki-create-functions name))
         ((y-or-n-p (format "“%s” is not created yet.  Add it to %s? "
                            name md-store-concept-file))
          (md-wiki-create name))
         (t (message "“%s” stays uncreated" name))))))))

;;;; Showing embeds

(defcustom md-wiki-embed-lines 20
  "How many lines of a note an embed such as \"![[note]]\" shows at most."
  :type 'natnum
  :group 'md-block)

(defun md-wiki--attachments (root)
  "Return a table of the images below ROOT by their lower-case file names.
Of two images with one name, keep the one with the shorter path.  Leave
out hidden names and symbolic links, as for notes."
  (let ((table (make-hash-table :test #'equal))
        (pending (list root)))
    (while pending
      (dolist (file (ignore-errors
                      (directory-files (pop pending) t "\\`[^.]")))
        (cond
         ((file-symlink-p file))
         ((file-directory-p file) (push file pending))
         ((member (downcase (or (file-name-extension file) ""))
                  image-file-name-extensions)
          (let* ((name (downcase (file-name-nondirectory file)))
                 (known (gethash name table)))
            (when (or (null known) (< (length file) (length known))
                      (and (= (length file) (length known))
                           (string< file known)))
              (puthash name file table)))))))
    table))

(defun md-wiki--excerpt (source fragment)
  "Return the part of the note SOURCE that FRAGMENT names, or nil.
A nil FRAGMENT means the note without its front matter.  Otherwise it is
a heading, which stands for its section, or \"^name\", which stands for
the paragraph or list item of that name."
  (with-temp-buffer
    (insert source)
    (goto-char (point-min))
    (cond
     ((null fragment)
      (buffer-substring (or (plist-get (car (md-syntax-nodes 'front-matter))
                                       :end)
                            (point-min))
                        (point-max)))
     ((string-prefix-p "^" fragment)
      (let ((case-fold-search t))
        (when (re-search-forward
               (concat "\\(?:^\\|[ \t]\\)" (regexp-quote fragment) "[ \t]*$")
               nil t)
          (let* ((name (match-beginning 0))
                 (alone (progn (goto-char name) (bolp))))
            (beginning-of-line)
            (if (and (not alone)
                     (looking-at "[ \t]*\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]"))
                ;; A list item, with the items below it.
                (let ((start (point))
                      (indentation (current-indentation)))
                  (while (and (zerop (forward-line 1))
                              (not (eobp))
                              (not (looking-at-p "[ \t]*$"))
                              (> (current-indentation) indentation)))
                  (buffer-substring start (point)))
              ;; A name on a line of its own follows its block.
              (goto-char name)
              (when alone (skip-chars-backward " \t\n"))
              (let ((end (point)))
                (buffer-substring
                 (if (re-search-backward "^[ \t]*$" nil t)
                     (pos-bol 2)
                   (point-min))
                 end)))))))
     (t
      (let* ((title (md-store-link-normalize
                     (string-trim (car (last (split-string fragment "#" t))))))
             (nodes (md-syntax-nodes 'heading))
             (tail (seq-drop-while
                    (lambda (node)
                      (not (equal title (md-store-link-normalize
                                         (md-wiki--title node)))))
                    nodes)))
        (when-let* ((heading (car tail)))
          (buffer-substring
           (plist-get heading :begin)
           (or (plist-get (seq-find (lambda (node)
                                      (<= (plist-get node :level)
                                          (plist-get heading :level)))
                                    (cdr tail))
                          :begin)
               (point-max)))))))))

(defun md-wiki--card (text caption)
  "Return TEXT beside a rule and above CAPTION, for display.
Show at most `md-wiki-embed-lines' lines of it."
  (let* ((rule (concat (propertize "│" 'face 'md-embed-rule) "  "))
         (plain (md-embed-plain-text
                 (replace-regexp-in-string
                  (concat " <!-- md-block:[^\n]*? -->"
                          "\\|\\(?:^\\|[ \t]+\\)\\^[[:alnum:]-]+[ \t]*$")
                  "" text t t)))
         (lines (split-string
                 (string-trim
                  (replace-regexp-in-string "\n\\{3,\\}" "\n\n" plain t t))
                 "\n"))
         (more (> (length lines) md-wiki-embed-lines)))
    (concat (mapconcat (lambda (line) (concat rule line))
                       (append (seq-take lines md-wiki-embed-lines)
                               (and more '("…")))
                       "\n")
            "\n" rule
            (propertize (concat "↗  " caption) 'face 'md-embed-origin))))

(defun md-wiki--note-source (file)
  "Return the current source of the note FILE, or nil if it cannot be read."
  (condition-case nil
      (if-let* ((buffer (get-file-buffer file)))
          (with-current-buffer buffer (md-block--source))
        (plist-get (md-block--read-note file) :source))
    (error nil)))

;;;###autoload
(defun md-wiki-embedder (file)
  "Return a function that says what the embeds in the note FILE show.
It is a value for `md-render-embed-function'.  An image is looked for
beside the note, then at that path in the workspace, then by its name
anywhere in the workspace.  A note shows as an excerpt; only notes in
the workspace can embed notes.

Call this in the buffer of the note while it still visits FILE, because
the index is brought up to date here, with the drafts of open notes."
  (let* ((root (and (bound-and-true-p md-block-directory)
                    (ignore-errors (md-block--root))))
         (root (and root (file-in-directory-p file root) root))
         (store (and root (ignore-errors (md-store-sync))))
         attachments)
    (lambda (content)
      (pcase-let ((`(,path ,fragment ,label) (md-syntax-wiki-parts content)))
        (if (member (downcase (or (file-name-extension path) ""))
                    image-file-name-extensions)
            (when-let* ((image
                         (or (seq-find
                              #'file-regular-p
                              (delq nil
                                    (list (expand-file-name
                                           path (file-name-directory file))
                                          (and root (expand-file-name
                                                     (string-remove-prefix
                                                      "/" path)
                                                     root)))))
                             (and root
                                  (gethash
                                   (downcase (file-name-nondirectory path))
                                   (or attachments
                                       (setq attachments
                                             (md-wiki--attachments root))))))))
              (append (list 'image image)
                      (if (string-match "\\`\\([0-9]+\\)\\(?:x\\([0-9]+\\)\\)?\\'"
                                        (or label ""))
                          (list (string-to-number (match-string 1 label))
                                (and (match-string 2 label)
                                     (string-to-number
                                      (match-string 2 label))))
                        (list nil nil))))
          ;; A note that embeds a part of itself shows the link.
          (when-let* ((root)
                      (name (md-store-link-name content))
                      (store)
                      (target (md-store-resolve-name store file name))
                      ((file-name-absolute-p target))
                      (source (md-wiki--note-source target))
                      (text (md-wiki--excerpt source fragment)))
            (list 'text
                  (md-wiki--card
                   text
                   (concat (file-name-base target)
                           (and fragment (concat "   ·   " fragment)))))))))))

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
