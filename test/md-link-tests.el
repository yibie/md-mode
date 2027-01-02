;;; md-link-tests.el --- Test Markdown link parsing and dispatch -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Exercise link insertion and both opening entry points without starting
;; external applications or reading from a user's workspace.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-mode)

(defun md-link-tests--open (target rendered)
  "Follow TARGET in a temporary source buffer or RENDERED view."
  (insert "[Link](" target ")\n")
  (md-mode)
  (when rendered (md-mode-render))
  (goto-char (point-min))
  (search-forward "Lin")
  (md-mode-open-at-point))

(defmacro md-link-tests--with-org-types (&rest body)
  "Run BODY with Org link types that are dropped afterwards."
  (declare (debug t) (indent 0))
  `(progn
     (require 'org)
     (org-load-modules-maybe)
     (let ((org-link-parameters (copy-tree org-link-parameters)))
       ,@body)))

(ert-deftest md-link-type-completes-and-edits-org-payload ()
  (md-link-tests--with-org-types
    (let (choices edited-from)
      (org-link-set-parameters "ticket+test" :follow #'ignore
                               :complete (lambda () "ticket+test:ABC-1"))
      (with-temp-buffer
        (md-mode)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt collection &rest _args)
                     (setq choices collection)
                     "ticket+test"))
                  ((symbol-function 'read-string)
                   (lambda (_prompt &rest _args) "Fix")))
          (call-interactively (key-binding (kbd "C-c C-l"))))
        (should (equal (seq-take choices 4) '("web" "file" "email" "image")))
        (should (member "ticket+test" choices))
        (should (member "doi" choices))
        (dolist (own '("http" "mailto" "elisp" "shell" "file+sys"))
          (should-not (member own choices)))
        (should (equal (buffer-string) "[Fix](ticket+test:ABC-1)"))
        (goto-char 3)
        (cl-letf (((symbol-function 'read-string)
                   (lambda (prompt &optional initial _history default &rest _args)
                     (if (equal prompt "ticket+test: ")
                         (progn (setq edited-from initial) "ABC-2")
                       default))))
          (call-interactively #'md-mode-insert-link))
        (should (equal edited-from "ABC-1"))
        (should (equal (buffer-string) "[Fix](ticket+test:ABC-2)"))))))

(ert-deftest md-link-type-without-completion-reads-text ()
  (md-link-tests--with-org-types
    (org-link-set-parameters "ticket" :follow #'ignore)
    (with-temp-buffer
      (md-mode)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (prompt &rest _args)
                   (if (equal prompt "ticket: ") "ABC-1" "Fix"))))
        (md-mode-insert-link "ticket" (md-link-read-payload "ticket") "Fix"))
      (should (equal (buffer-string) "[Fix](ticket:ABC-1)")))))

(ert-deftest md-link-type-opens-in-either-view-as-org-does ()
  (md-link-tests--with-org-types
    (let (payloads)
      (org-link-set-parameters
       "ticket" :follow (lambda (id _arg) (push id payloads)))
      (org-link-set-parameters
       "issue" :follow (lambda (id) (push (concat "#" id) payloads)))
      (dolist (rendered '(nil t))
        (with-temp-buffer
          (md-link-tests--open "TICKET:ABC-1#comment" rendered))
        (with-temp-buffer
          (md-link-tests--open "issue:7" rendered)))
      (should (equal payloads '("#7" "ABC-1#comment" "#7" "ABC-1#comment"))))))

(ert-deftest md-link-keeps-its-own-web-and-file-handling ()
  (md-link-tests--with-org-types
    (let (opened)
      (dolist (type '("https" "mailto" "file"))
        (org-link-set-parameters
         type :follow (lambda (&rest _) (ert-fail "Org followed the link"))))
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (url &rest _args) (push url opened)))
                ((symbol-function 'find-file)
                 (lambda (file &rest _args) (push file opened))))
        (dolist (target '("https://example.invalid/" "mailto:a@example.invalid"
                          "file:///tmp/md-link-test.txt"))
          (with-temp-buffer
            (md-link-tests--open target nil))))
      (should (equal (length opened) 3)))))

(ert-deftest md-link-type-rejects-unknown-and-code-types ()
  (md-link-tests--with-org-types
    (cl-letf (((symbol-function 'browse-url)
               (lambda (&rest _args) (ert-fail "Unexpected browser dispatch")))
              ((symbol-function 'yes-or-no-p)
               (lambda (&rest _args) (ert-fail "Unexpected code prompt"))))
      (dolist (target '("unregistered:payload" "elisp:(ignore)" "shell:true"))
        (dolist (rendered '(nil t))
          (with-temp-buffer
            (should-error (md-link-tests--open target rendered)
                          :type 'user-error))))
      (with-temp-buffer
        (md-mode)
        (should-error (md-mode-insert-link "elisp" "(ignore)" "Run")
                      :type 'user-error)))))

(ert-deftest md-link-own-links-do-not-load-org ()
  ;; Other tests load Org, so check in a new process.
  (with-temp-buffer
    (let ((status
           (call-process
            (expand-file-name invocation-name invocation-directory) nil t nil
            "-Q" "--batch"
            "--eval" "(setq native-comp-jit-compilation nil)"
            "--eval" (format "(setq load-path '%S)" load-path)
            "-l" "md-mode"
            "--eval"
            (format "%S"
                    '(progn
                       (defalias 'browse-url #'ignore)
                       (dolist (rendered '(nil t))
                         (with-temp-buffer
                           (insert "[A](https://example.invalid/) "
                                   "[B](doi:10.1/x)\n")
                           (md-mode)
                           (when rendered (md-mode-render))
                           (unless rendered
                             (goto-char (point-min))
                             (search-forward "[B")
                             (md-mode-link-at-point))
                           (goto-char (point-min))
                           (md-mode-open-at-point)))
                       (kill-emacs (if (featurep 'ol) 3 0)))))))
      (should (equal (list status (buffer-string)) (list 0 (buffer-string)))))))

(ert-deftest md-link-parses-balanced-and-escaped-destinations ()
  (dolist (destination '("https://example.invalid/a_(b(c))"
                         "https://example.invalid/a_\\(b\\)"
                         "<https://example.invalid/a_(b)>"))
    (dolist (rendered '(nil t))
      (let (opened)
        (cl-letf (((symbol-function 'browse-url)
                   (lambda (url &rest _args) (setq opened url))))
          (with-temp-buffer
            (md-link-tests--open destination rendered)
            (when rendered (should (equal (buffer-string) "Link\n")))))
        (should (equal opened (if (string-search "b(c)" destination)
                                  "https://example.invalid/a_(b(c))"
                                "https://example.invalid/a_(b)")))))))

(ert-deftest md-link-opens-a-lone-parenthesis-in-either-view ()
  (dolist (rendered '(nil t))
    (let (opened)
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (url &rest _args) (setq opened url))))
        (with-temp-buffer
          (md-link-tests--open "https://example.invalid/a(b" rendered)))
      (should (equal opened "https://example.invalid/a(b")))))

(ert-deftest md-link-renders-titles-wrapped-labels-and-blanks ()
  (dolist (case '(("[a](b.md \"Title (1)\") z" "a z" "b.md")
                  ("[a](<b c.md> 'Title') z" "a z" "b c.md")
                  ("[a](x_(y).md\n(Title)) z" "a z" "x_(y).md")
                  ("[two\nlines](b.md) z" "two\nlines z" "b.md")
                  ("[a]( my file.md ) z" "a z" "my file.md")
                  ("[a](x(y.md) z" "a z" "x(y.md")))
    (with-temp-buffer
      (insert (nth 0 case))
      (md-mode)
      (md-mode-render)
      (should (equal (buffer-string) (nth 1 case)))
      (should (equal (md-render-link-url-at-point (point-min)) (nth 2 case)))
      (should (equal (substring-no-properties
                      (md-render-reconstruct (point-min) (point-max)))
                     (nth 0 case))))))

(ert-deftest md-link-stray-bracket-does-not-hide-later-markup ()
  (with-temp-buffer
    (insert "[x\n\n[b](c.md)")
    (md-mode)
    (md-mode-render)
    (should (equal (buffer-string) "[x\n\nb")))
  (with-temp-buffer
    (insert "`[x` ![a](no.png)")
    (md-mode)
    (cl-letf (((symbol-function 'md-render--displayable-image-p) #'identity)
              ((symbol-function 'md-render--resolve-image-url)
               (lambda (url &rest _args) url))
              ((symbol-function 'md-render--file-image)
               (lambda (file) (list 'image :file file))))
      (md-mode-render))
    (should (equal (buffer-string) "[x a"))
    (should (equal (get-text-property (1- (point-max)) 'display)
                   '(image :file "no.png")))))

(ert-deftest md-link-opens-relative-files-and-line-suffixes-in-either-view ()
  (let ((dir (make-temp-file "md-link-tests-" t))
        (auto-mode-alist '(("\\.md\\'" . md-mode))))
    (unwind-protect
        (let ((default-directory (file-name-as-directory dir)))
          (write-region "One\nTwo\nThree\n" nil "code.txt" nil 'silent)
          (write-region "# Start\n\n## Café Room\n" nil "my note.md" nil 'silent)
          (save-window-excursion
            (dolist (rendered '(nil t))
              (dolist (case '(("code.txt:2" "code.txt" 2)
                              ("code.txt#L2" "code.txt" 2)
                              ("file:code.txt#L3" "code.txt" 3)
                              ("my%20note.md" "my note.md" nil)
                              ("my%20note.md#caf%C3%A9-room" "my note.md" 3)))
                (with-temp-buffer
                  (md-link-tests--open (nth 0 case) rendered)
                  (should (equal buffer-file-name (expand-file-name (nth 1 case))))
                  (when (nth 2 case)
                    (should (= (line-number-at-pos) (nth 2 case)))))))))
      (dolist (file '("code.txt" "my note.md"))
        (when-let* ((buffer (get-file-buffer (expand-file-name file dir))))
          (kill-buffer buffer)))
      (delete-directory dir t))))

(ert-deftest md-link-opens-same-note-anchors-without-changing-view ()
  (dolist (rendered '(nil t))
    (with-temp-buffer
      (insert "[Link](#a-heading-1)\n\n## A **heading**\n\n"
              "```text\n## A heading\n```\n\n## A heading")
      (md-mode)
      (when rendered (md-mode-render))
      (goto-char (point-min))
      (search-forward "Lin")
      (md-mode-open-at-point)
      (should (looking-at (if rendered "A heading\\'" "## A heading\\'")))
      (should (eq (bound-and-true-p md-render-view-mode) rendered)))))

(provide 'md-link-tests)
;;; md-link-tests.el ends here
