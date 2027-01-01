;;; md-code.el --- Run fenced code with Org Babel -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `md-code-run' runs the fenced code block at point and keeps its output in
;; a fence labeled "result" below it.  Running the block again replaces that
;; fence, so the note stays plain Markdown.
;;
;; Org Babel does the work, with the languages enabled in
;; `org-babel-load-languages'.  The code is copied into a temporary Org
;; buffer.  Babel never sees the note, so its file-local variables cannot
;; change how the code runs.
;;
;; A block runs on its own and Emacs waits for it.  There are no variables,
;; sessions or references between blocks, and opening, rendering or
;; exporting a note never runs code.

;;; Code:

(require 'ansi-color)
(require 'cl-lib)
(require 'md-mode)
(require 'md-syntax)
(require 'subr-x)

(defvar org-babel-error-buffer-name)
(defvar org-confirm-babel-evaluate)
(defvar org-src-preserve-indentation)
(declare-function org-babel-execute-src-block "ob-core"
                  (&optional arg info params executor-type))
(declare-function org-escape-code-in-string "org-src" (s))
(declare-function org-mode "org" ())

(defcustom md-code-confirm t
  "Whether `md-code-run' asks before it runs code.
The value is t, nil, or a function called with the Babel language and the
code, which returns non-nil to ask.  This option is used instead of
`org-confirm-babel-evaluate', because notes often come from other people."
  :type '(choice (const :tag "Always ask" t)
                 (const :tag "Never ask" nil)
                 (function :tag "Ask if the function returns non-nil"))
  :group 'md)
;; A note must not turn the question off for itself.
(put 'md-code-confirm 'risky-local-variable t)

(defcustom md-code-languages
  '(("elisp" . "emacs-lisp") ("el" . "emacs-lisp")
    ("py" . "python") ("python3" . "python")
    ("javascript" . "js") ("node" . "js")
    ("rb" . "ruby") ("pl" . "perl") ("hs" . "haskell")
    ("c" . "C") ("cpp" . "C++") ("c++" . "C++") ("r" . "R"))
  "Alist mapping fence languages to Org Babel languages.
Keys are lower-case fence languages.  A language that is not listed has
the same name in Org Babel."
  :type '(alist :key-type string :value-type string)
  :group 'md)

(defun md-code--block (position)
  "Return the fenced code block at POSITION in the source buffer, or nil.
The value is a plist.  `:begin' and `:end' bound the block, and
`:result-end' is the end of its result, or nil.  The other properties are
`:language', `:body', `:source' and `:indent'."
  (when-let* ((node (md-syntax-node-at position))
              ((eq (plist-get node :type) 'fence)))
    (unless (plist-get node :closed)
      (user-error "The code block has no closing fence"))
    (save-excursion
      (save-restriction
        (widen)
        (let* ((begin (plist-get node :begin))
               (end (plist-get node :end))
               (next (cadr (memq node (md-syntax-nodes))))
               (indent (progn (goto-char begin)
                              (buffer-substring-no-properties
                               begin (progn (skip-chars-forward " \t")
                                            (point)))))
               (body-begin (pos-bol 2))
               (body-end (progn (goto-char end)
                                (when (bolp) (forward-line -1))
                                (pos-bol)))
               (body (buffer-substring-no-properties body-begin body-end)))
          (list :begin begin :end end :indent indent
                :language (plist-get node :language)
                :source (buffer-substring-no-properties begin end)
                :body (if (string-empty-p indent)
                          body
                        (replace-regexp-in-string
                         (format "^[ \t]\\{1,%d\\}" (length indent)) "" body))
                :result-end
                (and (equal (plist-get next :language) "result")
                     (plist-get next :closed)
                     (string-blank-p (buffer-substring-no-properties
                                      end (plist-get next :begin)))
                     (plist-get next :end))))))))

(defun md-code--babel-language (language)
  "Return the Org Babel language for the fence LANGUAGE.
Signal a user error when Org Babel cannot run it."
  (unless language
    (user-error "The code block has no language"))
  (require 'org)
  (let* ((lower (downcase language))
         (known (cdr (assoc lower md-code-languages))))
    (or (seq-find (lambda (name)
                    (and name (fboundp (intern-soft
                                        (concat "org-babel-execute:" name)))))
                  (list known language lower))
        (user-error
         "No Org Babel support for %s; see `org-babel-load-languages'"
         language))))

(defun md-code--execute (language body)
  "Run BODY with the Org Babel LANGUAGE and return what it printed.
For Emacs Lisp, return the printed value instead.  Return nil when Org did
not run the code."
  (let ((directory default-directory)
        (path exec-path)
        (environment process-environment))
    (with-temp-buffer
      (setq default-directory directory)
      (delay-mode-hooks (org-mode))
      (setq-local org-src-preserve-indentation t)
      (insert "#+begin_src " language " :session none :cache no :results none "
              (if (equal language "emacs-lisp") "value verbatim" "output")
              "\n" (org-escape-code-in-string body) "#+end_src\n")
      (goto-char (point-min))
      (let* ((org-confirm-babel-evaluate nil)
             ;; The note may have its own environment, for example from
             ;; direnv.  Babel uses more buffers, so bind it for them all.
             (exec-path path)
             (process-environment environment)
             (result (org-babel-execute-src-block)))
        (if (or (null result) (stringp result))
            result
          (format "%S" result))))))

(defun md-code--error-tick ()
  "Return a value that changes when Org Babel reports errors."
  (when-let* ((buffer (get-buffer org-babel-error-buffer-name)))
    (cons buffer (buffer-chars-modified-tick buffer))))

(defun md-code--result-fence (output indent)
  "Return a result fence holding OUTPUT, with each line after INDENT.
Return nil when OUTPUT is blank."
  (let ((text (string-trim-right (ansi-color-filter-apply output)))
        (ticks 2)
        (start 0))
    (unless (string-empty-p text)
      ;; The fence must be longer than any in the output.
      (while (string-match "`+" text start)
        (setq ticks (max ticks (- (match-end 0) (match-beginning 0)))
              start (match-end 0)))
      (let ((fence (make-string (1+ ticks) ?`)))
        (replace-regexp-in-string
         "^." (lambda (char) (concat indent char))
         (concat fence "result\n" text "\n" fence "\n") t t)))))

(defun md-code--insert-result (block output)
  "Replace the result of BLOCK in the source buffer with OUTPUT.
Only remove the old result when OUTPUT is blank."
  (let ((begin (plist-get block :begin))
        (end (plist-get block :end))
        (fence (md-code--result-fence output (plist-get block :indent))))
    (save-excursion
      (save-restriction
        (widen)
        (unless (and (<= end (point-max))
                     (equal (buffer-substring-no-properties begin end)
                            (plist-get block :source)))
          (user-error "The code block changed while it ran"))
        (goto-char end)
        (when-let* ((old (plist-get (md-code--block begin) :result-end)))
          (delete-region end old))
        (when fence
          (insert (if (bolp) "\n" "\n\n") fence)
          (unless (looking-at-p "[ \t]*$")
            (insert "\n")))))))

;;;###autoload
(defun md-code-run ()
  "Run the fenced code block at point and show its output below it.
The output replaces the one from the previous run.  Code that only reports
errors leaves the old output alone.  This works in both views.

Ask first unless `md-code-confirm' says otherwise, and wait until the
code has finished.

Org Babel runs the code, so its language must be enabled in
`org-babel-load-languages'."
  (interactive)
  (unless (derived-mode-p 'md-mode) (user-error "Not in md-mode"))
  (let* ((note (current-buffer))
         (rendered md-mode--rendered-p)
         (position (md-mode-source-position))
         (shown (and rendered (md-render-source-block-at-point)))
         (block (if rendered
                    (let ((source (md-mode-source-string)))
                      (with-temp-buffer
                        (insert source)
                        (md-code--block position)))
                  (barf-if-buffer-read-only)
                  (md-code--block position)))
         ;; Code embedded from another note is not in this note's source.
         (block (and (or (not rendered)
                         (and shown block
                              (string-search shown (plist-get block :source))))
                     block))
         (language (if block
                       (md-code--babel-language (plist-get block :language))
                     (user-error "Not in a fenced code block")))
         (body (plist-get block :body))
         (errors (md-code--error-tick)))
    (when (and (if (functionp md-code-confirm)
                   (funcall md-code-confirm language body)
                 md-code-confirm)
               (not (yes-or-no-p (format "Run this %s code on your system? "
                                         language))))
      (user-error "Code not run"))
    (let* ((output (md-code--execute language body))
           (failed (not (equal errors (md-code--error-tick)))))
      (unless output
        (user-error "Org Babel returned no result for this code"))
      (when (and failed (string-blank-p output))
        (user-error "The code reported errors; see %s"
                    org-babel-error-buffer-name))
      ;; The code may have selected another buffer.  Toggling the view also
      ;; keeps the line at point where it is in the window.
      (with-current-buffer note
        (when rendered (md-mode-toggle-markup))
        (unwind-protect
            (md-code--insert-result block output)
          (when rendered (md-mode-toggle-markup))))
      (message (cond
                (failed
                 (format "The code reported errors; see %s"
                         org-babel-error-buffer-name))
                ((string-blank-p output) "The code printed nothing")
                (t "Code finished"))))))

(provide 'md-code)
;;; md-code.el ends here
