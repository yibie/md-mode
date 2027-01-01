;;; md-actions.el --- Object actions for Markdown notes and views -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `md-act' and the optional `md-embark-mode' use the same targets.
;; Resolve objects from syntax or view metadata, never from the visible
;; title of a task or from a fresh workspace scan.  A timeline cell can
;; describe a task, a time slot and a day independently.

;;; Code:

(require 'cl-lib)
(require 'md-mode)
(require 'md-store-link)
(require 'md-syntax)
(require 'md-property-source)
(require 'tabulated-list)

(declare-function md-task-planner-marked-p "md-task-planner" ())
(declare-function md-board-actions "md-board" ())
(declare-function md-board-selection-stamp "md-board" ())
(declare-function md-store-wiki-status "md-store" (content &optional file))
(declare-function md-graph-targets "md-graph" ())
(declare-function textui-tiles-selected "textui-tiles" ())
(defvar embark-target-finders)
(defvar embark-default-action-overrides)

(defcustom md-action-extra-commands nil
  "Extra interactive commands to offer for each object type.
Commands run at point in the original buffer, without injected arguments.
For example, use `((md-typst my-preview) (md-task my-task-command))'."
  :type '(alist :key-type symbol :value-type (repeat command))
  :risky t
  :group 'md)

(defun md-actions--target (type title actions)
  "Build a TYPE target with TITLE and a list of ACTIONS.
An action is (LABEL FUNCTION ARG...).  With no arguments, FUNCTION
is an interactive command.  Titles serve only as human-readable labels."
  (list type (truncate-string-to-width (substring-no-properties title) 60 nil nil "…")
        (append actions
                (cl-loop for command in (alist-get type md-action-extra-commands)
                         when (commandp command)
                         collect (list (symbol-name command) command)))))

(defun md-actions--fields (function)
  "Build task field actions using FUNCTION with explicit field names."
  `(("Set priority" ,function "priority")
    ("Schedule" ,function "scheduled")
    ("Set deadline" ,function "deadline")
    ("Set time" ,function "time")
    ("Set effort" ,function "effort")))

(defun md-actions--agenda ()
  "Return objects at the current planner or task list position."
  (let* ((pos (point))
         (row (get-text-property pos 'md-task-row))
         (event (get-text-property pos 'md-task-event))
         (date (or (get-text-property pos 'md-task-context-date)
                   (get-text-property pos 'md-task-date)
                   (unless (get-text-property pos 'md-task-spanning)
                     (plist-get event :date))
                   (get-text-property pos 'md-task-section)))
         (slot (or (get-text-property pos 'md-task-context-slot)
                   (get-text-property pos 'md-task-slot)))
         (planner (featurep 'md-task-planner))
         (marked (and planner (md-task-planner-marked-p)))
         targets)
    (when row
      (push (md-actions--target
             'md-task (or (plist-get row :title) "Task")
             (append '(("Visit task" md-task-open) ("Toggle done" md-task-toggle))
                     (when planner '(("Toggle mark" md-task-planner-mark)))
                     (md-actions--fields 'md-task-edit)))
            targets))
    (when (and date (md-property-date-p date))
      (when slot
        (let ((stamp (format "%s %02d:%02d" date (/ slot 60) (% slot 60))))
          (push (md-actions--target
                 'md-slot stamp
                 (append (when marked
                           `(("Schedule marked here" md-task-planner-schedule-marked
                              ,date ,slot)))
                         `(("Copy timestamp" kill-new ,stamp))))
                targets)))
      (push (md-actions--target
             'md-day date
             (append (if planner
                         `(("Day agenda" md-task-planner-select agenda ,date)
                           ("Day timeline" md-task-planner-select today ,date)
                           ("Week" md-task-planner-select week ,date))
                       '(("Day agenda" md-task-open)))
                     (when marked
                       `(("Schedule marked on day" md-task-planner-schedule-marked ,date)))
                     `(("Copy date" kill-new ,date))))
            targets))
    (or (nreverse targets)
        (list (md-actions--target
               'md-agenda "Agenda"
               '(("Toggle completed tasks" md-task-show-done)
                 ("Refresh tasks" md-task-refresh)))))))

(defun md-actions--source-url ()
  "Return the current source link URL outside inline code or comments."
  (when-let* ((link (md-mode-link-at-point))
              (start (plist-get link :begin)))
    (when (cl-loop for (from . to) in (md-syntax-inline-spans (pos-bol) (pos-eol))
                   thereis (and (<= from start) (< start to)))
      (plist-get link :target))))

(defun md-actions--wiki (reading)
  "Return a target for the wiki link at point, rendered if READING."
  (when-let* ((content (md-mode-wiki-link-at-point))
              ((or reading
                   (let ((position (point)))
                     (cl-loop for (_ begin end) in (md-syntax-wiki-links)
                              thereis (<= begin position end))))))
    (let ((name (md-store-link-name content))
          (status (and (fboundp 'md-store-wiki-status)
                       (md-store-wiki-status content))))
      (md-actions--target
       'md-wiki (md-syntax-wiki-label content)
       `(("Open link" md-wiki-open ,content)
         ,@(when (and name (eq status 'uncreated))
             `(("Create concept entry" md-wiki-create ,name)))
         ,@(when name `(("Show mentions" md-wiki-mentions ,name)))
         ("Copy link" kill-new ,(concat "[[" content "]]")))))))

(defun md-actions--note ()
  "Return objects at point in Markdown source or the reading view."
  (let* ((reading (bound-and-true-p md-render-view-mode))
         (node (unless reading (md-syntax-node-at)))
         (kind (plist-get node :type))
         (code (or (memq kind '(fence front-matter))
                   (get-text-property (point) 'md-render-source-block-body)))
         (editable (not (or reading buffer-read-only)))
         targets)
    (when (or (md-render-typst-fence-p node)
              (and reading (get-text-property (point) 'md-render-typst-body)))
      (push (md-actions--target 'md-typst "Typst"
                                '(("Preview this fence" md-typst-preview)))
            targets))
    (when (and (not targets)
               (if reading
                   (get-text-property (point) 'md-render-source-block-body)
                 (and (eq kind 'fence) (plist-get node :language))))
      (push (md-actions--target 'md-code "Code" '(("Run code" md-code-run)))
            targets))
    (when (and (not code) (md-render-formula-at-point))
      (push (md-actions--target 'md-math "Formula"
                                '(("Preview with Typst" md-typst-preview)))
            targets))
    (when (get-char-property (point) 'md-view-body)
      (push (md-actions--target 'md-view "Saved view"
                                '(("Open view" md-view-open)
                                  ("Refresh view" md-view-refresh)))
            targets))
    (when (and reading (get-char-property (point) 'md-embed-id))
      (push (md-actions--target 'md-embed "Embedded block"
                                '(("Visit original" md-block-visit-embed)
                                  ("Edit original" md-block-edit-embed)))
            targets))
    (unless code
      (when-let* ((tag (get-char-property (point) 'md-tag-path)))
        (push (md-actions--target 'md-tag (concat "#" tag)
                                  `(("Find tag and descendants" md-tag-find ,tag)))
              targets))
      (when-let* ((wiki (md-actions--wiki reading))) (push wiki targets))
      (when-let* ((url (if reading (md-render-link-url-at-point)
                         (md-actions--source-url)))
                  ((not (string-prefix-p "[[" url))))
        (push (md-actions--target 'md-link url
                                  (list (list "Open link" (if reading
                                                              'md-render-open-link-at-point
                                                            'md-mode-open-at-point))
                                        (list "Copy URL" 'kill-new url)))
              targets))
      (when editable
        (pcase kind
          ('task
           (push (md-actions--target
                  'md-task "Task"
                  (append '(("Toggle done" md-mode-toggle-todo))
                          (when (and buffer-file-name (not (buffer-narrowed-p)))
                            (md-actions--fields 'md-task-set-field))))
                 targets))
          ('heading
           (push (md-actions--target 'md-heading "Heading"
                                     '(("Promote" md-mode-promote-heading)
                                       ("Demote" md-mode-demote-heading)))
                 targets)))
        (when (md-mode-table-line-p)
          (push (md-actions--target 'md-table "Table"
                                    '(("Align" md-mode-table)
                                      ("Insert row" md-mode-insert-table-row)
                                      ("Insert column" md-mode-insert-table-column)))
                targets))))
    (push (md-actions--target
           'md-note "Note"
           (append (list (list (if reading "Show source" "Render")
                               'md-mode-toggle-markup))
                   (when buffer-file-name
                     '(("Local graph" md-notes-graph)
                       ("Global graph" md-notes-global-graph)
                       ("Block graph" md-notes-block-graph)
                       ("Properties" md-property-panel)
                       ("References" md-notes-references)))
                   ;; The fast line scanner has no paragraph or plain-item
                   ;; nodes.  Resolve exact ownership only on invocation.
                   (when (and buffer-file-name (not reading) (not code)
                              (not (buffer-narrowed-p))
                              (not (save-excursion (beginning-of-line)
                                                   (looking-at-p "[ \t]*$"))))
                     '(("Focus block" md-graph-focus-block)))
                   (when (and buffer-file-name (>= emacs-major-version 31)
                              (bound-and-true-p md-block-directory))
                     (append '(("Add note to board" md-board-add-note))
                             (when (and editable (memq kind '(heading paragraph item task)))
                               '(("Add block to board" md-board-add-block)))))
                   '(("Toggle block IDs" md-block-toggle-ids)
                     ("Export Typst source" md-export-typst)
                     ("Export PDF via Typst" md-export-typst-pdf)
                     ("Export hard-wrapped copy" md-export-hard-wrap))))
          targets)
    (nreverse targets)))

(defun md-action-targets ()
  "Return (TYPE TITLE ACTIONS) objects at point, most specific first.
Do not open notes, run a renderer or acquire a database snapshot."
  (save-match-data
    (cond
     ((derived-mode-p 'md-mode) (md-actions--note))
     ((bound-and-true-p md-board-mode)
      (list (md-actions--target 'md-board "Whiteboard" (md-board-actions))))
     ((derived-mode-p 'md-graph-mode)
      (mapcar (lambda (target) (apply #'md-actions--target target))
              (md-graph-targets)))
     ((derived-mode-p 'md-task--mode) (md-actions--agenda))
     ((and (derived-mode-p 'md-kanban--mode) (textui-tiles-selected))
      (list (md-actions--target 'md-card "Card"
                                '(("Visit note" md-kanban-visit)
                                  ("Edit property" md-kanban-edit)
                                  ("Move card" md-kanban-move)))))
     ((derived-mode-p 'md-database-mode)
      (list (md-actions--target
             'md-database "Database"
             (append (when (tabulated-list-get-id) '(("Open row or group" md-database-open)))
                     '(("Add filter" md-database-add-filter)
                       ("Sort" md-database-sort) ("Group by" md-database-group-by)))))))))

(defun md-actions--stamp ()
  "Identify the current position and revision for short-lived actions."
  (list (current-buffer) (point) (buffer-chars-modified-tick)
        (when (derived-mode-p 'md-kanban--mode) (textui-tiles-selected))
        (when (bound-and-true-p md-board-mode) (md-board-selection-stamp))))

(defun md-actions--caption (type title)
  "Identify TYPE and TITLE without exposing internal names in the menu."
  (pcase type
    ('md-day (concat "Day · " title))
    ('md-slot (concat "Time slot · " title))
    ('md-tag (concat "Tag · " title))
    ('md-link (concat "Link · " title))
    ('md-task (if (equal title "Task") title (concat "Task · " title)))
    (_ title)))

(defun md-actions--choose (targets)
  "Ask for one of TARGETS' actions and dispatch in the original context."
  (unless targets (user-error "No Markdown object here"))
  (let* ((stamp (md-actions--stamp))
         (choices (cl-loop
                   for (type title actions) in targets
                   for caption = (md-actions--caption type title)
                   append (cl-loop for action in actions
                                   collect (cons (concat caption ": " (car action))
                                                 (cons type action)))))
         (choice (assoc (completing-read "Action: " choices nil t) choices))
         (type (nth 1 choice))
         (action (cddr choice)))
    (unless (and (equal stamp (md-actions--stamp))
                 (member action (nth 2 (assq type (md-action-targets)))))
      (user-error "Markdown object changed; choose the action again"))
    (let ((current-prefix-arg nil))
      (if (cddr action)
          (apply (cadr action) (cddr action))
        (call-interactively (cadr action))))))

;;;###autoload
(defun md-act ()
  "Choose an action for an object at point without assigning any key."
  (interactive)
  (md-actions--choose (md-action-targets)))

;;;; Optional Embark bridge

(defvar md-actions--installed nil
  "Exact default-action entries owned by `md-embark-mode'.")

(defvar md-actions--owns-finder nil
  "Whether this mode added its finder to Embark.")

(defun md-embark-targets ()
  "Return Embark targets, leaving minibuffer and active regions alone."
  (unless (or (minibufferp) (use-region-p))
    (cl-loop for (type title) in (md-action-targets)
             collect (cons type (propertize title 'md-object-type type
                                            'md-object-stamp (md-actions--stamp))))))

(defun md-embark-actions (label)
  "Offer commands for the object Embark selected via LABEL.
Use the current object, never a command read from LABEL's properties."
  (let* ((type (get-text-property 0 'md-object-type label))
         (target (and (equal (get-text-property 0 'md-object-stamp label)
                             (md-actions--stamp))
                      (assq type (md-action-targets)))))
    (unless (and target (equal label (cadr target)))
      (user-error "Markdown object changed; select it again"))
    (md-actions--choose (list target))))

;;;###autoload
(define-minor-mode md-embark-mode
  "Expose Markdown objects to Embark, without modifying any keymap.
Use your own Embark bindings to switch targets or invoke their default
action.  Existing per-type defaults take precedence."
  :global t
  :group 'md
  (if md-embark-mode
      (progn
        (unless (require 'embark nil t)
          (setq md-embark-mode nil)
          (user-error "Embark is unavailable; use M-x md-act instead"))
        (unless (memq #'md-embark-targets embark-target-finders)
          (add-hook 'embark-target-finders #'md-embark-targets -50)
          (setq md-actions--owns-finder t))
        (dolist (type '(md-typst md-code md-math md-tag md-link md-embed md-view md-heading
                                 md-table md-note md-task md-slot md-day md-agenda
                                 md-database md-card md-graph-note md-graph-topic
                                 md-graph-block md-graph-view md-board))
          (unless (assq type embark-default-action-overrides)
            (let ((entry (cons type #'md-embark-actions)))
              (push entry embark-default-action-overrides)
              (push entry md-actions--installed)))))
    (when (featurep 'embark)
      (when md-actions--owns-finder
        (remove-hook 'embark-target-finders #'md-embark-targets)
        (setq md-actions--owns-finder nil))
      (dolist (entry md-actions--installed)
        (when (eq (cdr entry) #'md-embark-actions)
          (setq embark-default-action-overrides
                (delq entry embark-default-action-overrides))))
      (setq md-actions--installed nil))))

(provide 'md-actions)
;;; md-actions.el ends here
