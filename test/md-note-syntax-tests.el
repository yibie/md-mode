;;; md-note-syntax-tests.el --- Test highlights, comments and footnotes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Exercise the syntax that notes share with Obsidian: ==highlights==,
;; %%comments%%, footnotes and custom task states.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-export)
(require 'md-mode)
(require 'md-property)

(defun md-note-syntax-tests--visible ()
  "Return the text of the current buffer that is not hidden."
  (cl-loop for pos = (point-min) then next
           while (< pos (point-max))
           for next = (next-single-property-change pos 'invisible nil (point-max))
           unless (eq (get-text-property pos 'invisible) t)
           concat (buffer-substring-no-properties pos next)))

(defun md-note-syntax-tests--render (source)
  "Return the visible text of SOURCE in the rendered view.
Check that the source can be restored from it."
  (with-temp-buffer
    (insert source)
    (md-mode)
    (md-mode-render)
    (should (equal (substring-no-properties
                    (md-render-reconstruct (point-min) (point-max)))
                   source))
    (md-note-syntax-tests--visible)))

(ert-deftest md-note-syntax-renders-highlights ()
  (dolist (case '(("a ==b c== d" . "a b c d")
                  ("这是==重点==内容" . "这是重点内容")
                  ("==a=b== ==c== ==d==" . "a=b c d")
                  ("**==a==** ==**b**==" . "a b")
                  ("# T ==a==" . "T a")
                  ;; Operators, code and escapes are not highlights.
                  ("a==1 or b==2" . "a==1 or b==2")
                  ("x == y == z" . "x == y == z")
                  ("`==a==`" . "==a==")
                  ("==x and `==` y" . "==x and == y")
                  ("\\==a==" . "\\==a==")))
    (should (equal (md-note-syntax-tests--render (car case)) (cdr case))))
  (with-temp-buffer
    (insert "==a==")
    (md-mode)
    (md-mode-render)
    (should (memq 'md-render-highlight
                  (ensure-list (get-text-property 1 'face)))))
  (with-temp-buffer
    (insert "# a ==b== **c**")
    (md-mode)
    (font-lock-ensure)
    (md-mode-render)
    (dolist (pos '(3 5))
      (should (= 1 (cl-count 'md-render-header-1
                             (get-text-property pos 'face)))))))

(ert-deftest md-note-syntax-hides-comments ()
  (dolist (case '(("a %%b%% c" . "a  c")
                  ("文字%%注释%%。" . "文字。")
                  ("%%a%%\nb" . "b")
                  ("a %%b\nc%% d" . "a  d")
                  ("a\n\n%%\n# b\n\n```py\nc\n```\n| d |\n|---|\n%%\n\ne" . "a\n\n\ne")
                  ("%%\n```mermaid\n%% b\n```\n%%\n\nc" . "\nc")
                  ("a %%b `%%` c%% d" . "a  d")
                  ("%%[[a]] ==b== #c [^1]%%d" . "d")
                  ;; Code, percentages and unclosed marks stay.
                  ("`%%a%%`" . "%%a%%")
                  ("5%% to 6%% a" . "5%% to 6%% a")
                  ("%% a\n\nb" . "%% a\n\nb")
                  ("%% a\n\nb `%%`" . "%% a\n\nb %%")
                  ("a %%b\n\nc%% d" . "a %%b\n\nc%% d")))
    (should (equal (md-note-syntax-tests--render (car case)) (cdr case))))
  (let ((table (md-note-syntax-tests--render "| a%%b%% |\n|---|\n| c%%d%% |\n")))
    (should-not (string-match-p "[bd%]" table))))

(ert-deftest md-note-syntax-leaves-other-text-literal ()
  (should (equal (substring-no-properties
                  (md-render-convert "==a== %%b%% c[^1]\n\n[^1]: d"))
                 "==a== %%b%% c[^1]\n\n[^1]: d")))

(ert-deftest md-note-syntax-renders-footnotes ()
  (dolist (case '(("a[^1] b[^n-2]\n\n[^1]: c\n[^n-2]: d" . "a[1] b[n-2]\n\n[1]: c\n[n-2]: d")
                  ("# H[^1]\n\n[^1]: c" . "H[1]\n\n[1]: c")
                  ("a^[b *c*]." . "a[b c].")
                  ;; These are not footnotes.
                  ("a[^1]" . "a[^1]")
                  ("use ^[a-z]" . "use ^[a-z]")
                  ("`[^1]` \\[^1]\n\n[^1]: c" . "[^1] \\[^1]\n\n[1]: c")))
    (should (equal (md-note-syntax-tests--render (car case)) (cdr case)))))

(ert-deftest md-note-syntax-follows-footnotes-in-either-view ()
  (dolist (rendered '(nil t))
    (with-temp-buffer
      (insert "`[^1]` a[^1] b[^1]\n\n```\n[^1]: no\n```\n\n[^1]: c\n\n[^2]: d")
      (md-mode)
      (when rendered (md-mode-render))
      (goto-char (point-min))
      (search-forward "b[")
      (md-mode-open-at-point)
      (should (looking-at-p (if rendered "\\[1]: c" "\\[^1]: c")))
      (md-mode-open-at-point)
      (should (looking-back "` ?a\\|] a\\| a" (pos-bol)))
      (should (looking-at-p (if rendered "\\[1] b" "\\[^1] b")))
      (search-forward (if rendered "[2" "[^2"))
      (should-error (md-mode-open-at-point) :type 'user-error))))

(ert-deftest md-note-syntax-toggles-custom-task-states ()
  (dolist (case '(("- [/] a" . "- [x] a") ("- [-] a" . "- [ ] a")
                  ("- [!] a" . "- [x] a") ("- [x] a" . "- [ ] a")
                  ("1. [>] a" . "1. [x] a")))
    (with-temp-buffer
      (insert (car case))
      (md-mode)
      (md-mode-toggle-todo)
      (should (equal (buffer-string) (cdr case)))))
  (dolist (source '("- [1] a" "- [a](b)" "- [/]a"))
    (with-temp-buffer
      (insert source)
      (md-mode)
      (should-error (md-mode-toggle-todo) :type 'user-error))))

(ert-deftest md-note-syntax-indexes-custom-task-states ()
  (with-temp-buffer
    (insert "- [ ] a\n- [/] b\n- [-] c\n- [x] d\n- [1] e\n")
    (should (equal (mapcar (lambda (object)
                             (list (plist-get object :kind)
                                   (plist-get object :label)
                                   (plist-get object :done)))
                           ;; The first object is the note.
                           (cdr (md-property-local-objects)))
                   '((task "a" nil) (task "b" nil) (task "c" t)
                     (task "d" t) (item "[1] e" nil))))))

(ert-deftest md-note-syntax-exports-without-comments ()
  (with-temp-buffer
    (insert "---\na: ==b==\n---\na %%b%% ==c *d*== `==e==` `%%f%%`\n\n%%\ng\n%%\n")
    (md-export--convert-note-syntax)
    (should (equal (buffer-string)
                   "---\na: ==b==\n---\na  [c *d*]{.mark} `==e==` `%%f%%`\n\n"))))

(defun md-note-syntax-tests--shown ()
  "Return the text of the current buffer as its display properties show it."
  (cl-loop for pos = (point-min) then next
           while (< pos (point-max))
           for next = (min (next-single-property-change pos 'display nil
                                                        (point-max))
                           (next-single-char-property-change
                            pos 'invisible nil (point-max)))
           for display = (get-text-property pos 'display)
           unless (get-char-property pos 'invisible)
           concat (if (stringp display)
                      (substring-no-properties display)
                    (buffer-substring-no-properties pos next))))

(ert-deftest md-note-syntax-renders-obsidian-callouts ()
  (let ((source (concat "> [!note]\n> a\n\n>[!faq]+ Why *so*\n> b\n"
                        "> > [!example] Inner\n> > c\n\n"
                        "> [!BUG]- Gone\n> d\n> e\n\n> [!odd-one]\n\nz\n")))
    (with-temp-buffer
      (insert source)
      (md-mode)
      (md-mode-render)
      (should (equal (md-note-syntax-tests--shown)
                     (concat "\n  Note\n  a\n\n\n\n  ▾ Why so\n  b\n"
                             "  ┃ Inner\n  ┃ c\n\n\n\n  ▸ Gone\n\n\n\n"
                             "  Odd-One\n\n\nz\n")))
      (dolist (kind '(NOTE FAQ BUG ODD-ONE))
        (should (text-property-any (point-min) (point-max)
                                   'md-render-callout kind)))
      ;; Unfold the third callout and fold the second.
      (goto-char (point-min))
      (search-forward "Gone")
      (goto-char (1- (match-beginning 0)))
      (md-render--toggle-callout)
      (should (string-search "  ▾ Gone\n  d\n  e\n"
                             (md-note-syntax-tests--shown)))
      (goto-char (point-min))
      (search-forward "Why")
      (goto-char (1- (match-beginning 0)))
      (md-render--toggle-callout)
      (should (string-search "  ▸ Why so\n\n" (md-note-syntax-tests--shown)))
      (md-render--toggle-callout)
      (should (string-search "  ▾ Why so\n  b\n" (md-note-syntax-tests--shown)))
      (should (equal (md-mode-source-string) source))
      (md-mode-show-source)
      (should (equal (buffer-string) source))
      (font-lock-ensure)
      (dolist (marker '("[!note]" "[!faq]+" "[!example]" "[!BUG]-"))
        (goto-char (point-min))
        (search-forward marker)
        (should (memq 'md-mode-callout
                      (ensure-list (get-text-property (match-beginning 0)
                                                      'face))))))))

(ert-deftest md-note-syntax-callout-folds-keep-comments-and-links ()
  (with-temp-buffer
    (insert "> [!faq]+ See [[x]]\n> a %%hidden%% b\n")
    (md-mode)
    (md-mode-render)
    (goto-char (point-min))
    (search-forward "See x")
    ;; The title's link still opens; the sign before it folds.
    (should (equal (md-render-link-url-at-point (1- (point))) "[[x]]"))
    (goto-char (text-property-not-all (point-min) (point-max)
                                      'md-render-callout-fold nil))
    (dotimes (_ 2)
      (should (equal (md-note-syntax-tests--shown)
                     "\n  ▾ See x\n  a  b\n\n"))
      (md-render--toggle-callout)
      (should (equal (md-note-syntax-tests--shown) "\n  ▸ See x\n\n"))
      (md-render--toggle-callout))
    (md-mode-show-source)
    (should-not (overlays-in (point-min) (point-max)))))

(provide 'md-note-syntax-tests)
;;; md-note-syntax-tests.el ends here
