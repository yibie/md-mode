;;; md-actions.el --- Object actions for Markdown notes and views -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `md-act' and `md-embark-mode' use the same targets.  With the mode
;; on, `embark-act' offers one key for each common action of an object
;; and the whole list at RET.
;; Resolve objects from syntax or view metadata, never from the visible
;; title of a task or from a fresh workspace scan.  A timeline cell can
;; describe a task, a time slot and a day independently.

;;; Code:

(require 'cl-lib)
(require 'embark)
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
(declare-function md-daily--file-time "md-daily" ())
(declare-function md-embed-at-point "md-embed" ())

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
         (workspace (and buffer-file-name
                         (bound-and-true-p md-notes-directory)))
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
    (when (and reading (fboundp 'md-embed-at-point) (md-embed-at-point))
      (push (md-actions--target 'md-embed "Embedded block"
                                '(("Visit original" md-block-visit-embed)
                                  ("Edit original" md-block-edit-embed)
                                  ("Undo the last edit" md-block-undo-embed-edit)))
            targets))
    (when (and editable (not code) workspace
               (save-excursion
                 (goto-char (pos-bol))
                 (re-search-forward "\\[[^][\n]+\\](md-block:[^)\n]+)"
                                    (pos-eol) t)))
      (let ((embed (save-excursion
                     (goto-char (pos-bol))
                     (search-forward "<!-- md-embed -->" (pos-eol) t))))
        (push (md-actions--target
               'md-block-link (if embed "Embedded block" "Block link")
               `((,(if embed "Turn into a link" "Turn into an embed")
                  md-block-toggle-embed)
                 ("Copy what is below the block" md-block-copy-children)))
              targets)))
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
    ;; Like the focus action below, find the exact block on invocation.
    (when (and workspace editable (not code) (not (buffer-narrowed-p))
               (not (save-excursion (beginning-of-line)
                                    (looking-at-p "[ \t]*$"))))
      (push (md-actions--target 'md-block "Block"
                                '(("Copy link to this block" md-block-copy-link)
                                  ("Add block ID" md-block-add-id)
                                  ("Select" md-block-mark)
                                  ("Copy without IDs" md-block-copy)
                                  ("Move" md-block-move-to)
                                  ("List backlinks" md-block-show-backlinks)))
            targets))
    ;; Only a line that shows backlinks has any to visit or expand.
    (when (and workspace (bound-and-true-p md-block-backlinks-mode)
               (let ((end (pos-eol)))
                 (seq-some (lambda (overlay) (eql end (overlay-start overlay)))
                           (bound-and-true-p md-backlinks--overlays))))
      (push (md-actions--target
             'md-backlink "Backlinks"
             '(("Visit a reference" md-block-visit-backlink)
               ("Expand or collapse" md-block-toggle-backlinks)
               ("Refresh" md-block-refresh-backlinks)))
            targets))
    (when (and workspace (require 'md-daily nil t)
               (ignore-errors (md-daily--file-time)))
      (push (md-actions--target 'md-daily "Daily note"
                                '(("Earlier day" md-daily-previous)
                                  ("Later day" md-daily-next)))
            targets))
    (push (md-actions--target
           'md-note "Note"
           (append (list (list (if reading "Show source" "Render")
                               'md-mode-toggle-markup))
                   (when workspace
                     '(("Toggle visual backlinks" md-block-backlinks-mode)
                       ("Refresh backlinks" md-block-refresh-backlinks)))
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
                              (bound-and-true-p md-notes-directory))
                     (append '(("Add note to board" md-board-add-note))
                             (when (and editable (memq kind '(heading paragraph item task)))
                               '(("Add block to board" md-board-add-block)))))
                   '(("Toggle block IDs" md-block-toggle-ids)
                     ("Export Typst source" md-export-typst)
                     ("Export PDF via Typst" md-export-typst-pdf)
                     ("Export hard-wrapped copy" md-export-hard-wrap))))
          targets)
    (when workspace
      (push (md-actions--target
             'md-workspace "Notes"
             (append '(("Today's daily note" md-daily-today)
                       ("Recent daily notes" md-daily-view)
                       ("New note" md-notes-new)
                       ("Switch note" md-notes-switch)
                       ("Search text" md-notes-search)
                       ("Jump to block" md-block-jump)
                       ("Find tag" md-tag-find))
                     (when editable
                       '(("Insert link to a block" md-block-insert-link)
                         ("Insert embedded block" md-block-insert-embed)
                         ("Insert saved view" md-view-insert)
                         ("Set a note property" md-notes-set-property)))
                     '(("TODO list" md-task-list)
                       ("Agenda" md-task-agenda)
                       ("Calendar" md-task-calendar)
                       ("Kanban" md-notes-kanban)
                       ("Database" md-notes-database)
                       ("Object properties" md-property-database)
                       ("Undo cross-note move" md-block-undo-move)
                       ("Recover a block" md-block-recover)
                       ("All commands" md-notes-command-menu))))
            targets))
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
  "Choose an action for an object at point, the note or the notes folder."
  (interactive)
  (md-actions--choose (md-action-targets)))

