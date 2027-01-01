;;; md-task-inline.el --- Show editable task fields inline -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Reuse the source field pass.  One owner spans the continuation lines
;; of each compact task.  Its start follows the title through rendering.
;; Never index the workspace to move point or paint a label.

;;; Code:

(require 'cl-lib)
(require 'md-property-source)

(defvar md-mode--rendered-p)
(autoload 'md-task-set-field "md-task" nil t)

(defcustom md-task-inline t
  "Whether to compact local task dates and priorities in workspace notes.
Use `md-block-toggle-ids' for temporary raw display.  After changing
this option, reopen the note or call `md-property-inline-refresh'."
  :type 'boolean
  :group 'md)

(defcustom md-task-inline-date-labels '("Plan" . "Due")
  "Labels for scheduled dates and deadlines, for example (\"计划\" . \"截止\")."
  :type '(cons (string :tag "Scheduled") (string :tag "Deadline"))
  :group 'md)

(defface md-task-priority
  '((((class color) (background light)) :background "#ece7f8" :foreground "#593893" :weight bold)
    (((class color) (background dark)) :background "#403557" :foreground "#e1ceff" :weight bold)
    (t :inherit bold))
  "Priority of an open task."
  :group 'md)

(defface md-task-planned
  '((((class color) (background light)) :background "#deefe9" :foreground "#176354")
    (((class color) (background dark)) :background "#1e403c" :foreground "#98e0ca")
    (t :inherit font-lock-type-face))
  "Planned day of an open task."
  :group 'md)

(defface md-task-due
  '((((class color) (background light)) :background "#e2ebfc" :foreground "#274f92")
    (((class color) (background dark)) :background "#263e60" :foreground "#bad8ff")
    (t :inherit font-lock-keyword-face))
  "Deadline of an open task."
  :group 'md)

(defface md-task-overdue
  '((((class color) (background light)) :background "#fce1de" :foreground "#a32426" :weight bold)
    (((class color) (background dark)) :background "#562f35" :foreground "#ffb2af" :weight bold)
    (t :inherit error))
  "Past deadline of an unfinished task."
  :group 'md)

(defvar-local md-task-inline--owners nil "Local task display overlays.")
(defvar-local md-task-inline--open nil "Task revealing its editable fields.")
(defvar-local md-task-inline--midnight nil "Next local day change.")

(defun md-task-inline-active-p ()
  "Return whether this note has any compactable task fields."
  (consp md-task-inline--owners))

(defun md-task-inline--click (event)
  "Edit the field under mouse EVENT, rejecting an obsolete label."
  (interactive "e")
  (let* ((pos (event-start event))
         (hit (posn-string pos))
         (text (car hit))
         (owner (and hit (get-text-property (cdr hit) 'md-task-owner text)))
         (key (and hit (get-text-property (cdr hit) 'md-task-key text))))
    (select-window (posn-window pos))
    (unless (and owner key (eq (overlay-buffer owner) (current-buffer))
                 (eq text (overlay-get owner 'before-string))
                 (not (buffer-narrowed-p)))
      (user-error "Task changed; click a current label in the full note"))
    (goto-char (overlay-start owner))
    (md-task-set-field key current-prefix-arg)))

(defvar-keymap md-task-inline--map
  "<down-mouse-1>" #'ignore
  "<mouse-1>" #'md-task-inline--click)

(defun md-task-inline--label (owner field today)
  "Create a clickable FIELD label for OWNER relative to TODAY."
  (pcase-let* ((`(,key . ,value) field)
               (priority (equal key "priority"))
               (plan (equal key "scheduled"))
               (extra (member key '("time" "effort" "end")))
               (overdue (and (equal key "deadline") (string< value today)))
               (face (cond ((overlay-get owner 'md-task-done) 'shadow)
                           (priority 'md-task-priority)
                           ((or plan extra) 'md-task-planned)
                           (overdue 'md-task-overdue)
                           (t 'md-task-due)))
               (label (cond (priority value)
                            (extra (concat (pcase key ("end" "End ") ("effort" "Est ") (_ "")) value))
                            (t
                             (concat (if plan (car md-task-inline-date-labels)
                                       (cdr md-task-inline-date-labels))
                                     " " (replace-regexp-in-string
                                          "-" "/" (if (equal (substring today 0 4)
                                                             (substring value 0 4))
                                                      (substring value 5) value)))))))
    (propertize (concat " " label " ")
                'face face 'mouse-face 'highlight 'keymap md-task-inline--map
                'md-task-owner owner 'md-task-key key
                'help-echo (format "%s: %s · Click to change" key value))))

(defun md-task-inline--paint (owner)
  "Show OWNER as labels or ordinary source, without changing text."
  (let ((compact (and (not (eq owner md-task-inline--open))
                      (not (overlay-get owner 'md-task-dirty))
                      (listp buffer-invisibility-spec)
                      (memq 'md-block-id buffer-invisibility-spec))))
    (overlay-put owner 'before-string
                 (and compact (overlay-get owner 'md-task-labels)))
    (dolist (part (overlay-get owner 'md-task-parts))
      (overlay-put part 'display (and compact "")))))

(defun md-task-inline--date-refresh (buffer)
  "Refresh labels in BUFFER after midnight from cached local values."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((today (format-time-string "%F")))
        (dolist (owner md-task-inline--owners)
          (md-task-inline--labels owner today))
        (setq md-task-inline--midnight nil)
        (md-task-inline--schedule)))))

(defun md-task-inline--schedule ()
  "Schedule a one-shot update at the next local midnight."
  (when (and md-task-inline--owners (not md-task-inline--midnight))
    (pcase-let ((`(,_ ,_ ,_ ,day ,month ,year . ,_) (decode-time)))
      (setq md-task-inline--midnight
            (run-at-time (encode-time 0 0 0 (1+ day) month year)
                         nil #'md-task-inline--date-refresh (current-buffer))))))

(defun md-task-inline--labels (owner today)
  "Format the cached fields of OWNER for TODAY."
  (overlay-put owner 'md-task-labels
               (concat (propertize " " 'cursor t) " "
                       (mapconcat (lambda (field)
                                    (md-task-inline--label owner field today))
                                  (overlay-get owner 'md-task-fields) " ")))
  (md-task-inline--paint owner))

(defun md-task-inline--invalidate (owner after beg end &rest _)
  "Expose OWNER immediately AFTER a change between BEG and END."
  (when (and after (overlay-buffer owner) (not (overlay-get owner 'md-task-dirty))
             ;; BEG may be just past these fields when starting a sibling.
             (not (and (< beg end) (= beg (overlay-end owner)) (eq (char-after beg) ?\n))))
    (overlay-put owner 'md-task-dirty t)
    (md-task-inline--paint owner)))

(defun md-task-inline-add (row today)
  "Compact unambiguous local fields on task ROW using TODAY.
Return the keys handled here, leaving other fields to the usual display."
  (when (and md-task-inline (eq (plist-get row :kind) 'task))
    (let* ((ranges (plist-get row :ranges))
           (fields (cl-loop for key in md-property-task-keys
                            for pair = (assoc key (plist-get row :fields))
                            for value = (cdr pair)
                            when (and pair
                                      (pcase key
                                        ("priority" (string-match-p "\\`[[:alnum:]-]\\{1,12\\}\\'" value))
                                        ("time" (md-property-time-range value))
                                        ("effort" (md-property-effort value))
                                        (_ (md-property-date-p value))))
                            collect pair)))
      (when fields
        (let* ((owner (make-overlay (1- (cadar ranges)) (plist-get row :after) nil t))
               (parts (if (= (length fields) (length ranges)) (list owner)
                        (cl-loop for (key beg end) in ranges
                                 when (assoc key fields)
                                 collect (make-overlay (1- beg) end nil t)))))
          (overlay-put owner 'md-task-owner owner)
          (dolist (part parts) (overlay-put part 'md-task-owner owner))
          (overlay-put owner 'md-task-parts parts)
          (overlay-put owner 'md-task-done (plist-get row :done))
          (overlay-put owner 'md-task-fields fields)
          (overlay-put owner 'modification-hooks '(md-task-inline--invalidate))
          (overlay-put owner 'insert-behind-hooks '(md-task-inline--invalidate))
          (push owner md-task-inline--owners)
          (md-task-inline--labels owner today)
          (md-task-inline--schedule)
          fields)))))

(defun md-task-inline-clear (&optional clone)
  "Release the task display, leaving original handles alone in a CLONE."
  (unless clone
    (when md-task-inline--midnight (cancel-timer md-task-inline--midnight))
    (dolist (owner md-task-inline--owners)
      (mapc #'delete-overlay (overlay-get owner 'md-task-parts))
      (delete-overlay owner)))
  (setq md-task-inline--owners nil md-task-inline--open nil
        md-task-inline--midnight nil))

(defun md-task-inline-reveal (&optional all)
  "Reveal the task fields at point, updating ALL on markup changes."
  (when md-task-inline--owners
    (let ((previous md-task-inline--open)
          (current (and (not md-mode--rendered-p) (> (point) (point-min))
                        (get-char-property (1- (point)) 'md-task-owner))))
      (setq md-task-inline--open current)
      (if all
          (mapc #'md-task-inline--paint md-task-inline--owners)
        (unless (eq previous current)
          (when previous (md-task-inline--paint previous))
          (when current (md-task-inline--paint current))))
      ;; Do not let Emacs advance C-e or the next typed character past
      ;; the empty replacement and into the last property value.
      (when (and (not md-mode--rendered-p) (eolp) (md-task-inline-end))
        (setq disable-point-adjustment t)))))

(defun md-task-inline-end ()
  "Return the end of compact properties following this task title."
  (when-let* (((consp md-task-inline--owners))
              ((not (buffer-narrowed-p)))
              (end (pos-eol))
              (owner (get-char-property end 'md-task-owner))
              ((= end (overlay-start owner)))
              ((overlay-get owner 'before-string)))
    (overlay-end owner)))

(defun md-task-inline--inspect ()
  "Reveal a property instead of silently joining it to a neighboring line."
  (interactive)
  (if (bolp) (backward-char) (goto-char (1+ (pos-eol))))
  (message "Task fields revealed; edit the source directly"))

(defun md-task-inline-before-command ()
  "Keep line-end edits outside the compact task's property lines."
  (when (and md-task-inline--owners (not md-mode--rendered-p)
             (not (buffer-narrowed-p)) (not (use-region-p)))
    (cond
     ((and (memq this-command '(newline newline-and-indent delete-char
                                        delete-forward-char kill-line kill-visual-line))
           (or (eolp) (eq (get-text-property (point) 'invisible) 'md-block-id)))
      (when-let* ((end (md-task-inline-end)))
        (if (memq this-command '(newline newline-and-indent))
            (goto-char end)
          (setq this-command #'md-task-inline--inspect))))
     ((and (memq this-command '(delete-backward-char backward-delete-char
                                                     backward-delete-char-untabify))
           (bolp) (> (point) (1+ (point-min)))
           (equal (get-char-property (- (point) 2) 'display) "")
           (get-char-property (- (point) 2) 'md-task-owner))
      (setq this-command #'md-task-inline--inspect)))))

(provide 'md-task-inline)
;;; md-task-inline.el ends here
