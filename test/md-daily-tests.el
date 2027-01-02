;;; md-daily-tests.el --- Tests for daily notes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Tests for daily notes, in a workspace made for each test.

;;; Code:

(require 'ert)
(require 'md-mode)
(require 'md-daily)

(defmacro md-daily-tests--with-workspace (&rest body)
  "Run BODY in an empty workspace with the default daily note options."
  (declare (indent 0) (debug t))
  `(let* ((md-block-directory
           (file-name-as-directory (make-temp-file "md-daily-" t)))
          (md-daily-style 'file)
          (md-daily-directory "daily")
          (md-daily-file "daily.md")
          (md-daily-date-format "%Y-%m-%d")
          (md-daily-template nil))
     (unwind-protect
         (save-window-excursion ,@body)
       (dolist (buffer (buffer-list))
         (when-let* ((file (buffer-file-name buffer))
                     ((file-in-directory-p file md-block-directory)))
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (delete-directory md-block-directory t))))

(defun md-daily-tests--day (day)
  "Return the time at noon of DAY of March 2031."
  (encode-time (list 0 0 12 day 3 2031 nil -1 nil)))

(defun md-daily-tests--write (name text)
  "Write TEXT to the note NAME of the workspace."
  (let ((file (expand-file-name name md-block-directory)))
    (make-directory (file-name-directory file) t)
    (write-region text nil file nil 'silent)))

(ert-deftest md-daily-starts-an-unsaved-draft ()
  (md-daily-tests--with-workspace
    (md-daily-today (md-daily-tests--day 5))
    (should (equal (file-relative-name buffer-file-name
                                       (file-truename md-block-directory))
                   "daily/2031-03-05.md"))
    (should (equal (buffer-string) "# 2031-03-05\n\n"))
    (should (buffer-modified-p))
    (should-not (file-exists-p (expand-file-name "daily" md-block-directory)))
    (save-buffer)
    (should (file-exists-p buffer-file-name))))

(ert-deftest md-daily-opens-the-note-that-exists ()
  (md-daily-tests--with-workspace
    (md-daily-tests--write "daily/2031-03-05.md" "kept\n")
    (md-daily-today (md-daily-tests--day 5))
    (should (equal (buffer-string) "kept\n"))
    (should-not (buffer-modified-p))))

(ert-deftest md-daily-fills-the-template ()
  (md-daily-tests--with-workspace
    (md-daily-tests--write
     "templates/day.md"
     "# {{title}}\n{{date}} {{time}} {{date:YYYY/M/D}} {{date:Qo}} {{other}}\n")
    (let ((md-daily-template "templates/day.md"))
      (md-daily-today (md-daily-tests--day 5))
      (should (equal (buffer-string)
                     (concat "# 2031-03-05\n"
                             "2031-03-05 12:00 2031/3/5 {{date:Qo}} {{other}}\n")))
      (let ((md-daily-template "templates/none.md"))
        (should-error (md-daily-today (md-daily-tests--day 6))
                      :type 'user-error)))))

(ert-deftest md-daily-moves-between-days-that-exist ()
  (md-daily-tests--with-workspace
    (md-daily-tests--write "daily/2031-03-01.md" "one\n")
    (md-daily-tests--write "daily/2031-03-09.md" "nine\n")
    (md-daily-tests--write "daily/notes.md" "not a day\n")
    (md-daily-today (md-daily-tests--day 5))
    (md-daily-previous)
    (should (equal (buffer-string) "one\n"))
    (should-error (md-daily-previous) :type 'user-error)
    (md-daily-next)
    (should (equal (file-name-base buffer-file-name) "2031-03-05"))
    (md-daily-next)
    (should (equal (buffer-string) "nine\n"))
    (should-error (md-daily-next) :type 'user-error)))

(ert-deftest md-daily-keeps-days-as-headings ()
  (md-daily-tests--with-workspace
    (md-daily-tests--write
     "daily.md"
     "# daily\n\n## 2031-03-07\n\nseven\n\n```\n## 2031-03-05\n```\n\n## 2031-03-01\n\none\n")
    (let ((md-daily-style 'heading))
      (md-daily-today (md-daily-tests--day 7))
      (should-not (buffer-modified-p))
      (should (looking-at "\nseven"))
      (md-daily-today (md-daily-tests--day 5))
      (should (equal (buffer-string)
                     (concat "# daily\n\n## 2031-03-07\n\nseven\n\n"
                             "```\n## 2031-03-05\n```\n\n"
                             "## 2031-03-05\n\n\n\n"
                             "## 2031-03-01\n\none\n")))
      (md-daily-previous)
      (should (looking-at "\none"))
      (md-daily-next)
      (md-daily-next)
      (should (looking-at "\nseven"))
      (md-daily-today (md-daily-tests--day 9))
      (should (string-prefix-p "# daily\n\n## 2031-03-09\n\n\n\n## 2031-03-07\n"
                               (buffer-string))))))

(ert-deftest md-daily-starts-the-file-of-headings ()
  (md-daily-tests--with-workspace
    (let ((md-daily-style 'heading))
      (md-daily-today (md-daily-tests--day 5))
      (should (equal (buffer-string) "# daily\n\n## 2031-03-05\n\n"))
      (should-not (file-exists-p buffer-file-name)))))

(ert-deftest md-daily-refuses-unusable-options ()
  (md-daily-tests--with-workspace
    (let ((md-daily-date-format "%Y-%m"))
      (should-error (md-daily-previous) :type 'user-error))
    (let ((md-daily-directory "/tmp"))
      (should-error (md-daily-today (md-daily-tests--day 5))
                    :type 'user-error)))
  (let ((md-block-directory nil))
    (should-error (md-daily-today) :type 'user-error)))

(provide 'md-daily-tests)
;;; md-daily-tests.el ends here
