;;; md-view-links-tests.el --- Test pages that fill themselves -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; An author page lists every book whose author property links to it.
;; Every query runs on both backends.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'seq)
(require 'md-mode)
(require 'md-view)
(require 'md-wiki-tests
         (expand-file-name "md-wiki-tests.el"
                           (file-name-directory
                            (or load-file-name buffer-file-name))))

(defconst md-view-links-tests--page
  "```md-view\ntags: book\nwhere: author = this\ncolumns: title\n```\n")

(defconst md-view-links-tests--books
  `(("people/余华.md" . ,(concat "# 余华\n\n" md-view-links-tests--page))
    ("one.md" . "---\ntags: book\nauthor: \"[[余华]]\"\n---\n# One\n")
    ("block.md" . "---\ntags:\n  - book\n  - novel\nauthor:\n  - \"[[莫言]]\"\n  - \"[[people/余华|Yu]]\"\n---\n# Block\n")
    ("flow.md" . "---\ntags: [book]\nauthor: [\"[[余华#Life]]\", X]\n---\n# Flow\n")
    ("semi.md" . "---\ntags: book\nauthor: \"[[莫言]]; [[余华.md]]\"\n---\n# Semi\n")
    ("bare.md" . "---\ntags: book\nauthor: [[余华]]\nnested:\n  a: 1\n---\n# Bare\n")
    ("plain.md" . "---\ntags: book\nauthor: \"[Yu](people/%E4%BD%99%E5%8D%8E.md)\"\n---\n# Plain\n")
    ("translated.md" . "---\ntags: book\ntranslator: \"[[余华]]\"\n---\n# Translated\n\n[[余华]]\n")
    ("text.md" . "---\ntags: book\nauthor: 余华\n---\n# Text\n")
    ("other.md" . "---\ntags: book\nauthor: \"[[莫言]]\"\n---\n# Other\n"))
  "Several ways to write the same author, and some notes that must not match.")

(defun md-view-links-tests--buffer (name)
  "Visit the fixture note NAME."
  (find-file-noselect (expand-file-name name)))

(defun md-view-links-tests--titles (name)
  "Render note NAME and return the titles in each of its views.
A view that failed gives its message instead."
  (with-current-buffer (md-view-links-tests--buffer name)
    (unless (bound-and-true-p md-render-view-mode) (md-mode-render))
    (md-view--update (point-min) (point-max) t)
    (prog1 (mapcar (lambda (site)
                     (if (overlay-get site 'md-view-failed)
                         (substring-no-properties (overlay-get site 'display))
                       (sort (mapcar (lambda (row)
                                       (string-remove-prefix "! " (car (plist-get row :cells))))
                                     (plist-get (overlay-get site 'md-view-result) :rows))
                             #'string<)))
                   md-view--sites)
      (md-mode-show-source))))

(ert-deftest md-view-links-author-page-fills-itself ()
  (md-wiki-tests--backends md-view-links-tests--books
    (should (equal '(("Bare" "Block" "Flow" "One" "Plain" "Semi"))
                   (md-view-links-tests--titles "people/余华.md")))
    ;; A new book, then a draft that changes its author.
    (md-wiki-tests--write "new.md" "---\ntags: book\nauthor: \"[[余华]]\"\n---\n# New\n")
    (should (member "New" (car (md-view-links-tests--titles "people/余华.md"))))
    (with-current-buffer (md-view-links-tests--buffer "other.md")
      (goto-char (point-min))
      (search-forward "莫言")
      (replace-match "余华"))
    (should (member "Other" (car (md-view-links-tests--titles "people/余华.md"))))
    (with-current-buffer (md-view-links-tests--buffer "other.md") (set-buffer-modified-p nil))))

(ert-deftest md-view-links-concept-entries-are-pages ()
  (md-wiki-tests--backends
      `(("concepts.md"
         . ,(concat "# Concepts\n\n" md-view-links-tests--page
                    "\n## 余华 <!-- md-block:mb-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa -->\n\n"
                    md-view-links-tests--page "\n### Books\n\n" md-view-links-tests--page
                    "\n```md-view\nwhere: author = this.title\ncolumns: title\n```\n"
                    "\n## 莫言 <!-- md-block:mb-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb -->\n\n"
                    md-view-links-tests--page))
        ,@(cdr md-view-links-tests--books))
    ;; The same query under four headings stands for three pages.  A link
    ;; with a folder never leads to a concept.
    (should (equal '(nil ("Bare" "Flow" "One" "Semi") ("Bare" "Flow" "One" "Semi")
                         ("Text") ("Block" "Other" "Semi"))
                   (md-view-links-tests--titles "concepts.md")))))

