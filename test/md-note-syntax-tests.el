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

(provide 'md-note-syntax-tests)
;;; md-note-syntax-tests.el ends here
