;;; md-syntax-tests.el --- Test Markdown block nodes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Tests for md-syntax.el.  They use only its public interface.

;;; Code:

(require 'ert)
(require 'seq)

(load-file (expand-file-name "../md-syntax.el"
                             (file-name-directory
                              (or load-file-name buffer-file-name))))

(declare-function md-mode "md-mode")
(declare-function md-mode-render "md-mode")
(declare-function md-mode-show-source "md-mode")

(defmacro md-syntax-tests-with (source &rest body)
  "Evaluate BODY at the start of a temporary buffer holding SOURCE."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (insert ,source)
     (goto-char (point-min))
     ,@body))

(defun md-syntax-tests-values (property &optional type)
  "Return the values of PROPERTY in all nodes of TYPE."
  (mapcar (lambda (node) (plist-get node property)) (md-syntax-nodes type)))

(defun md-syntax-tests-source (node)
  "Return the buffer text covered by NODE."
  (buffer-substring-no-properties (plist-get node :begin)
                                  (plist-get node :end)))

;;;; Node types

(ert-deftest md-syntax-covers-each-type-with-exact-bounds ()
  (md-syntax-tests-with
      (concat "---\ntitle: x\n---\n" "text\n" "## Plan  \n"
              "- [ ] open\n" "```elisp x\n(a)\n```\n" "  12) [X] done")
    (should (equal (md-syntax-tests-values :type)
                   '(front-matter heading task fence task)))
    (should (equal (mapcar #'md-syntax-tests-source (md-syntax-nodes))
                   '("---\ntitle: x\n---\n" "## Plan  \n" "- [ ] open\n"
                     "```elisp x\n(a)\n```\n" "  12) [X] done")))
    (should (equal (md-syntax-tests-values :begin) '(1 23 33 44 63)))
    (should (equal (md-syntax-tests-values :end) '(18 33 44 63 77)))
    (should (equal (md-syntax-tests-values :level 'heading) '(2)))
    (should (equal (md-syntax-tests-values :title 'heading) '("Plan")))
    (should (equal (md-syntax-tests-values :done 'task) '(nil t)))
    (should (equal (md-syntax-tests-values :text 'task) '("open" "done")))
    (should (equal (md-syntax-tests-values :language 'fence) '("elisp")))
    (should (equal (md-syntax-tests-values :closed 'fence) '(t)))))

(ert-deftest md-syntax-empty-buffer-has-no-nodes ()
  (with-temp-buffer
    (should-not (md-syntax-nodes))
    (should-not (md-syntax-node-at))))

(ert-deftest md-syntax-matches-md-mode-line-syntax ()
  (md-syntax-tests-with
      (concat "#\n#tag\n####### seven\n# \n    # deep\n# closed #\n"
              "- [ ]tight\n+ [x] plus\n* [ ] star\n- [/] half\n"
              "- [/]no\n- [1] no\n- [y](no)\n[ ] no\n")
    (should (equal (md-syntax-tests-values :title 'heading)
                   '("" "deep" "closed #")))
    (should (equal (md-syntax-tests-values :text 'task)
                   '("tight" "plus" "star" "half")))))

;;;; Front matter

(ert-deftest md-syntax-front-matter-hides-comments-and-tasks ()
  (md-syntax-tests-with "---\n# comment\n- [ ] no\n```\n...\n# Yes\n"
    (should (equal (md-syntax-tests-values :type) '(front-matter heading)))
    (should (equal (md-syntax-tests-values :title 'heading) '("Yes")))))

(ert-deftest md-syntax-front-matter-needs-first-line-and-closing ()
  (dolist (source '("\n---\n# A\n---\n" "---\n# A\n" "---\n# A\n --- \n"))
    (md-syntax-tests-with source
      (should (equal (md-syntax-tests-values :type) '(heading))))))

;;;; Fences

(ert-deftest md-syntax-fence-hides-headings-and-tasks ()
  (md-syntax-tests-with "```sh\n# no\n- [ ] no\n```\n# Yes\n"
    (should (equal (md-syntax-tests-values :type) '(fence heading)))))

(ert-deftest md-syntax-four-backticks-contain-three ()
  (md-syntax-tests-with "````md\n```\n# no\n```\n# no\n`````\n# Yes\n"
    (should (equal (md-syntax-tests-values :type) '(fence heading)))
    (should (equal (md-syntax-tests-source (car (md-syntax-nodes)))
                   "````md\n```\n# no\n```\n# no\n`````\n"))))

(ert-deftest md-syntax-closing-fence-has-no-info ()
  (md-syntax-tests-with "```\n``` text\n# no\n``` \t\n# Yes\n"
    (should (equal (md-syntax-tests-values :type) '(fence heading)))
    (should (equal (md-syntax-tests-values :language 'fence) '(nil)))))

(ert-deftest md-syntax-opening-fence-info-has-no-backtick ()
  (md-syntax-tests-with "``` code ```\n# Yes\n"
    (should (equal (md-syntax-tests-values :type) '(heading)))))

(ert-deftest md-syntax-fence-indentation ()
  ;; Indented in a list item, including the content of the fence.
  (md-syntax-tests-with "1.  x\n\n    ```\n    # no\n    ```\n# Yes\n"
    (should (equal (md-syntax-tests-values :type) '(fence heading))))
  ;; Four columns deeper than the opening fence is still content.
  (dolist (indentation '("    " "\t"))
    (md-syntax-tests-with
        (concat "```\n" indentation "```\n# no\n   ```\n# Yes\n")
      (setq tab-width 2)
      (should (equal (md-syntax-tests-values :type) '(fence heading))))))

(ert-deftest md-syntax-unclosed-fence-reaches-end ()
  (md-syntax-tests-with "# A\n```\n# no\n- [ ] no\n"
    (should (equal (md-syntax-tests-values :type) '(heading fence)))
    (let ((fence (car (md-syntax-nodes 'fence))))
      (should-not (plist-get fence :closed))
      (should (= (plist-get fence :end) (point-max)))
      (should (eq (md-syntax-node-at (point-max)) fence))))
  (md-syntax-tests-with "```"
    (should (equal (md-syntax-tests-values :end) '(4)))
    (should (eq (md-syntax-node-at (point-max)) (car (md-syntax-nodes))))))

;;;; Node at position

(ert-deftest md-syntax-node-at-uses-whole-lines ()
  (md-syntax-tests-with "# A\ntext\n- [ ] t\n```\nx\n```\n"
    (pcase-let ((`(,heading ,task ,fence) (md-syntax-nodes)))
      (should (eq (md-syntax-node-at) heading))
      (should (eq (md-syntax-node-at 4) heading))
      (should-not (md-syntax-node-at 5))
      (should-not (md-syntax-node-at 9))
      (should (eq (md-syntax-node-at 10) task))
      (should (eq (md-syntax-node-at 17) task))
      (should (eq (md-syntax-node-at 18) fence))
      (should (eq (md-syntax-node-at (copy-marker 22)) fence))
      (should (eq (md-syntax-node-at (1- (point-max))) fence))
      (should-not (md-syntax-node-at (point-max)))))
  (md-syntax-tests-with "# A"
    (should (md-syntax-node-at (point-max)))))

;;;; Narrowing

(ert-deftest md-syntax-narrowing-keeps-whole-buffer-structure ()
  (md-syntax-tests-with "# A\n```\n# no\n```\n- [ ] t\n# B\n"
    ;; The restriction starts inside the fence and ends after the task.
    (narrow-to-region 9 26)
    (should (equal (md-syntax-tests-values :type) '(fence task)))
    (should (equal (md-syntax-tests-values :begin) '(5 18)))
    (should (equal (plist-get (plist-get (car (md-syntax-nodes 'task))
                                         :heading)
                              :title)
                   "A"))
    (should (equal (plist-get (md-syntax-node-at 1) :title) "A"))
    (should (= (point-min) 9))
    (should (= (point-max) 26))
    ;; The filtered result must not be what the cache holds.
    (widen)
    (should (equal (md-syntax-tests-values :type)
                   '(heading fence task heading)))))

(ert-deftest md-syntax-front-matter-only-at-real-buffer-start ()
  (md-syntax-tests-with "text\n---\n# A\n---\n"
    (narrow-to-region 6 (point-max))
    (should (equal (md-syntax-tests-values :type) '(heading)))))

(ert-deftest md-syntax-labeled-restriction-is-not-cached ()
  (md-syntax-tests-with "```\n# no\n```\n"
    (with-restriction 5 (point-max) :label 'md-syntax-tests
      (md-syntax-nodes))
    (should (equal (md-syntax-tests-values :type) '(fence)))))

;;;; Cache

(ert-deftest md-syntax-cache-is-reused-until-text-changes ()
  (md-syntax-tests-with "- [ ] t\n"
    (let ((node (car (md-syntax-nodes))))
      (put-text-property 1 3 'face 'bold)
      (should (eq (car (md-syntax-nodes)) node)))
    ;; Same length, so positions alone would not reveal the change.
    (goto-char 4)
    (delete-char 1)
    (insert "x")
    (should (equal (md-syntax-tests-values :done) '(t)))
    (with-silent-modifications
      (subst-char-in-region 4 5 ?x ?\s))
    (should (equal (md-syntax-tests-values :done) '(nil)))
    (erase-buffer)
    (should-not (md-syntax-nodes))))

(ert-deftest md-syntax-result-list-is-fresh ()
  (md-syntax-tests-with "# A\n# B\n"
    (setcdr (md-syntax-nodes) nil)
    (should (= (length (md-syntax-nodes)) 2))))

;;;; No side effects

(ert-deftest md-syntax-preserves-editor-state ()
  (dolist (query (list #'md-syntax-nodes #'md-syntax-node-at))
    ;; A fresh buffer each time, so that every query really scans.
    (md-syntax-tests-with
        (propertize "---\na: b\n---\n# A\n```\nx\n```\n- [ ] t\n"
                    'fontified t 'field 'x)
      (set-buffer-modified-p nil)
      (setq buffer-read-only t)
      (goto-char 20)
      (looking-at "\\(.\\)")
      (let ((data (match-data))
            (tick (buffer-modified-tick))
            (text (buffer-string)))
        (funcall query)
        (should (= (point) 20))
        (should (equal (match-data) data))
        (should (= (buffer-modified-tick) tick))
        (should-not (buffer-modified-p))
        (should (equal-including-properties (buffer-string) text))))))

(ert-deftest md-syntax-rendered-text-signals ()
  (md-syntax-tests-with "# A\n"
    (should (md-syntax-nodes))
    ;; What rendering does to a heading.
    (delete-region 1 3)
    (put-text-property 1 2 'md-render-source "# A")
    (should-error (md-syntax-nodes) :type 'user-error)
    (narrow-to-region 2 3)
    (should-error (md-syntax-nodes) :type 'user-error)
    (should-error (md-syntax-node-at) :type 'user-error)))

(ert-deftest md-syntax-follows-md-mode-views ()
  ;; md-syntax.el itself needs neither md-mode nor TextUI.
  (skip-unless (and (locate-library "textui") (require 'md-mode nil t)))
  (md-syntax-tests-with "# A\n\n```\n# no\n```\n"
    (md-mode)
    (let ((nodes (md-syntax-nodes)))
      (md-mode-render)
      (should-error (md-syntax-nodes) :type 'user-error)
      (md-mode-show-source)
      (should (equal (md-syntax-nodes) nodes)))))

;;;; Use case: open tasks by heading

(defun md-syntax-tests-outline-path (node)
  "Return the titles of the headings above NODE, outermost first."
  (let (path)
    (while (setq node (plist-get node :heading))
      (push (plist-get node :title) path))
    path))

(defun md-syntax-tests-open-tasks-by-heading ()
  "Return an alist from outline path to the texts of its open tasks.
Paths are in buffer order; tasks before any heading have a nil path."
  (mapcar (lambda (group)
            (cons (md-syntax-tests-outline-path (cadr group))
                  (mapcar (lambda (task) (plist-get task :text))
                          (cdr group))))
          (seq-group-by (lambda (task) (plist-get task :heading))
                        (seq-remove (lambda (task) (plist-get task :done))
                                    (md-syntax-nodes 'task)))))

(ert-deftest md-syntax-lists-open-tasks-by-heading ()
  (md-syntax-tests-with
      (concat "- [ ] before\n"
              "# Work\n- [ ] w1\n- [x] finished\n"
              "## Next\n- [ ] n1\n```\n# no\n- [ ] no\n```\n- [ ] n2\n"
              "# Home\n### Deep\n- [ ] d1\n## Next\n- [ ] n3\n"
              "# Empty\n- [x] finished\n")
    (should (equal (md-syntax-tests-open-tasks-by-heading)
                   '((nil "before")
                     (("Work") "w1")
                     (("Work" "Next") "n1" "n2")
                     (("Home" "Deep") "d1")
                     (("Home" "Next") "n3"))))))

(ert-deftest md-syntax-same-titles-stay-separate ()
  (md-syntax-tests-with "# A\n- [ ] 1\n# A\n- [ ] 2\n"
    (should (equal (md-syntax-tests-open-tasks-by-heading)
                   '((("A") "1") (("A") "2"))))))

(provide 'md-syntax-tests)

;;; md-syntax-tests.el ends here
