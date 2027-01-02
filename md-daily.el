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

;; A note for each day: a file named after its date in one folder of the
;; workspace, which is what the Daily notes plugin of Obsidian reads.  A
;; new day is an unsaved draft; nothing is written until it is saved.
;;
;; `md-daily-view' shows the recent days one below the other, and
;; `md-daily-insert-link' inserts a link to the note of a day.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-block)
(require 'md-render)
(require 'md-syntax)

(declare-function md-wiki-embedder "md-wiki" (file))
(declare-function md-card-function "md-card" (file))
(declare-function org-read-date "org"
                  (&optional with-time to-time from-string prompt
                             default-time default-input inactive))

(defgroup md-daily nil
  "Daily notes in a Markdown workspace."
  :group 'md-mode
  :prefix "md-daily-")

(defcustom md-daily-directory "daily"
  "Folder of the daily notes, relative to the workspace."
  :type 'string
  :group 'md-daily)

(defcustom md-daily-date-format "%Y-%m-%d"
  "Format of the date that names a daily note.
It takes the constructs of `format-time-string' and must hold `%Y',
`%m' and `%d', each once, so that the date can be read back, and
none of \"/\", \"#\", \"|\", \"[\" and \"]\", so that it can be a link.
The default is what Obsidian writes as \"YYYY-MM-DD\"."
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
                                                    start)))
                 (not (string-match-p "[][/#|]" md-daily-date-format)))
      (user-error "`md-daily-date-format' must hold %%Y, %%m and %%d and \
none of /#|[]"))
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
        ;; The blocks of each day are new blocks: two notes cannot share
        ;; the IDs that saving the template gave its blocks.
        (md-daily--fill (replace-regexp-in-string md-syntax-block-id-regexp
                                                  "\\2" (buffer-string))
                        title time)))))

;;;; Files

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

;;;; Commands

(defun md-daily--move (direction)
  "Open the nearest day that exists in DIRECTION from the current one."
  (let ((neighbor (md-daily--neighbor (md-daily--file-times)
                                      (or (md-daily--file-time) (current-time))
                                      direction)))
    (unless neighbor
      (user-error (if (< direction 0)
                      "No earlier daily note"
                    "No later daily note")))
    (md-daily--open-file neighbor)))

