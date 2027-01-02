;;; md-daily.el --- Daily notes in a Markdown workspace -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yibie

;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; A note for each day.  By default each day is a file named after its
;; date in one folder of the workspace, which is what the Daily notes
;; plugin of Obsidian reads.  `md-daily-style' can keep the days as
;; headings of one file instead.
;;
;; A new day is an unsaved draft: nothing is written until it is saved.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-block)

(declare-function md-mode-show-source "md-mode" ())
(declare-function org-read-date "org"
                  (&optional with-time to-time from-string prompt
                             default-time default-input inactive))

(defgroup md-daily nil
  "Daily notes in a Markdown workspace."
  :group 'md-mode
  :prefix "md-daily-")

(defcustom md-daily-style 'file
  "How the days are kept.
With `file', each day is a file in `md-daily-directory'.  With
`heading', each day is a second-level heading in `md-daily-file',
the newest first."
  :type '(choice (const :tag "A file for each day" file)
                 (const :tag "A heading for each day in one file" heading))
  :group 'md-daily)

(defcustom md-daily-directory "daily"
  "Folder of the daily notes, relative to the workspace."
  :type 'string
  :group 'md-daily)

(defcustom md-daily-file "daily.md"
  "Note that holds every day when `md-daily-style' is `heading'.
The name is relative to the workspace."
  :type 'string
  :group 'md-daily)

(defcustom md-daily-date-format "%Y-%m-%d"
  "Format of the date that names a daily note or its heading.
It takes the constructs of `format-time-string' and must hold `%Y',
`%m' and `%d', each once, so that the date can be read back.  The
default is what Obsidian writes as \"YYYY-MM-DD\"."
  :type 'string
  :group 'md-daily)

(defcustom md-daily-template nil
  "Note whose text starts a new day, relative to the workspace, or nil.
In the text, {{date}}, {{time}} and {{title}} stand for the day, the
time of day and the name of the new note, as in Obsidian.  {{date:FORMAT}}
and {{time:FORMAT}} take the tokens YYYY, YY, MMMM, MMM, MM, M, DD, D,
dddd, ddd, HH, H, mm and ss; with any other letters they stay as
written."
  :type '(choice (const :tag "A heading with the date" nil) file)
  :group 'md-daily)

;;;; Dates

(defun md-daily--name (time)
  "Return the name of the day at TIME."
  (format-time-string md-daily-date-format time))

(defun md-daily--date-regexp ()
  "Return a regexp for a day name and the order of its parts.
The value is (REGEXP . PARTS), where PARTS lists `year', `month' and
`day' in the order of their groups."
  (let ((parts nil)
        (regexp "")
        (start 0))
    (while (string-match "%\\([Ymd]\\)" md-daily-date-format start)
      (let ((letter (aref md-daily-date-format (match-beginning 1))))
        (setq regexp (concat regexp
                             (regexp-quote (substring md-daily-date-format
                                                      start (match-beginning 0)))
                             (if (eq letter ?Y)
                                 "\\([0-9]\\{4\\}\\)"
                               "\\([0-9]\\{2\\}\\)"))
              start (match-end 0))
        (push (pcase letter (?Y 'year) (?m 'month) (_ 'day)) parts)))
    (setq parts (nreverse parts))
    (unless (and (= (length parts) 3)
                 (memq 'year parts) (memq 'month parts) (memq 'day parts)
                 (not (string-search "%" (substring md-daily-date-format
                                                    start))))
      (user-error "`md-daily-date-format' must hold only %%Y, %%m and %%d"))
    (cons (concat "\\`" regexp
                  (regexp-quote (substring md-daily-date-format start))
                  "\\'")
          parts)))

(defun md-daily--time (year month day)
  "Return the time at the start of DAY of MONTH of YEAR."
  (encode-time (list 0 0 0 day month year nil -1 nil)))

(defun md-daily--parse (name)
  "Return the time of the day named NAME, or nil when it names none."
  (pcase-let ((`(,regexp . ,parts) (md-daily--date-regexp)))
    (when (string-match regexp name)
      (let ((values (cl-loop for part in parts
                             for group from 1
                             collect (cons part (string-to-number
                                                 (match-string group name))))))
        (md-daily--time (alist-get 'year values)
                        (alist-get 'month values)
                        (alist-get 'day values))))))

(defun md-daily--neighbor (times time direction)
  "Return the day in TIMES nearest to TIME in DIRECTION, or nil.
DIRECTION is -1 for an earlier day and 1 for a later one."
  (let ((day (time-to-days time))
        (best nil))
    (dolist (other times best)
      (let ((other-day (time-to-days other)))
        (when (and (if (< direction 0) (< other-day day) (> other-day day))
                   (or (null best)
                       (if (< direction 0)
                           (> other-day (time-to-days best))
                         (< other-day (time-to-days best)))))
          (setq best other))))))

;;;; Templates

(defconst md-daily--moment-tokens
  '(("YYYY" . "%Y") ("YY" . "%y") ("MMMM" . "%B") ("MMM" . "%b")
    ("MM" . "%m") ("M" . "%-m") ("DD" . "%d") ("D" . "%-d")
    ("dddd" . "%A") ("ddd" . "%a") ("HH" . "%H") ("H" . "%-H")
    ("mm" . "%M") ("ss" . "%S"))
  "Date tokens of Obsidian paired with those of `format-time-string'.")

(defun md-daily--moment-format (format)
  "Return FORMAT in Obsidian's tokens for `format-time-string', or nil.
Nil means FORMAT holds letters that are not a known token."
  (let ((case-fold-search nil)
        (token (concat "\\(?:"
                       (mapconcat #'car md-daily--moment-tokens "\\|")
                       "\\)"))
        (start 0)
        (result ""))
    (while (and result (< start (length format)))
      (cond
       ((eq (string-match token format start) start)
        (setq result (concat result
                             (cdr (assoc (match-string 0 format)
                                         md-daily--moment-tokens)))
              start (match-end 0)))
       ((eq (string-match "[^[:alpha:]%]+" format start) start)
        (setq result (concat result (match-string 0 format))
              start (match-end 0)))
       (t (setq result nil))))
    result))

(defun md-daily--fill (text title time)
  "Return TEXT with its placeholders replaced for TITLE at TIME."
  (let ((case-fold-search nil))
    (replace-regexp-in-string
     "{{\\(date\\|time\\|title\\)\\(?::\\([^{}\n]*\\)\\)?}}"
     (lambda (placeholder)
       (let ((kind (match-string 1 placeholder))
             (format (match-string 2 placeholder)))
         ;; Before Emacs 32 the replacement goes where the match data say.
         (save-match-data
           (cond
            ((equal kind "title") (if format placeholder title))
            ((null format)
             (format-time-string (if (equal kind "date") "%Y-%m-%d" "%H:%M")
                                 time))
            ((when-let* ((translated (md-daily--moment-format format)))
               (format-time-string translated time)))
            (t placeholder)))))
     text t t)))

(defun md-daily--template (title time)
  "Return the text of `md-daily-template' for TITLE at TIME, or nil."
  (when md-daily-template
    (let ((file (expand-file-name md-daily-template (md-block--root))))
      (unless (file-readable-p file)
        (user-error "Cannot read the daily note template: %s" file))
      (with-temp-buffer
        (insert-file-contents file)
        (md-daily--fill (buffer-string) title time)))))

;;;; A file for each day

(defun md-daily--directory ()
  "Return the folder of the daily notes inside the workspace."
  (let* ((root (md-block--root))
         (directory (file-name-as-directory
                     (expand-file-name md-daily-directory root))))
    (unless (and (not (file-name-absolute-p md-daily-directory))
                 (string-prefix-p root directory))
      (user-error "`md-daily-directory' must name a folder in the workspace"))
    directory))

(defun md-daily--day-file (time)
  "Return the file of the day at TIME."
  (md-block--file (expand-file-name (concat (md-daily--name time) ".md")
                                    (md-daily--directory))))

(defun md-daily--make-directory ()
  "Make the folder of the current buffer's file before it is saved."
  (when buffer-file-name
    (make-directory (file-name-directory buffer-file-name) t)))

(defun md-daily--open-file (time)
  "Open the file of the day at TIME, as an unsaved draft when it is new."
  (let* ((file (md-daily--day-file time))
         (new (not (or (file-exists-p file) (get-file-buffer file))))
         (text (and new (or (md-daily--template (file-name-base file) time)
                            (concat "# " (file-name-base file) "\n\n")))))
    ;; Saving makes a missing folder, so do not show the advice to make it.
    (let ((inhibit-message (or inhibit-message new)))
      (find-file file))
    (when (and new (zerop (buffer-size)))
      ;; A file in a folder that does not exist yet opens read-only.
      (setq buffer-read-only nil)
      (insert text)
      (add-hook 'before-save-hook #'md-daily--make-directory nil t))))

(defun md-daily--file-times ()
  "Return the days that have a file or an open draft."
  (let* ((directory (md-daily--directory))
         (names (and (file-directory-p directory)
                     (directory-files directory nil "\\.md\\'"))))
    (dolist (buffer (buffer-list))
      (when-let* ((file (buffer-file-name buffer))
                  ((equal (file-name-directory file) directory)))
        (push (file-name-nondirectory file) names)))
    (delq nil (mapcar (lambda (name)
                        (md-daily--parse (file-name-base name)))
                      (delete-dups names)))))

(defun md-daily--file-time ()
  "Return the day of the daily note in the current buffer, or nil."
  (and buffer-file-name
       (equal (file-name-directory buffer-file-name) (md-daily--directory))
       (md-daily--parse (file-name-base buffer-file-name))))

;;;; A heading for each day

(defun md-daily--headings ()
  "Return the day headings of the current buffer as (TIME . POSITION).
Headings inside fenced code are not days."
  (let ((headings nil)
        (fence nil))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (cond
         ((looking-at "[ \t]*\\(```\\|~~~\\)")
          (let ((marker (match-string 1)))
            (cond ((null fence) (setq fence marker))
                  ((equal fence marker) (setq fence nil)))))
         ((and (null fence) (looking-at "## +\\(.*?\\)[ \t]*$"))
          (when-let* ((time (md-daily--parse (match-string 1))))
            (push (cons time (point)) headings))))
        (forward-line 1)))
    (nreverse headings)))

(defun md-daily--insert-heading (time headings)
  "Insert a heading for the day at TIME among HEADINGS, the newest first.
Leave point on the line after the heading."
  (let* ((day (time-to-days time))
         (older (seq-find (lambda (heading)
                            (< (time-to-days (car heading)) day))
                          headings))
         (name (md-daily--name time)))
    (goto-char (if older (cdr older) (point-max)))
    (unless (bolp) (insert "\n"))
    (unless (or (bobp) (looking-back "\n\n" (- (point) 2))) (insert "\n"))
    (insert "## " name "\n\n")
    (let ((start (point)))
      (if-let* ((text (md-daily--template name time)))
          (progn (insert text)
                 (unless (bolp) (insert "\n")))
        (when older (insert "\n")))
      (when older (insert "\n"))
      (goto-char start))))

(defun md-daily--visit-heading-file ()
  "Show the source of `md-daily-file', starting it when there is none."
  (let* ((file (md-block--file (expand-file-name md-daily-file
                                                 (md-block--root))))
         (new (not (or (file-exists-p file) (get-file-buffer file)))))
    (find-file file)
    (when (buffer-narrowed-p) (user-error "Widen the note first"))
    (when (derived-mode-p 'md-mode) (md-mode-show-source))
    (when (and new (zerop (buffer-size)))
      (insert "# " (file-name-base file) "\n"))))

(defun md-daily--open-heading (time)
  "Go to the heading of the day at TIME, adding it when it is new."
  (md-daily--visit-heading-file)
  (let* ((headings (md-daily--headings))
         (day (time-to-days time))
         (found (seq-find (lambda (heading)
                            (= (time-to-days (car heading)) day))
                          headings)))
    (if (not found)
        (md-daily--insert-heading time headings)
      (goto-char (cdr found))
      (forward-line 1))))

(defun md-daily--heading-time ()
  "Return the day of the heading that point is under, or nil."
  (and buffer-file-name
       (equal buffer-file-name
              (expand-file-name md-daily-file (md-block--root)))
       (car (seq-find (lambda (heading) (<= (cdr heading) (point)))
                      (reverse (md-daily--headings))))))

;;;; Commands

(defun md-daily--open (time)
  "Open the day at TIME in the way of `md-daily-style'."
  (if (eq md-daily-style 'heading)
      (md-daily--open-heading time)
    (md-daily--open-file time)))

(defun md-daily--move (direction)
  "Open the nearest day that exists in DIRECTION from the current one."
  (let* ((headings (eq md-daily-style 'heading))
         (time (or (if headings (md-daily--heading-time) (md-daily--file-time))
                   (current-time)))
         (times (if headings
                    (progn (md-daily--visit-heading-file)
                           (mapcar #'car (md-daily--headings)))
                  (md-daily--file-times)))
         (neighbor (md-daily--neighbor times time direction)))
    (unless neighbor
      (user-error (if (< direction 0)
                      "No earlier daily note"
                    "No later daily note")))
    (md-daily--open neighbor)))

;;;###autoload
(defun md-daily-today (&optional time)
  "Open today's daily note, starting it when there is none.
A new note is an unsaved draft.  TIME, when non-nil, replaces now."
  (interactive)
  (md-daily--open (or time (current-time))))

;;;###autoload
(defun md-daily-goto (time)
  "Open the daily note of the day at TIME, starting it when there is none."
  (interactive
   (progn (require 'org)
          (list (org-read-date nil t nil "Daily note: "))))
  (md-daily--open time))

;;;###autoload
(defun md-daily-previous ()
  "Open the nearest earlier daily note that exists."
  (interactive)
  (md-daily--move -1))

;;;###autoload
(defun md-daily-next ()
  "Open the nearest later daily note that exists."
  (interactive)
  (md-daily--move 1))

(provide 'md-daily)
;;; md-daily.el ends here
