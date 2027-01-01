;;; md-export-tests.el --- Test the hard-wrapped copy -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Every test exports synthetic Markdown.  Notes with files live under the
;; disposable directories of `md-block-tests--notes'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'md-mode)
(require 'md-export nil t)
(require 'md-block-id-tests
         (expand-file-name "md-block-id-tests.el"
                           (file-name-directory
                            (or load-file-name buffer-file-name))))

(declare-function md-export-hard-wrap "md-export" (column))

(defun md-export-tests--wrap (text &optional column)
  "Return shortened note TEXT as exported at COLUMN, by default 20."
  (with-temp-buffer
    (insert (md-block-id-tests--expand text))
    (delay-mode-hooks (md-mode))
    (md-export-tests--result (or column 20))))

(defun md-export-tests--result (column)
  "Export the current buffer at COLUMN and return the shortened result."
  (save-window-excursion
    (let ((buffer (md-export-hard-wrap column)))
      (unwind-protect
          (with-current-buffer buffer
            (md-block-id-tests--shrink
             (buffer-substring-no-properties (point-min) (point-max))))
        (kill-buffer buffer)))))

(defun md-export-tests--check (cases &optional column)
  "Check CASES of (TEXT RESULT) at COLUMN, and that RESULT is stable.
A nil RESULT means that TEXT stays as it is."
  (pcase-dolist (`(,text ,result) cases)
    (let ((result (or result text)))
      (should (equal (list text (md-export-tests--wrap text column))
                     (list text result)))
      (should (equal (list text (md-export-tests--wrap result column))
                     (list text result))))))

;;;; Paragraphs

(ert-deftest md-export-wraps-english-paragraphs ()
  (md-export-tests--check
   '(("one two three four five six seven\n"
      "one two three four\nfive six seven\n")
     ;; Exactly 20 columns fit.
     ("aaaa bbbb cccc ddddd eeee" "aaaa bbbb cccc ddddd\neeee")
     ("aaaa bbbb cccc dddddd eeee" "aaaa bbbb cccc\ndddddd eeee")
     ;; Soft line breaks may move; words stay separated by one space.
     ("one\ntwo\nthree four five six seven\n\nnext\npart\n"
      "one two three four\nfive six seven\n\nnext part\n")
     ("one \ntwo\n" "one two\n")
     ("one  two\n" nil)
     ("aaaa bbbb cccc ddddd  eeee\n" "aaaa bbbb cccc\nddddd  eeee\n")
     ("short\n" nil) ("short" nil) ("" nil) ("\n\n" nil))))

(ert-deftest md-export-wraps-by-display-width ()
  (md-export-tests--check
   '(("一二三四五六七八九十甲乙丙\n" "一二三四五六七八九十\n甲乙丙\n")
     ;; Joining and breaking Chinese text adds no spaces.
     ("一二三\n四五六七八九十甲乙丙\n" "一二三四五六七八九十\n甲乙丙\n")
     ("一二三，\n“四五”\n六\n" "一二三，“四五”六\n")
     ;; A line does not start with closing punctuation or end with opening.
     ("一二三四五六七八九十，甲乙\n" "一二三四五六七八九\n十，甲乙\n")
     ("一二三四五六七八九（甲乙）丙\n" "一二三四五六七八九\n（甲乙）丙\n")
     ;; Mixed text breaks at its spaces, never between a word and Chinese.
     ("一二三四五六七 Emacs 八九十甲\n" "一二三四五六七 Emacs\n八九十甲\n")
     ("一二三四五六七八Emacs九十甲\n" "一二三四五六七\n八Emacs九十甲\n")
     ("用\nEmacs\n写\n" "用 Emacs 写\n")
     ;; An existing space between Chinese characters is not lost.
     ("一二三四五六七八九十 甲乙丙\n" "一二三四五六七八九\n十 甲乙丙\n")
     ("참 좋은 날씨 입니다 그렇죠\n" "참 좋은 날씨 입니다\n그렇죠\n"))))

(ert-deftest md-export-keeps-hard-breaks ()
  (md-export-tests--check
   '(("one  \ntwo\nthree\n" "one  \ntwo three\n")
     ("one\\\ntwo\nthree\n" "one\\\ntwo three\n")
     ("one   \ntwo\n" nil)
     ("one two three four five six  \nseven\neight\n"
      "one two three four\nfive six  \nseven eight\n")
     ("一二三  \n四五\n六\n" "一二三  \n四五六\n")
     ;; An escaped backslash is no hard break, and none may appear.
     ("one\\\\\ntwo\n" "one\\\\ two\n")
     ("one two three four \\ five\n" "one two three\nfour \\ five\n")
     ("last  \n" nil) ("last  " nil) ("last\\\n" nil))))

