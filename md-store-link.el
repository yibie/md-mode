;;; md-store-link.el --- Resolve wiki links like Obsidian -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Part of md-store.  A note stores each [[link]] exactly as written, with
;; the directory it was written in.  What it leads to depends on every
;; other name in the workspace, drafts included, so it is recomputed for
;; each snapshot and never saved.
;;
;; Resolution follows Obsidian 1.16.2 as recorded in test/wiki-links.  Files
;; come first.  A name without a file may be a heading with an identity
;; in the concept file.  Anything else stays an uncreated name.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-syntax)

(defcustom md-store-concept-file "concepts.md"
  "Note collecting the entries of names that have no file of their own.
The path is relative to `md-notes-directory'.  Every heading there with
a block identity is the entry of its title."
  :type 'string
  :group 'md-block)

(defconst md-store-link--attachment-regexp
  (concat "\\.\\(?:avif\\|base\\|bmp\\|canvas\\|csv\\|flac\\|gif\\|jpe?g\\|m4a"
          "\\|mov\\|mp[34]\\|og[gv]\\|pdf\\|png\\|svg\\|wav\\|web[mp]\\)\\'")
  "Match link paths naming a file that is not a note.")

(defun md-store-link-normalize (name)
  "Return NAME in the form used to compare files and concepts."
  (downcase
   ;; Loading and running this is slow; only combining characters need it.
   (if (string-match-p "[\u0300-\u036f\u1100-\u11ff\u3099\u309a]" name)
       (ucs-normalize-NFC-string name)
     name)))

(defun md-store-link-name (content)
  "Return the note name in wiki link CONTENT, or nil if it names no note."
  (let ((name (replace-regexp-in-string
               "\\.[mM][dD]\\'" "" (car (md-syntax-wiki-parts content)))))
    (unless (or (string-empty-p name)
                (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*://" name)
                (let ((case-fold-search t))
                  (string-match-p md-store-link--attachment-regexp name)))
      name)))

(defun md-store-link-raw (directory name)
  "Return the stored target of a link to NAME written in DIRECTORY.
DIRECTORY is relative to the workspace, and empty at its root."
  (concat "[[" (directory-file-name directory) "|" name))

(defun md-store-link-raw-p (target)
  "Return non-nil if TARGET is a wiki link that is not yet resolved."
  (string-prefix-p "[[" target))

(defun md-store-link-unresolved (name)
  "Return the target shared by all links to the uncreated NAME."
  (concat "[[" name))

(defun md-store-link-table (root paths concepts)
  "Index canonical PATHS below ROOT and CONCEPTS, an alist of (TITLE . ID).
The first of several entries with the same title wins."
  (let ((files (make-hash-table :test #'equal))
        (names (make-hash-table :test #'equal)))
    (dolist (path paths)
      (let ((key (md-store-link-normalize
                  (file-name-sans-extension (substring path (length root))))))
        (push (cons key path) (gethash (file-name-nondirectory key) files))))
    (maphash
     (lambda (name entries)
       (when (cdr entries)
         (puthash name
                  (sort entries
                        (lambda (a b)
                          (if (= (length (cdr a)) (length (cdr b)))
                              (string< (cdr a) (cdr b))
                            (< (length (cdr a)) (length (cdr b))))))
                  files)))
     files)
    (pcase-dolist (`(,title . ,id) concepts)
      (let ((key (md-store-link-normalize title)))
        (unless (gethash key names) (puthash key id names))))
    (list :root root :files files :names names)))

(defun md-store-link--relative (directory name)
  "Return NAME starting with a dot segment as a path from the root.
DIRECTORY contains the link.  Extra parent segments stop at the root."
  (let ((parts (reverse (split-string directory "/" t))))
    (dolist (part (split-string name "/"))
      (pcase part
        ("." nil)
        (".." (pop parts))
        (_ (push part parts))))
    (string-join (nreverse parts) "/")))

(defun md-store-link--file (table directory name)
  "Return the note path for NAME linked from DIRECTORY in TABLE, or nil.
An exact path from the root wins.  Then the shortest path ending in NAME
does, first among the notes below DIRECTORY, then everywhere."
  (let* ((relative (string-match-p "\\`\\.\\.?/" name))
         (absolute (string-prefix-p "/" name))
         (key (md-store-link-normalize
               (cond (relative (md-store-link--relative directory name))
                     (absolute (substring name 1))
                     (t name))))
         (entries (gethash (file-name-nondirectory key) (plist-get table :files)))
         (own (unless (or relative (string-empty-p directory))
                (concat (plist-get table :root) directory "/"))))
    (cdr (or (assoc key entries)
             (unless absolute
               (or (and own
                        (cl-find-if (lambda (entry)
                                      (and (string-prefix-p own (cdr entry))
                                           (string-suffix-p key (car entry))))
                                    entries))
                   (cl-find-if (lambda (entry) (string-suffix-p key (car entry)))
                               entries)))))))

(defun md-store-link-resolve (table raw)
  "Return what the stored target RAW leads to according to TABLE.
This is a note path, the block ID of a concept, or an uncreated name."
  (string-match "\\`\\[\\[\\(\\(?:.\\|\n\\)*\\)|\\([^|]*\\)\\'" raw)
  (let ((directory (match-string 1 raw))
        (name (match-string 2 raw)))
    (or (md-store-link--file table directory name)
        (gethash (md-store-link-normalize name) (plist-get table :names))
        (md-store-link-unresolved name))))

(provide 'md-store-link)
;;; md-store-link.el ends here
