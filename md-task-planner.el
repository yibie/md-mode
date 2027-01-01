;;; md-task-planner.el --- Daily and weekly task workspace -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; One snapshot drives all local tabs.  A deadline is not a duration:
;; only an explicit end extends a scheduled event.  Marks are tied to
;; one revision, never resolved by a display label or a line number.

;;; Code:

(require 'calendar)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'text-property-search)
(require 'md-task)
(require 'md-task-inline)
(require 'textui-planner)

(declare-function org-read-date "org" (&optional with-time to-time from-string
                                                 prompt default-time default-input
                                                 inactive))

(defvar-local md-task--snapshot nil "Rows backing the planner index.")
(defvar-local md-task--included nil "Completion filter used for the index.")
(defvar-local md-task--today nil "Local date of the index.")
(defvar-local md-task--days nil "Dated events keyed by day.")
(defvar-local md-task--badges nil "Daily count and event kinds for calendar cells.")
(defvar-local md-task--events nil "Ordered occurrences, including invalid dates.")
(defvar-local md-task--spans nil "Scheduled events with explicit inclusive ends.")
(defvar-local md-task--late nil "Open deadlines before today.")
(defvar-local md-task--active nil "Tasks passing the completion filter.")
(defvar-local md-task--open-count 0 "Number of unchecked source boxes.")
(defvar-local md-task--total 0 "Number of task rows in the snapshot.")
(defvar-local md-task--late-count 0 "Number of open past deadlines.")
(defvar-local md-task--anchor nil "First corner of a rectangular selection.")
(defvar-local md-task--nodes nil "Cell coordinates on the current page.")
(defvar-local md-task--folds nil "Collapsed agenda headings.")
(defvar-local md-task--query "" "Task search expression.")
(defvar-local md-task--items nil "Cached list descriptors.")
(defvar-local md-task--page 0 "First visible descriptor.")
(defvar-local md-task--size 1 "Maximum descriptors per page.")
(defvar-local md-task--width 0 "Body width used for the last layout.")
(defvar-local md-task--height 0 "Height used for the last layout.")

(defface md-task-hour-rule
  '((((class color) (background light)) :foreground "#d5d2ce")
    (((class color) (background dark)) :foreground "#44454c")
    (t :inherit shadow))
  "Quiet separator between hour slots."
  :group 'md)

(defconst md-task--tabs
  '((?1 today "Today") (?2 week "Week") (?3 agenda "Agenda")
    (?4 someday "Someday") (?5 kanban "Kanban") (?6 search "Search")
    (?7 views "Views"))
  "Planner key, presentation and label triples.")

(defun md-task--field (row key)
  "Return the effective value of KEY in ROW."
  (cdr (assoc key (plist-get row :fields))))

(defun md-task--absolute (date)
  "Convert ISO DATE to a Gregorian day number without local time arithmetic."
  (pcase-let ((`(,y ,m ,d) (mapcar #'string-to-number (split-string date "-"))))
    (calendar-absolute-from-gregorian (list m d y))))

(defun md-task--iso (day)
  "Convert Gregorian DAY to ISO format."
  (pcase-let ((`(,m ,d ,y) (calendar-gregorian-from-absolute day)))
    (unless (<= 1 y 9999) (user-error "Day outside supported range"))
    (format "%04d-%02d-%02d" y m d)))

(defun md-task--shift (date delta)
  "Return ISO DATE moved by DELTA calendar days."
  (md-task--iso (+ (md-task--absolute date) delta)))

(defun md-task--weekday (date)
  "Return the abbreviated weekday for DATE."
  (aref ["Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"]
        (mod (md-task--absolute date) 7)))

(defun md-task--title (row)
  "Return a compact display label for ROW, leaving Markdown untouched."
  (let ((title (replace-regexp-in-string
                "\\[\\([^]\n]+\\)\\]([^)]+)" "\\1"
                (md-syntax-unlink-names (md-tag-display-title row)))))
    (replace-regexp-in-string "\\*\\*\\([^*\n]+\\)\\*\\*" "\\1" title)))

(defun md-task--index ()
  "Index this snapshot once, without expanding multi-year intervals."
  (let ((now (format-time-string "%F")))
    (unless (and (eq md-task--snapshot md-task--rows) md-task--days
                 (eq md-task--included md-task--done) (equal now md-task--today))
      (setq md-task--snapshot md-task--rows md-task--today now
            md-task--included md-task--done
            md-task--marked (make-hash-table :test #'equal)
            md-task--days (make-hash-table :test #'equal)
            md-task--badges (make-hash-table :test #'equal)
            md-task--spans nil md-task--late nil md-task--items nil
            md-task--anchor nil
            md-task--total (length md-task--rows)
            md-task--open-count (cl-count-if-not #'md-task--done-p md-task--rows)
            md-task--active (if md-task--done md-task--rows
                              (seq-remove #'md-task--done-p md-task--rows))
            md-task--events (md-task-events md-task--active t))
      (dolist (entry (reverse md-task--events))
        (when-let* ((date (plist-get entry :date)))
          (let* ((row (plist-get entry :task))
                 (end (md-task--field row "end"))
                 (badge (or (gethash date md-task--badges)
                            (puthash date (vector 0 nil nil) md-task--badges))))
            (push entry (gethash date md-task--days))
            (cl-incf (aref badge 0))
            (pcase (plist-get entry :event)
              ('deadline
               (aset badge 1 t)
               (when (and (string< date now) (not (md-task--done-p row)))
                 (push entry md-task--late)))
              ('scheduled
               (aset badge 2 t)
               (when (and end (md-property-date-p end) (string< date end))
                 (push (list date end entry) md-task--spans)))))))
      (setq md-task--late-count (length md-task--late)))))

(defun md-task--day-events (date)
  "Return DATE's occurrences plus continuing explicit spans."
  (append (gethash date md-task--days)
          (cl-loop for (start end entry) in md-task--spans
                   when (and (string< start date) (not (string< end date)))
                   collect (list :event 'span :date date :task (plist-get entry :task)))))

(defun md-task--matches (rows query)
  "Search ROWS for QUERY, reading each required source at most once.
Use #tag for a path subtree and key=value for exact fields.  Words must occur
in the full task text, not just in its truncated display label."
  (let ((case-fold-search t) words tags fields source file)
    (dolist (part (split-string query nil t))
      (cond ((string-prefix-p "#" part) (push (substring part 1) tags))
            ((string-match (concat "\\`\\(" md-store-key-regexp "\\)=\\(.*\\)\\'") part)
             (push (cons (match-string 1 part) (match-string 2 part)) fields))
            (t (push (regexp-quote part) words))))
    (cl-loop
     for row in rows
     when (and (cl-every (lambda (tag) (member tag (plist-get row :tags))) tags)
               (cl-every (lambda (field) (equal (cdr field) (md-task--field row (car field))))
                         fields)
               (or (not words)
                   (progn
                     (unless (equal file (plist-get row :file))
                       (setq file (md-block--file (plist-get row :file))
                             source (if-let* ((live (get-file-buffer file)))
                                        (with-current-buffer live (md-block--source))
                                      (plist-get (md-block--read-note file) :source)))
                       (unless (equal (secure-hash 'sha256 source) (plist-get row :digest))
                         (user-error "Task source changed; refresh with g")))
                     (let* ((object (plist-get row :object))
                            (text (substring source (1- (plist-get row :position))
                                             (1- (plist-get object :end)))))
                       (cl-every (lambda (word) (string-match-p word text)) words)))))
     collect row)))

(defun md-task--list-items ()
  "Return unpainted descriptors for the current list."
  (pcase md-task--view
    ('agenda
     (let ((events (if md-task--date (md-task--day-events md-task--date) md-task--events))
           last items)
       (dolist (entry events)
         (let ((section (or (plist-get entry :date)
                            (if (eq (plist-get entry :event) 'invalid)
                                "Review dates" "Unscheduled"))))
           (unless (equal section last)
             (push section items)
             (setq last section))
           (unless (member section md-task--folds) (push entry items))))
       (vconcat (nreverse items))))
    ('overdue (vconcat md-task--late))
    ('someday (vconcat (seq-filter (lambda (e) (eq (plist-get e :event) 'undated))
                                   md-task--events)))
    (_ (vconcat (mapcar (lambda (row) (list :task row))
                        (if (eq md-task--view 'search)
                            (md-task--matches md-task--active md-task--query)
                          (cl-stable-sort (copy-sequence md-task--active)
                                          #'string< :key #'md-task--priority)))))))

(defun md-task--cell (text width x &rest properties)
  "Fit TEXT to WIDTH at column X with action PROPERTIES."
  (let ((cell (textui-planner-cell text width x)))
    (add-text-properties 0 (length cell) (cons 'mouse-face (cons 'highlight properties)) cell)
    cell))

(defun md-task--marked-p (row)
  "Return the marked task for ROW or nil."
  (gethash (plist-get row :row-id) md-task--marked))

(defun md-task--bar (entry text width x face)
  "Make a clickable ENTRY with TEXT spanning WIDTH at X in FACE."
  (let ((row (plist-get entry :task)))
    (md-task--cell text width x 'md-task-row row 'md-task-event entry
                   'help-echo (concat (md-task--title row) "   ·   " (plist-get row :path))
                   'face (cond ((md-task--marked-p row) 'region)
                               ((md-task--done-p row) 'shadow) (t face)))))

(defun md-task--action (label action &optional face)
  "Make LABEL a clickable ACTION, optionally using FACE."
  (propertize label 'md-task-action action 'face (or face 'link)
              'mouse-face 'highlight 'help-echo "Click or press RET"))

(defun md-task--header ()
  "Insert planner tabs and local selection status."
  (insert "\n  ")
  (pcase-dolist (`(,key ,tab ,name) md-task--tabs)
    (when (and (< md-task--width 80) (eq key ?5)) (insert "\n  "))
    (insert (md-task--action (format " %c %s " key name) key
                             (if (eq tab md-task--view) 'md-task-priority 'shadow))
            " "))
  (let ((marked (hash-table-count md-task--marked)))
    (when (or (> marked 0) md-task--anchor)
      (insert (propertize (format "   %d marked%s" marked (if md-task--anchor " · M-m finish" ""))
                          'face 'font-lock-keyword-face))))
  (insert "\n\n  "
          (propertize
           (pcase md-task--view
             ('today (concat (md-task--weekday md-task--date) "   " md-task--date))
             ('week (format "%s   —   %s" (car (md-task--week-dates))
                            (car (last (md-task--week-dates)))))
             ('agenda (or md-task--date "Agenda"))
             ('someday "Someday") ('search (concat "Search    " md-task--query))
             ('overdue "Overdue") (_ "All tasks"))
           'face '(:inherit bold :height 1.3))
          (propertize (format "%s%d open   /   %d total%s"
                              (if (< md-task--width 76) "\n  " "     ")
                              md-task--open-count md-task--total
                              (if md-task--done "   ·   including done" ""))
                      'face 'shadow))
  (when (and md-task--late (not (eq md-task--view 'overdue)))
    (insert "    " (md-task--action (format " %d overdue " md-task--late-count)
                                    'overdue 'md-task-overdue)))
  (insert "\n\n"))

(defun md-task--entry-line (entry _index)
  "Draw one list ENTRY at _INDEX."
  (if (stringp entry)
      (insert "  " (md-task--cell
                    (concat (if (member entry md-task--folds) "▸  " "▾  ") entry
                            (when (md-property-date-p entry)
                              (concat "   " (md-task--weekday entry)
                                      (when (equal entry md-task--today) "   ·   Today"))))
                    md-task--width 0 'face 'font-lock-function-name-face
                    'md-task-section entry 'md-task-action 'fold))
    (let* ((row (plist-get entry :task))
           (plan (memq (plist-get entry :event) '(scheduled nil)))
           (time (and plan (md-task--field row "time")))
           (effort (md-task--field row "effort"))
           (end (and plan (md-task--field row "end")))
           (title (concat (md-task--title row)
                          (when time (concat "    " time))
                          (when end (concat "    · End " end))
                          (when effort (concat "    · " effort))
                          (when (eq md-task--view 'overdue)
                            (concat "    " (plist-get entry :date)))))
           (label (md-task--label row (and (plist-get entry :event) entry)
                                  md-task--today title)))
      (when (md-task--marked-p row) (aset label 1 ?*))
      (insert (propertize (textui-planner-row (concat "  " label) md-task--width)
                          'md-task-event entry 'md-task-row row 'mouse-face 'highlight
                          'help-echo (concat title "   ·   " (plist-get row :path))))))
  (insert "\n"))

(defun md-task--page (items size)
  "Render ITEMS, limiting work to SIZE rows."
  (setq md-task--size (max 1 size))
  (let ((first t))
    (setq md-task--page
          (textui-planner-page
           items md-task--page md-task--size
           (lambda (item index)
             (when (and first (eq md-task--view 'agenda) (listp item))
               (md-task--entry-line (or (plist-get item :date)
                                        (if (eq (plist-get item :event) 'invalid)
                                            "Review dates" "Unscheduled")) index))
             (setq first nil)
             (md-task--entry-line item index)))))
  (when (> (length items) md-task--size)
    (insert "\n   " (md-task--action " { prev " ?{)
            (format "    %d–%d / %d    " (1+ md-task--page)
                    (min (length items) (+ md-task--page md-task--size)) (length items))
            (md-task--action " next } " ?}) "\n")))

;;;; Daily planner

(defun md-task--month-rows ()
  "Build mini-calendar rows for the selected month."
  (let* ((prefix (substring md-task--date 0 8))
         (first (md-task--absolute (concat prefix "01")))
         (offset (mod (1- first) 7))
         (days (calendar-last-day-of-month
                (string-to-number (substring prefix 5 7))
                (string-to-number prefix)))
         (rows (list (propertize " Mo   Tu   We   Th   Fr   Sa   Su  " 'face 'shadow))))
    (dotimes (week (ceiling (+ days offset) 7))
      (let (line)
        (dotimes (x 7)
          (let* ((day (+ 1 (- (* week 7) offset) x))
                 (date (format "%s%02d" prefix day))
                 (badge (gethash date md-task--badges [0 nil nil]))
                 (due (aref badge 1))
                 (plan (aref badge 2)))
            (setq line
                  (concat line
                          (if (not (<= 1 day days)) "     "
                            (md-task--cell
                             (format " %2d%s" day (cond ((and due plan) "◆") (due "•")
                                                        (plan "·") (t " ")))
                             5 (* x 5) 'md-task-date date 'md-task-count (aref badge 0)
                             'help-echo (format "%s   ·   %d events" date (aref badge 0))
                             'face (cond ((equal date md-task--date) 'md-task-priority)
                                         ((equal date md-task--today) 'highlight)
                                         (due 'md-task-due) (plan 'md-task-planned)
                                         (t 'default))))))))
        (push line rows)))
    (nreverse rows)))

(defun md-task--sidebar ()
  "Build the daily calendar, legend and overdue shortcuts."
  (append (list (propertize " Calendar" 'face 'bold) "")
          (md-task--month-rows)
          (list "" (concat (propertize " · Plan " 'face 'md-task-planned)
                           "  " (propertize " • Due " 'face 'md-task-due)
                           (propertize "   ◆ Both" 'face 'shadow))
                "" "" (md-task--action
                       (format " %s Overdue   %d " (if (memq 'overdue md-task--folds) "▸" "▾")
                               md-task--late-count)
                       'fold (if md-task--late 'md-task-overdue 'shadow)))
          (cl-loop for entry in (unless (memq 'overdue md-task--folds) md-task--late) repeat 5
                   collect (md-task--bar
                            entry (format " %s   %s" (substring (plist-get entry :date) 5)
                                          (md-task--title (plist-get entry :task)))
                            35 0 'default))
          (when (and (> md-task--late-count 5) (not (memq 'overdue md-task--folds)))
            (list (md-task--action " Show all…" 'overdue)))))

(defun md-task--clock (minutes)
  "Format MINUTES from local midnight."
  (format "%02d:%02d" (/ minutes 60) (% minutes 60)))

(defun md-task--timeline (events width x)
  "Lay out timed EVENTS in WIDTH columns at X and return lines.
Round outward to half-hour cells only for display, never for storage."
  (let ((first 16) (last 34) spans untimed)
    (dolist (entry events)
      (if-let* (((eq (plist-get entry :event) 'scheduled))
                (time (md-property-time-range (md-task--field (plist-get entry :task) "time")))
                (start (/ (car time) 30))
                (end (ceiling (cdr time) 30)))
          (progn
            (setq first (min first start) last (max last end))
            (push (list start end entry) spans))
        (push entry untimed)))
    (setq md-task--items (vconcat (nreverse untimed)))
    (pcase-let* ((`(,placed . ,overflow)
                  (textui-planner-pack (reverse spans) (max 1 (min 3 (/ (- width 8) 22)))))
                 (lanes (1+ (cl-loop for p in placed maximize (nth 2 p) into lane
                                     finally return (or lane 0))))
                 (track (/ (- width 8) lanes))
                 (grid (make-vector (* 48 lanes) nil))
                 (lines nil))
      (dolist (p placed)
        (cl-loop for slot from (car p) below (cadr p)
                 do (aset grid (+ (* slot lanes) (nth 2 p)) p)))
      (cl-loop
       for slot from first below last
       for time = (md-task--clock (* slot 30))
       do
       (let ((line (propertize (if (zerop (% slot 2)) (concat time "   ") "  ·     ")
                               'face 'shadow)))
         (dotimes (lane lanes)
           (let* ((bar (aref grid (+ (* slot lanes) lane)))
                  (entry (nth 3 bar))
                  (row (plist-get entry :task))
                  (column (+ x 8 (* lane track)))
                  (size (1- track)))
             (setq line
                   (concat line
                           (if row
                               (propertize
                                (md-task--bar
                                 entry
                                 (pcase (- slot (car bar))
                                   (0 (concat " " (md-task--title row)
                                              (when (or (> size 34) (= 1 (- (cadr bar) (car bar))))
                                                (concat "   " (md-task--field row "time")))))
                                   (1 (concat " " (when (<= size 34)
                                                    (concat (md-task--field row "time") "   "))
                                              (or (md-task--field row "project")
                                                  (plist-get row :path))
                                              (when-let* ((effort (md-task--field row "effort")))
                                                (concat "   ·   " effort))))
                                   (_ " "))
                                 size column (if (zerop (% lane 2)) 'md-task-planned 'md-task-due))
                                ;; Keep RET and navigation task-first.  These
                                ;; describe the cell under the occupied bar.
                                'md-task-context-slot (* slot 30)
                                'md-task-context-date md-task--date)
                             (md-task--cell (if (zerop (% slot 2))
                                                (propertize (make-string size ?─) 'face 'md-task-hour-rule)
                                              "")
                                            size column 'md-task-date md-task--date
                                            'md-task-slot (* slot 30)
                                            'help-echo (concat time "   ·   s schedules marked tasks")))
                           " "))))
         (push line lines)))
      (append (list (concat (propertize "Time blocks" 'face 'bold)
                            (propertize (format "   %d planned" (length spans)) 'face 'shadow)
                            (when overflow
                              (md-task--action (format "    +%d more · open day" (length overflow))
                                               'day)))
                    "")
              (nreverse lines)))))

(defun md-task--daily ()
  "Draw one day with an optional side panel and a paged untimed list."
  (let* ((wide (>= md-task--width 76))
         (left (and wide (md-task--sidebar)))
         (x (if wide 40 0))
         (right (md-task--timeline (md-task--day-events md-task--date)
                                   (- md-task--width x) x))
         (height (max (length left) (length right))))
    (while (or left right)
      (insert "  " (if wide (textui-planner-cell (or (pop left) "") 40) "")
              (or (pop right) "") "\n"))
    (insert "\n  " (propertize "All day & deadlines" 'face 'bold)
            (propertize (format "    %d\n" (length md-task--items)) 'face 'shadow))
    (md-task--page md-task--items (max 5 (- md-task--height height 13)))))

;;;; Weekly planner

(defun md-task--week-dates ()
  "Return Monday through Sunday of the selected week."
  (let* ((day (md-task--absolute md-task--date))
         (start (- day (mod (1- day) 7))))
    (cl-loop for d from start below (+ start 7) collect (md-task--iso d))))

(defun md-task--week-spans (dates track)
  "Draw clipped explicit ranges across DATES at TRACK width."
  (let* ((first (car dates)) (last (car (last dates)))
         (spans (cl-loop for (start end entry) in md-task--spans
                         when (and (not (string< last start)) (not (string< end first)))
                         collect (list (or (cl-position start dates :test #'equal) 0)
                                       (1+ (or (cl-position end dates :test #'equal) 6))
                                       entry)))
         (packed (textui-planner-pack spans 4)))
    (dotimes (lane 4)
      (let ((x 0))
        (pcase-dolist (`(,start ,end ,i ,entry) (car packed))
          (when (= lane i)
            (let* ((row (plist-get entry :task))
                   (range (concat (md-task--field row "scheduled") " – " (md-task--field row "end"))))
              (insert (make-string (if (zerop x) (+ 2 (* start track)) (* (- start x) track)) ?\s)
                      (propertize
                       (md-task--bar entry (concat "  " (md-task--title row) "    " range)
                                     (1- (* (- end start) track)) (* start track)
                                     (if (zerop (% lane 2)) 'md-task-priority 'md-task-planned))
                       'md-task-spanning t) " ")
              (setq x end))))
        (when (> x 0) (insert "\n"))))
    (when (cdr packed)
      (insert (propertize (format "   +%d more ranges   ·   open a day to see all\n"
                                  (length (cdr packed))) 'face 'shadow)))
    (when spans (insert "\n"))))

(defun md-task--week-card (entry)
  "Return a compact second line for a weekly ENTRY."
  (let* ((row (plist-get entry :task))
         (time (md-property-time-range (md-task--field row "time"))))
    (concat " " (cond ((eq (plist-get entry :event) 'deadline) "Due")
                      ((eq (plist-get entry :event) 'span) "Ongoing")
                      (time (md-task--field row "time"))
                      (t "Plan"))
            (when-let* ((priority (md-task--field row "priority")))
              (concat "  · " priority)))))

(defun md-task--weekly ()
  "Draw a seven-day board or a vertical day list for narrow windows."
  (let* ((dates (md-task--week-dates))
         (track (/ md-task--width 7))
         (narrow (< track 12))
         (width (if narrow md-task--width (1- track)))
         (limit (if narrow 4 (max 4 (/ (- md-task--height 16) 3))))
         (columns nil))
    (cl-loop
     for date in dates for i from 0
     for x = (if narrow 0 (* i track))
     for events = (if narrow (md-task--day-events date) (gethash date md-task--days))
     for header = (md-task--cell
                   (concat " " (md-task--weekday date) "  " (substring date 5))
                   width x 'md-task-date date 'md-task-count (length events)
                   'face (if (equal date md-task--today) 'md-task-priority 'bold))
     do
     (let ((cards nil) (extra 0))
       (dolist (entry events)
         (let* ((row (plist-get entry :task))
                (end (md-task--field row "end"))
                (due (eq (plist-get entry :event) 'deadline)))
           (unless (and (not narrow) (not due) end (md-property-date-p end) (string< date end))
             (if (>= (length cards) limit) (cl-incf extra)
               (let ((face (cond ((and due (string< date md-task--today)) 'md-task-overdue)
                                 (due 'md-task-due) (t 'md-task-planned))))
                 (push (cons (md-task--bar entry (concat " " (md-task--title row)) width x face)
                             (md-task--bar entry (md-task--week-card entry) width x face))
                       cards))))))
       (when (> extra 0)
         (push (list (md-task--cell (format " +%d more" extra) width x
                                    'md-task-date date 'face 'link)) cards))
       (push (cons header (nreverse cards)) columns)))
    (setq columns (nreverse columns))
    (if narrow
        (dolist (col columns)
          (insert "  " (car col) "\n")
          (dolist (item (cdr col))
            (insert "  " (car item) "\n")
            (when (cdr item) (insert "  " (cdr item) "\n")))
          (insert "\n"))
      (insert "  " (mapconcat #'car columns " ") "\n\n")
      (md-task--week-spans dates track)
      (let ((tails (mapcar #'cdr columns)))
        (while (seq-some #'identity tails)
          (dolist (part '(car cdr))
            (insert "  " (mapconcat (lambda (col) (or (funcall part (car col))
                                                      (make-string width ?\s)))
                                    tails " ") "\n"))
          (insert "\n")
          (setq tails (mapcar #'cdr tails)))))
    (insert (propertize "  RET on a day opens all occurrences.   Green: plan    Blue: due\n"
                        'face 'shadow))))

;;;; Navigation and selection

(defun md-task--node ()
  "Return the current cell, or nil between cells."
  (let ((pos (if (and (eolp) (not (bolp))) (1- (point)) (point))))
    (when-let* ((cell (get-text-property pos 'textui-planner-cell)))
      (seq-find (lambda (node)
                  (and (= (car node) (car cell)) (<= (pos-bol) (nth 3 node) pos)))
                md-task--nodes))))

(defun md-task--resize (window)
  "Reflow the active workspace when WINDOW changes size."
  (when (and (eq window (selected-window))
             (eq (current-buffer) (window-buffer window))
             (not (eq md-task--view 'calendar))
             (or (/= md-task--width (max 22 (- (window-body-width window) 4)))
                 (/= md-task--height (window-body-height window))))
    (setq md-task--anchor nil)
    (md-task-planner-draw)))

(defun md-task-planner-draw ()
  "Paint only the active planner viewport using the task snapshot."
  (let* ((inhibit-read-only t)
         (gc-cons-threshold (max gc-cons-threshold (* 8 1024 1024)))
         (old (and (> (point) (point-min)) (md-task--node)))
         (window (get-buffer-window)))
    (md-task--index)
    (setq md-task--width (max 22 (- (window-body-width window) 4))
          md-task--height (window-body-height window))
    (unless (or md-task--items (memq md-task--view '(today week)))
      (setq md-task--items (md-task--list-items)))
    (add-hook 'window-size-change-functions #'md-task--resize nil t)
    (setq-local bidi-paragraph-direction 'left-to-right)
    (if (memq md-task--view '(today week))
        (when hl-line-mode (hl-line-mode -1))
      (unless hl-line-mode (hl-line-mode 1)))
    (erase-buffer)
    (md-task--header)
    (pcase md-task--view
      ('today (md-task--daily))
      ('week (md-task--weekly))
      (_ (if (zerop (length md-task--items))
             (insert "   No matching tasks.\n")
           (md-task--page md-task--items (- md-task--height 11)))))
    (insert (propertize "\n  RET open   x done   e edit   m mark   s plan   B bulk   U clear   [ ] browse   . today\n"
                        'face 'shadow))
    (setq md-task--nodes (textui-planner-nodes))
    (let ((target (or (and old (cl-find old md-task--nodes
                                        :test (lambda (a b) (and (= (car a) (car b))
                                                                 (= (cadr a) (cadr b))))))
                      (and md-task--date
                           (seq-find (lambda (n)
                                       (let ((pos (nth 3 n)))
                                         (and (get-text-property pos 'md-task-count)
                                              (equal (get-text-property pos 'md-task-date)
                                                     md-task--date))))
                                     md-task--nodes))
                      (seq-find (lambda (n) (get-text-property (nth 3 n) 'md-task-row))
                                md-task--nodes)
                      (car md-task--nodes))))
      (goto-char (or (nth 3 target) (point-min))))
    (set-buffer-modified-p nil)))

(defun md-task-planner-select (view &optional date)
  "Switch to VIEW at DATE without requesting a new snapshot."
  (when (and date (not (md-property-date-p date))) (user-error "Invalid date: %s" date))
  (when (eq view 'search)
    ;; A query is an explicit read.  A failed or stale lookup must not
    ;; turn the cells of a previous tab into actions in the new one.
    (md-task--index))
  (let ((items (when (eq view 'search)
                 (let ((md-task--view 'search)) (md-task--list-items)))))
    (setq md-task--date date md-task--view view md-task--page 0
          md-task--items items md-task--anchor nil md-task--nodes nil)
    (goto-char (point-min))
    (md-task--draw)))

(defun md-task--move (direction)
  "Move to a nearby cell in DIRECTION without repainting the grid."
  (if (eq md-task--view 'calendar)
      (if-let* ((date (get-text-property (point) 'md-task-date)))
          (let ((target (md-task--shift date (pcase direction
                                               ('up -7) ('down 7) ('left -1) (_ 1)))))
            (unless (equal (substring date 0 7) (substring target 0 7))
              (setq md-task--date target)
              (md-task--draw))
            (goto-char (prop-match-beginning
                        (progn (goto-char (point-min))
                               (text-property-search-forward 'md-task-date target #'equal)))))
        (goto-char (next-single-property-change (point-min) 'md-task-date)))
    (when-let* ((next (if-let* ((cell (md-task--node)))
                          (textui-planner-neighbor md-task--nodes cell direction)
                        (car md-task--nodes))))
      (goto-char (nth 3 next)))))

(defun md-task-planner-mark (&optional rectangle)
  "Toggle a task or day, or mark a RECTANGLE in two steps."
  (interactive "P")
  (let* ((node (md-task--node))
         (rows (make-hash-table :test #'equal)))
    (when (eq md-task--view 'calendar)
      (user-error "Use 1 or 2 to select a day in the planner"))
    (if (and rectangle (not md-task--anchor))
        (progn
          (setq md-task--anchor (or node (user-error "Choose a cell first")))
          (message "Move to the opposite corner and press M-m"))
      (dolist (cell (if rectangle
                        (textui-planner-region md-task--nodes md-task--anchor
                                               (or node (user-error "Choose another cell")))
                      (list node)))
        (let* ((pos (or (nth 3 cell) (point)))
               (row (get-text-property pos 'md-task-row))
               (date (get-text-property pos 'md-task-date)))
          (cond (row (puthash (plist-get row :row-id) row rows))
                ((and date (not (get-text-property pos 'md-task-slot)))
                 (dolist (entry (md-task--day-events date))
                   (let ((task (plist-get entry :task)))
                     (puthash (plist-get task :row-id) task rows)))))))
      (setq md-task--anchor nil)
      (when (zerop (hash-table-count rows)) (user-error "No tasks selected"))
      (let ((remove (and (not rectangle) (cl-every #'md-task--marked-p (hash-table-values rows)))))
        (maphash (lambda (id row)
                   (if remove (remhash id md-task--marked) (puthash id row md-task--marked)))
                 rows))
      (md-task--draw))))

(defun md-task--browse (delta)
  "Move DELTA days, weeks, months or result pages."
  (pcase md-task--view
    ('calendar (md-task-month delta))
    ((or 'today 'week)
     (md-task-planner-select md-task--view (md-task--shift md-task--date
                                                           (* delta (if (eq md-task--view 'week) 7 1)))))
    (_ (if md-task--date
           (md-task-planner-select 'agenda (md-task--shift md-task--date delta))
         (setq md-task--page (+ md-task--page (* delta md-task--size))
               md-task--anchor nil)
         (goto-char (point-min))
         (md-task--draw)))))

(defun md-task--fold ()
  "Toggle the daily overdue panel or current agenda section."
  (unless (memq md-task--view '(today agenda)) (user-error "Use TAB on Today or Agenda"))
  (let* ((event (get-text-property (point) 'md-task-event))
         (section (or (and (eq md-task--view 'today) 'overdue)
                      (get-text-property (point) 'md-task-section)
                      (plist-get event :date)
                      (user-error "Choose a date heading"))))
    (if (member section md-task--folds)
        (setq md-task--folds (delete section md-task--folds))
      (push section md-task--folds))
    (setq md-task--items nil md-task--anchor nil)
    (md-task--draw)))

;;;; Draft edits

(defun md-task--plan-change (row date slot)
  "Return a checked change for ROW at DATE and optional minute SLOT.
Move explicit ranges as a unit.  A date-only move never changes TIME."
  (let* ((start (md-task--field row "scheduled"))
         (end (md-task--field row "end"))
         (fields (list (cons "scheduled" date))))
    (when end
      (unless (and start (md-property-date-p start) (md-property-date-p end)
                   (not (string< end start)))
        (user-error "Review the existing scheduled/end range before moving it"))
      (push (cons "end" (md-task--shift date (- (md-task--absolute end)
                                                (md-task--absolute start)))) fields))
    (when slot
      (let* ((raw (md-task--field row "time"))
             (range (md-property-time-range raw))
             (effort (md-task--field row "effort"))
             (duration (cond (range (- (cdr range) (car range)))
                             (raw (user-error "Invalid existing time: %s" raw))
                             (effort (or (md-property-effort effort)
                                         (user-error "Invalid effort: %s" effort)))
                             (t 30))))
        (when (> (+ slot duration) 1440) (user-error "Time would cross midnight"))
        (push (cons "time" (concat (md-task--clock slot) "-"
                                   (md-task--clock (+ slot duration)))) fields)))
    (cons row fields)))

(defun md-task--change (changes)
  "Apply CHANGES to unsaved drafts and refresh the snapshot."
  (md-property-apply-task-changes changes)
  (md-task--refresh t)
  (message "Updated %d tasks in drafts; save each note to persist" (length changes)))

(defun md-task-planner-marked-p ()
  "Return non-nil if there are tasks selected for planning."
  (and md-task--marked (> (hash-table-count md-task--marked) 0)))

(defun md-task-planner-schedule-marked (date &optional slot)
  "Schedule marked tasks on DATE, optionally starting at minute SLOT."
  (unless (md-task-planner-marked-p)
    (user-error "Mark tasks before scheduling them"))
  (let ((rows (hash-table-values md-task--marked)))
    (unless (md-property-date-p date) (user-error "Invalid date: %s" date))
    (unless (or (null slot) (and (integerp slot) (<= 0 slot 1439)))
      (user-error "Invalid start minute: %s" slot))
    (when (or (not (cdr rows))
              (yes-or-no-p (format "Schedule %d tasks on %s%s? " (length rows) date
                                   (if slot (concat " at " (md-task--clock slot)) ""))))
      (md-task--change (mapcar (lambda (row) (md-task--plan-change row date slot)) rows)))))

(defun md-task--bulk (prompt)
  "Schedule marked tasks at the current target or PROMPT for a day."
  (unless (md-task-planner-marked-p)
    (user-error "Mark tasks with m first"))
  (md-task-planner-schedule-marked
   (if prompt (progn (require 'org) (org-read-date nil nil nil "Plan marked: "))
     (or (get-text-property (point) 'md-task-date)
         (user-error "Choose a calendar day or empty slot; B prompts for a day")))
   (unless prompt (get-text-property (point) 'md-task-slot))))

(defun md-task--adjust (key)
  "Change a single occurrence or task priority according to KEY."
  (let* ((row (md-task--current))
         (entry (get-text-property (point) 'md-task-event))
         (event (plist-get entry :event)))
    (md-task--change
     (list
      (if (memq key '(S-up S-down))
          (let* ((old (md-task--field row "priority"))
                 (choices '("A" "B" "C"))
                 (i (if old (or (cl-position old choices :test #'equal)
                                (user-error "Use P for custom priorities"))
                      (if (eq key 'S-up) 3 -1)))
                 (next (+ i (if (eq key 'S-up) -1 1))))
            (unless (<= 0 next 2) (user-error "Already at priority limit"))
            (cons row (list (cons "priority" (nth next choices)))))
        (unless (memq event '(scheduled deadline span))
          (user-error "Choose a dated occurrence first"))
        (let* ((due (eq event 'deadline))
               (date (md-task--field row (if due "deadline" "scheduled")))
               (moved (md-task--shift date (if (eq key 'S-left) -1 1))))
          (if due (cons row (list (cons "deadline" moved)))
            (md-task--plan-change row moved nil))))))
    ;; A shift can reorder the page.  Never leave the cursor on an
    ;; unrelated task where a second Shift-arrow would move it too.
    (let ((node (seq-find
                 (lambda (n)
                   (let* ((pos (nth 3 n))
                          (new (get-text-property pos 'md-task-row))
                          (occurrence (get-text-property pos 'md-task-event)))
                     (and (equal (plist-get row :row-id) (plist-get new :row-id))
                          (eq event (plist-get occurrence :event)))))
                 md-task--nodes)))
      (goto-char (or (nth 3 node) (point-min))))))

(defun md-task-planner-command (key)
  "Dispatch a planner tab or local action identified by KEY."
  (pcase key
    (?1 (md-task-planner-select 'today (or md-task--date (format-time-string "%F"))))
    (?2 (md-task-planner-select 'week (or md-task--date (format-time-string "%F"))))
    (?3 (md-task-planner-select 'agenda))
    (?4 (md-task-planner-select 'someday))
    (?5 (let ((md-database--scope "tasks")) (md-notes-kanban)))
    ((or ?6 ?/)
     (let ((query (read-string "Task text, #tag, field=value: " md-task--query)))
       (let ((md-task--query query)) (md-task-planner-select 'search))
       (setq md-task--query query)))
    (?7 (md-notes-database t))
    ('overdue (md-task-planner-select 'overdue))
    ('day (md-task-planner-select 'agenda md-task--date))
    (?. (md-task-planner-select 'today (format-time-string "%F")))
    (?j (require 'org)
        (md-task-planner-select (if (eq md-task--view 'week) 'week 'today)
                                (org-read-date nil nil nil "Jump to day: ")))
    (?\[ (md-task--browse -1))
    (?\] (md-task--browse 1))
    ((or ?{ ?})
     (unless (and md-task--items (not (eq md-task--view 'calendar)))
       (user-error "No list to page"))
     (setq md-task--page (+ md-task--page (* (if (eq key ?{) -1 1) md-task--size))
           md-task--anchor nil)
     (md-task--draw))
    ((or 'left 'right 'up 'down) (md-task--move key))
    ((or 'S-left 'S-right 'S-up 'S-down) (md-task--adjust key))
    ((or 'fold ?\t 'tab) (md-task--fold))
    (?m (md-task-planner-mark))
    (?\M-m (md-task-planner-mark t))
    (?U (when md-task--marked (clrhash md-task--marked))
        (setq md-task--anchor nil)
        (md-task--draw))
    (?B (md-task--bulk t))
    (?s (if (md-task-planner-marked-p)
            (md-task--bulk nil)
          (md-task-edit "scheduled" current-prefix-arg)))))

(provide 'md-task-planner)
;;; md-task-planner.el ends here
