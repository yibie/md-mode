;;; md-list-tests.el --- Tests for rendered list markers -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Tests for the bullets and the aligned text of rendered list items.

;;; Code:

(require 'ert)
(require 'md-render)

(defmacro md-list-tests--with-render (text &rest body)
  "Render TEXT in a temporary buffer and run BODY there."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (insert ,text)
     (cl-letf (((symbol-function 'char-displayable-p) #'always))
       (md-render-replace-markup :force t :render-images nil))
     ,@body))

(defun md-list-tests--line (text)
  "Return the start of the line that holds TEXT."
  (goto-char (point-min))
  (search-forward text)
  (pos-bol))

(defun md-list-tests--column (text)
  "Return the column where the item holding TEXT starts its text."
  (plist-get (get-text-property (md-list-tests--line text)
                                'md-render-line-context)
             :column))

(defun md-list-tests--marker (text)
  "Return what is shown for the marker of the item holding TEXT."
  (let ((start (md-list-tests--line text)))
    (goto-char start)
    (skip-chars-forward " \t")
    (let ((display (get-text-property (point) 'display)))
      (if (stringp display) (substring-no-properties display) display))))

(ert-deftest md-list-shows-bullets-by-depth ()
  (md-list-tests--with-render "- one\n  * two\n    + three\n      - four\n"
    (should (equal (md-list-tests--marker "one") "•"))
    (should (equal (md-list-tests--marker "two") "◦"))
    (should (equal (md-list-tests--marker "three") "▪"))
    (should (equal (md-list-tests--marker "four") "•"))
    (should (equal (buffer-string)
                   "- one\n  * two\n    + three\n      - four\n"))))

(ert-deftest md-list-keeps-written-markers-on-request ()
  (let ((md-render-list-bullets nil))
    (md-list-tests--with-render "- one\n"
      (should-not (md-list-tests--marker "one"))
      (should (= (md-list-tests--column "one") 3)))))

(ert-deftest md-list-aligns-sibling-numbers ()
  (md-list-tests--with-render "9. nine\n10. ten\n    - child\n\n1. other\n"
    (should (= (md-list-tests--column "nine") (md-list-tests--column "ten")))
    (should-not (md-list-tests--marker "nine"))
    (should (eq (get-text-property (md-list-tests--line "ten") 'face)
                'md-render-list-marker))
    ;; The child starts where the text of its parent starts.
    (should (= (md-list-tests--column "child")
               (+ 3 (md-list-tests--column "ten"))))
    (goto-char (md-list-tests--line "child"))
    (should (equal (get-text-property (point) 'display)
                   `(space :align-to (,(md-list-tests--column "ten")
                                      . width))))))

(ert-deftest md-list-separates-lists-by-marker ()
  (md-list-tests--with-render "- bullet\n\n100. number\n\n1) paren\n"
    (should (= (md-list-tests--column "bullet")
               (md-list-tests--column "paren")))
    (should (> (md-list-tests--column "number")
               (md-list-tests--column "paren")))))

(ert-deftest md-list-leaves-other-lines-alone ()
  (md-list-tests--with-render
      "---\ntags:\n  - alpha\n---\n\n- - -\n\n```\n- code\n```\n"
    (dolist (text '("alpha" "- -" "code"))
      (let ((start (md-list-tests--line text)))
        (should-not (get-text-property start 'md-render-line-context))
        (should-not (md-list-tests--marker text))))))

(ert-deftest md-list-indents-wrapped-lines ()
  (md-list-tests--with-render "- one\n"
    (md-render-apply-continuation-layout :enabled t)
    (should (equal (get-text-property (point-min) 'wrap-prefix)
                   '(space :align-to (3 . width))))))

(provide 'md-list-tests)
;;; md-list-tests.el ends here
