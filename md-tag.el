;;; md-tag.el --- Extract Markdown tag paths -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A path is its own portable identity.  Expand ancestors for lookup,
;; never for storage in Markdown.  Keep raw property values separate:
;; editing a tags field must not copy inline or inferred values into it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-property-source)

(defcustom md-tag-compact t
  "Whether workspace notes and object titles show only a nested tag's leaf.
Move into a path to reveal it in source.  Use `md-block-toggle-ids'
for temporary full paths, or refresh the note after changing this option."
  :type 'boolean
  :group 'md)

(defconst md-tag-regexp "#[[:alnum:]_/-]+"
  "Match a possible tag, including malformed slash paths for validation.")

(defun md-tag-valid-p (path)
  "Return non-nil for a complete PATH without the leading hash."
  (and (stringp path)
       (string-match-p "\\`[[:alnum:]_-]+\\(?:/[[:alnum:]_-]+\\)*\\'" path)))

(defun md-tag-values (value)
  "Parse literal paths in the tags field VALUE, with optional hashes."
  (delete-dups
   (cl-loop for word in (and value (split-string value "[,， \t\u3000]+" t))
            for path = (string-remove-prefix "#" word)
            when (md-tag-valid-p path) collect path)))

(defun md-tag-expand (paths)
  "Return PATHS and all their segment ancestors once, preserving case.
For example work/code/lisp matches work and work/code, not workshop,
code or personal/code/lisp."
  (let (keys)
    (dolist (path paths)
      (push path keys)
      (let ((i 0))
        (while (setq i (string-search "/" path i))
          (push (substring path 0 i) keys)
          (cl-incf i))))
    (delete-dups (nreverse keys))))

(defun md-tag-prefix-end (begin path)
  "Return the first leaf position of a nested PATH with hash at BEGIN."
  (when-let* ((slash (cl-position ?/ path :from-end t)))
    (+ begin 2 slash)))

(defun md-tag-display-title (row)
  "Return the cached display title of ROW without changing query values."
  (or (and md-tag-compact (plist-get (plist-get row :object) :short-label))
      (plist-get row :title)))

(defun md-tag--line-context (start)
  "Return line end and ordered non-tag ranges on the line of START.
Skip link labels and destinations, HTML attributes and other property
values, including schema type selectors.  Scan only once per tagged line."
  (save-excursion
    (save-match-data
      (goto-char start)
      (beginning-of-line)
      (let ((end (pos-eol)))
        (cons end
              (if (and (looking-at (concat " *\\(" md-store-key-regexp "\\)::"))
                       (not (equal (match-string-no-properties 1) "tags")))
                  (list (cons (point) end))
                (cl-loop while (re-search-forward
                                (concat md-syntax-wiki-regexp
                                        "\\|\\[[^]\n]*\\]\\(?:([^)\n]*)"
                                        "\\|\\[[^]\n]*\\]\\)\\|<[^>\n]*>")
                                end t)
                         collect (cons (match-beginning 0) (match-end 0)))))))))

(defun md-tag-eligible-p (start &optional context)
  "Check the hash at START in an active span, excluding URL fragments.
With CONTEXT, advance its ranges as START increases on the same line."
  (and (memq (char-before start)
             '(nil ?\s ?\t ?\n ?\u3000 ?, ?， ?。 ?： ?； ?、 ?（ ?【))
       (let ((line (or context (md-tag--line-context start))))
         (while (and (cdr line) (<= (cdadr line) start))
           (pop (cdr line)))
         (or (null (cdr line)) (< start (caadr line))))))

       (defun md-tag-occurrences (spans)
         "Return ordered (START END PATH) triples in active Markdown SPANS."
         (save-excursion
           (save-match-data
             (let (hits context)
               (pcase-dolist (`(,begin . ,end) spans)
                 (goto-char begin)
                 (while (re-search-forward md-tag-regexp end t)
                   (let* ((start (match-beginning 0))
                          (path (buffer-substring-no-properties (1+ start) (point))))
                     (when (or (not context) (> start (car context)))
                       (setq context (md-tag--line-context start)))
                     (when (and (md-tag-valid-p path) (md-tag-eligible-p start context))
                       (push (list start (point) path) hits)))))
               (nreverse hits)))))

       (defun md-tag--short-label (block prefixes)
         "Make a compact first-line label for BLOCK from reverse-ordered PREFIXES.
Keep code, link text and identical-looking untagged words intact."
         (save-excursion
           (goto-char (plist-get block :position))
           (let ((end (pos-eol)) pieces)
             (pcase-dolist (`(,start . ,leaf) prefixes)
               (when (<= leaf end)
                 (push (buffer-substring-no-properties leaf end) pieces)
                 (setq end start)))
             (when pieces
               (push (buffer-substring-no-properties (point) end) pieces)
               (md-property-source-label (plist-get block :kind) (string-join pieces))))))

       (defun md-tag-index-blocks (blocks hits)
         "Attach literal inline HITS to freshly parsed BLOCKS in one pass.
Return all direct paths for the note index, including explicit fields.
Assign a hit to the innermost owner, never an enclosing heading or list."
         (let (paths)
           (cl-loop for tail on blocks
                    for block = (car tail) for next = (cadr tail)
                    for start = (plist-get block :position)
                    for stop = (min (plist-get block :end)
                                    (or (plist-get next :position) (point-max)))
                    for fields = (plist-get block :fields)
                    do
                    (while (and hits (< (caar hits) start)) (pop hits))
                    (let (local prefixes)
                      (while (and hits (< (caar hits) stop))
                        (pcase-let ((`(,beg ,_ ,tag) (pop hits)))
                          (unless (or (plist-get block :metadata)
                                      (cl-some (lambda (range) (<= (cadr range) beg (nth 2 range)))
                                               (plist-get block :ranges)))
                            (push tag local)
                            (when-let* ((leaf (md-tag-prefix-end beg tag)))
                              (push (cons (1+ beg) leaf) prefixes))
                            (push tag paths))))
                      (when prefixes
                        (setf (plist-get (car tail) :short-label) (md-tag--short-label block prefixes)))
                      (when local
                        (setf (plist-get (car tail) :inline-tags) (delete-dups (nreverse local)))))
                    (dolist (tag (md-tag-values (cdr (assoc "tags" fields))))
                      (push tag paths)))
           (delete-dups (nreverse paths))))

       (provide 'md-tag)
;;; md-tag.el ends here