(ert-deftest md-view-links-names-can-be-created-later ()
  (md-wiki-tests--backends
      `(("list.md" . "```md-view\nwhere: author = [[莫言]]\ncolumns: title\n```\n")
        ,@md-view-links-tests--books)
    (let ((books '(("Block" "Other" "Semi"))))
      (should (equal books (md-view-links-tests--titles "list.md")))
      ;; The query names the page, so creating it changes nothing.
      (md-wiki-create "莫言")
      (should (equal books (md-view-links-tests--titles "list.md")))
      (with-current-buffer (md-view-links-tests--buffer "concepts.md")
        (goto-char (point-max))
        (insert "\n" md-view-links-tests--page))
      (should (equal books (md-view-links-tests--titles "concepts.md")))
      (with-current-buffer (md-view-links-tests--buffer "concepts.md") (set-buffer-modified-p nil)))))

(ert-deftest md-view-links-full-view-and-saved-view-agree ()
  (md-wiki-tests--backends md-view-links-tests--books
    (let ((md-database-view-directory (expand-file-name "views/" md-store-cache-directory))
          (count 6))
      (save-window-excursion
        (switch-to-buffer (md-view-links-tests--buffer "people/余华.md"))
        (md-mode-render)
        (md-view--update (point-min) (point-max) t)
        (goto-char (overlay-start (car md-view--sites)))
        (md-view-open)
        (should (= count md-database--count))
        (should (string-search "author = [[余华]]" md-database--status))
        (md-database-save-view "余华的书")
        (md-database-load-view "余华的书")
        (should (= count md-database--count))
        (kill-buffer)))))

(ert-deftest md-view-links-with-scope-and-inheritance ()
  (md-wiki-tests--backends
      '(("author.md" . "# Author\n\n```md-view\nscope: headings\nwhere: author = this\ncolumns: title\n```\n")
        ("anthology.md" . "---\neditor: \"[[author]]\"\n---\n# Anthology\n\n## Story\nauthor:: [[author]]; [[else]]\n\n## Essay\nauthor:: [A](author.md)\n\n## Poem\nauthor:: [[else]]\n"))
    (should (equal '(("Essay" "Story")) (md-view-links-tests--titles "author.md")))))

(ert-deftest md-view-links-rejects-other-comparisons ()
  (let ((host '(:file "/tmp/a.md" :target "/tmp/a.md" :label "a")))
    (dolist (query '("where: author > this" "where: author = [[a]] x" "where: author = [[#b]]"
                     "where: author = [[a.pdf]]" "where: author = this.missing"))
      (should-error (md-view--parse query nil host) :type 'user-error))
    ;; Quoted text stays text.
    (should (equal [["=" "author" "this"]]
                   (plist-get (plist-get (md-view--parse "where: author = \"this\"" nil host)
                                         :rules)
                              :conditions)))))

(ert-deftest md-view-links-shows-labels ()
  (should (equal "Yu; B; 余华" (md-property-plain "[[people/余华|Yu]]; [B](b.md); [[余华]]")))
  (should (equal "[x] y" (md-property-plain "[x] y"))))

;;;; Lists in front matter

(defun md-view-links-tests--front (text)
  "Parse the front matter lines TEXT."
  (with-temp-buffer
    (insert "---\n" text "---\n\nBody\n")
    (md-property-front-matter)))

(ert-deftest md-view-links-reads-lists ()
  (pcase-dolist (`(,text ,value)
                 '(("k: [a, \"b, c\", 'it''s', [[x]]]\n" "a; b, c; it's; [[x]]")
                   ("k: [[[a]], [[b]]]\n" "[[a]]; [[b]]")
                   ("k:\n- a\n-\n- \"[[b|c]]\"\n" "a; [[b|c]]")
                   ("k: []\n" "") ("k: [a,]\n" "a") ("k: [[a]]\n" "[[a]]")
                   ("tags:\n  - a\n  - \"#b/c\"\n" "a, #b/c")))
    (let ((front (md-view-links-tests--front text)))
      (should-not (plist-get front :unsupported))
      (should (equal value (cdar (plist-get front :fields))))))
  ;; Only the field that cannot be read is left out, and nothing is writable.
  (dolist (bad '("k:\n  a: 1\n" "k: [a, [b, c]]\n" "k: [a\n" "k: [a: b]\n" "k:\n  - a\n  - b: 1\n"
                 "k: |\n  text\n\n  more\n" "k: one\n  two\n" "k: 1\nk: 2\n" "k: a # b\n"
                 "k:\n  - a\n    b\n" "two words: 1\n"))
    (let ((front (md-view-links-tests--front (concat "a: 1\n" bad "z: 2\n"))))
      (should (plist-get front :unsupported))
      (should (equal '(("a" . "1") ("z" . "2")) (plist-get front :fields))))))

(ert-deftest md-view-links-keeps-lists-when-editing ()
  (pcase-dolist (`(,before ,key ,value ,after)
                 '(("a: 1\nk:\n  - x\n  - y\nz: 2\n" "k" "x;  w" "a: 1\nk:\n  - \"x\"\n  - \"w\"\nz: 2\n")
                   ("k: [x, y]\n" "k" "z" "k: [\"z\"]\n")
                   ("k:\n- x\nz: 2\n" "k" "" "k: []\nz: 2\n")
                   ("k:\n- x\nz: 2\n" "k" nil "z: 2\n")
                   ("tags: [x]\n" "tags" "x, y" "tags: [\"x\", \"y\"]\n")
                   ("k:\n- \"x;y\"\nz: 2\n" "k" nil "z: 2\n")
                   ("k: x\n" "k" "a; b" "k: \"a; b\"\n")))
    (md-block-tests--notes `(("n.md" . ,(concat "---\n" before "---\n\nBody\n")))
      (with-current-buffer (md-block-tests--buffer "n.md")
        (md-notes-set-property key value)
        (should (equal (concat "---\n" after "---\n\nBody\n") (buffer-string)))
        (primitive-undo 1 buffer-undo-list)
        (set-buffer-modified-p nil))))
  (md-block-tests--notes '(("n.md" . "---\nk:\n- \"x;y\"\n---\n"))
    (with-current-buffer (md-block-tests--buffer "n.md")
      (let ((text (buffer-string)))
        (should-error (md-notes-set-property "k" "z") :type 'user-error)
        (should (equal text (buffer-string)))
        (set-buffer-modified-p nil)))))

(provide 'md-view-links-tests)
;;; md-view-links-tests.el ends here
