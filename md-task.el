;;; md-task.el --- Task list, agenda and calendar -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The Markdown checkbox is the sole completion state.  One task may
;; generate two independent calendar occurrences, never two task records.

;;; Code:

(require 'calendar)
(require 'cl-lib)
(require 'hl-line)
(require 'seq)
(require 'subr-x)
(require 'md-database)
(require 'md-property-inline)

(declare-function md-mode-toggle-todo "md-mode" ())
(declare-function md-mode-show-source "md-mode" ())
(declare-function md-mode-render "md-mode" ())
(declare-function md-mode-source-position "md-mode" ())
(declare-function md-task-planner-draw "md-task-planner" ())
(declare-function md-task-planner-command "md-task-planner" (key))
(declare-function md-task-planner-select "md-task-planner" (view &optional date))

(defvar-local md-task--rows nil "Task snapshot in source order.")
(defvar-local md-task--view nil "Current presentation.")
(defvar-local md-task--date nil "Selected day or calendar anchor.")
(defvar-local md-task--done nil "Whether completed tasks are included.")
(defvar-local md-task--marked nil "Selection keyed by snapshot row ID.")

;;;###autoload
(defun md-task-set-field (key &optional remove)
  "Set task KEY at point, or REMOVE its local value with a prefix.
Prompt for the field if KEY is nil.  Work in either view of a note."
  (interactive (list (pcase last-command-event
                       (?p "priority") (?s "scheduled") (?d "deadline"))
                     current-prefix-arg))
  (unless (and (derived-mode-p 'md-mode) (not (buffer-narrowed-p))
               (not (buffer-base-buffer)) buffer-file-name
               (eq (current-buffer) (get-file-buffer buffer-file-name))
               (or (not buffer-read-only) (bound-and-true-p md-render-view-mode)))
    (user-error "Open a full, writable Markdown note"))
  (let* ((file (md-block--file buffer-file-name))
         (pos (md-mode-source-position))
         (source (md-block--source))
         (rows (with-temp-buffer (insert source) (md-property-local-objects)))
         (row (seq-find (lambda (item)
                          (and (eq (plist-get item :kind) 'task)
                               (<= (plist-get item :position) pos (plist-get item :after))))
                        rows)))
    (unless (and row (not (plist-get row :unsupported)))
      (user-error "Place point on an unambiguous checkbox task or its fields"))
    (unless key (setq key (completing-read "Task field: " md-property-task-keys nil t)))
    (unless (member key md-property-task-keys) (user-error "Unknown task field: %s" key))
    (let* ((object (append (list :file file :digest (secure-hash 'sha256 source)) row))
           ;; Only explicit types can override the built-in readers.
           (store (and (md-property-type row) (md-store-sync)))
           (cells (md-property-cells row (and store (md-property-schemas store)) rows)))
      (md-property-edit object store key remove cells)
      (md-property-inline-flush))))

(defun md-task-rows (store)
  "Return STORE tasks with effective fields and stable source targets."
  ;; The task views do not need another full set of field postings.
  (let ((gc-cons-threshold (max gc-cons-threshold (* 16 1024 1024))))
    (md-property-rows store "tasks")))

(defun md-task--done-p (row)
  "Return whether ROW has a checked source box."
  (plist-get (plist-get row :object) :done))

(defun md-task--priority (row)
  "Return the priority marker of ROW, sorting missing values last."
  (or (cdr (assoc "priority" (plist-get row :fields))) "—"))

(defun md-task-events (tasks include-done)
  "Build ordered events for TASKS, respecting INCLUDE-DONE.
Keep invalid and undated rows visible outside the calendar."
  (let (events)
    (dolist (row tasks)
      (when (or include-done (not (md-task--done-p row)))
        (let (dated)
          (dolist (event '(scheduled deadline))
            (when-let* ((value (cdr (assoc (symbol-name event) (plist-get row :fields)))))
              (setq dated t)
              (push (if (md-property-date-p value)
                        (list :event event :date value :task row)
                      (list :event 'invalid :field event :raw value :task row))
                    events)))
          (unless dated (push (list :event 'undated :task row) events)))))
    ;; Compute keys once, not at every comparison.  Untimed events
    ;; come first, then timed plans in clock order and priority order.
    (let ((pairs
           (cl-loop for entry in (nreverse events)
                    for event = (plist-get entry :event)
                    for row = (plist-get entry :task)
                    for time = (and (eq event 'scheduled)
                                    (cdr (assoc "time" (plist-get row :fields))))
                    collect (cons (concat (or (plist-get entry :date)
                                              (if (eq event 'invalid) "z1" "z2"))
                                          (if (md-property-time-range time)
                                              (substring time 0 5) "     ")
                                          (md-task--priority row))
                                  entry))))
      (mapcar #'cdr (cl-stable-sort pairs #'string< :key #'car)))))

(defun md-task-calendar-counts (events)
  "Count dated occurrences from EVENTS by ISO date."
  (let ((counts (make-hash-table :test #'equal)))
    (dolist (event events)
      (when-let* ((date (plist-get event :date)))
        (cl-incf (gethash date counts 0))))
    counts))

(defun md-task--calendar (events)
  "Draw a month using cached EVENTS."
  (let* ((year (string-to-number (substring md-task--date 0 4)))
         (month (string-to-number (substring md-task--date 5 7)))
         (offset (mod (1- (calendar-day-of-week (list month 1 year))) 7))
         (days (calendar-last-day-of-month month year))
         (today (format-time-string "%F"))
         (counts (md-task-calendar-counts events)))
    (insert (propertize "    Mon     Tue     Wed     Thu     Fri     Sat     Sun\n\n" 'face 'shadow)
            "   " (make-string (* 8 offset) ?\s))
    (dotimes (index days)
      (let* ((day (1+ index)) (date (format "%04d-%02d-%02d" year month day))
             (count (gethash date counts 0))
             (label (cond ((zerop count) "    ") ((> count 99) " 99+") (t (format " ·%-2d" count)))))
        (insert (propertize
                 (format " %2d%s " day label)
                 'md-task-date date 'md-task-count count 'mouse-face 'highlight
                 'help-echo (format "%s · %d events" date count)
                 'face (cond ((equal today date) 'highlight) ((> count 0) 'link)
                             (t 'default))))
        (when (zerop (mod (+ day offset) 7)) (insert "\n\n   "))))
    (insert (propertize "\n\n   n / p   month      t   today      RET   day's agenda\n" 'face 'shadow))))

(defun md-task--label (row &optional entry today title)
  "Build an action for ROW and agenda ENTRY relative to TODAY.
Use TITLE instead of the source label if provided."
  (let* ((done (md-task--done-p row))
         (event (plist-get entry :event))
         (overdue (and today (not done) (eq event 'deadline)
                       (string< (plist-get entry :date) today)))
         (caption (pcase event ('scheduled "Plan") ('deadline "Due") ('span "Ongoing")
                         ('invalid (format "Bad %s: %s" (plist-get entry :field) (plist-get entry :raw)))
                         ('undated "No date") (_ "")))
         (label (concat "   " (if done "☑  " "☐  ")
                        (propertize (md-task--priority row) 'face 'font-lock-keyword-face)
                        "   " (when entry (propertize (format "%-10s" caption)
                                                      'face (cond (overdue 'md-task-overdue)
                                                                  ((eq event 'invalid) 'warning)
                                                                  (t 'shadow))))
                        ;; Avoid expensive fallback bold glyph synthesis for
                        ;; every CJK line of a newly displayed planner page.
                        (propertize (or title (md-tag-display-title row))
                                    'face (cond (done 'shadow) (title 'default) (t 'bold)))
                        (propertize (concat "     " (plist-get row :path)) 'face 'shadow))))
    (propertize label 'md-task-row row 'mouse-face 'highlight)))

(defun md-task--planner-p ()
  "Return non-nil when an optional planner is available."
  (and (require 'textui-planner nil t) (require 'md-task-planner)))

(defun md-task--draw ()
  "Render only the current snapshot; do not query on navigation."
  (if (and (not (eq md-task--view 'calendar)) (md-task--planner-p))
      (md-task-planner-draw)
    (md-task--basic)))

(defun md-task--basic ()
  "Draw the month calendar or the plain list without TextUI."
  (let* ((inhibit-read-only t)
         (old (line-number-at-pos))
         (calendar (eq md-task--view 'calendar))
         (today (format-time-string "%F"))
         (heading (pcase md-task--view ('calendar "Calendar") ('agenda "Agenda") (_ "TODO")))
         (open (seq-count (lambda (r) (not (md-task--done-p r))) md-task--rows))
         (events (unless (eq md-task--view 'list) (md-task-events md-task--rows md-task--done)))
         last)
    (erase-buffer)
    (insert "\n  " (propertize heading 'face '(:inherit bold :height 1.3))
            (if md-task--date (concat "    " (if calendar (substring md-task--date 0 7) md-task--date)) "")
            (propertize (format "     %d open  /  %d total\n\n" open (length md-task--rows)) 'face 'shadow))
    (pcase md-task--view
      ('calendar (md-task--calendar events))
      ('list
       (dolist (row (cl-stable-sort (copy-sequence md-task--rows) #'string< :key #'md-task--priority))
         (when (or md-task--done (not (md-task--done-p row)))
           (insert (md-task--label row) "\n"))))
      ('agenda
       (dolist (entry events)
         (let ((date (plist-get entry :date)))
           (when (or (not md-task--date) (equal md-task--date date))
             (let ((section (or date (if (eq (plist-get entry :event) 'invalid) "Review dates" "Unscheduled"))))
               (unless (equal last section)
                 (insert (propertize (concat "\n   " section "\n") 'face 'font-lock-function-name-face))
                 (setq last section)))
             (insert (md-task--label (plist-get entry :task) entry today) "\n"))))
       (unless last (insert "   No matching tasks.\n"))))
    (unless calendar
      (insert (propertize "\n   RET visit    x toggle    e edit    s plan    d due    P priority\n" 'face 'shadow)))
    (insert (propertize "   a agenda    c calendar    l list    D include done    g refresh\n" 'face 'shadow))
    (goto-char (point-min))
    (forward-line (1- old))
    (set-buffer-modified-p nil)))

(defun md-task--refresh (warm)
  "Read a WARM snapshot or reconcile the entire directory."
  (setq md-task--rows (md-task-rows (md-store-sync (not warm))))
  (when md-task--marked (clrhash md-task--marked))
  (md-task--draw))

(defun md-task-refresh ()
  "Refresh the task snapshot including external edits."
  (interactive)
  (md-notes--request #'md-task--refresh nil))

(defun md-task--current ()
  "Return the task at point, never another card on the same line."
  (or (get-text-property (point) 'md-task-row)
      (and (eolp) (not (bolp)) (get-text-property (1- (point)) 'md-task-row))
      (user-error "No task at point")))

(defun md-task-open ()
  "Visit the checked task at point or show one calendar day."
  (interactive)
  (let ((action (get-text-property (point) 'md-task-action))
        (date (get-text-property (point) 'md-task-date)))
    (cond
     (action (md-task-planner-command action))
     ((and date (get-text-property (point) 'md-task-slot))
      (md-task-planner-select 'agenda date))
     (date
      (if (md-task--planner-p)
          (md-task-planner-select (if (eq md-task--view 'today) 'today 'agenda) date)
        (setq md-task--view 'agenda md-task--date date)
        (goto-char (point-min))
        (md-task--draw)))
     (t (let ((row (md-task--current)))
          (md-notes--visit (plist-get row :file) (plist-get row :digest) (plist-get row :position)))))))

(defun md-task--click (event)
  "Open the target of EVENT, or focus a scheduling target for marks."
  (interactive "e")
  (mouse-set-point event)
  (if (and md-task--marked (> (hash-table-count md-task--marked) 0)
           (get-text-property (point) 'md-task-date))
      (message "Press s to schedule %d marked tasks here" (hash-table-count md-task--marked))
    (md-task-open)))

(defun md-task-toggle ()
  "Toggle the actual Markdown checkbox in its checked draft."
  (interactive)
  (let* ((row (md-task--current))
         (file (plist-get row :file)))
    (with-current-buffer (md-notes--buffer file (plist-get row :digest))
      (when (or (buffer-narrowed-p) (not (derived-mode-p 'md-mode)))
        (user-error "Open the full note in md-mode"))
      (let ((rendered (bound-and-true-p md-render-view-mode)))
        (when rendered (md-mode-show-source))
        (unwind-protect
            (save-excursion
              (md-database--editable)
              (goto-char (plist-get row :position))
              (let ((obj (md-property-object-at (point))))
                (unless (and (eq (plist-get obj :kind) 'task) (not (plist-get obj :unsupported)))
                  (user-error "Unsafe task; edit the source directly")))
              (undo-boundary)
              (atomic-change-group (md-mode-toggle-todo))
              (md-block-ids-refresh)
              (undo-boundary))
          (when rendered (md-mode-render)))))
    (md-task--refresh t)))

(defun md-task-edit (key &optional remove)
  "Edit task property KEY, or REMOVE its local value."
  (interactive (list (pcase last-command-event
                       (?s "scheduled") (?d "deadline") (?P "priority"))
                     current-prefix-arg))
  (let ((row (md-task--current)))
    (if key
        (md-property-edit (plist-get row :object) (md-store-sync)
                          key remove (plist-get row :cells))
      (md-database-edit-row row remove)))
  (md-task--refresh t))

(defun md-task-show-done ()
  "Toggle display of completed tasks."
  (interactive)
  (setq md-task--done (not md-task--done))
  (when md-task--marked (clrhash md-task--marked))
  (md-task--draw))

(defun md-task-month (delta)
  "Move DELTA months in the cached calendar."
  (interactive (list (if (eq last-command-event ?p) -1 1)))
  (unless (eq md-task--view 'calendar) (user-error "Use c for the calendar"))
  (let ((n (+ (* 12 (string-to-number (substring md-task--date 0 4)))
              (1- (string-to-number (substring md-task--date 5 7))) delta)))
    (unless (<= 1 (/ n 12) 9999) (user-error "Month outside supported range"))
    (setq md-task--date (format "%04d-%02d-01" (/ n 12) (1+ (mod n 12))))
    (md-task--draw)))

(defun md-task--switch ()
  "Switch presentation on the cached tasks."
  (interactive)
  (let* ((view (pcase last-command-event (?a 'agenda) (?l 'list) (_ 'calendar)))
         (date (when (eq view 'calendar)
                 (or (and (not (eq last-command-event ?t)) md-task--date)
                     (format-time-string "%F")))))
    (if (md-task--planner-p) (md-task-planner-select view date)
      (setq md-task--view view md-task--date date)
      (goto-char (point-min))
      (md-task--draw))))

(defun md-task--plan ()
  "Run the planner command bound to the current key."
  (interactive)
  (unless (md-task--planner-p)
    (user-error "Planner needs TextUI with textui-planner on the load path"))
  (md-task-planner-command last-command-event))

(defvar-keymap md-task--mode-map
  :parent special-mode-map
  "g" #'md-task-refresh "RET" #'md-task-open "<mouse-1>" #'md-task--click
  "x" #'md-task-toggle "D" #'md-task-show-done "e" #'md-task-edit
  "s" #'md-task-edit "d" #'md-task-edit "P" #'md-task-edit
  "n" #'md-task-month "p" #'md-task-month
  "t" #'md-task--switch "c" #'md-task--switch "a" #'md-task--switch "l" #'md-task--switch)

(defvar-keymap md-task--planner-map
  :parent md-task--mode-map
  "s" #'md-task--plan
  "1" #'md-task--plan "2" #'md-task--plan "3" #'md-task--plan
  "4" #'md-task--plan "5" #'md-task--plan "6" #'md-task--plan "7" #'md-task--plan
  "/" #'md-task--plan "." #'md-task--plan "j" #'md-task--plan
  "[" #'md-task--plan "]" #'md-task--plan "TAB" #'md-task--plan
  "m" #'md-task--plan "U" #'md-task--plan "B" #'md-task--plan
  "{" #'md-task--plan "}" #'md-task--plan
  "M-m" #'md-task--plan
  "<left>" #'md-task--plan "<right>" #'md-task--plan
  "<up>" #'md-task--plan "<down>" #'md-task--plan
  "S-<left>" #'md-task--plan "S-<right>" #'md-task--plan
  "S-<up>" #'md-task--plan "S-<down>" #'md-task--plan)

(define-derived-mode md-task--mode special-mode "MD Tasks"
  "Browse Markdown tasks without adding persistent IDs."
  (setq-local truncate-lines t line-spacing 0.15)
  (when (md-task--planner-p) (use-local-map md-task--planner-map))
  (hl-line-mode 1))

(defun md-task--open (view date)
  "Show VIEW at optional ISO DATE, using a warm index when available."
  (when (and date (not (md-property-date-p date))) (user-error "Invalid date: %s" date))
  (let ((root (md-block--root))
        (buffer (md-notes--view-buffer "*MD Tasks*" #'md-task--mode)))
    (with-current-buffer buffer
      (md-task--mode)
      (let ((inhibit-read-only t)) (erase-buffer))
      (setq-local md-block-directory root default-directory root md-task--view view md-task--date date)
      (goto-char (point-min))
      (md-notes--request #'md-task--refresh t))
    (pop-to-buffer-same-window buffer)
    buffer))

;;;###autoload
(defun md-task-list ()
  "Display open Markdown tasks ordered by priority."
  (interactive)
  (md-task--open 'list nil))

;;;###autoload
(defun md-task-agenda (&optional date)
  "Display scheduled dates and deadlines, optionally restricted to DATE."
  (interactive)
  (md-task--open 'agenda date))

;;;###autoload
(defun md-task-today (&optional date)
  "Display the daily planner for DATE or today."
  (interactive)
  (unless (md-task--planner-p) (user-error "Daily view needs textui-planner"))
  (md-task--open 'today (or date (format-time-string "%F"))))

;;;###autoload
(defun md-task-week (&optional date)
  "Display the week containing DATE or today."
  (interactive)
  (unless (md-task--planner-p) (user-error "Weekly view needs textui-planner"))
  (md-task--open 'week (or date (format-time-string "%F"))))

;;;###autoload
(defun md-task-calendar (&optional date)
  "Display the task calendar for the month containing DATE or today."
  (interactive)
  (md-task--open 'calendar (or date (format-time-string "%F"))))

(provide 'md-task)
;;; md-task.el ends here
