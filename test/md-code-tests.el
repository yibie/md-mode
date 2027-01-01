;;; md-code-tests.el --- Test running fenced code -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run code blocks with Org Babel.  Only Emacs Lisp and the shell are used.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-actions)
(require 'md-code)
(require 'md-mode)
(require 'ob-emacs-lisp)
(require 'ob-shell)

(defvar org-babel-default-header-args)

(defmacro md-code-tests--with (source text &rest body)
  "Insert SOURCE in a `md-mode' buffer, go after TEXT and run BODY."
  (declare (indent 2) (debug t))
  `(with-temp-buffer
     (insert ,source)
     (md-mode)
     (goto-char (point-min))
     (search-forward ,text)
     (let ((md-code-confirm nil))
       ,@body)))

(defun md-code-tests--run (source text)
  "Return SOURCE after running the code block that holds TEXT."
  (md-code-tests--with source text
    (let ((before (buffer-substring (pos-bol) (point))))
      (md-mode-context-action)
      (should (equal before (buffer-substring (pos-bol) (point)))))
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest md-code-inserts-and-replaces-the-result ()
  (let ((done "```sh\necho hi\n```\n\n```result\nhi\n```\n\ntext\n"))
    (should (equal (md-code-tests--run "```sh\necho hi\n```\ntext\n" "echo")
                   done))
    (should (equal (md-code-tests--run done "echo") done))
    (should (equal (md-code-tests--run (string-replace "\nhi\n" "\nold\n" done)
                                       "echo")
                   done)))
  ;; At the end of a buffer without a final newline.
  (should (equal (md-code-tests--run "```sh\necho hi\n```" "echo")
                 "```sh\necho hi\n```\n\n```result\nhi\n```\n"))
  ;; A later result belongs to other text.
  (should (equal (md-code-tests--run
                  "```sh\necho hi\n```\n\ntext\n\n```result\nold\n```\n" "echo")
                 (concat "```sh\necho hi\n```\n\n```result\nhi\n```\n"
                         "\ntext\n\n```result\nold\n```\n"))))

(ert-deftest md-code-removes-the-result-of-silent-code ()
  (should (equal (md-code-tests--run
                  "```sh\ntrue\n```\n\n```result\nold\n```\n\ntext\n" "true")
                 "```sh\ntrue\n```\n\ntext\n")))

(ert-deftest md-code-result-stays-valid-markdown ()
  ;; Output with a fence, Org syntax and terminal colors.
  (should (equal (md-code-tests--run
                  (concat "```sh\nprintf '```\\n* a\\n'\necho '#+end_src'\n"
                          "* b\nprintf '\\033[31mred\\033[0m'\n```\n")
                  "printf")
                 (concat "```sh\nprintf '```\\n* a\\n'\necho '#+end_src'\n"
                         "* b\nprintf '\\033[31mred\\033[0m'\n```\n\n"
                         "````result\n```\n* a\n#+end_src\nred\n````\n")))
  ;; In a list item, the code loses the indentation and the result gets it.
  (should (equal (md-code-tests--run
                  "- a\n  ```sh\n  cat <<E\n  x\n\n    y\n  E\n  ```\n  b\n" "cat")
                 (concat "- a\n  ```sh\n  cat <<E\n  x\n\n    y\n  E\n  ```\n\n"
                         "  ```result\n  x\n\n    y\n  ```\n\n  b\n"))))

(ert-deftest md-code-shows-values-of-emacs-lisp ()
  (should (equal (md-code-tests--run "```elisp\n(list 1 \"a\")\n```\n" "list")
                 "```elisp\n(list 1 \"a\")\n```\n\n```result\n(1 \"a\")\n```\n")))

