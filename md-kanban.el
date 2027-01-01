;;; md-kanban.el --- Browse grouped notes as a board -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; This is a projection of the same snapshot as the property table.
;; Load bounded pages on explicit queries, never on focus or resize.
;; A move edits the Markdown draft, never the SQLite cache directly.

;;; Code:

(require 'cl-lib)
(require 'face-remap)
(require 'seq)
(require 'subr-x)
(require 'md-database)
(require 'textui-tiles)

(declare-function md-mode-show-source "md-mode" ())
(declare-function md-mode-render "md-mode" ())

(defface md-kanban-card
  '((((class color) (background dark)) :background "#26303d")
    (((class color) (background light)) :background "#e9edf3")
    (t :inherit default))
  "Background of a note card."
  :group 'md-block)

(defface md-kanban-selected
  '((((class color) (background dark)) :background "#234e5b" :foreground "#e2faff")
    (((class color) (background light)) :background "#c9e7ec" :foreground "#123c49")
    (t :inverse-video t))
  "Whole-card selection."
  :group 'md-block)

(defconst md-kanban--group-limit 10
  "Maximum number of columns to fetch per page.")

(defvar-local md-kanban--lanes [])
(defvar-local md-kanban--offset 0)
(defvar-local md-kanban--group-count 0)
(defvar-local md-kanban--status nil)
(defvar-local md-kanban--undo nil)

(defface md-kanban-heading
  '((((class color) (background dark)) :foreground "#89d5ce" :weight bold)
    (((class color) (background light)) :foreground "#216263" :weight bold)
    (t :weight bold))
  "Column labels in the board."
  :group 'md-block)

(defun md-kanban--text (string face)
  "Render STRING using FACE and greedy line breaks."
  (list :type :text :align 'left :wrap 'greedy
        :value (propertize string 'face face)))

(defun md-kanban--card (row)
  "Make a static tile for a single cached ROW."
  (let* ((raw (md-database--value row "Note" t))
         (title (if (string-blank-p raw) (plist-get row :path) raw))
         (fields (plist-get row :fields))
         (labels
          (cl-loop for key in (or md-database--visible md-database--columns)
                   for field = (and (string-prefix-p "·" key) (substring key 1))
                   for value = (and field (not (equal field md-database--group))
                                    (cdr (assoc field fields)))
                   when (and value (not (string-empty-p value)))
                   collect (concat field "  " (md-property-plain value)) into items
                   when (= (length items) 2) return items
                   finally return items))
         (meta (if labels (string-join labels "   /   ") (plist-get row :path))))
    (cons (md-store-row-id row)
          (list :type :flex :direction :column :gap 0 :padding 1
                :face 'md-kanban-card
                :children
                (list (md-kanban--text (truncate-string-to-width title 88 nil nil "…")
                                       (if (plist-get row :unsupported) 'warning 'bold))
                      (md-kanban--text (truncate-string-to-width meta 48 nil nil "…")
                                       'shadow))))))

(defun md-kanban--column (lane)
  "Return a tile column backed only by the cached rows in LANE."
  (let* ((rows (plist-get lane :rows))
         (total (plist-get lane :total))
         (offset (plist-get lane :offset))
         (name (md-database--group-label (plist-get lane :value)))
         (count (if (= total (length rows)) (number-to-string total)
                  (format "%d–%d / %d" (1+ offset) (+ offset (length rows)) total))))
    (list :header
          (list :type :text :wrap 'greedy :align 'left
                :value (concat (propertize (truncate-string-to-width name 28 nil nil "…")
                                           'face 'md-kanban-heading)
                               (propertize (concat "   " count) 'face 'shadow)))
          :count (length rows)
          :item (lambda (i) (md-kanban--card (aref rows i))))))

(defun md-kanban--present (lanes column row)
  "Display LANES at COLUMN and ROW without consulting the index."
  (textui-tiles-set-columns (mapcar #'md-kanban--column lanes) column row)
  (setq md-kanban--lanes lanes
        md-kanban--status
        (concat
         (format "  Kanban   /   %s     %d notes" md-database--group
                 md-database--summary-total)
         (when (> md-kanban--group-count md-kanban--group-limit)
           (format "     groups %d–%d of %d" (1+ md-kanban--offset)
                   (+ md-kanban--offset (length lanes)) md-kanban--group-count))
         (format "     %s %s" (car tabulated-list-sort-key)
                 (if (cdr tabulated-list-sort-key) "↓" "↑"))
         (when (or md-database--filter md-database--conditions)
           (format "     filtered (%d)" (+ (if md-database--filter 1 0)
                                           (length md-database--conditions))))
         (when (zerop (length lanes)) "     No matches · c clears filters")))
  (force-mode-line-update))

(defun md-kanban--draw (&optional offset target)
  "Project groups starting at OFFSET and track TARGET (FILE . VALUE)."
  (md-store-check md-database--store md-database--generation)
  (let* ((start (or offset 0))
         (sql (md-store-db md-database--store))
         (rows (unless sql (md-database--filtered-rows)))
         (page (md-database--groups start md-kanban--group-limit rows))
         (count (car page)))
    (if (and (> start 0) (>= start count))
        (md-kanban--draw 0 target)
      (let* ((keys (mapcar (lambda (entry) (elt entry 0)) (cddr page)))
             (lanes (vconcat
                     (cl-loop for value in keys
                              collect (md-database--slice
                                       value 0 rows
                                       (and (equal value (cdr target)) (car target))))))
             (col (and target (cl-position (cdr target) keys :test #'equal)))
             (row (and col (cl-position (car target) (plist-get (aref lanes col) :rows)
                                        :key #'md-store-row-id
                                        :test #'equal))))
        (setq md-database--summary-total (cadr page))
        (setq md-kanban--offset start md-kanban--group-count count)
        (md-kanban--present lanes (or col 0) (or row 0))))))

(defun md-kanban--current ()
  "Return the focused note from the current page."
  (unless (textui-tiles-selected) (user-error "No card selected"))
  (pcase-let ((`(,column . ,row) (textui-tiles-location)))
    (aref (plist-get (aref md-kanban--lanes column) :rows) row)))

(defun md-kanban--refresh-now (warm &optional target)
  "Acquire a WARM or fully checked snapshot and follow TARGET if available."
  (md-database--snapshot warm)
  (md-kanban--draw md-kanban--offset target))

(defun md-kanban-refresh ()
  "Recheck the note inventory and rebuild the board."
  (interactive)
  (let ((target (when-let* ((file (textui-tiles-selected)))
                  (cons file (md-database--group-value (md-kanban--current))))))
    (md-notes--request (lambda (ready) (md-kanban--refresh-now ready target)) nil)))

(defun md-kanban--page (delta groups)
  "Move DELTA pages in the current column or across GROUPS."
  (md-store-check md-database--store md-database--generation)
  (if groups
      (let ((offset (+ md-kanban--offset (* delta md-kanban--group-limit))))
        (unless (< -1 offset md-kanban--group-count) (user-error "No more groups"))
        (md-kanban--draw offset))
    (let* ((column (or (car (textui-tiles-location)) (user-error "No columns")))
           (lanes (copy-sequence md-kanban--lanes))
           (lane (aref lanes column))
           (offset (+ (plist-get lane :offset) (* delta (max 1 md-database-page-size)))))
      (unless (< -1 offset (plist-get lane :total)) (user-error "No more cards"))
      (aset lanes column
            (md-database--slice (plist-get lane :value) offset
                             (unless (md-store-db md-database--store)
                               (md-database--filtered-rows))))
      (md-kanban--present lanes column 0))))

(defun md-kanban-next-page (&optional groups)
  "Advance one note page, or one page of GROUPS with a prefix."
  (interactive "P")
  (md-kanban--page 1 groups))

(defun md-kanban-previous-page (&optional groups)
  "Go back one note page, or one page of GROUPS with a prefix."
  (interactive "P")
  (md-kanban--page -1 groups))

(defun md-kanban-sort (column)
  "Sort all lanes by COLUMN, repeating to reverse the order."
  (interactive (list (completing-read "Sort cards by: " md-database--columns nil t)))
  (md-store-check md-database--store md-database--generation)
  (unless (member column md-database--columns) (user-error "Unknown column"))
  (setq tabulated-list-sort-key
        (cons column (and (equal column (car tabulated-list-sort-key))
                          (not (cdr tabulated-list-sort-key)))))
  (md-kanban--draw))

(defun md-kanban-visit ()
  "Visit the selected card's verified Markdown draft."
  (interactive)
  (let ((row (md-kanban--current)))
    (md-notes--visit (plist-get row :file) (plist-get row :digest)
                     (when (plist-get row :position) (max 1 (plist-get row :position))))))

(defun md-kanban-edit (remove)
  "Edit any field of the focused card or REMOVE a local field."
  (interactive "P")
  (md-store-check md-database--store md-database--generation)
  (let ((row (md-kanban--current)))
    (md-database-edit-row row remove)
    (md-kanban--refresh-now t (cons (md-store-row-id row) (md-database--group-value row)))))

(defun md-kanban--spec (row)
  "Return the declared type of ROW's grouping property."
  (let ((base (or (md-store-parent md-database--store) md-database--store)))
    (cdr (assoc md-database--group
                (md-property-definitions (or (plist-get row :object) row)
                                         (md-property-schemas base))))))

(defun md-kanban--read-destination ()
  "Read an existing or new exact property value."
  (md-kanban--current)
  (md-store-check md-database--store md-database--generation)
  (md-database--check-stored md-database--group)
  (let* ((key md-database--group)
         (spec (md-kanban--spec (md-kanban--current)))
         (choices (or (plist-get spec :choices)
                      (md-store-choices md-database--store 'value key)))
         (value (completing-read (format "Move to %s: " key)
                                 choices nil (and (plist-get spec :choices) t))))
    (when (string-empty-p value)
      (user-error "Use C-u m to remove the property"))
    value))

(defun md-kanban--edit (row value)
  "Set ROW's grouping field to VALUE, returning a guarded inverse edit."
  (md-database--check-stored md-database--group)
  (let* ((file (plist-get row :file))
         (key md-database--group)
         (root (md-block--root))
         (position (or (plist-get row :position) 0))
         (start (max 0 (1- position)))
         (spec (md-kanban--spec row))
         (old (md-database--group-value row))
         (buffer (md-notes--buffer file (plist-get row :digest))))
    (when (equal value old) (user-error "Card already in that group"))
    (unless (md-property-value-valid-p spec value)
      (user-error "Invalid %s for %s" (plist-get spec :kind) key))
    (when (and value (memq (plist-get spec :kind) '(node nodes)))
      (user-error "Use e to select a checked relation target"))
    (when (plist-get row :unsupported) (user-error "Edit complex front matter in source"))
    (with-current-buffer buffer
      (let* ((md-block-directory root)
             (before (md-block--source))
             (end (with-temp-buffer
                    (insert before)
                    (if (zerop position)
                        (let ((front (md-store-front-matter)))
                          (when (and (assoc key (plist-get front :lists))
                                     (cdr (md-property-split key old)))
                            (user-error "Several values in %s; use e to edit them" key))
                          (1- (or (plist-get front :close) 1)))
                      (1- (plist-get (md-property-object-at position) :after))))))
        (md-property-set position key value)
        (let ((after (md-block--source)))
          ;; Record only the old metadata region, not the body or another
          ;; buffer's undo list.  New front matter has an empty old prefix.
          (list :file file :buffer buffer :digest (secure-hash 'sha256 after)
                :original (plist-get row :digest)
                :old old :row-id (md-store-row-id row)
                :start (1+ start) :prefix (substring before start end)
                :length (+ (- end start) (- (length after) (length before)))))))))

(defun md-kanban-move (value)
  "Move the current card to VALUE, or clear the property with a prefix.
Update only its Markdown draft.  Use U to undo the last board move."
  (interactive (list (unless current-prefix-arg (md-kanban--read-destination))))
  (md-store-check md-database--store md-database--generation)
  (when (and value (or (not (stringp value)) (string-empty-p value)))
    (user-error "Empty destination"))
  (let* ((row (md-kanban--current))
         (file (plist-get row :file)))
    (setq md-kanban--undo (md-kanban--edit row value))
    (md-kanban--refresh-now t (cons (md-store-row-id row) value))
    (message "Moved %s (unsaved)%s" (file-name-nondirectory file)
             (if (equal (md-store-row-id row) (textui-tiles-selected)) ""
               "; outside this page or filter"))))

(defun md-kanban-undo ()
  "Restore the last moved draft's exact metadata unless it changed."
  (interactive)
  (let* ((edit (or md-kanban--undo (user-error "No board move to undo")))
         (file (plist-get edit :file))
         (root (md-block--root))
         (buffer (plist-get edit :buffer)))
    (unless (and (buffer-live-p buffer)
                 (eq buffer (md-notes--buffer file (plist-get edit :digest))))
      (user-error "Original draft closed or replaced"))
    (with-current-buffer buffer
      (unless (and (derived-mode-p 'md-mode) (not (buffer-narrowed-p)))
        (user-error "Open the full Markdown draft to undo"))
      (let ((md-block-directory root)
            (rendered (bound-and-true-p md-render-view-mode)))
        (when rendered (md-mode-show-source))
        (unwind-protect
            (save-excursion
              (md-database--editable)
              (undo-boundary)
              (atomic-change-group
                (goto-char (plist-get edit :start))
                (delete-region (point) (+ (point) (plist-get edit :length)))
                (insert (plist-get edit :prefix))
                (unless (equal (plist-get edit :original)
                               (secure-hash 'sha256 (md-block--source)))
                  (user-error "Cannot restore this exact draft; cancelled")))
              (undo-boundary)
              (md-block-ids-refresh))
          (when rendered (md-mode-render)))))
    (setq md-kanban--undo nil)
    (md-kanban--refresh-now t (cons (plist-get edit :row-id) (plist-get edit :old)))
    (message "Restored %s (unsaved)" (file-name-nondirectory file))))

(defvar-keymap md-kanban--mode-map
  :parent textui-tiles-mode-map
  "RET" #'md-kanban-visit
  "m" #'md-kanban-move
  "e" #'md-kanban-edit
  "U" #'md-kanban-undo
  "g" #'md-kanban-refresh
  "s" #'md-kanban-sort
  "f" #'md-database-filter
  "F" #'md-database-add-filter
  "u" #'md-database-pop-filter
  "c" #'md-database-clear-filter
  "]" #'md-kanban-next-page
  "[" #'md-kanban-previous-page)

(define-derived-mode md-kanban--mode textui-tiles-mode "MD Kanban"
  "Browse Markdown properties as columns of cards."
  (setq-local md-database--filter-renderer #'md-kanban--draw
              tabulated-list-sort-key (list "Note")
              textui-tiles-min-width 27
              header-line-format
              '(:eval (if (< (window-body-width) 76)
                          "  RET open   m move   U undo   q quit"
                        "  RET open   m move   U undo   f/F filter   s sort   [ ] page   g refresh   q quit"))
              tab-line-format '(:eval md-kanban--status))
  (face-remap-add-relative 'textui-tiles-current 'md-kanban-selected))

(defun md-kanban-open (field view &optional scope derive)
  "Display the board for FIELD and table definition VIEW in optional SCOPE.
DERIVE is a value of `md-database--derive'."
  (let ((root (md-block--root))
        (buffer (generate-new-buffer "*MD Kanban*")))
    (pop-to-buffer-same-window buffer)
    (md-kanban--mode)
    (setq-local md-block-directory root default-directory root md-database--scope scope
                md-database--derive derive)
    (when view (md-database--apply-view view))
    (setq md-database--group field)
    (md-notes--request #'md-kanban--refresh-now t)
    buffer))

(provide 'md-kanban)
;;; md-kanban.el ends here
