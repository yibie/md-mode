;;; md-database.el --- Browse and edit note properties -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The database is a projection of ordinary Markdown, not a second store.
;; Only unambiguous single-line front matter fields are writable.  Never
;; reserialize a whole YAML document or silently discard unknown syntax.

;;; Code:

(require 'cl-lib)
(require 'hl-line)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'md-align)
(require 'md-notes)
(require 'md-store)
(require 'md-database-views)
(require 'md-property)

(declare-function md-mode-render "md-mode" ())
(declare-function md-mode-show-source "md-mode" ())

;;;; Tabulated notes

(defvar-local md-database--scope nil "Optional effective property scope.")
(defvar-local md-database--derive nil
  "Optional (FUNCTION . NAMES) to compute the properties NAMES of each row.
FUNCTION takes a store and returns a projection of it.")
(defvar-local md-database--rows nil "Current SQL page, or all Elisp rows.")
(defvar-local md-database--count 0 "Filtered count across all pages.")
(defvar-local md-database--total 0 "Note count before filtering.")
(defvar-local md-database--columns nil "Column names, including computed fields.")
(defvar-local md-database--formats nil "Column formats for the current snapshot.")
(defvar-local md-database--visible nil "Ordered columns, or nil for all fields.")
(defvar-local md-database--view nil "Last saved or loaded definition, if any.")
(defvar-local md-database--view-label nil "Name and unsaved change indicator.")
(defvar-local md-database--status nil "Summary for the view bar.")
(defconst md-database--view-bar
  '("   " (:propertize md-database--view-label face bold) md-database--status)
  "View summary when the tab line is available.")
(defvar-local md-database--filter nil "Optional (COLUMN . QUERY) filter.")
(defvar-local md-database--conditions nil "Indexed conditions, newest first.")
(defvar-local md-database--store nil "Index shared with the relationship views.")
(defvar-local md-database--generation nil "Index revision used by this table.")
(defvar-local md-database--group nil "Field used to partition matching notes.")
(defvar-local md-database--measure nil "Field used for numeric summaries.")
(defvar-local md-database--group-sort '("Group") "Sort key of the group table.")
(defvar-local md-database--summary-total 0 "Matching notes before grouping.")
(defvar-local md-database--detail nil "Drilled (FIELD . VALUE), not a saved filter.")
(defvar-local md-database--return-offset 0 "Group page to revisit after drill-down.")

(defcustom md-database-page-size 200
  "Maximum number of matching notes or groups to render per page.
Filtering and sorting always cover the entire snapshot."
  :type 'natnum
  :group 'md-block)

(defvar-local md-database--numeric nil "Columns with only numeric values.")
(defvar-local md-database--matches [] "All matching rows in display order.")
(defvar-local md-database--offset 0 "First result on the current page.")

(defun md-database--summary-p ()
  "Return non-nil for a summary rather than its underlying notes."
  (and (not md-database--detail) (or md-database--group md-database--measure)))

(defun md-database--value (row key &optional display)
  "Return ROW's column KEY.
For DISPLAY, use a short title and the labels of links."
  (pcase key
    ("Note" (let ((title (if display (md-tag-display-title row) (plist-get row :title))))
              (if (plist-get row :unsupported) (concat "! " title) title)))
    ("Path" (plist-get row :path))
    (_ (let ((value (or (cdr (assoc (substring key 1) (plist-get row :fields))) "")))
         (if display (md-property-plain value) value)))))

(defun md-database--cell (row key)
  "Style ROW's column KEY only when it is displayed."
  (let ((value (md-database--value row key t)))
    (pcase key
      ("Note" (propertize value 'face (if (plist-get row :unsupported)
                                          'warning 'font-lock-function-name-face)))
      ("Path" (propertize value 'face 'shadow))
      (_ value))))

(defun md-database--scaled (format)
  "Return the column FORMAT, widened with the text of this buffer."
  (pcase-let ((`(,name ,width . ,rest) format))
    `(,name ,(ceiling (* width (md-align-scale (md-align-window)))) . ,rest)))

(defun md-database--show-columns ()
  "Project the current layout without changing sort or filter keys."
  ;; Summary widths are computed from the group page, not note properties.
  (unless (md-database--summary-p)
    (setq tabulated-list-format
          (vconcat
           (cl-loop for key in (or md-database--visible md-database--columns)
                    ;; Keep a blank column if the field has temporarily vanished.
                    collect (md-database--scaled
                             (or (assoc key md-database--formats)
                                 (list key (max 6 (+ 2 (string-width key))) t))))))
    (tabulated-list-init-header)))

(defun md-database--layout (keys rows)
  "Build columns from aggregate statistics or in-memory KEYS and ROWS."
  (let* ((stats (md-store-columns md-database--store))
         (fields (md-store-fields md-database--store)))
    (setq md-database--columns
          (if stats (mapcar #'car stats)
            (append '("Note") (mapcar (lambda (key) (concat "·" key)) keys) '("Path")))
          md-database--numeric nil
          md-database--formats
          (cl-loop
           for key in md-database--columns
           for info = (assoc key stats)
           for values = (unless info
                          (if (string-prefix-p "·" key)
                              (hash-table-keys (gethash (substring key 1) fields))
                            (mapcar (lambda (row) (md-database--value row key)) rows)))
           for width = (or (cadr info)
                           (cl-loop for value in values maximize (string-width value)))
           when (if info (nth 2 info)
                  (cl-every (lambda (value)
                              (or (string-empty-p value)
                                  (string-match-p md-store-number-regexp value)))
                            values))
           do (push key md-database--numeric)
           ;; Leave an alignment space after the widest value.  Otherwise
           ;; tabulated-list has nowhere to anchor the next column when a
           ;; CJK font's pixel width differs from its character width.
           collect (list key (min (if (equal key "Note") 32 22)
                                  (max (+ 2 (string-width key)) (1+ (or width 0))
                                       (if (equal key "Note") 16 6)))
                         t :pad-right (if (< (window-body-width) 72) 1 2))))))

(defun md-database--before-p (a b)
  "Compare cached sort keys in A and B, breaking ties by file path."
  (let ((x (car a)) (y (car b)))
    (cond ((equal x y) (string< (md-store-row-id (cdr a))
                                (md-store-row-id (cdr b))))
          ((null x) nil)
          ((null y) t)
          ((numberp x) (< x y))
          (t (string< x y)))))

(defun md-database--ordered (rows)
  "Sort ROWS globally without constructing cells for offscreen pages."
  (let* ((key (car tabulated-list-sort-key))
         (numeric (member key md-database--numeric))
         (pairs (cl-loop for row in rows
                         for value = (md-database--value row key)
                         collect (cons (unless (string-empty-p value)
                                         (if numeric (string-to-number value)
                                           (downcase value)))
                                       row)))
         (sorted (sort pairs #'md-database--before-p)))
    (vconcat (mapcar #'cdr (if (cdr tabulated-list-sort-key)
                               (nreverse sorted) sorted)))))

(defun md-database--matching-rows ()
  "Select rows from the current index, preserving snapshot boundaries."
  (if (not md-database--conditions)
      md-database--rows
    (unless (= md-database--generation (md-store-generation md-database--store))
      (user-error "Index changed; refresh the table with g"))
    (let ((files (md-store-query md-database--store
                                 (cons 'and md-database--conditions)))
          (notes (md-store-notes md-database--store)))
      (mapcar (lambda (file) (gethash file notes)) files))))

(defun md-database--condition-label (condition)
  "Format an indexed CONDITION for the mode line."
  (pcase-let ((`(,op ,key . ,values) condition))
    (pcase op
      ('tag (concat "#" key))
      ('satisfies key)
      ('links (format "%s = [[%s]]" (if (equal key "") "file.links" key) (cadr values)))
      (_ (format "%s %s %s" key (pcase op ('>= "≥") ('<= "≤") (_ op))
                 (car values))))))

;;;; Named views

(defun md-database--definition (name)
  "Capture the current rules under NAME without any result rows."
  (append
   (list :name name
         :columns (vconcat md-database--visible)
         :sort (vector (car tabulated-list-sort-key)
                       (if (cdr tabulated-list-sort-key) "desc" "asc"))
         :filter (if md-database--filter
                     (vector (car md-database--filter) (cdr md-database--filter))
                   [])
         :conditions (vconcat
                      (cl-loop for (op . args) in md-database--conditions
                               collect (vconcat (cons (symbol-name op) args)))))
   (when (or md-database--group md-database--measure)
     (list :summary (vector (or md-database--group "") (or md-database--measure "")
                            (car md-database--group-sort)
                            (if (cdr md-database--group-sort) "desc" "asc"))))))

(defun md-database--view-dirty-p ()
  "Return non-nil when the current named view has unsaved changes."
  (and md-database--view
       (not (equal md-database--view
                   (md-database--definition (plist-get md-database--view :name))))))

(defun md-database--update-status ()
  "Summarize the current rules without querying the index on redisplay."
  (let* ((name (or (plist-get md-database--view :name)
                   (if (or md-database--conditions md-database--filter
                           md-database--group md-database--measure
                           md-database--visible)
                       "Custom" md-database--default-view)))
         (summary (md-database--summary-p))
         (size (max 1 md-database-page-size))
         (matches (if summary md-database--summary-total md-database--count))
         (sort (car tabulated-list-sort-key)))
    (setq mode-name (if summary "Summary" "Notes")
          md-database--view-label (concat (when md-database--scope (concat (capitalize md-database--scope) " · ")) name (when (md-database--view-dirty-p) " *"))
          md-database--status
          (concat (format "    %d/%d" matches md-database--total)
                  (when md-database--detail
                    (format "    %s  ·  b Back" (md-database--group-label
                                                 (cdr md-database--detail))))
                  (when (and summary md-database--group)
                    (format "    By %s (%d)" md-database--group md-database--count))
                  (when (and summary md-database--measure)
                    (format "    Stats: %s" md-database--measure))
                  (when (zerop matches)
                    (cond ((zerop md-database--total) "  No notes")
                          (md-database--detail "  No matching notes in this group")
                          (t "  No matches · c Clear")))
                  (when (> md-database--count size)
                    (format "  [%d–%d]" (1+ md-database--offset)
                            (min md-database--count (+ md-database--offset size))))
                  (unless (or summary (assoc sort (append tabulated-list-format nil)))
                    (format "    Sort: %s %s" sort
                            (if (cdr tabulated-list-sort-key) "desc" "asc")))
                  (when md-database--conditions
                    (concat "    " (mapconcat #'md-database--condition-label
                                              (reverse md-database--conditions) "  ·  ")))
                  (when md-database--filter
                    (format "    %s: %s" (car md-database--filter)
                            (cdr md-database--filter))))))
  (when (equal tab-line-format md-database--view-bar)
    (setq-local mode-line-process
                (cond ((md-database--summary-p)
                       "   RET Notes   b Back   G Group   A Stats   s Sort   V Save")
                      (md-database--detail "   b Summary   RET Visit   e Edit   s Sort")
                      (t "   v Views  V Save  G Group  A Stats  C Columns  F Filter  s Sort"))))
  (force-mode-line-update))

(defun md-database--apply-view (view)
  "Restore validated VIEW rules or reset to the default table."
  (let* ((saved (unless (eq view :default) view))
         (sort (or (plist-get saved :sort) ["Note" "asc"]))
         (filter (plist-get saved :filter))
         (summary (or (plist-get saved :summary) ["" "" "Group" "asc"])))
    (setq tabulated-list-sort-key (cons (aref sort 0) (equal (aref sort 1) "desc"))
          md-database--group (unless (equal "" (aref summary 0)) (aref summary 0))
          md-database--measure (unless (equal "" (aref summary 1)) (aref summary 1))
          md-database--group-sort (cons (aref summary 2) (equal "desc" (aref summary 3)))
          md-database--detail nil
          md-database--visible (append (plist-get saved :columns) nil)
          md-database--conditions (mapcar #'md-database--decode-condition
                                          (plist-get saved :conditions))
          md-database--filter (when (> (length filter) 0)
                                (cons (aref filter 0) (aref filter 1)))
          ;; JSON object members may have been reordered by another editor.
          md-database--view (when saved
                              (md-database--definition (plist-get saved :name))))))

(defun md-database--choose-view (&optional name delete)
  "Look up NAME or prompt for a view, excluding the default for DELETE."
  (let* ((catalog (md-database--catalog))
         (index (nth 2 catalog)))
    (unless name
      (let ((choices (mapcar (lambda (v) (plist-get v :name)) (cadr catalog))))
        (unless delete (push md-database--default-view choices))
        (unless choices (user-error "No saved database views"))
        (setq name (completing-read (if delete "Delete view: " "Open view: ")
                                    choices nil t))))
    (or (and (not delete) (equal name md-database--default-view) :default)
        (and index (gethash name index))
        (user-error "No such database view: %s" name))))

(defun md-database--check-table ()
  "Require a populated database snapshot for the current workspace."
  (unless (and (derived-mode-p 'md-database-mode) md-database--store
               (equal (md-store-root md-database--store) (md-block--root)))
    (user-error "Open the database and wait for its first snapshot")))

;;;###autoload
(defun md-database-save-view (name)
  "Save table rules and visible columns as NAME, confirming replacement.
Only explicit rules are saved, including their literal filter values."
  (interactive
   (progn
     (md-database--check-table)
     (list (read-string "Save view as: " nil nil (plist-get md-database--view :name)))))
  (md-database--check-table)
  (when md-database--scope (user-error "Use scope: in an md-view to save object queries"))
  (when md-database--derive (user-error "Keep this query in its md-view: it computes values"))
  (unless (md-database--view-name-p name)
    (user-error "Choose a nonblank, trimmed name other than All notes"))
  (let* ((views (md-database--read-views))
         (old (seq-find (lambda (view) (equal name (plist-get view :name))) views))
         (new (md-database--definition (substring-no-properties name))))
    (when (or (not old) (yes-or-no-p (format "Replace saved view %s? " name)))
      (md-database--write-views (cons new (remq old views)) views)
      (setq md-database--view new)
      (md-database--update-status)
      (message "Saved database view: %s" name))))

;;;###autoload
(defun md-database-load-view (&optional name)
  "Switch to saved view NAME or choose All notes to reset the table.
Reconcile open drafts and start on the first page of current matches."
  (interactive)
  (md-database--check-table)
  (let ((view (md-database--choose-view name)))
    (md-notes--request (lambda (warm) (md-database--refresh-now warm view)) t)))

;;;###autoload
(defun md-database-delete-view (&optional name)
  "Delete saved view NAME after confirmation, leaving current results intact."
  (interactive)
  (md-database--check-table)
  (let* ((view (md-database--choose-view name t))
         (label (plist-get view :name))
         (views (md-database--read-views)))
    (unless (member view views)
      (user-error "Saved views changed; choose the view again"))
    (when (yes-or-no-p (format "Delete saved view %s? " label))
      (md-database--write-views (remove view views) views)
      (when (equal label (plist-get md-database--view :name))
        (setq md-database--view nil)
        (md-database--update-status))
      (message "Deleted database view: %s" label))))

;;;###autoload
(defun md-database-select-columns (columns)
  "Show COLUMNS in order after Note, or all columns when nil.
Choose Note alone for a title-only table.  Sort and filter keys stay active."
  (interactive
   (progn
     (md-database--check-table)
     (list (completing-read-multiple
            "Columns after Note (comma-separated, empty for all): "
            md-database--columns nil t))))
  (md-database--check-table)
  (md-store-check md-database--store md-database--generation)
  (unless (seq-every-p (lambda (key) (member key md-database--columns)) columns)
    (user-error "Unknown database column"))
  (setq md-database--visible (when columns (seq-uniq (cons "Note" columns))))
  (md-database--show-columns)
  (md-database--page md-database--offset))

;;;; Summary and drill-down

(defun md-database--group-value (row)
  "Return ROW's exact group value, treating absent and empty alike."
  (when md-database--group
    (let ((value (cdr (assoc md-database--group (plist-get row :fields)))))
      (unless (equal value "") value))))

(defun md-database--group-label (value)
  "Return the display label of a group VALUE, never its identity."
  (cond ((not md-database--group) "All matches")
        ((not value) "No value")
        ((equal value "No value") "\"No value\"")
        (t (md-property-plain value))))

(defun md-database--group-before-p (a b)
  "Order group keys A and B ascending, with missing values last."
  (and a (or (not b) (if (numberp a) (< a b) (string< a b)))))

(defun md-database--aggregate (rows)
  "Group all filtered memory ROWS before sorting and slicing the result."
  ;; Match the SQL row order: key, notes, numeric, sum, average, min, max.
  (let ((buckets (make-hash-table :test #'equal))
        (column (cl-position (car md-database--group-sort) md-database--summary-columns
                             :test #'equal))
        (desc (cdr md-database--group-sort)))
    (unless md-database--group (puthash nil (vector nil 0 0 nil nil nil nil) buckets))
    (dolist (row rows)
      (let* ((key (md-database--group-value row))
             (stats (or (gethash key buckets)
                        (puthash key (vector key 0 0 nil nil nil nil) buckets)))
             (raw (and md-database--measure
                       (cdr (assoc md-database--measure (plist-get row :fields))))))
        (cl-incf (aref stats 1))
        (when (and raw (string-match-p md-store-number-regexp raw))
          (let ((n (string-to-number raw)))
            (cl-incf (aref stats 2))
            (aset stats 3 (+ n (or (aref stats 3) 0)))
            (aset stats 5 (min n (or (aref stats 5) n)))
            (aset stats 6 (max n (or (aref stats 6) n)))))))
    (setq md-database--summary-total (length rows))
    (let ((groups (hash-table-values buckets)))
      (dolist (stats groups)
        (when (> (aref stats 2) 0)
          (aset stats 4 (/ (float (aref stats 3)) (aref stats 2)))))
      (vconcat
       (sort groups
             (lambda (a b)
               (let ((x (aref a column)) (y (aref b column)))
                 (cond ((or (equal x y) (and (numberp x) (numberp y) (= x y)))
                        (md-database--group-before-p (aref a 0) (aref b 0)))
                       ((and desc x y) (md-database--group-before-p y x))
                       (t (md-database--group-before-p x y))))))))))

(defun md-database--summary-labels ()
  "Return sortable column names in the current summary."
  (if md-database--measure md-database--summary-columns '("Group" "Notes")))

(defun md-database--summary-entry (values)
  "Format one group from VALUES without coercing missing numbers to zero."
  (let ((key (elt values 0))
        (skipped (- (elt values 1) (elt values 2))))
    (list (cons md-database--group key)
          (vconcat
           (list (propertize (md-database--group-label key)
                             'face (if (or key (not md-database--group))
                                       'font-lock-function-name-face 'shadow)
                             'mouse-face 'highlight
                             'help-echo "RET: show matching notes"))
           (cl-loop for i from 1 to (if md-database--measure 6 1)
                    for n = (elt values i)
                    collect (cond ((and (= i 2) (> skipped 0))
                                   (propertize (number-to-string n) 'face 'warning
                                               'help-echo (format "%d missing or nonnumeric"
                                                                  skipped)))
                                  ((null n) (propertize "—" 'face 'shadow))
                                  ((integerp n) (number-to-string n))
                                  (t (format "%.12g" n))))))))

(defun md-database--query-options ()
  "Return the indexed conditions shared by summaries and note pages."
  (list :query (when md-database--conditions (cons 'and md-database--conditions))
        :filter md-database--filter))

(defun md-database--slice (value offset rows &optional selected)
  "Fetch one VALUE page at OFFSET from SQL or memory ROWS.
Without grouping, return a page of all matches.
If SELECTED is a file name, locate its page instead."
  (let* ((size (max 1 md-database-page-size))
         (sort tabulated-list-sort-key)
         (page
          (when (md-store-db md-database--store)
            (md-store-page
             md-database--store
             (append (md-database--query-options)
                     (list :detail (and md-database--group
                                        (cons md-database--group value))
                           :total md-database--total
                           :sort sort :numeric (member (car sort) md-database--numeric)
                           :size size :offset offset :selected selected)))))
         (ordered
          (unless page
            (md-database--ordered
             (if (not md-database--group) rows
               (cl-loop for row in rows
                        when (equal value (md-database--group-value row))
                        collect row)))))
         (total (if page (car page) (length ordered)))
         (index (and ordered selected
                     (cl-position selected ordered :test #'equal
                                  :key #'md-store-row-id)))
         (start (cond (page (cadr page)) (index (* size (/ index size))) (t offset))))
    (list :value value :offset start :total total
          :rows (if page (vconcat (cddr page))
                  (seq-subseq ordered start (min total (+ start size)))))))

(defun md-database--sql-groups (offset size)
  "Fetch filtered groups from SQL at OFFSET with page SIZE."
  (md-store-summary-page
   md-database--store
   (append (md-database--query-options)
           (list :group md-database--group :measure md-database--measure
                 :offset offset :size size
                 :order (cl-position (car md-database--group-sort)
                                     md-database--summary-columns :test #'equal)
                 :descending (cdr md-database--group-sort)))))

(defun md-database--groups (offset size rows)
  "Group memory ROWS or SQL matches before paging at OFFSET by SIZE.
Return (GROUP-COUNT NOTE-COUNT . GROUPS)."
  (if (md-store-db md-database--store)
      (md-database--sql-groups offset size)
    (let* ((all (md-database--aggregate rows))
           (n (length all)))
      (cl-list* n md-database--summary-total
                (cl-loop for i from offset below (min n (+ offset size))
                         collect (aref all i))))))

(defun md-database--summary-page (offset size)
  "Show up to SIZE groups at OFFSET, counting all matching notes."
  (let* ((page (when (md-store-db md-database--store)
                 (md-database--sql-groups offset size)))
         (count (if page (car page) (length md-database--matches))))
    ;; A group may have disappeared while its notes were being edited.
    (if (and (> offset 0) (>= offset count))
        (md-database--summary-page 0 size)
      (when page (setq md-database--summary-total (cadr page)))
      (setq md-database--count count md-database--offset offset
            tabulated-list-entries
            (mapcar #'md-database--summary-entry
                    (if page (cddr page)
                      (seq-subseq md-database--matches offset (min count (+ offset size)))))
            tabulated-list-format
            (vconcat
             (cl-loop for label in (md-database--summary-labels) for i from 0
                      for widest = (cl-loop for entry in tabulated-list-entries
                                            maximize (string-width (aref (cadr entry) i)))
                      collect (md-database--scaled
                               (list label (if (zerop i)
                                               (max 16 (min 32 (1+ (or widest 0))))
                                             (max 7 (+ 2 (length label)) (or widest 0)))
                                     t :right-align (> i 0) :pad-right 2)))))
      (let ((tabulated-list-sort-key md-database--group-sort))
        (tabulated-list-init-header)))))

(defun md-database--read-field (prompt)
  "Read a field with PROMPT, or nil for an empty selection."
  (md-database--check-table)
  (let ((key (completing-read prompt (md-store-choices md-database--store 'field) nil t)))
    (unless (string-empty-p key) key)))

(defun md-database--summarize (group measure)
  "Apply GROUP and MEASURE without changing note filters or sort order."
  (md-database--check-table)
  (md-store-check md-database--store md-database--generation)
  (unless (and (or (null group) (md-database--view-key-p group))
               (or (null measure) (md-database--view-key-p measure)))
    (user-error "Invalid summary property"))
  (setq md-database--group group md-database--measure measure md-database--detail nil)
  (unless (and (or group measure)
               (member (car md-database--group-sort) (md-database--summary-labels)))
    (setq md-database--group-sort '("Group")))
  (md-database--show-columns)
  (md-database--draw)
  (goto-char (point-min)))

;;;###autoload
(defun md-database-group-by (field)
  "Group all matches by FIELD, or clear grouping when FIELD is nil."
  (interactive (list (unless current-prefix-arg
                       (md-database--read-field "Group by (empty clears): "))))
  (md-database--summarize field md-database--measure))

;;;###autoload
(defun md-database-statistics (field)
  "Summarize numeric values of FIELD per group, or clear statistics with nil."
  (interactive (list (unless current-prefix-arg
                       (md-database--read-field "Numeric field (empty clears): "))))
  (md-database--summarize md-database--group field))

;;;###autoload
(defun md-database-back ()
  "Return from group details to the summary, or from the summary to notes."
  (interactive)
  (md-database--check-table)
  (md-store-check md-database--store md-database--generation)
  (cond
   (md-database--detail
    (let ((id md-database--detail))
      (setq md-database--detail nil)
      (md-database--draw nil md-database--return-offset)
      (goto-char (point-min))
      (when-let* ((i (cl-position id tabulated-list-entries :key #'car :test #'equal)))
        (forward-line i))))
   ((md-database--summary-p) (md-database--summarize nil nil))
   (t (user-error "Not in a group or summary"))))

;;;; Filter, sort and render the current view

(defun md-database--page (offset &optional selected)
  "Render the page at OFFSET, retaining SELECTED if present."
  (md-store-check md-database--store md-database--generation)
  (let ((size (max 1 md-database-page-size)))
    (if (md-database--summary-p)
        (md-database--summary-page offset size)
      (md-database--note-page offset size selected)))
  (md-database--update-status)
  ;; The entire result has already been sorted, including numeric values.
  (let (tabulated-list-sort-key) (tabulated-list-print t)))

(defun md-database--rescale ()
  "Fit the current page to a new font or text scale.
Keep the old layout while the index is changing; its refresh redraws."
  (when md-database--store
    (ignore-error user-error
      (md-database--show-columns)
      (md-database--page md-database--offset))))

(defun md-database--note-page (offset size selected)
  "Prepare SIZE notes at OFFSET or the page containing SELECTED."
  (let* ((page (when (md-store-db md-database--store)
                 (md-store-page
                  md-database--store
                  (list :query (when md-database--conditions
                                 (cons 'and md-database--conditions))
                        :filter md-database--filter :detail md-database--detail
                        :sort tabulated-list-sort-key
                        :numeric (member (car tabulated-list-sort-key) md-database--numeric)
                        :size size :offset offset :selected selected :total md-database--total))))
         (total (if page (car page) (length md-database--matches)))
         (offset (if page (cadr page) offset))
         (end (min total (+ offset size))))
    (unless (and (>= offset 0) (or (zerop offset) (< offset total)))
      (user-error "No more results in this direction"))
    (when page (setq md-database--rows (cddr page)))
    (setq md-database--offset offset
          md-database--count total
          tabulated-list-entries
          (cl-loop for row in (if page md-database--rows
                                (append (seq-subseq md-database--matches offset end) nil))
                   collect (list (md-store-row-id row)
                                 (vconcat
                                  (mapcar (lambda (key) (md-database--cell row key))
                                          (or md-database--visible md-database--columns))))))))

(defun md-database-next-page (&optional count)
  "Move forward COUNT result pages."
  (interactive "p")
  (let ((offset (+ md-database--offset (* (or count 1) (max 1 md-database-page-size)))))
    (unless (or (zerop offset) (< 0 offset md-database--count))
      (user-error "No more results in this direction"))
    (md-database--page offset))
  (goto-char (point-min)))

(defun md-database-previous-page (&optional count)
  "Move backward COUNT result pages."
  (interactive "p")
  (md-database-next-page (- (or count 1))))

(defun md-database--filtered-rows ()
  "Return the in-memory rows satisfying both kinds of filter."
  (let ((case-fold-search t)
        (rows (md-database--matching-rows))
        (filter md-database--filter))
    (if (not filter) rows
      (let ((regexp (regexp-quote (cdr filter))))
        (cl-loop for row in rows
                 when (string-match-p regexp (md-database--value row (car filter)))
                 collect row)))))

(defun md-database--draw (&optional retain group-offset)
  "Filter and sort, optionally RETAIN the note or restore GROUP-OFFSET."
  (md-store-check md-database--store md-database--generation)
  (let ((case-fold-search t)
        (gc-cons-threshold (max gc-cons-threshold (* 16 1024 1024)))
        (selected (and retain (not (md-database--summary-p)) (tabulated-list-get-id)))
        (offset (or group-offset 0)))
    (unless (md-store-db md-database--store)
      (let ((rows (md-database--filtered-rows)))
        (when (car md-database--detail)
          (setq rows (cl-loop for row in rows
                              when (equal (md-database--group-value row)
                                          (cdr md-database--detail))
                              collect row)))
        (setq md-database--matches (if (md-database--summary-p)
                                       (md-database--aggregate rows)
                                     (md-database--ordered rows)))
        (when-let* ((file selected)
                    (i (cl-position file md-database--matches :test #'equal
                                    :key #'md-store-row-id))
                    (size (max 1 md-database-page-size)))
          (setq offset (* size (/ i size))))))
    (md-database--page offset selected)))

(defun md-database-refresh (&optional warm)
  "Update the table, reusing the directory inventory when WARM."
  (interactive)
  (md-notes--request #'md-database--refresh-now warm))

(defun md-database--snapshot (warm &optional reuse)
  "Acquire a WARM or fully checked inventory, allowing REUSE of column stats."
  (let* ((base (md-store-sync (not warm)))
         (scoped (if md-database--scope (md-property-projection base md-database--scope) base))
         (store (if md-database--derive (funcall (car md-database--derive) scoped) scoped))
         (same (and (eq md-database--store store)
                    (eql md-database--generation (md-store-generation store)))))
    (unless (and same reuse)
      (let ((keys (sort (hash-table-keys (md-store-fields store)) #'string<)))
        (setq md-database--store store
              md-database--generation (md-store-generation store)
              md-database--total (md-store-count store)
              md-database--rows (unless (md-store-db store)
                                  (hash-table-values (md-store-notes store))))
        (md-database--layout (remove "title" keys) md-database--rows)))))

(defun md-database--refresh-now (warm &optional view)
  "Redraw the table, reusing a WARM inventory and optionally switching VIEW."
  (md-database--snapshot warm view)
  (when view (md-database--apply-view view))
  (md-database--show-columns)
  (md-database--draw (not view))
  (when view (goto-char (point-min))))

(defun md-database--check-stored (key)
  "Refuse to write the property KEY if this view computes it."
  (when (member key (cdr md-database--derive))
    (user-error "%s is computed by the query" key)))

(defun md-database--read-condition ()
  "Prompt for an indexed condition, offering actual field values."
  (let* ((ops '(("=" . =) (">=" . >=) ("<=" . <=) (">" . >) ("<" . <)
                ("Has tag" . tag)))
         (op (cdr (assoc (completing-read "Match: " ops nil t) ops)))
         (fields (unless (eq op 'tag) (md-store-choices md-database--store 'field))))
    (if (eq op 'tag)
        (let ((tags (md-store-choices md-database--store 'tag)))
          (unless tags (user-error "No tags indexed"))
          (list op (completing-read "Tag: " tags nil t)))
      (unless fields (user-error "No properties indexed"))
      (let ((key (completing-read "Field: " fields nil t)))
        (list op key (if (eq op '=)
                         (completing-read "Equals: " (md-store-choices md-database--store 'value key) nil t)
                       (read-number "Number: ")))))))

(defvar-local md-database--filter-renderer #'md-database--draw
  "Function to redraw the current projection after changing filters.")

(defun md-database-add-filter (operator key &optional value)
  "Add an AND condition with OPERATOR, field KEY and VALUE.
For the tag operator, KEY is the tag itself."
  (interactive (md-database--read-condition))
  (let ((previous md-database--conditions))
    (push (if (eq operator 'tag) (list operator key)
            (list operator key value))
          md-database--conditions)
    (condition-case err
        (funcall md-database--filter-renderer)
      (user-error (setq md-database--conditions previous)
                  (signal (car err) (cdr err))))))

(defun md-database-pop-filter ()
  "Remove the most recent indexed condition."
  (interactive)
  (pop md-database--conditions)
  (funcall md-database--filter-renderer))

(defun md-database-filter (column query)
  "Filter COLUMN by literal QUERY.  An empty query clears the filter."
  (interactive (list (completing-read "Filter column: " md-database--columns nil t)
                     (read-string "Contains (empty clears): ")))
  (setq md-database--filter (unless (string-empty-p query) (cons column query)))
  (funcall md-database--filter-renderer))

(defun md-database-clear-filter ()
  "Clear all filters, keeping the current grouping and drill-down."
  (interactive)
  (setq md-database--filter nil md-database--conditions nil)
  (funcall md-database--filter-renderer))

(defun md-database-sort (column)
  "Sort by COLUMN; select it again to reverse the direction."
  (interactive (list (completing-read "Sort by: "
                                      (if (md-database--summary-p)
                                          (md-database--summary-labels)
                                        md-database--columns)
                                      nil t)))
  (md-store-check md-database--store md-database--generation)
  (let* ((summary (md-database--summary-p))
         (old (if summary md-database--group-sort tabulated-list-sort-key))
         (new (cons column (and (equal column (car old)) (not (cdr old))))))
    (unless (member column (if summary (md-database--summary-labels) md-database--columns))
      (user-error "No such column"))
    (if summary (setq md-database--group-sort new)
      (setq tabulated-list-sort-key new)
      (tabulated-list-init-header)))
  (md-database--draw))

(defun md-database--sort-click (event)
  "Sort every page by the column clicked in EVENT."
  (interactive "e")
  (let* ((pos (event-start event)) (part (posn-string pos)))
    (with-current-buffer (window-buffer (posn-window pos))
      (md-database-sort (get-text-property (if part (cdr part) (posn-point pos))
                                           'tabulated-list-column-name (car part))))))

(defun md-database--sort-at-point ()
  "Sort every page by the column at point."
  (interactive)
  (md-database-sort (get-text-property (point) 'tabulated-list-column-name)))

(defun md-database--current ()
  "Return the current row, or report the absence of one."
  (when (md-database--summary-p)
    (user-error "Open a group with RET before editing a note"))
  (or (cl-find (tabulated-list-get-id) md-database--rows :test #'equal
               :key #'md-store-row-id)
      (user-error "No note on this line")))

(defun md-database-open ()
  "Show the notes behind a group, or visit the selected note."
  (interactive)
  (if (not (md-database--summary-p))
      (let ((row (md-database--current)))
        (md-notes--visit (plist-get row :file) (plist-get row :digest)
                         (when (plist-get row :position) (max 1 (plist-get row :position)))))
    (md-store-check md-database--store md-database--generation)
    (setq md-database--detail (or (tabulated-list-get-id) (user-error "No group here"))
          md-database--return-offset md-database--offset)
    (md-database--show-columns)
    (md-database--draw)
    (goto-char (point-min))))

(defun md-database--open-row (event)
  "Visit the row clicked in EVENT."
  (interactive "e")
  (mouse-set-point event)
  (md-database-open))

(defun md-database-edit-row (row remove)
  "Edit one property on checked ROW, or REMOVE a local field."
  (let* ((file (plist-get row :file))
         (object (plist-get row :object))
         (digest (plist-get row :digest)))
    (when (plist-get row :unsupported)
      (user-error "Ambiguous fields; open the source to edit directly"))
    (if object
        (let* ((store (md-store-sync))
               (fields (if remove (plist-get object :fields)
                         (delete-dups
                          (append (mapcar (lambda (c) (plist-get c :key)) (plist-get row :cells))
                                  (md-store-property-choices store)))))
               (key (completing-read "Property: " fields nil remove)))
          (md-property-edit object store key remove (plist-get row :cells)))
      (let ((values (with-current-buffer (md-notes--buffer file digest)
                      (md-database--prompt remove))))
        (with-current-buffer (md-notes--buffer file digest)
          (apply #'md-notes-set-property values))))
    (message "Updated %s in memory; save the note to persist" (file-name-nondirectory file))))

(defun md-database-edit (remove)
  "Edit a property on this row, or REMOVE with a prefix."
  (interactive "P")
  (md-store-check md-database--store md-database--generation)
  (md-database-edit-row (md-database--current) remove)
  (md-database-refresh t))

(defvar-keymap md-database-mode-map
  :doc "Navigate and edit Markdown property rows."
  :parent tabulated-list-mode-map
  "RET" #'md-database-open
  "<mouse-1>" #'md-database--open-row
  "<remap> <tabulated-list-col-sort>" #'md-database--sort-click
  "<remap> <tabulated-list-sort>" #'md-database--sort-at-point
  "]" #'md-database-next-page
  "[" #'md-database-previous-page
  "e" #'md-database-edit
  "f" #'md-database-filter
  "F" #'md-database-add-filter
  "u" #'md-database-pop-filter
  "c" #'md-database-clear-filter
  "s" #'md-database-sort
  "K" #'md-notes-kanban
  "G" #'md-database-group-by
  "A" #'md-database-statistics
  "b" #'md-database-back
  "C" #'md-database-select-columns
  "V" #'md-database-save-view
  "v" #'md-database-load-view
  "D" #'md-database-delete-view
  "g" #'md-database-refresh)

(define-derived-mode md-database-mode tabulated-list-mode "MD Database"
  "Browse note properties.  Use V to save rules and v to switch views.
Use G to group, A to summarize, RET to inspect a group and b to return."
  (setq tabulated-list-padding 2
        tabulated-list-printer #'md-align-print-entry)
  (setq-local tabulated-list-sort-key (list "Note"))
  (add-hook 'text-scale-mode-hook #'md-database--rescale nil t)
  (add-hook 'buffer-face-mode-hook #'md-database--rescale nil t)
  (setq-local line-spacing 0.24)
  (if tab-line-format
      (setq-local mode-line-process md-database--view-bar)
    (setq-local tab-line-format md-database--view-bar))
  (hl-line-mode 1))

;;;###autoload
(defun md-notes-database (&optional choose)
  "Browse properties in the configured workspace as a live table.
With a prefix argument CHOOSE, select a saved view before opening."
  (interactive "P")
  (let* ((root (md-block--root))
         (view (and choose (md-database--choose-view)))
         (buffer (md-notes--view-buffer "*MD Database*" 'md-database-mode)))
    (with-current-buffer buffer
      (md-database-mode)
      (let ((inhibit-read-only t)) (erase-buffer))
      (setq-local md-notes-directory root default-directory root)
      (when view (md-database--apply-view view))
      (md-database-refresh t))
    (pop-to-buffer-same-window buffer)))

;;;###autoload
(defun md-property-database (scope)
  "Browse effective properties in SCOPE, including defaults and inheritance."
  (interactive (list (completing-read "Property scope: " md-property-scopes nil t)))
  (unless (member scope md-property-scopes) (user-error "Unknown scope: %s" scope))
  (let ((root (md-block--root))
        (buffer (generate-new-buffer "*MD Objects*")))
    (pop-to-buffer-same-window buffer)
    (md-database-mode)
    (setq-local md-notes-directory root default-directory root md-database--scope scope)
    (md-database-refresh t)))

;;;###autoload
(defun md-tag-find (path)
  "Browse objects tagged with PATH or one of its descendants.
Use a separate filtered table to preserve existing database filters."
  (interactive
   (let* ((store (md-store-sync))
          (choices (md-store-choices store 'tag)))
     (list (completing-read "Tag path: " choices nil nil nil nil
                            (get-char-property (point) 'md-tag-path)))))
  (setq path (string-remove-prefix "#" path))
  (unless (md-tag-valid-p path) (user-error "Invalid tag path: %s" path))
  (let ((root (md-block--root))
        (buffer (generate-new-buffer (format "*MD Tag: #%s*" path))))
    (pop-to-buffer-same-window buffer)
    (md-database-mode)
    (setq-local md-notes-directory root default-directory root
                md-database--scope "objects"
                md-database--conditions (list (list 'tag path)))
    (md-database-refresh t)
    buffer))

(autoload 'md-kanban-open "md-kanban")

;;;###autoload
(defun md-notes-kanban (&optional field)
  "Open a board grouped by FIELD, inheriting database rules when present.
Use K in a grouped table or choose a simple Markdown property."
  (interactive)
  (unless (require 'textui-tiles nil t)
    (user-error "Kanban needs TextUI with textui-tiles on the load path"))
  (let* ((table (derived-mode-p 'md-database-mode))
         (view (when table
                 (md-database--check-table)
                 (md-database--definition "Kanban")))
         (key (or field (and table md-database--group)
                  (completing-read "Group cards by property: "
                                   (when table (md-store-choices md-database--store 'field))
                                   nil nil nil nil "status"))))
    (unless (md-database--view-key-p key)
      (user-error "Choose a simple property name"))
    (md-kanban-open key view md-database--scope md-database--derive)))

(provide 'md-database)
;;; md-database.el ends here