;;;; Embark

(defun md-actions-open-link ()
  "Open the link at point in either view."
  (interactive)
  (call-interactively (if (bound-and-true-p md-render-view-mode)
                          #'md-render-open-link-at-point
                        #'md-mode-open-at-point)))

(defun md-actions-copy-url ()
  "Copy the whole address of the link at point."
  (interactive)
  (let ((url (nth 2 (assoc "Copy URL"
                           (nth 2 (assq 'md-link (md-action-targets)))))))
    (unless url (user-error "No link at point"))
    (kill-new url)
    (message "Copied %s" url)))

(defun md-actions-find-tag ()
  "Find the tag at point and those below it."
  (interactive)
  (md-tag-find (or (get-char-property (point) 'md-tag-path)
                   (user-error "No tag at point"))))

(defun md-actions-task-priority ()
  "Set the priority of the task at point."
  (interactive)
  (md-task-set-field "priority"))

(defun md-actions-task-schedule ()
  "Set the planned day of the task at point."
  (interactive)
  (md-task-set-field "scheduled"))

(defun md-actions-task-deadline ()
  "Set the deadline of the task at point."
  (interactive)
  (md-task-set-field "deadline"))

(defvar-keymap md-embark-block-map
  :doc "Actions on the source block at point."
  :parent embark-meta-map
  "l" #'md-block-copy-link
  "m" #'md-block-mark
  "w" #'md-block-copy
  "x" #'md-block-move-to
  "b" #'md-block-show-backlinks)

(defvar-keymap md-embark-backlink-map
  :doc "Actions on the visual backlinks of the line at point."
  :parent embark-meta-map
  "o" #'md-block-visit-backlink
  "e" #'md-block-toggle-backlinks
  "g" #'md-block-refresh-backlinks)

(defvar-keymap md-embark-embed-map
  :doc "Actions on the embedded block at point in Rendered view."
  :parent embark-meta-map
  "o" #'md-block-visit-embed
  "e" #'md-block-edit-embed
  "u" #'md-block-undo-embed-edit)

(defvar-keymap md-embark-block-link-map
  :doc "Actions on the line at point that is a link to a block."
  :parent embark-meta-map
  "t" #'md-block-toggle-embed
  "c" #'md-block-copy-children)

(defvar-keymap md-embark-daily-map
  :doc "Actions on a daily note."
  :parent embark-meta-map
  "p" #'md-daily-previous
  "n" #'md-daily-next)

(defvar-keymap md-embark-task-map
  :doc "Actions on the task at point."
  :parent embark-meta-map
  "t" #'md-mode-toggle-todo
  "p" #'md-actions-task-priority
  "s" #'md-actions-task-schedule
  "d" #'md-actions-task-deadline)

(defvar-keymap md-embark-heading-map
  :doc "Actions on the heading at point."
  :parent embark-meta-map
  "<" #'md-mode-promote-heading
  ">" #'md-mode-demote-heading)

(defvar-keymap md-embark-table-map
  :doc "Actions on the table at point."
  :parent embark-meta-map
  "a" #'md-mode-table
  "r" #'md-mode-insert-table-row
  "c" #'md-mode-insert-table-column)

(defvar-keymap md-embark-link-map
  :doc "Actions on the link at point."
  :parent embark-meta-map
  "o" #'md-actions-open-link
  "w" #'md-actions-copy-url)

(defvar-keymap md-embark-tag-map
  :doc "Actions on the tag at point."
  :parent embark-meta-map
  "f" #'md-actions-find-tag)

(defvar-keymap md-embark-note-map
  :doc "Actions on the current note."
  :parent embark-meta-map
  "v" #'md-mode-toggle-markup
  "B" #'md-block-backlinks-mode
  "g" #'md-notes-graph
  "G" #'md-notes-global-graph
  "p" #'md-property-panel
  "r" #'md-notes-references
  "f" #'md-graph-focus-block
  "I" #'md-block-toggle-ids)

(defvar-keymap md-embark-workspace-map
  :doc "Actions on the notes folder."
  :parent embark-meta-map
  "." #'md-daily-today
  "y" #'md-daily-view
  "n" #'md-notes-new
  "f" #'md-notes-switch
  "/" #'md-notes-search
  "j" #'md-block-jump
  "#" #'md-tag-find
  "l" #'md-block-insert-link
  "E" #'md-block-insert-embed
  "V" #'md-view-insert
  "P" #'md-notes-set-property
  "T" #'md-task-list
  "A" #'md-task-agenda
  "C" #'md-task-calendar
  "K" #'md-notes-kanban
  "d" #'md-notes-database
  "D" #'md-property-database
  "u" #'md-block-undo-move
  "R" #'md-block-recover)

(defconst md-actions--keymaps
  '((md-block . md-embark-block-map)
    (md-backlink . md-embark-backlink-map)
    (md-embed . md-embark-embed-map)
    (md-block-link . md-embark-block-link-map)
    (md-daily . md-embark-daily-map)
    (md-task . md-embark-task-map)
    (md-heading . md-embark-heading-map)
    (md-table . md-embark-table-map)
    (md-link . md-embark-link-map)
    (md-tag . md-embark-tag-map)
    (md-note . md-embark-note-map)
    (md-workspace . md-embark-workspace-map))
  "Keymaps of single-key actions by object type.")

(defun md-actions--commands ()
  "Return the commands bound in `md-actions--keymaps'."
  (let (commands)
    (pcase-dolist (`(,_ . ,map) md-actions--keymaps)
      (map-keymap (lambda (_key command)
                    (when (commandp command) (cl-pushnew command commands)))
                  (let ((own (copy-keymap (symbol-value map))))
                    (set-keymap-parent own nil)
                    own)))
    commands))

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
  "Make the objects of Markdown notes targets of `embark-act'.
Each kind of object has a keymap of single-key actions, such as
`md-embark-block-map', and its default action lists all its actions.
No key is bound outside Embark.  Per-type defaults and keymaps that
exist already take precedence."
  :global t
  :group 'md
  (if md-embark-mode
      (progn
        (unless (memq #'md-embark-targets embark-target-finders)
          (add-hook 'embark-target-finders #'md-embark-targets -50)
          (setq md-actions--owns-finder t))
        (dolist (type '(md-typst md-code md-math md-tag md-link md-embed md-block-link md-view md-heading
                                 md-block md-backlink md-daily md-workspace
                                 md-table md-note md-task md-slot md-day md-agenda
                                 md-database md-card md-graph-note md-graph-topic
                                 md-graph-block md-graph-view md-board))
          (unless (assq type embark-default-action-overrides)
            (let ((entry (cons type #'md-embark-actions)))
              (push entry embark-default-action-overrides)
              (push entry md-actions--installed))))
        (pcase-dolist (`(,type . ,map) md-actions--keymaps)
          (unless (assq type embark-keymap-alist)
            (push (list type map) embark-keymap-alist)))
        ;; These act at point; what they ask for is never the target.
        (dolist (command (md-actions--commands))
          (cl-pushnew 'embark--ignore-target
                      (alist-get command embark-target-injection-hooks))))
    (progn
      (pcase-dolist (`(,type . ,map) md-actions--keymaps)
        (setq embark-keymap-alist
              (delete (list type map) embark-keymap-alist)))
      (dolist (command (md-actions--commands))
        (when-let* ((entry (assq command embark-target-injection-hooks)))
          (setcdr entry (delq 'embark--ignore-target (cdr entry)))
          (unless (cdr entry)
            (setq embark-target-injection-hooks
                  (delq entry embark-target-injection-hooks)))))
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