(ert-deftest md-export-does-not-create-structure ()
  (dolist (marker '("-" "+" "*" "1." "1)" "23." "#" "##" "######" ">" ">x" "==="
                    "=" "---" "***" "___" "- - -" "```" "~~~" "|" ":" ":::"
                    "[x]: y" "[^1]: y" "$$" "<div>" "<!--" "-->" "%%" "{%"))
    ;; Try the marker at every position around the break.
    (dotimes (n 6)
      (let* ((text (concat (make-string (+ 13 n) ?a) " " marker " bbbb cc dd ee ff\n"))
             (result (md-export-tests--wrap text)))
        (ert-info ((format "%S" (list marker text result)))
          (should (equal (string-replace "\n" " " result)
                         (string-replace "\n" " " text)))
          (should (equal (md-export-tests--wrap result) result))
          (with-temp-buffer
            (insert result)
            (should (equal (mapcar (lambda (node) (plist-get node :type))
                                   (md-syntax-blocks))
                           (with-temp-buffer
                             (insert text)
                             (mapcar (lambda (node) (plist-get node :type))
                                     (md-syntax-blocks)))))
            (should-not (string-match-p
                         "\n\\(?:[-+*=>#|:_]\\|[0-9]+[.)] \\|```\\|~~~\\)"
                         result)))))))
  (md-export-tests--check
   '(("aaaa bbbb cccc dddd - eeee\n" "aaaa bbbb cccc\ndddd - eeee\n")
     ("aaaa bbbb cccc in 1986. Then\n" "aaaa bbbb cccc\nin 1986. Then\n")
     ;; Breaking this line early would make a rule, so it stays.
     ("--- aaaaaaaaaaaaaaaaaaaaaaaaa b\n" nil))))

(ert-deftest md-export-keeps-inline-pieces-whole ()
  (md-export-tests--check
   '(("see [a long link text](https://example.com/a) now\n"
      "see\n[a long link text](https://example.com/a)\nnow\n")
     ("see [a long\nlink](u) now it is\n" "see [a long link](u)\nnow it is\n")
     ("see ![an image of it](i.png \"a title\") now\n"
      "see\n![an image of it](i.png \"a title\")\nnow\n")
     ("see [a [nested] text](a) and [x y z][ref id] ok\n"
      "see\n[a [nested] text](a)\nand [x y z][ref id]\nok\n")
     ("run `git commit --amend now` ok\n" "run\n`git commit --amend now`\nok\n")
     ("run ``a ` b c d e f g h i`` ok\n" "run\n``a ` b c d e f g h i``\nok\n")
     ("see https://example.com/中文路径/很长很长 now\n"
      "see\nhttps://example.com/中文路径/很长很长\nnow\n")
     ("看 https://example.com/a，然后继续写很长的 文字\n"
      "看\nhttps://example.com/a，然后继续写很长的\n文字\n")
     ("let $a + b + c + d + e$ be so\n" "let\n$a + b + c + d + e$\nbe so\n")
     ("supercalifragilisticexpialidocious is it\n"
      "supercalifragilisticexpialidocious\nis it\n")
     ;; Chinese text next to a link needs no space.
     ("一二三四五六七八[九十](u)甲\n" "一二三四五六七八\n[九十](u)甲\n")
     ("一二\n[三四](u)\n五六\n" "一二[三四](u)五六\n")
     ("一\n[二](u)\n三\n[四](v)\n五\n" "一[二](u)三[四](v)五\n")
     ;; Joining here could turn an opening marker into a closing one.
     ("一二\n**三四**\n五六\n" nil)
     ("一二\n**“三四”**\n五六\n" nil)
     ("one\n**two**\nthree\n" "one **two** three\n")
     ("一二三四五六七八九**甲乙**丙\n" "一二三四五六七八\n九**甲乙**丙\n")
     ;; Joining must not turn two references into one link.
     ("[一]\n(二)\n" nil)
     ;; Code that spans lines leaves its paragraph alone.
     ("one `two\nthree` four five six seven eight\n" nil))))

