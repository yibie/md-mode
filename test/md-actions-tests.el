;;; md-actions-tests.el --- Check Markdown actions and Typst -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; All notes, exports and render caches are disposable.  Embark and CLI
;; integration tests skip when the optional packages are unavailable.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'md-actions)
(require 'md-export)
(require 'md-task-planner-tests)

(defvar embark-indicators)
(defvar embark-prompter)
(defvar embark-target-finders)
(defvar embark-default-action-overrides)
(declare-function embark-act "embark" (&optional arg))

(defun md-actions-tests--select (label)
  "Run `md-act' choosing the action ending with LABEL."
  (cl-letf (((symbol-function 'completing-read)
             (lambda (_prompt choices &rest _)
               (or (cl-loop for (choice . _) in choices
                            when (string-suffix-p (concat ": " label) choice)
                            return choice)
                   (ert-fail (list label choices))))))
    (md-act)))

(ert-deftest md-actions-note-nested-targets-no-scan ()
  (md-property-tests--each
   '(("a.md" . "- [ ] Write #工作/开发/编辑器\n\n# Title\n\n| a | b |\n|---|---|\n| c | d |\n"))
   (goto-char (point-min))
   (search-forward "开发")
   (cl-letf (((symbol-function 'md-store-sync)
              (lambda (&rest _) (ert-fail "Unexpected scan"))))
     (should (equal '(md-tag md-task md-block md-note md-workspace)
                    (mapcar #'car (md-action-targets))))
     (should (equal "#工作/开发/编辑器" (cadar (md-action-targets))))
     (let ((last-command-event ?d) field)
       (cl-letf (((symbol-function 'md-task-set-field)
                  (lambda (key &optional _) (setq field key))))
         (md-actions-tests--select "Set priority")
         (should (equal field "priority"))))
     (md-actions-tests--select "Toggle done")
     (should (string-prefix-p "- [x]" (buffer-string)))
     (search-forward "Title")
     (should (assq 'md-heading (md-action-targets)))
     (search-forward " c ")
     (should (assq 'md-table (md-action-targets))))))

(ert-deftest md-actions-links-not-examples ()
  (with-temp-buffer
    (let ((kill-ring nil) (interprogram-cut-function nil))
      (insert "`[sample](a.md)` [real](b.md)\n\n```text\n[example](c.md)\n```\n")
      (md-mode)
      (dolist (reading '(nil t))
        (when reading (md-mode-render))
        (goto-char (point-min))
        (search-forward "sam")
        (should-not (assq 'md-link (md-action-targets)))
        (search-forward "rea")
        (md-actions-tests--select "Copy URL")
        (should (equal "b.md" (car kill-ring)))
        (search-forward "exam")
        (should-not (assq 'md-link (md-action-targets)))))))

;; Commands that once had a key after the prefix key.
(defconst md-actions-tests--former-keys
  '(md-block-add-id md-block-backlinks-mode md-block-copy
      md-block-edit-embed md-block-insert-embed md-block-insert-link
      md-block-jump md-block-mark md-block-move-to
      md-block-recover md-block-refresh-backlinks md-block-show-backlinks
      md-block-toggle-backlinks md-block-toggle-ids md-block-undo-embed-edit
      md-block-undo-move md-block-visit-backlink md-daily-next
      md-daily-previous md-daily-today md-daily-view
      md-notes-database md-notes-graph md-notes-kanban
      md-notes-new md-notes-references md-notes-search
      md-notes-set-property md-notes-switch md-property-database
      md-property-panel md-tag-find md-task-agenda
      md-task-calendar md-task-list md-view-insert))

(ert-deftest md-actions-offer-every-command-that-lost-its-key ()
  (with-temp-buffer
    (insert-file-contents (locate-library "md-actions.el"))
    (let ((source (buffer-string)))
      (dolist (command md-actions-tests--former-keys)
        (should (or (where-is-internal command md-mode-map t)
                    (string-match-p
                     (concat " " (regexp-quote (symbol-name command)) "[ )]")
                     source)))))))

(ert-deftest md-actions-stale-target-rejected ()
  (with-temp-buffer
    (insert "- [ ] Same\n- [ ] Same\n")
    (md-mode)
    (goto-char (point-min))
    (let ((label (cdar (md-embark-targets))))
      (forward-line)
      (should-error (md-embark-actions label) :type 'user-error)
      (goto-char (point-min))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt choices &rest _)
                   (save-excursion (goto-char (point-max)) (insert "\n"))
                   (caar choices))))
        (should-error (md-act) :type 'user-error))
      (should-not (string-search "[x]" (buffer-string))))))

(ert-deftest md-actions-planner-separates-occupied-slot-day-and-task ()
  (md-task-planner-tests--with
   (list (cons "a.md" md-task-planner-tests--note))
   (md-task-planner-select 'someday)
   (md-task-planner-tests--goto "Read")
   (md-actions-tests--select "Toggle mark")
   (md-task-planner-select 'today "2028-02-29")
   (goto-char (text-property-any (point-min) (point-max) 'md-task-slot 720))
   (should (equal '(md-slot md-day) (mapcar #'car (md-action-targets))))
   ;; Only the first lane is guaranteed to fit on narrow test frames.
   (md-task-planner-tests--goto "**Spring**")
   (let ((targets (md-action-targets)))
     (should (equal '(md-task md-slot md-day) (mapcar #'car targets)))
     (should (equal "2028-02-29 09:00" (cadr (assq 'md-slot targets))))
     (should (equal "2028-02-29" (cadr (assq 'md-day targets))))
     (should-not (get-text-property (point) 'md-task-date))
     (should (eq (key-binding (kbd "RET")) #'md-task-open)))
   (md-actions-tests--select "Schedule marked here")
   (should-not (md-task-planner-marked-p))
   (with-current-buffer (md-block-tests--buffer "a.md")
     (should (string-search "effort:: 45m\n  time:: 09:00-09:45\n  scheduled:: 2028-02-29"
                            (buffer-string)))
     (should (equal md-task-planner-tests--note (md-block-tests--disk "a.md"))))))

(ert-deftest md-actions-planner-day-navigates-without-refresh ()
  (md-task-planner-tests--with
   (list (cons "a.md" md-task-planner-tests--note))
   (md-task-planner-tests--goto "**Spring**")
   (cl-letf (((symbol-function 'md-store-sync) (lambda (&rest _) (ert-fail "Scan"))))
     (md-actions-tests--select "Day agenda")
     (should (eq md-task--view 'agenda))
     (should (equal md-task--date "2028-02-29"))
     (md-task-planner-tests--goto "Call")
     (md-actions-tests--select "Week")
     (should (eq md-task--view 'week)))))

(ert-deftest md-actions-embark-no-keys-no-hard-dependency ()
  (with-temp-buffer
    (should-not (md-embark-targets))
    (should-error (md-act) :type 'user-error)
    (md-mode)
    (dolist (command '(md-embark-mode md-typst-preview md-export-typst
                              md-export-typst-pdf))
      (should-not (where-is-internal command md-mode-map t)))
    (let ((md-action-extra-commands '((md-note beginning-of-buffer))))
      (should (assoc "beginning-of-buffer" (nth 2 (assq 'md-note (md-action-targets))))))))

(ert-deftest md-actions-embark-keys-run-at-point-and-are-removed ()
  (let ((embark-keymap-alist nil)
        (embark-target-injection-hooks nil)
        (embark-default-action-overrides nil)
        (embark-target-finders nil)
        (md-embark-mode nil)
        (md-actions--installed nil)
        (md-actions--owns-finder nil))
    (md-embark-mode 1)
    (unwind-protect
        (save-window-excursion
         (with-temp-buffer
          (insert "- [ ] Write\n")
          (md-mode)
          (goto-char 3)
          (should (equal (alist-get 'md-task embark-keymap-alist)
                         '(md-embark-task-map)))
          (should (memq 'embark--ignore-target
                        (alist-get 'md-block-move-to
                                   embark-target-injection-hooks)))
          (switch-to-buffer (current-buffer))
          (let ((embark-indicators nil)
                (embark-prompter (lambda (map _update)
                                   (keymap-lookup map "t"))))
            (embark-act))
          (should (string-prefix-p "- [x]" (buffer-string)))
          ;; The whole address is copied, however long it is.
          (let ((url (concat "https://example.invalid/" (make-string 80 ?a))))
            (erase-buffer)
            (insert "[site](" url ")\n")
            (goto-char 3)
            (let ((embark-indicators nil)
                  (embark-prompter (lambda (map _update)
                                     (keymap-lookup map "w"))))
              (embark-act))
            (should (equal (current-kill 0) url)))
          (dolist (command md-actions-tests--former-keys)
            ;; A task field has one command for each field, and copying
            ;; a link to a block gives the block its ID.
            (should (or (memq command (md-actions--commands))
                        (memq command '(md-task-set-field md-block-add-id)))))))
      (md-embark-mode -1))
    (should-not embark-keymap-alist)
    (should-not embark-target-injection-hooks)))

(ert-deftest md-actions-embark-real-default-and-cycle ()
  (let* ((original '((md-link . ignore)))
         (embark-default-action-overrides original)
         (embark-target-finders nil)
         (embark-indicators nil)
         (md-embark-mode nil)
         (md-actions--installed nil))
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (insert "- [ ] Write\n")
            (md-mode)
            (goto-char 3)
            (md-embark-mode 1)
            (md-embark-mode 1)
            (should (eq 'ignore (alist-get 'md-link embark-default-action-overrides)))
            (dotimes (step 2)
              (let* ((cycle (= step 1))
                     (embark-prompter
                      (lambda (map _update)
                        (if cycle (progn (setq cycle nil) 'embark-cycle)
                          (lookup-key map (kbd "RET"))))))
                (cl-letf (((symbol-function 'completing-read)
                           (lambda (_prompt choices &rest _)
                             (dolist (pair choices)
                               (should (eq (cadr pair) (if (zerop step) 'md-task 'md-note))))
                             (caar choices))))
                  (embark-act))))
            (should (bound-and-true-p md-render-view-mode))
            (should (equal (md-mode-source-string) "- [x] Write\n"))))
      (md-embark-mode -1))
    (should-not embark-target-finders)
    (should (equal original embark-default-action-overrides))))

(ert-deftest md-actions-typst-explicit-only-and-roundtrip ()
  (let ((source "```typst\n$ x^2 $\n```\n\n```TYP\n= 你好\n```")
        (md-render-typst-enabled nil))
    (with-temp-buffer
      (insert source)
      (md-mode)
      (cl-letf (((symbol-function 'make-process)
                 (lambda (&rest _) (ert-fail "Implicit compilation"))))
        (dolist (reading '(nil t))
          (when reading (md-mode-render))
          (goto-char (point-min))
          (search-forward "x^")
          (should (assq 'md-typst (md-action-targets)))
          (should (equal "$ x^2 $" (md-render--typst-at-point)))
          (search-forward "你")
          (should (equal "= 你好" (md-render--typst-at-point)))
          (let ((md-render-typst-command "not-an-installed-typst-program"))
            (should-error (md-typst-preview) :type 'user-error)))
        (md-mode-show-source)
        (should (equal source (buffer-string)))
        (goto-char (point-max))
        (insert "\n\n```typst\n$ incomplete")
        (should-not (assq 'md-typst (md-action-targets)))
        (should-error (md-typst-preview) :type 'user-error)))))

(ert-deftest md-actions-typst-reading-opt-in ()
  (with-temp-buffer
    (let ((source "```typst\n$ a + b $\n```\n")
          (md-render-typst-enabled t)
          (md-render-math-enabled nil)
          (seen nil))
      (insert source)
      (md-mode)
      (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                ((symbol-function 'image-type-available-p) (lambda (_) t))
                ((symbol-function 'executable-find)
                 (lambda (program) (and (equal program "typst") "/fake/typst")))
                ((symbol-function 'md-render--watch-media)
                 (lambda (backend body &rest _) (push (list backend body) seen))))
        (md-mode-render)
        (should (equal seen '((typst "$ a + b $"))))
        (goto-char (text-property-not-all (point-min) (point-max) 'md-render-media-file nil))
        (should (assq 'md-typst (md-action-targets)))
        (md-mode-show-source)
        (should (equal source (buffer-string)))))))

(ert-deftest md-actions-typst-real-cli-one-fence ()
  (skip-unless (executable-find md-render-typst-command))
  (let ((md-render-cache-directory (make-temp-file "md-test-typst-" t))
        (md-render--media-jobs (make-hash-table :test #'equal))
        (text "```typst\n$ x^2 $\n```\n\n```typst\n#panic(\"never compile this\")\n```")
        preview)
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (insert text)
            (md-mode)
            (goto-char 5)
            (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                      ((symbol-function 'image-type-available-p) (lambda (_) t))
                      ((symbol-function 'create-image) (lambda (&rest _) '(image :type svg))))
              (setq preview (md-typst-preview))
              (should (equal text (buffer-string)))
              (with-current-buffer preview
                (let ((deadline (+ (float-time) 15)))
                  (while (and (> (hash-table-count md-render--media-jobs) 0)
                              (< (float-time) deadline))
                    (accept-process-output nil 0.05)))
                (should (equal '(image :type svg) (get-text-property 2 'display)))
                (should-not buffer-file-name)
                (should (equal "$ x^2 $" (get-text-property 2 'md-render-typst-body)))
                (should (= 1 (length (directory-files md-render-cache-directory nil "\\.svg\\'"))))
                (let ((file (get-text-property 2 'md-render-media-file)))
                  (with-temp-buffer
                    (insert-file-contents file)
                    (should (search-forward "<svg" nil t))))))))
      (when (buffer-live-p preview) (kill-buffer preview))
      (delete-directory md-render-cache-directory t))))

(ert-deftest md-actions-typst-export-both-views ()
  (skip-unless (executable-find "pandoc"))
  (let ((source "# 你好\n\nDraft <!-- md-block:mb-11111111111111111111111111111111 -->\n\n```typst\n#let example = 42\n```\n"))
    (save-window-excursion
      (with-temp-buffer
        (insert source)
        (md-mode)
        (dolist (reading '(nil t))
          (when reading (md-mode-render))
          (let ((pos (point)) (changed (buffer-modified-p))
                (undo buffer-undo-list) (kill kill-ring)
                (output (md-export-typst)))
            (unwind-protect
                (with-current-buffer output
                  (should-not buffer-file-name)
                  (should (string-prefix-p "= 你好" (buffer-string)))
                  (should (string-search "Draft" (buffer-string)))
                  (should-not (string-search "md-block:" (buffer-string)))
                  (should (string-search "```typst" (buffer-string))))
              (kill-buffer output))
            (should (= pos (point)))
            (should (eq changed (buffer-modified-p)))
            (should (eq undo buffer-undo-list))
            (should (eq kill kill-ring))
            (should (equal (md-mode-source-string) source))))))))

(ert-deftest md-actions-formula-uses-markdown-scanner ()
  (let ((text (concat "Text $a^2$ and `$literal$`\n\n$$\n\\frac{1}{x}\n$$\n\n"
                      "Cost $5 and $10.\n\n```text\n$x$\n```\n")))
    (with-temp-buffer
      (insert text)
      (md-mode)
      (let ((md-render-math-enabled nil))
        (dolist (reading '(nil t))
          (when reading
            (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
              (md-mode-render)))
          (goto-char (point-min))
          (search-forward "a^")
          (should (assq 'md-math (md-action-targets)))
          (should (equal "$a^2$" (md-render-formula-at-point)))
          (search-forward "lit")
          (should-not (assq 'md-math (md-action-targets)))
          (search-forward "frac")
          (should (equal "$$\n\\frac{1}{x}\n$$" (md-render-formula-at-point)))
          (search-forward "$5")
          (should-not (assq 'md-math (md-action-targets)))
          (search-forward "$x")
          (should-not (assq 'md-math (md-action-targets)))
          (should (equal text (md-mode-source-string))))))))

(ert-deftest md-actions-formula-preview-translates-tex ()
  (skip-unless (executable-find "pandoc"))
  (with-temp-buffer
    (insert "One $\\frac{1}{x}$ and $y$.")
    (md-mode)
    (goto-char 9)
    (let ((md-render-typst-command "pandoc") seen preview)
      (unwind-protect
          (save-window-excursion
            (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                      ((symbol-function 'image-type-available-p) (lambda (_) t))
                      ((symbol-function 'md-render--watch-media)
                       (lambda (backend body &rest _) (setq seen (cons backend body)))))
              (setq preview (md-actions-tests--select "Preview with Typst"))
              (should (eq (car seen) 'typst))
              (should (string-search "/" (cdr seen)))
              (should-not (string-search "frac" (cdr seen)))
              (should-not (string-search "and" (cdr seen)))))
        (when (buffer-live-p preview) (kill-buffer preview))))))

(ert-deftest md-actions-pdf-preserves-draft-and-existing-files ()
  (skip-unless (and (executable-find md-render-typst-command)
                    (executable-find "pandoc")))
  (let* ((dir (make-temp-file "md-test-pdf-" t))
         (file (expand-file-name "导出 note.pdf" dir))
         (source "# 新笔记\n\nDraft $x^2$.\n\n```typst\n#panic(\"example only\")\n```\n"))
    (unwind-protect
        (with-temp-buffer
          (insert source)
          (md-mode)
          (md-mode-render)
          (let ((pos (point)) (changed (buffer-modified-p))
                (undo buffer-undo-list) (kill kill-ring))
            (should (equal file (md-export-typst-pdf file)))
            (should-error (md-export-typst-pdf file) :type 'user-error)
            (should-error (md-export-typst-pdf (concat file ".md")) :type 'user-error)
            (with-temp-buffer
              (insert-file-contents-literally file nil 0 5)
              (should (equal "%PDF-" (buffer-string))))
            (should (equal pos (point)))
            (should (eq changed (buffer-modified-p)))
            (should (eq undo buffer-undo-list))
            (should (eq kill kill-ring))
            (should (equal source (md-mode-source-string)))))
      (delete-directory dir t))))

(ert-deftest md-actions-pdf-compiler-failure-leaves-no-output ()
  (let* ((dir (make-temp-file "md-test-pdf-" t))
         (path (expand-file-name "out.pdf" dir))
         (md-render-typst-command "false"))
    (unwind-protect
        (with-temp-buffer
          (md-mode)
          (cl-letf (((symbol-function 'md-export-typst-string)
                     (lambda (_) "test")))
            (should-error (md-export-typst-pdf path) :type 'user-error)
            (should-not (file-exists-p path))))
      (delete-directory dir t))))

(provide 'md-actions-tests)
;;; md-actions-tests.el ends here