(defun md-daily--read-time (prompt)
  "Read a day with PROMPT from a calendar and return its time.
The calendar starts at the day of the current daily note."
  (require 'org)
  (org-read-date nil t nil prompt (md-daily--file-time)))

;;;###autoload
(defun md-daily-today (&optional time)
  "Open today's daily note, starting it when there is none.
A new note is an unsaved draft.  TIME, when non-nil, replaces now."
  (interactive)
  (md-daily--open-file (or time (current-time))))

;;;###autoload
(defun md-daily-goto (time)
  "Open the daily note of the day at TIME, starting it when there is none."
  (interactive (list (md-daily--read-time "Daily note: ")))
  (md-daily--open-file time))

;;;###autoload
(defun md-daily-insert-link (time)
  "Insert a link to the daily note of the day at TIME.
The note is not made; following the link starts it."
  (interactive (list (md-daily--read-time "Link to day: ")))
  (barf-if-buffer-read-only)
  (md-daily--date-regexp)
  (insert "[[" (md-daily--name time) "]]"))

;;;###autoload
(defun md-daily-open-name (name)
  "Open the daily note named NAME and return non-nil, or return nil.
Nil means NAME is not the name of a day.  This is a function for
`md-wiki-create-functions'."
  (when-let* (((bound-and-true-p md-notes-directory))
              (time (ignore-errors (md-daily--parse name))))
    (md-daily--open-file time)
    t))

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

;;;; View

(defcustom md-daily-view-days 7
  "How many days `md-daily-view' shows at first, and adds when asked."
  :type 'natnum
  :group 'md-daily)

(defvar-local md-daily--view-count nil
  "How many days the current view shows.")

(defvar-local md-daily--view-days nil
  "Days of the current view as (MARKER . FILE), the newest first.")

(defun md-daily--source (file)
  "Return the text of the note FILE without its front matter.
Read an open note from its buffer, so that unsaved text shows."
  (with-temp-buffer
    (if-let* ((buffer (find-buffer-visiting file)))
        (insert (with-current-buffer buffer (md-block--source)))
      (insert-file-contents file))
    (goto-char (point-min))
    (when-let* ((end (md-syntax--front-matter-end)))
      (delete-region (point-min) end))
    (skip-chars-forward "\n")
    (delete-region (point-min) (point))
    (unless (looking-at-p (concat "# +" (regexp-quote (file-name-base file))
                                  "[ \t]*$"))
      (insert "# " (file-name-base file) "\n\n"))
    (string-trim-right (buffer-string))))

(defun md-daily--view-files (count)
  "Return the files of the COUNT newest days and whether more exist.
The value is (FILES . MORE)."
  (let* ((times (sort (md-daily--file-times)
                      (lambda (a b) (time-less-p b a))))
         (files (mapcar #'md-daily--day-file times)))
    (cons (seq-take files count) (> (length files) count))))

(defun md-daily--view-insert (files more)
  "Insert the notes FILES and, when MORE days exist, a button for them."
  (setq md-daily--view-days nil)
  (dolist (file files)
    (push (cons (copy-marker (point)) file) md-daily--view-days)
    (insert (md-daily--source file) "\n\n"))
  (setq md-daily--view-days (nreverse md-daily--view-days))
  (let ((end (copy-marker (point))))
    (let ((md-render-wiki-links (or (car files) t))
          (md-render-embed-function
           (and files (md-wiki-embedder (car files))))
          (md-render-card-function
           (and files (md-card-function (car files)))))
      (md-render-replace-markup :force t))
    (goto-char end)
    (set-marker end nil))
  (cond
   ((null files)
    (insert "No daily notes yet.  Press t to start today's.\n"))
   (more
    (insert-text-button "Earlier days" 'action #'md-daily-view-more
                        'follow-link t)
    (insert "\n"))))

(defun md-daily-view-more (&optional _button)
  "Show more earlier days in the current view."
  (interactive nil md-daily-view-mode)
  (setq md-daily--view-count (+ md-daily--view-count md-daily-view-days))
  (md-daily-view-refresh))

(defun md-daily-view-refresh ()
  "Read the daily notes again and show them."
  (interactive nil md-daily-view-mode)
  (pcase-let ((`(,files . ,more) (md-daily--view-files md-daily--view-count))
              (day (md-daily--view-file))
              (inhibit-read-only t))
    (erase-buffer)
    (setq default-directory (md-daily--directory))
    (md-daily--view-insert files more)
    (goto-char (or (car (rassoc day md-daily--view-days)) (point-min)))))

(defun md-daily--view-file ()
  "Return the file of the day at point in the current view, or nil."
  (cdr (seq-find (lambda (day) (<= (car day) (point)))
                 (reverse md-daily--view-days))))

(defun md-daily-view-visit ()
  "Open the note of the day at point."
  (interactive nil md-daily-view-mode)
  (find-file (or (md-daily--view-file) (user-error "No day here"))))

(defun md-daily--view-step (direction)
  "Move to the start of the next day in DIRECTION in the current view."
  (let* ((starts (mapcar #'car md-daily--view-days))
         (target (if (> direction 0)
                     (seq-find (lambda (start) (> start (point))) starts)
                   (seq-find (lambda (start) (< start (point)))
                             (reverse starts)))))
    (unless target (user-error "No more days here"))
    (goto-char target)))

(defun md-daily-view-next ()
  "Move to the day below, which is the earlier one."
  (interactive nil md-daily-view-mode)
  (md-daily--view-step 1))

(defun md-daily-view-previous ()
  "Move to the day above, which is the later one."
  (interactive nil md-daily-view-mode)
  (md-daily--view-step -1))

(defvar-keymap md-daily-view-mode-map
  :doc "Keys of the view of daily notes."
  "RET" #'md-daily-view-visit
  "n" #'md-daily-view-next
  "p" #'md-daily-view-previous
  "t" #'md-daily-today
  "m" #'md-daily-view-more
  "g" #'md-daily-view-refresh)

(define-derived-mode md-daily-view-mode special-mode "MD Daily"
  "Major mode of the view of daily notes, the newest first."
  (setq-local revert-buffer-function
              (lambda (&rest _) (md-daily-view-refresh))))

;;;###autoload
(defun md-daily-view ()
  "Show the recent daily notes one below the other, the newest first.
The view is read-only; RET opens the note of the day at point."
  (interactive)
  (md-daily--directory)
  (pop-to-buffer-same-window (get-buffer-create "*md-daily*"))
  (unless (derived-mode-p 'md-daily-view-mode)
    (md-daily-view-mode))
  (setq md-daily--view-count md-daily-view-days)
  (md-daily-view-refresh))

(provide 'md-daily)
;;; md-daily.el ends here