(ert-deftest md-export-keeps-other-structures ()
  (dolist (text '("# A heading that is much longer than the column ##\n"
                  "- a list item that is much longer than it\n  and\n  goes on\n"
                  "1. an ordered item that is much longer than it\nlazy text\n"
                  "- a\n\n  an indented paragraph in a loose list item\n"
                  "> a quote that is much longer than the column\nlazy\ntext\n"
                  "```\ncode that is much longer than the column\n\nx\ny\n```\n"
                  "~~~\ncode that is much longer than the column\n\nx\ny\n~~~\n"
                  "```\nunclosed code that is much longer\n\nx\ny\n"
                  "    indented code that is much longer than it\n"
                  "| a table | that is much longer | than it |\n|---|---|---|\n| x | y | z |\n"
                  "a table | that is much longer | than it\n---|---|---\nx | y | z\n"
                  "A setext heading that is much longer\nthan it\n===\n"
                  "A setext heading that is much longer\nthan it\n---\n"
                  "A setext heading that is much longer\nthan it\n-  \n"
                  "<div>\nhtml text that is much longer than it\n\nmore\nof it\n</div>\n"
                  "<!-- a comment that is much longer\n\nmore\nof it -->\n"
                  "text with <b>inline html</b> that is longer\nx\n"
                  "text with <!-- a comment --> that is longer\nx\n"
                  "---\ntitle: front matter that is much longer\nx: y\n---\n"
                  "+++\ntitle = \"front matter that is longer\"\nx = 1\n+++\n"
                  "[ref]: https://example.com/long \"title that is longer\"\n"
                  "[^1]: a footnote that is much longer than it\n    and\n    more\n"
                  "Term\n: a definition that is much longer than it\n"
                  "*[HTML]: Hyper Text Markup Language that is long\n"
                  "$$\na + b + c + d + e + f + g + h + i\n\nj\nk\n$$\n"
                  "\\begin{align}\na + b + c + d + e + f + g\n\\end{align}\n"
                  "{% include a.html with=\"long arguments\" %}\nx\n"
                  "::: note that is much longer than it\nx\n:::\n"
                  "a tab\tin text that is much longer than it\nx\n"
                  "* * *\n" "-----\n"))
    (ert-info ((format "%S" text))
      (should (equal (md-export-tests--wrap text) text))
      ;; The structure also stays intact next to wrapped paragraphs.
      (unless (string-match-p "\\`\\(?:---\n\\|\\+\\+\\+\\)" text)
        (should (equal (md-export-tests--wrap (concat "one\ntwo\n\n" text))
                       (concat "one two\n\n" text))))
      (unless (string-match-p "\\`\\(?:<div\\|```\nunclosed\\)" text)
        (should (equal (md-export-tests--wrap (concat text "\none\ntwo"))
                       (concat text "\none two")))))))

;;;; Identities

(ert-deftest md-export-removes-only-real-identities ()
  (md-export-tests--check
   '(("# Head{1} ##\n\none\ntwo\n" "# Head ##\n\none\ntwo\n")
     ("- item{1}\n  - sub{2}\n" "- item\n  - sub\n"))
   1)
  (should (equal (md-export-tests--wrap
                  (concat "# Head{1} ##\n\npara{2}\nmore\n\n- item{1}\n\n"
                          "```\ncode{1}\n```\n\n    code{1}\n\n"
                          "`x{2}`\n\n<!-- note -->\n\n> quote{1}\n"))
                 (concat "# Head ##\n\npara more\n\n- item\n\n"
                         "```\ncode{1}\n```\n\n    code{1}\n\n"
                         "`x{2}`\n\n<!-- note -->\n\n> quote{1}\n")))
  (let ((link "[p](md-block:mb-11111111111111111111111111111111)"))
    (should (equal (md-export-tests--wrap (concat "see " link " now{1}\n"))
                   (concat "see\n" link "\nnow\n"))))
  ;; Removing a comment neither creates nor loses a hard break.
  (should (equal (md-export-tests--wrap "one  {1}\ntwo\n") "one two\n"))
  (should (equal (md-export-tests--wrap "one{1}  \ntwo\n") "one  \ntwo\n"))
  (should (equal (md-export-tests--wrap "one\\{1}\ntwo\n") "one\\ two\n")))

;;;; The command

