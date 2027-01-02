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
  `(let* ((md-notes-directory
           (file-name-as-directory (make-temp-file "md-daily-" t)))
          (md-daily-directory "daily")
          (md-daily-date-format "%Y-%m-%d")
          (md-daily-template nil))
     (unwind-protect
         (save-window-excursion ,@body)
       (dolist (buffer (buffer-list))
         (when-let* ((file (buffer-file-name buffer))
                     ((file-in-directory-p file md-notes-directory)))
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (delete-directory md-notes-directory t))))

(defun md-daily-tests--day (day)
  "Return the time at noon of DAY of March 2031."
  (encode-time (list 0 0 12 day 3 2031 nil -1 nil)))

(defun md-daily-tests--write (name text)
  "Write TEXT to the note NAME of the workspace."
  (let ((file (expand-file-name name md-notes-directory)))
    (make-directory (file-name-directory file) t)
    (write-region text nil file nil 'silent)))

(ert-deftest md-daily-starts-an-unsaved-draft ()
  (md-daily-tests--with-workspace
    (md-daily-today (md-daily-tests--day 5))
    (should (equal (file-relative-name buffer-file-name
                                       (file-truename md-notes-directory))
                   "daily/2031-03-05.md"))
    (should (equal (buffer-string) "# 2031-03-05\n\n"))
    (should (buffer-modified-p))
    (should-not (file-exists-p (expand-file-name "daily" md-notes-directory)))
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
     (concat "# {{title}} <!-- md-block:mb-" (make-string 32 ?0) " -->\n"
             "{{date}} {{time}} {{date:YYYY/M/D}} {{date:Qo}} {{other}}\n"))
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

(ert-deftest md-daily-inserts-a-link-that-starts-the-note ()
  (md-daily-tests--with-workspace
    (md-daily-tests--write "start.md" "# Start\n\n")
    (find-file (expand-file-name "start.md" md-notes-directory))
    (goto-char (point-max))
    (md-daily-insert-link (md-daily-tests--day 5))
    (should (string-suffix-p "[[2031-03-05]]" (buffer-string)))
    (should-not (file-exists-p (expand-file-name "daily" md-notes-directory)))
    (should (md-daily-open-name "2031-03-05"))
    (should (equal (file-name-base buffer-file-name) "2031-03-05"))
    (should (equal (buffer-string) "# 2031-03-05\n\n"))
    (should-not (md-daily-open-name "Some concept"))
    (should (memq #'md-daily-open-name md-wiki-create-functions))))

(ert-deftest md-daily-view-shows-recent-days ()
  (md-daily-tests--with-workspace
    (md-daily-tests--write "daily/2031-03-01.md" "# 2031-03-01\n\nfirst day\n")
    (md-daily-tests--write "daily/2031-03-02.md"
                           "---\ntags: [a]\n---\n\nsecond *day*\n")
    (md-daily-tests--write "daily/2031-03-03.md" "# 2031-03-03\n\nsaved\n")
    (md-daily-tests--write "daily/notes.md" "not a day\n")
    (find-file (expand-file-name "daily/2031-03-03.md" md-notes-directory))
    (erase-buffer)
    (insert "# 2031-03-03\n\nunsaved text\n")
    (let ((md-daily-view-days 2))
      (unwind-protect
          (progn
            (md-daily-view)
            (should (derived-mode-p 'md-daily-view-mode))
            (should buffer-read-only)
            (let ((text (buffer-substring-no-properties (point-min)
                                                        (point-max))))
              (should (string-match-p "unsaved text" text))
              (should-not (string-match-p "saved\n\\'" text))
              (should (string-match-p "2031-03-02" text))
              (should (string-match-p "second day" text))
              (should-not (string-match-p "tags" text))
              (should-not (string-match-p "first day\\|not a day" text))
              (should (string-match-p "Earlier days" text))
              (should (< (string-search "unsaved text" text)
                         (string-search "second day" text))))
            (md-daily-view-next)
            (should (equal (file-name-base (md-daily--view-file))
                           "2031-03-02"))
            (md-daily-view-more)
            (should (equal (file-name-base (md-daily--view-file))
                           "2031-03-02"))
            (let ((text (buffer-substring-no-properties (point-min)
                                                        (point-max))))
              (should (string-match-p "first day" text))
              (should-not (string-match-p "Earlier days" text)))
            (md-daily-view-visit)
            (should (equal (file-name-base buffer-file-name) "2031-03-02")))
        (when (get-buffer "*md-daily*") (kill-buffer "*md-daily*"))))))

(ert-deftest md-daily-view-says-when-there-are-no-days ()
  (md-daily-tests--with-workspace
    (unwind-protect
        (progn
          (md-daily-view)
          (should (string-match-p "No daily notes yet" (buffer-string))))
      (when (get-buffer "*md-daily*") (kill-buffer "*md-daily*")))))

(ert-deftest md-daily-refuses-unusable-options ()
  (md-daily-tests--with-workspace
    (let ((md-daily-date-format "%Y-%m"))
      (should-error (md-daily-previous) :type 'user-error))
    (let ((md-daily-date-format "%Y/%m/%d"))
      (should-error (md-daily-insert-link (md-daily-tests--day 5))
                    :type 'user-error))
    (let ((md-daily-directory "/tmp"))
      (should-error (md-daily-today (md-daily-tests--day 5))
                    :type 'user-error)))
  (let ((md-notes-directory nil))
    (should-error (md-daily-today) :type 'user-error)))

(provide 'md-daily-tests)
;;; md-daily-tests.el ends here