(ert-deftest md-code-runs-in-the-rendered-view ()
  (md-code-tests--with "# A\n\n```sh\necho hi\n```\n\ntext\n" "A"
    (md-mode-render)
    (search-forward "echo")
    (md-mode-context-action)
    (should md-mode--rendered-p)
    (should (get-text-property (point) 'md-render-source-block-body))
    (should (equal (md-mode-source-string)
                   "# A\n\n```sh\necho hi\n```\n\n```result\nhi\n```\n\ntext\n"))
    (should (buffer-modified-p))))

(ert-deftest md-code-ignores-rendered-code-from-elsewhere ()
  (md-code-tests--with "```sh\necho hi\n```\n" "echo"
    (md-mode-render)
    (goto-char (point-min))
    (search-forward "echo")
    (cl-letf (((symbol-function 'md-render-source-block-at-point)
               (lambda (&rest _) "echo other"))
              ((symbol-function 'md-code--execute)
               (lambda (&rest _) (ert-fail "Code ran"))))
      (should-error (md-code-run) :type 'user-error)
      (should md-mode--rendered-p))))

(ert-deftest md-code-asks-before-running ()
  (let ((source "```sh\necho hi\n```\n")
        (org-confirm-babel-evaluate nil)
        questions)
    (md-code-tests--with source "echo"
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (prompt) (push prompt questions) nil))
                ((symbol-function 'md-code--execute)
                 (lambda (&rest _) (ert-fail "Code ran"))))
        (let ((md-code-confirm t))
          (should-error (md-code-run) :type 'user-error))
        (let ((md-code-confirm (lambda (language body)
                                 (should (equal language "sh"))
                                 (should (equal body "echo hi\n"))
                                 t)))
          (should-error (md-code-run) :type 'user-error)))
      (should (= (length questions) 2))
      (should (equal (buffer-string) source))))
  (should (risky-local-variable-p 'md-code-confirm)))

(ert-deftest md-code-refuses-what-it-cannot-run ()
  (dolist (source '("```\nx\n```\n" "```no-such-language\nx\n```\n"
                    "```sh\nx\n" "x\n"))
    (md-code-tests--with source "x"
      (should-error (md-code-run) :type 'user-error)
      (should (equal (buffer-string) source))))
  (md-code-tests--with "```sh\necho hi\n```\n" "echo"
    (setq buffer-read-only t)
    (should-error (md-code-run) :type 'buffer-read-only))
  ;; The Org setting that forbids running code still counts.
  (md-code-tests--with "```sh\necho hi\n```\n" "echo"
    (let ((org-babel-default-header-args '((:eval . "never"))))
      (should-error (md-code-run) :type 'user-error))))

(ert-deftest md-code-keeps-the-note-when-the-code-fails ()
  (md-code-tests--with "```elisp\n(error \"Boom\")\n```\n" "Boom"
    (should-error (md-code-run))
    (should (equal (buffer-string) "```elisp\n(error \"Boom\")\n```\n")))
  (let ((source "```sh\nexit 3\n```\n\n```result\nold\n```\n"))
    (md-code-tests--with source "exit"
      (should-error (md-code-run) :type 'user-error)
      (should (equal (buffer-string) source))))
  ;; What the code printed before it failed is still worth keeping.
  (should (equal (md-code-tests--run "```sh\necho hi; exit 3\n```\n" "echo")
                 "```sh\necho hi; exit 3\n```\n\n```result\nhi\n```\n")))

(ert-deftest md-code-uses-the-directory-and-environment-of-the-note ()
  (md-code-tests--with "```sh\npwd -P; echo $MD_CODE_TEST\n```\n" "pwd"
    (let ((directory (file-name-as-directory
                      (file-truename (make-temp-file "md-code-" t)))))
      (unwind-protect
          (progn
            (setq default-directory directory)
            (setq-local process-environment
                        (cons "MD_CODE_TEST=local" process-environment))
            (md-code-run)
            (should (string-suffix-p
                     (format "```result\n%s\nlocal\n```\n"
                             (directory-file-name directory))
                     (buffer-string))))
        (delete-directory directory)))))

(ert-deftest md-code-run-is-one-undo-step ()
  (let ((source "```sh\necho hi\n```\n\n```result\nold\n```\n"))
    (md-code-tests--with source "echo"
      (buffer-enable-undo)
      (setq buffer-undo-list nil)
      (md-code-run)
      (undo-boundary)
      (should-not (equal (buffer-string) source))
      (primitive-undo 1 (cdr buffer-undo-list))
      (should (equal (buffer-string) source)))
    ;; A run from the rendered view can be undone after showing the source.
    (md-code-tests--with source "echo"
      (buffer-enable-undo)
      (setq buffer-undo-list nil)
      (md-mode-render)
      (goto-char (point-min))
      (search-forward "echo")
      (md-code-run)
      (md-mode-show-source)
      (undo-boundary)
      (should-not (equal (buffer-string) source))
      (primitive-undo 1 (cdr buffer-undo-list))
      (should (equal (buffer-string) source)))))

(ert-deftest md-code-is-an-object-action ()
  (cl-flet ((types () (mapcar #'car (md-action-targets))))
    (md-code-tests--with "```sh\necho hi\n```\n" "echo"
      (should (memq 'md-code (types)))
      (md-mode-render)
      (goto-char (point-min))
      (search-forward "echo")
      (should (memq 'md-code (types))))
    (md-code-tests--with "```typst\nx\n```\n" "x"
      (should-not (memq 'md-code (types))))))

(provide 'md-code-tests)
;;; md-code-tests.el ends here