(ert-deftest md-export-leaves-the-source-alone ()
  (dolist (state '(saved draft narrowed shown rendered))
    (md-block-id-tests--with "# Head{1}\n\nPara one two| three{2}\nfour five\n"
      (kill-new "kept")
      (when (eq state 'draft) (insert " draft"))
      (when (eq state 'shown) (md-block-toggle-ids))
      (when (eq state 'rendered) (md-mode-render))
      (when (eq state 'narrowed) (narrow-to-region (pos-bol) (pos-eol)))
      (set-mark (1- (point)))
      (setq mark-active t deactivate-mark nil)
      (cl-letf* ((observe
                  (lambda ()
                    (list (buffer-string) (point) (mark) mark-active
                          deactivate-mark (point-min) (point-max)
                          (buffer-modified-p) (buffer-chars-modified-tick)
                          (copy-tree buffer-undo-list)
                          (copy-sequence kill-ring) (md-block-tests--disk "a.md")
                          (md-block-tests--disk "b.md") buffer-invisibility-spec
                          (directory-files md-block-directory))))
                 (before (funcall observe))
                 (result (md-export-tests--result 20)))
        (should (equal (funcall observe) before))
        (should (equal result
                       (if (eq state 'draft)
                           "# Head\n\nPara one two draft\nthree four five\n"
                         "# Head\n\nPara one two three\nfour five\n")))))))

(ert-deftest md-export-uses-no-filling-or-search-commands ()
  (let (called)
    (cl-letf (((symbol-function 'fill-delete-newlines)
               (lambda (&rest _) (push 'fill called))))
      (dolist (command '(fill-paragraph fill-region fill-region-as-paragraph
                         do-auto-fill fill-individual-paragraphs kill-new
                         gui-set-selection write-region process-file
                         call-process directory-files-recursively))
        (advice-add command :before (lambda (&rest _) (push command called))
                    '((name . md-export-tests))))
      ;; Advising a primitive may itself compile and write a trampoline.
      (setq called nil)
      (unwind-protect
          (md-export-tests--wrap "one two three four five six\nseven{1}\n")
        (dolist (command '(fill-paragraph fill-region fill-region-as-paragraph
                           do-auto-fill fill-individual-paragraphs kill-new
                           gui-set-selection write-region process-file
                           call-process directory-files-recursively))
          (advice-remove command 'md-export-tests))))
    (should-not called)))

(ert-deftest md-export-shows-a-detached-preview ()
  (md-block-id-tests--with "one\ntwo{1}\n"
    (let ((source (current-buffer)) preview)
      (cl-letf (((symbol-function 'read-number)
                 (lambda (_prompt &optional default &rest _) default)))
        (setq preview (call-interactively #'md-export-hard-wrap)))
      (unwind-protect
          (progn
            (should (eq (window-buffer) source))
            (should (get-buffer-window preview))
            (with-current-buffer preview
              (should-not buffer-file-name)
              (should-not buffer-auto-save-file-name)
              (should buffer-read-only)
              (should-not (buffer-modified-p)))
            ;; The next export replaces it, unless it was saved as a file.
            (should (eq preview (md-export-hard-wrap 20)))
            (with-current-buffer preview
              (setq buffer-file-name (expand-file-name "copy.txt")))
            (let ((other (md-export-hard-wrap 20)))
              (should-not (eq preview other))
              (kill-buffer other)))
        (with-current-buffer preview
          (setq buffer-file-name nil)
          (kill-buffer))))))

(ert-deftest md-export-rejects-what-it-cannot-export ()
  (md-block-id-tests--with "one\ntwo\n"
    (dolist (column '(0 -1 1.5 nil "80"))
      (should-error (md-export-hard-wrap column) :type 'user-error))
    (with-temp-buffer
      (should-error (md-export-hard-wrap 20) :type 'user-error))
    ;; A rendered view whose text changed has no exact source any more.
    (md-mode-render)
    (let ((inhibit-read-only t)) (insert "x"))
    (should-error (md-export-hard-wrap 20) :type 'user-error)))

(ert-deftest md-export-loads-on-demand ()
  (should (commandp 'md-export-hard-wrap)))

;;;; Conservation

(defconst md-export-tests--words
  ["one" "two," "three." "a" "supercalifragilistic" "中" "中文字" "你好，世界。"
   "“引用”" "（注）" "……" "**bold**" "**粗体**" "*强调*" "**“粗”**" "`code x`"
   "`代码`" "[link text](u v)" "[链接](https://e.com/a)" "[r s][t]" "![图](i.png)"
   "https://e.com/中/x" "$x + y$" "$5" "\\*" "\\" "-" "+" "1." "12)" "#" ">" "==="
   "---" "~~删除~~" "_u_" "한국어" "😀" "a*b" "[" "]" "(" ")" ":" "&amp;" "!" "　"]
  "Pieces of synthetic paragraphs.")

(defun md-export-tests--random-paragraph ()
  "Return a random paragraph of `md-export-tests--words'."
  (concat "start"
          (cl-loop repeat (+ 3 (random 30))
                   concat (aref [" " " " " " "" "" "\n" "\n" "  " "  \n" "\\\n"]
                                (random 10))
                   concat (aref md-export-tests--words
                                (random (length md-export-tests--words))))
          (aref ["" "\n" "  \n"] (random 3))))

(ert-deftest md-export-conserves-random-text ()
  (random "md-export")
  (dotimes (_ 400)
    (let* ((text (md-export-tests--random-paragraph))
           (column (+ 5 (random 40)))
           (once (md-export-tests--wrap text column)))
      (ert-info ((format "%S" (list column text once)))
        (should (equal (replace-regexp-in-string "[ \n]+" "" once)
                       (replace-regexp-in-string "[ \n]+" "" text)))
        ;; Words that were apart stay apart.
        (should (equal (split-string (replace-regexp-in-string "[^ -~\n]+" " " once))
                       (split-string (replace-regexp-in-string "[^ -~\n]+" " " text))))
        (should (equal (md-export-tests--wrap once column) once))))))

(provide 'md-export-tests)

;;; md-export-tests.el ends here
