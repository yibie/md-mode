;;; md-block.el --- Directory-scoped source block links -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Explicit, opt-in links to source blocks.  Identity is an inline comment
;; suffix, not a path.  Candidate discovery uses fixed-string grep batches;
;; every result is checked structurally against current effective source.
;; No index, redirects, background scan or automatic identity allocation.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'md-syntax)
(require 'md-property-source)

(declare-function md-mode-source-string "md-mode" ())
(declare-function md-mode-show-source "md-mode" ())

(defgroup md-block nil
  "Directory-scoped Markdown blocks."
  :group 'text)

(defcustom md-block-directory nil
  "Local directory containing eligible .md files, or nil to disable.
Subdirectories are included.  Symbolic links are never followed.  Set this
explicitly; commands never infer a note directory from the current file."
  :type '(choice (const :tag "Disabled" nil) directory)
  :group 'md-block)

(defconst md-block--id-regexp md-syntax-block-token-regexp
  "Syntax of a globally scoped block identity.")

(defun md-block--root ()
  "Return the explicitly configured local root, or signal a user error."
  (unless (and md-block-directory
               (not (file-remote-p md-block-directory))
               (file-directory-p md-block-directory))
    (user-error "No local md-block-directory is configured"))
  (file-name-as-directory (file-truename md-block-directory)))

(defun md-block--file (file &optional existing)
  "Validate FILE inside the configured root and return its canonical name.
With EXISTING, reject missing files and multiply linked files as well."
  (let* ((root (md-block--root))
         (configured (file-name-as-directory (expand-file-name md-block-directory)))
         (file (expand-file-name (or file "")))
         (base (if (string-prefix-p configured file) configured root))
         (canonical (expand-file-name (file-relative-name file base) root)))
    (unless (and (not (file-remote-p file))
                 (string-suffix-p ".md" file)
                 (string-prefix-p base file)
                 (file-in-directory-p file root)
                 (equal canonical (file-truename file))
                 (not (file-symlink-p file)))
      (user-error "Note is outside the root, symbolic, or not .md: %s" file))
    (when existing
      (unless (and (file-regular-p file)
                   (= 1 (file-attribute-link-number (file-attributes file))))
        (user-error "Note is missing, nonregular, or hard-linked: %s" file)))
    canonical))

(defun md-block--live-lock-p (file live)
  "Recognize FILE only as an Emacs lock link for a note listed in LIVE."
  (let ((name (file-name-nondirectory file)))
    (and live (string-prefix-p ".#" name)
         (assoc (expand-file-name (substring name 2) (file-name-directory file))
                live)
         (string-match-p "\\`[^/]+@[^/]+\\.[0-9]+\\(?::[0-9]+\\)?\\'"
                         (or (file-symlink-p file) "")))))

(defun md-block--files (&optional live)
  "Enumerate eligible notes without following symbolic links.
With a LIVE alist, ignore the lock links of those exact open notes.
Report traversal and read failures instead of returning incomplete data."
  (let ((pending (list (md-block--root))) files)
    (condition-case failure
        (while pending
          (dolist (file (directory-files (pop pending) t
                                         directory-files-no-dot-files-regexp))
            (cond
             ((file-symlink-p file)
              (when (and (string-suffix-p ".md" file)
                         (not (md-block--live-lock-p file live)))
                (user-error "Symbolic note excluded; search incomplete: %s" file)))
             ((file-directory-p file) (push file pending))
             ((string-suffix-p ".md" file)
              (unless (and (file-regular-p file) (file-readable-p file)
                           (not (string-match-p "[\n\r]" file)))
                (user-error "Unreadable or unsupported note: %s" file))
              (push file files)))))
      (file-error (user-error "Incomplete note enumeration: %s"
                              (error-message-string failure))))
    (sort files #'string<)))

(defun md-block--source ()
  "Return current effective source without changing views or buffers."
  (if (and (derived-mode-p 'md-mode) (fboundp 'md-mode-source-string))
      (md-mode-source-string)
    (save-restriction
      (widen)
      (when (buffer-narrowed-p)
        (user-error "A labeled restriction prevents reading the whole source"))
      (when (text-property-not-all (point-min) (point-max) 'md-render-source nil)
        (user-error "Rendered buffer has no supported source interface"))
      (buffer-substring-no-properties (point-min) (point-max)))))

(defun md-block--live-notes ()
  "Return an alist of eligible open files and their unique source buffers."
  (let ((root (md-block--root)) result)
    (dolist (buffer (buffer-list))
      (when-let* ((file (buffer-file-name buffer))
                  ((not (file-remote-p file)))
                  ((string-suffix-p ".md" file))
                  ((file-in-directory-p file root)))
        (setq file (md-block--file file))
        (when (assoc file result)
          (user-error "Multiple live buffers visit %s; search is ambiguous" file))
        (push (cons file buffer) result)))
    result))

(defun md-block--read-note (file)
  "Read and validate FILE's supported encoding without trusting grep.
Return (:source TEXT :ascii-compatible BOOLEAN).  Support UTF-8 (optional
BOM) and UTF-16LE/BE with a BOM.  Reject other signatures, NUL-containing
unmarked data, invalid Unicode and non-round-tripping encodings."
  (condition-case failure
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally file)
        (let* ((raw (buffer-string))
               (coding
                (cond
                 ((or (string-prefix-p "\xff\xfe\0\0" raw)
                      (string-prefix-p "\0\0\xfe\xff" raw)
                      (string-match-p "\\`+/v[89+/]" raw)) nil)
                 ((string-prefix-p "\xff\xfe" raw) 'utf-16le-with-signature)
                 ((string-prefix-p "\xfe\xff" raw) 'utf-16be-with-signature)
                 ((string-search "\0" raw) nil)
                 ((string-prefix-p "\xef\xbb\xbf" raw) 'utf-8-with-signature)
                 (t 'utf-8)))
               (text (and coding (decode-coding-string raw coding)))
               (used last-coding-system-used))
          (unless (and coding
                       (not (string-search "\0" text))
                       (not (seq-some (lambda (char)
                                        (or (> char #x10ffff)
                                            (<= #xd800 char #xdfff))) text))
                       (equal raw (encode-coding-string text used)))
            (user-error "Incomplete note query: unsupported or invalid encoding in %s" file))
          (list :source text
                :ascii-compatible (memq coding '(utf-8 utf-8-with-signature)))))
    (file-error (user-error "Incomplete note read, %s: %s" file
                            (error-message-string failure)))))

(defun md-block--documents (&optional patterns)
  "Read candidate source documents matching fixed-string PATTERNS.
Batch grep only selects ASCII-compatible files; closed notes are validated
first and BOM-marked UTF-16 notes bypass that byte filter.  Structural
verification belongs to callers.  Decoded data is local to this query.
Overlay all open notes, including unsaved notes absent from disk results.
Return (FILE . SOURCE) entries; reject any partial read or grep failure."
  (let* ((live (md-block--live-notes))
         (files (md-block--files live))
         (candidates (unless patterns (copy-sequence files)))
         decoded result)
    (when patterns
      ;; Validate closed notes before filtering.  UTF-16 cannot be excluded
      ;; by an ASCII byte-pattern miss; retain its decoded source this query.
      (dolist (file files)
        (unless (assoc file live)
          (let ((note (md-block--read-note file)))
            (unless (plist-get note :ascii-compatible)
              (push (cons file (plist-get note :source)) decoded)
              (push file candidates)))))
      (setq files (seq-remove (lambda (file) (assoc file decoded)) files))
      (unless (executable-find "grep") (user-error "grep is unavailable"))
      (while files
        (let ((batch (seq-take files 128)))
          (setq files (nthcdr (length batch) files))
          (with-temp-buffer
            (let ((status (apply #'process-file "grep" nil '(t t) nil
                                 (append '("-F" "-l")
                                         (cl-loop for pattern in patterns
                                                  append (list "-e" pattern))
                                         '("--") batch))))
              (unless (memq status '(0 1))
                (user-error "Incomplete grep scan (%s): %s" status
                            (string-trim (buffer-string))))
              (setq candidates
                    (append (split-string (buffer-string) "\n" t)
                            candidates)))))))
    (setq candidates (delete-dups (append (mapcar #'car live) candidates)))
    (dolist (file candidates)
      (condition-case failure
          (push
           (cons file
                 (if-let* ((buffer (cdr (assoc file live))))
                     (with-current-buffer buffer
                       (unless (verify-visited-file-modtime buffer)
                         (user-error "External change in open note; reconcile before searching: %s"
                                     file))
                       (md-block--source))
                   (or (cdr (assoc file decoded))
                       (plist-get (md-block--read-note file) :source))))
           result)
        (file-error (user-error "Incomplete note read, %s: %s" file
                                (error-message-string failure)))))
    (nreverse result)))

(defun md-block--active-p (position spans)
  "Return non-nil when POSITION belongs to one of active SPANS."
  (seq-some (lambda (span) (<= (car span) position (1- (cdr span)))) spans))

(defun md-block--entries (file source &optional on-link)
  "Return source block entries for FILE with current SOURCE text.
If ON-LINK is non-nil, also report references from the same parse."
  (with-temp-buffer
    (insert source)
    (let* ((case-fold-search nil)
           (nodes (md-syntax-blocks))
           (spans (md-syntax-active-spans nodes)))
      (when on-link
        (md-block--map-backlinks
         on-link (md-property-link-spans spans (md-property-front-matter))))
      (cl-loop for node in nodes
               do (when (and (or (eq (plist-get node :reason) 'container)
                                 (and (memq (plist-get node :type) '(item task))
                                      (not (plist-get node :safe))))
                             (string-match-p
                              "md-block:"
                              (buffer-substring-no-properties
                               (plist-get node :begin) (plist-get node :end))))
                    (user-error "Unsupported container with block syntax in %s" file))
               when (memq (plist-get node :type) '(heading paragraph item task))
               collect
               (let* ((text (plist-get node :text))
                      (id (when (string-match md-syntax-block-id-regexp text)
                            ;; The preceding space must be active, not inside
                            ;; an earlier comment or a code span.
                            (let ((pos (+ (plist-get node :begin)
                                          (match-beginning 0))))
                              (while (and spans (<= (cdar spans) pos))
                                (pop spans))
                              (when (and spans (<= (caar spans) pos))
                                (match-string 1 text))))))
                 (list :file file :node node :id id :source source))))))

(defun md-block-resolve (id)
  "Resolve ID to exactly one current source block in the configured root.
Signal a user error for missing, duplicate, or incompletely read results."
  (unless (let ((case-fold-search nil))
            (string-match-p (concat "\\`" md-block--id-regexp "\\'") id))
    (user-error "Malformed block ID: %s" id))
  (let ((matches
         (cl-loop for (file . source) in (md-block--documents (list id))
                  append (seq-filter
                          (lambda (entry) (equal (plist-get entry :id) id))
                          (md-block--entries file source)))))
    (pcase (length matches)
      (0 (user-error "Missing block ID: %s" id))
      (1 (car matches))
      (_ (user-error "Duplicate block ID %s (%d occurrences); no target selected"
                     id (length matches))))))

(defun md-block--map-backlinks (function spans &optional id)
  "Call FUNCTION with target ID and position for links in active SPANS.
With ID, restrict matches to this one target.  Use the same structural
checks for interactive lookups and batched visual backlink queries."
  (let* ((case-fold-search nil)
         (regexp (concat "\\[[^]\n]+\\](md-block:\\("
                         (or (and id (regexp-quote id)) md-block--id-regexp)
                         "\\))")))
    (goto-char (point-min))
    (while (re-search-forward regexp nil t)
      ;; Active spans already exclude unsupported nodes.  Both sequences
      ;; are ordered, so never walk every node again for each reference.
      (let ((begin (match-beginning 0)) (end (match-end 0))
            (target (match-string-no-properties 1)))
        (while (and spans (<= (cdar spans) begin)) (pop spans))
        (when (and spans (<= (caar spans) begin)
                   (not (eq (char-before begin) ?!)))
          (while (and spans (< (cdar spans) end)) (pop spans))
          (when (and spans (< (caar spans) end))
            (save-excursion (funcall function target begin))))))))

(defun md-block-backlinks (id)
  "Return only structurally active inline links to block ID.
Validate ID uniqueness first.  Each result names :file and :position."
  (md-block-resolve id)
  (let ((target (concat "md-block:" id)) result)
    (dolist (document (md-block--documents (list target)))
      (with-temp-buffer
        (insert (cdr document))
        (md-block--map-backlinks
         (lambda (_target begin)
           (push (list :file (car document) :position begin
                       :source (cdr document)
                       :line (line-number-at-pos begin)) result))
         (md-property-link-spans (md-syntax-active-spans) (md-property-front-matter))
         id)))
    (nreverse result)))

(defun md-block--label (entry)
  "Return a completion label for block ENTRY."
  (let* ((node (plist-get entry :node))
         (parent (plist-get node :heading)) path)
    (while parent
      (push (plist-get parent :title) path)
      (setq parent (plist-get parent :heading)))
    (format "%s | %s | %s [%d]"
            (file-relative-name (plist-get entry :file) (md-block--root))
            (string-join path " / ") (plist-get node :text)
            (plist-get node :begin))))

(defun md-block--read-block (prompt &optional include-empty)
  "Choose a source block by note, heading path and first line using PROMPT.
With INCLUDE-EMPTY, include an EOF boundary for notes with no blocks."
  (let ((choices
         (cl-loop for (file . source) in (md-block--documents)
                  append
                  (let ((entries (md-block--entries file source)))
                    (when (and include-empty (null entries)
                               (string-match-p "\\`[ \t\n]*\\'" source))
                      (setq entries
                            (list (list :file file :source source :id nil
                                        :node (list :type 'boundary
                                                    :begin (1+ (length source))
                                                    :end (1+ (length source))
                                                    :text "[empty note]")))))
                    (cl-loop for entry in entries
                             collect (cons (md-block--label entry) entry))))))
    (unless choices (user-error "No source blocks in the configured directory"))
    (cdr (assoc (completing-read prompt choices nil t) choices))))

(defun md-block--visit (entry)
  "Visit ENTRY in source view and return its buffer."
  (let ((buffer (find-file-noselect (md-block--file (plist-get entry :file)))))
    (with-current-buffer buffer
      (when (derived-mode-p 'md-mode) (md-mode-show-source))
      (unless (equal (md-block--source) (plist-get entry :source))
        (user-error "Selected note changed; select its block again"))
      (goto-char (plist-get (plist-get entry :node) :begin)))
    buffer))

;;;###autoload
(defun md-block-open-link (target)
  "Open custom TARGET inside Emacs, never through an external browser."
  (interactive "sBlock target: ")
  (unless (let ((case-fold-search nil))
            (string-match (concat "\\`md-block:\\(" md-block--id-regexp "\\)\\'")
                          target))
    (user-error "Malformed md-block target: %s" target))
  (pop-to-buffer (md-block--visit (md-block-resolve (match-string 1 target)))))

;;;###autoload
(defun md-block-jump ()
  "Choose a note, heading path and block first line, then visit its source."
  (interactive)
  (pop-to-buffer (md-block--visit (md-block--read-block "Jump to block: "))))

(defun md-block--editable ()
  "Reject buffers that cannot safely participate in source editing."
  (md-block--file buffer-file-name t)
  (when (or write-contents-functions write-file-functions)
    (user-error "Custom file writers are unsupported for block editing"))
  (when (or buffer-read-only (buffer-base-buffer) (buffer-narrowed-p))
    (user-error "Block editing needs a writable, unnarrowed source buffer"))
  (md-syntax-nodes))

(defun md-block--selected ()
  "Return the safe block at point, or signal a user error."
  (md-block--editable)
  (let ((node (md-syntax-block-at)))
    (unless (and node (plist-get node :safe))
      (user-error "Unsupported or ambiguous source block"))
    node))

;;;###autoload
(defun md-block-mark ()
  "Select the complete source block at point, including its subtree."
  (interactive)
  (let ((node (md-block--selected)))
    (goto-char (plist-get node :begin))
    (push-mark (plist-get node :end) nil t)))

;;;###autoload
(defun md-block-copy ()
  "Copy the source block without identity markers, including child markers."
  (interactive)
  (let* ((node (md-block--selected))
         (file buffer-file-name)
         (text (buffer-substring-no-properties (plist-get node :begin)
                                               (plist-get node :end))))
    (with-temp-buffer
      (insert text)
      (dolist (entry (reverse (md-block--entries file text)))
        (when (plist-get entry :id)
          (goto-char (plist-get (plist-get entry :node) :begin))
          (when (re-search-forward md-syntax-block-id-regexp (pos-eol) t)
            (replace-match "\\2"))))
      (kill-new (buffer-string)))
    (message "Copied block without identities")))

(defun md-block-new-id ()
  "Return a new block identity that no note is likely to use."
  (concat "mb-" (md5 (format "%s:%s:%s:%s" (current-time) (random)
                             (emacs-pid) (buffer-name)))))

;;;###autoload
(defun md-block-add-id ()
  "Explicitly offer to mark the source block at point with a global ID.
Do not save the note.  Existing duplicate IDs are rejected, not replaced."
  (interactive)
  (let* ((node (md-block--selected))
         (entry (seq-find (lambda (item)
                            (= (plist-get (plist-get item :node) :begin)
                               (plist-get node :begin)))
                          (md-block--entries buffer-file-name (md-block--source))))
         (existing (plist-get entry :id)))
    (unless entry (user-error "Block first line is protected syntax"))
    (when (and (not existing)
               (string-match-p "<!-- md-block:" (plist-get node :text)))
      (user-error "Block has an unrecognized identity comment; inspect it first"))
    (if existing
        (progn (md-block-resolve existing) existing)
      (unless (yes-or-no-p "Add a persistent identity comment to this block? ")
        (user-error "Identity marking cancelled; nothing changed"))
      (let* ((id (md-block-new-id))
             (candidates (md-block--documents (list id))))
        (when (seq-some (lambda (doc) (string-match-p id (cdr doc))) candidates)
          (user-error "Generated ID collision; retry marking"))
        (save-excursion
          (goto-char (plist-get node :begin))
          (end-of-line)
          (when (and (eq (plist-get node :type) 'heading)
                     (re-search-backward "[ \t]+#+[ \t]*$" (pos-bol) t))
            (goto-char (match-beginning 0)))
          (insert " <!-- md-block:" id " -->"))
        id))))

;;;###autoload
(defun md-block-insert-link ()
  "Insert a link to a chosen block, offering explicit identity marking.
The link label is a hint only; identity never depends on the note name."
  (interactive)
  (md-block--editable)
  (let* ((origin (copy-marker (point) t))
         (entry (md-block--read-block "Link to block: "))
         (buffer (md-block--visit entry))
         (id (with-current-buffer buffer (md-block-add-id)))
         (label (file-name-base (plist-get entry :file))))
    (unwind-protect
        (with-current-buffer (marker-buffer origin)
          (goto-char origin)
          (insert "[" (replace-regexp-in-string "[][\\\\]" "" label)
                  "](md-block:" id ")"))
      (set-marker origin nil))))

;;;###autoload
(defun md-block-show-backlinks ()
  "Choose an identified block and visit one of its exact backlinks."
  (interactive)
  (let* ((entry (md-block--read-block "Backlinks to block: "))
         (id (plist-get entry :id)))
    (unless id (user-error "Selected block has no ID; no identity was generated"))
    (let ((choices
           (cl-loop for link in (md-block-backlinks id)
                    collect (cons (format "%s:%d"
                                          (file-relative-name
                                           (plist-get link :file) (md-block--root))
                                          (plist-get link :line)) link))))
      (unless choices (user-error "No backlinks to block %s" id))
      (let* ((link (cdr (assoc (completing-read "Backlink: " choices nil t) choices)))
             (buffer (find-file-noselect (plist-get link :file))))
        (pop-to-buffer buffer)
        (when (derived-mode-p 'md-mode) (md-mode-show-source))
        (unless (equal (md-block--source) (plist-get link :source))
          (user-error "Backlink note changed; choose it again"))
        (goto-char (plist-get link :position))))))

(provide 'md-block)
;;; md-block.el ends here
