;;; md-view-query.el --- Data-only inline view declarations -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Parse a deliberately small line grammar into the database's validated
;; rules.  Never pass note text to a Lisp reader, a shell or an SQL parser.
;;
;; Simple conditions become indexed rules of the database.  All others, and
;; formulas that decide which rows appear or in which order, are computed
;; for each row first, see `md-view--derive'.  The database then filters,
;; sorts and groups that projection like any other.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'md-database)
(require 'md-view-expr)

(defcustom md-view-row-limit 8
  "Default number of rows or cards to preview, between 1 and 50."
  :type '(integer :tag "Rows (1–50)")
  :group 'md-block)

(defun md-view--options (text)
  "Return checked option pairs from TEXT in source order."
  (when (> (length text) 8192) (user-error "View declaration exceeds 8192 characters"))
  (let ((case-fold-search nil) options)
    (dolist (line (split-string text "\n" t "[ \t]+"))
      (unless (string-match "\\`\\([a-z-]+\\):[ \t]*\\(.+\\)\\'" line)
        (user-error "Expected key: value"))
      (let ((key (match-string 1 line))
            (value (match-string 2 line)))
        (unless (member key '("view" "type" "tags" "where" "columns" "sort"
                              "limit" "group-by" "measure" "formula" "scope"
                              "totals" "image"))
          (user-error "Unknown view option: %s" key))
        (when (and (assoc key options) (not (member key '("where" "formula"))))
          (user-error "Duplicate option: %s" key))
        (unless (and (md-database--view-text-p value) (not (string-blank-p value)))
          (user-error "Invalid value for %s" key))
        (push (cons key value) options)))
    (unless (<= 1 (length options) 40) (user-error "Use 1–40 view options"))
    (nreverse options)))

(defun md-view--field (key)
  "Return validated property KEY."
  (unless (md-database--view-key-p key) (user-error "Invalid field: %s" key))
  key)

(defun md-view--column (name)
  "Translate NAME into a database column."
  (pcase name
    ((or "title" "Note") "Note")
    ((or "path" "Path") "Path")
    (_ (concat "·" (md-view--field (string-remove-prefix "·" name))))))

(defun md-view--formulas (options context host)
  "Collect uniquely named formulas from OPTIONS using CONTEXT and HOST."
  (let (forms)
    (pcase-dolist (`(,key . ,value) options)
      (when (equal key "formula")
        (unless (string-match (concat "\\`\\(" md-store-key-regexp "\\) *= *\\(.+\\)\\'") value)
          (user-error "Expected formula: name = expression"))
        (let ((name (match-string 1 value)) (expr (match-string 2 value)))
          (when (or (assoc name forms)
                    (member name '("title" "path" "tags" "Note" "Path")))
            (user-error "Reserved or duplicate formula name: %s" name))
          (push (cons name (md-view-expr-parse expr nil context host)) forms))))
    (nreverse forms)))

(defun md-view--rules (tree forms)
  "Return the database conditions equivalent to TREE, or nil.
These have to be indexed, so the properties cannot come from FORMS."
  (cl-flet ((stored-p (key) (not (or (assoc key forms) (member key '("title" "path"))))))
    (pcase tree
      (`(and ,x ,y)
       (when-let* ((a (md-view--rules x forms)) (b (md-view--rules y forms)))
         (append a b)))
      (`(= (field ,(and key (pred stored-p))) (text ,value)) (list (vector "=" key value)))
      (`(has (field "tags") (text ,tag))
       (when (md-tag-valid-p (string-remove-prefix "#" tag))
         (list (vector "tag" (string-remove-prefix "#" tag)))))
      (`(links ,(and key (pred stored-p)) ,target ,label)
       (list (vector "links" key target label)))
      (`(,(and op (or '< '<= '> '>=)) (field ,(and key (pred stored-p))) ,limit)
       (when-let* ((number (md-view-expr-number
                            (if (eq (car-safe limit) 'text) (cadr limit) limit))))
         (list (vector (symbol-name op) key number)))))))

(defun md-view--ordered-name (option expression)
  "Return (NAME . DIRECTION) from the EXPRESSION of the sorting OPTION."
  (unless (string-match "\\`\\([^ ]+\\)\\(?: +\\(asc\\|desc\\)\\)?\\'" expression)
    (user-error "Expected %s: field [asc|desc]" option))
  (cons (match-string 1 expression) (or (match-string 2 expression) "asc")))

(defconst md-view--totals
  '("sum" "average" "median" "min" "max" "range" "count" "empty" "unique" "checked")
  "Functions for the totals: option.")

(defun md-view--parse-totals (text columns)
  "Return an alist from COLUMNS to their functions in the totals option TEXT."
  (let (totals)
    (dolist (part (split-string text "," nil " *"))
      (unless (and (string-match "\\`\\([^ ]+\\) +\\([a-z]+\\)\\'" part)
                   (member (match-string 2 part) md-view--totals))
        (user-error "Expected totals: field %s" (string-join md-view--totals "|")))
      (let ((column (md-view--column (match-string 1 part))) (function (match-string 2 part)))
        (unless (member column columns)
          (user-error "Add %s to columns to show its total" (match-string 1 part)))
        (when (assoc column totals)
          (user-error "Use one total for each column"))
        (push (cons column function) totals)))
    (nreverse totals)))

(defun md-view--parse (text context &optional host)
  "Resolve TEXT and host CONTEXT to a presentation and checked database rules.
HOST describes the current note, see `md-view-expr-parse'."
  (let* ((case-fold-search nil)
         (options (md-view--options text))
         (option (lambda (key) (cdr (assoc key options))))
         (name (funcall option "view"))
         (scope (funcall option "scope"))
         (base (when name
                 (unless (md-database--view-name-p name)
                   (user-error "Use a saved view name"))
                 (md-database--choose-view name)))
         (summary (plist-get base :summary))
         (by (when-let* ((value (funcall option "group-by")))
               (md-view--ordered-name "group-by" value)))
         (group (or (car by)
                    (and summary (not (equal "" (aref summary 0))) (aref summary 0))))
         (measure (or (funcall option "measure")
                      (and summary (not (equal "" (aref summary 1))) (aref summary 1))))
         (type (or (funcall option "type") (if (or group measure) "summary" "table")))
         (listing (member type '("table" "list" "cards")))
         (limit (or (funcall option "limit") (number-to-string md-view-row-limit)))
         (order (when-let* ((value (funcall option "sort")))
                  (md-view--ordered-name "sort" value)))
         (sort (if order (vector (md-view--column (car order)) (cdr order))
                 (or (plist-get base :sort) ["Note" "asc"])))
         (columns (funcall option "columns"))
         (image (when-let* ((value (funcall option "image"))) (md-view--column value)))
         (forms (md-view--formulas options context host))
         (projection (if columns
                         (mapcar #'md-view--column (split-string columns "," nil " *"))
                       (append (plist-get base :columns) nil)))
         (projected (or projection (and forms '("Note"))))
         (shown (append projected
                        (cl-loop for (label . _) in forms
                                 for col = (concat "·" label)
                                 unless (member col projected) collect col)))
         (totals (when-let* ((value (funcall option "totals")))
                   (md-view--parse-totals value shown)))
         (conditions (append (plist-get base :conditions) nil))
         tests names)
    (when (and scope (not (member scope md-property-scopes)))
      (user-error "Unknown property scope: %s" scope))
    (unless (or listing (member type '("kanban" "summary")))
      (user-error "Unknown view type: %s" type))
    (unless (and (string-match-p "\\`[1-9][0-9]?\\'" limit) (<= (string-to-number limit) 50))
      (user-error "Use a limit from 1 to 50"))
    (when (and (equal type "kanban") (not group)) (user-error "Kanban requires group-by"))
    (when (and (not (equal type "summary")) (assoc "measure" options))
      (user-error "Use summary for measures"))
    (when (and (equal type "summary") (not (or group measure)))
      (user-error "Summary requires group-by or measure"))
    (when (and (equal type "summary") (or columns order totals))
      (user-error "Summary uses aggregate columns and group order"))
    (when (and totals (not listing)) (user-error "Use totals with a table, list or cards"))
    (when (and image (not (equal type "cards"))) (user-error "Use image with cards"))
    (when (or (> (length projection) 32)
              (/= (length (seq-uniq projection)) (length projection)))
      (user-error "Use up to 32 distinct columns"))
    ;; A saved group turns into a summary, but does not split a table.
    (when (and listing (not by)) (setq group nil))
    (when group (md-view--field group))
    (when measure (md-view--field measure))
    (pcase-dolist (`(,key . ,value) options)
      (pcase key
        ("tags"
         (dolist (tag (split-string value "," nil " *"))
           (unless (md-tag-valid-p (string-remove-prefix "#" tag))
             (user-error "Invalid tag: %s" tag))
           (push (vector "tag" (string-remove-prefix "#" tag)) conditions)))
        ("where"
         (let* ((tree (md-view-expr-parse value t context host))
                (rules (md-view--rules tree forms)))
           (setq names (append names (md-view-expr-fields tree)))
           (if rules (dolist (rule rules) (push rule conditions))
             (push (cons value tree) tests)
             (push (vector "satisfies" value) conditions))))))
    (when (> (length conditions) 64) (user-error "Too many filters"))
    (let* ((used (append (list (aref sort 0) image) (mapcar #'car totals)
                         (and group (list (concat "·" group)))
                         (and measure (list (concat "·" measure)))))
           (keys (cl-loop for col in (delete-dups (append used (copy-sequence shown)))
                          when (and col (string-prefix-p "·" col)) collect (substring col 1))))
      ;; The fields of a file are formulas that need no declaration.
      (dolist (key keys)
        (when (and (string-prefix-p "file." key) (not (assoc key forms)))
          (setq forms (nconc forms (list (cons key (list 'file (substring key 5))))))))
      (setq names (seq-remove
                   (lambda (key) (or (assoc key forms) (member key '("title" "path" "tags"))))
                   (delete-dups
                    (append names (seq-remove (lambda (key) (assoc key forms)) keys)
                            (mapcan (lambda (form) (md-view-expr-fields (cdr form))) forms)))))
      (let ((rules (list :name (or name (capitalize type))
                         :columns (if shown (vconcat (cons "Note" (remove "Note" shown))) [])
                         :filter (or (plist-get base :filter) [])
                         :conditions (vconcat conditions)
                         :sort sort)))
        (when (or group (equal type "summary"))
          (setq rules
                (plist-put rules :summary
                           (vector (or group "") (or (and (not listing) measure) "")
                                   (if (and summary (not by) (not listing))
                                       (aref summary 2) "Group")
                                   (cond (by (cdr by))
                                         ((and summary (not listing)) (aref summary 3))
                                         (t "asc"))))))
        (md-database--validate-view rules)
        (list :type type :scope scope :limit (string-to-number limit) :rules rules :base base
              :columns shown :forms forms :tests (nreverse tests) :totals totals :image image
              :names names
              ;; Compute the cells of a page only, unless all rows matter.
              :derive (and (or tests
                               (seq-some (lambda (col)
                                           (and col (string-prefix-p "·" col)
                                                (assoc (substring col 1) forms)))
                                         used)
                               (seq-some (lambda (form) (md-view-expr-index-p (cdr form)))
                                         forms))
                           t))))))

;;;; Computed rows

(defun md-view--compute (forms row)
  "Return the fields of ROW with the values of FORMS in front.
A formula can use those before it."
  (let ((row (copy-sequence row)))
    (pcase-dolist (`(,name . ,tree) forms)
      (let ((value (md-view-expr-value tree row))
            (fields (plist-get row :fields)))
        (plist-put row :fields
                   (cons (cons name value)
                         (if (assoc name fields)
                             (cl-remove name fields :key #'car :test #'equal)
                           fields)))))
    (plist-get row :fields)))

(defun md-view--derive (store forms tests &optional query)
  "Project the rows of STORE matching QUERY, with FORMS as properties.
Record which of the TESTS, an alist from labels to conditions, hold."
  (let ((forms (cl-loop for (name . tree) in forms
                        collect (cons name (md-view-expr-bind tree store))))
        (tests (cl-loop for (label . tree) in tests
                        collect (cons label (md-view-expr-bind tree store)))))
    (md-store-project
     store
     (mapcar
      (lambda (row)
        (let* ((fields (md-view--compute forms row))
               (row (append (list :fields fields :blocks nil :links nil) row)))
          (append (list :passes (cl-loop for (label . tree) in tests
                                         when (md-view-expr-true-p tree row) collect label)
                        :fields (cl-loop for (name . value) in fields
                                         for text = (md-view-expr-text value)
                                         when text collect (cons name text)))
                  row)))
      (md-store-rows store (list :query query))))))

(cl-defstruct (md-view--model (:constructor md-view--make-model))
              "One reading buffer's immutable query inputs and bounded result cache."
              store generation rows columns numeric
              (cache (make-hash-table :test #'equal)))

(defun md-view--model (store)
  "Prepare column types once for STORE."
  (with-temp-buffer
    (let ((rows (unless (md-store-db store) (hash-table-values (md-store-notes store)))))
      (setq md-database--store store)
      (md-database--layout
       (remove "title" (sort (hash-table-keys (md-store-fields store)) #'string<)) rows)
      (md-view--make-model :store store :generation (md-store-generation store)
                           :rows rows :columns md-database--columns
                           :numeric md-database--numeric))))

(defun md-view--deriver (spec)
  "Return the value of `md-database--derive' for the full view of SPEC, or nil.
It keeps the rows that a condition excludes, so that removing the
condition brings them back."
  (let ((forms (plist-get spec :forms)) (tests (plist-get spec :tests)))
    (when (or forms tests)
      (cons (lambda (store) (md-view--derive store forms tests)) (mapcar #'car forms)))))

(defun md-view--cells (row columns forms derived)
  "Format ROW's COLUMNS, retaining the row's jump target.
Compute FORMS unless the row already contains them, as in a DERIVED one."
  (let ((all (if (or derived (not forms)) row
               (append (list :fields
                             (mapcar (lambda (field)
                                       (cons (car field) (md-view-expr-text (cdr field))))
                                     (md-view--compute forms row)))
                       row))))
    (list :file (plist-get row :file) :digest (plist-get row :digest)
          :position (plist-get row :position) :source-row row
          :cells
          (cl-loop for col in columns
                   for value = (md-database--value all col t)
                   collect (if (and (string-empty-p value) (string-prefix-p "·" col)
                                    (assoc (substring col 1) forms))
                               "—" value)))))

(defun md-view--board (rows format limit)
  "Read at most LIMIT cards from ROWS and pass each to FORMAT."
  (let* ((groups (md-database--groups 0 (min 3 limit) rows))
         (remaining limit)
         (lanes
          (cl-loop for tail on (cddr groups)
                   for key = (elt (car tail) 0)
                   for md-database-page-size = (/ remaining (length tail))
                   for lane = (md-database--slice key 0 rows)
                   for items = (plist-get lane :rows)
                   do (cl-decf remaining (length items))
                   collect (list :title (md-database--group-label key)
                                 :count (plist-get lane :total)
                                 :rows (mapcar format items)))))
    (list :total (cadr groups) :shown (- limit remaining) :lanes lanes)))

(defun md-view--total (function column rows)
  "Apply the total FUNCTION to COLUMN of ROWS and return a short text."
  (let* ((values (delete "" (mapcar (lambda (row) (md-database--value row column)) rows)))
         (numbers (delq nil (mapcar #'md-view-expr-number values)))
         (extreme (lambda (op) (md-view-expr--extreme op (or numbers values))))
         (result
          (pcase function
            ("count" (length values))
            ("empty" (- (length rows) (length values)))
            ("unique" (length (delete-dups (mapcan (lambda (v) (md-property-split nil v))
                                                   values))))
            ("checked" (cl-count "true" values :test #'equal))
            ("min" (funcall extreme #'<))
            ("max" (funcall extreme #'>))
            ("range" (md-view-expr--arithmetic '- (funcall extreme #'>) (funcall extreme #'<)))
            ((guard (null numbers)) nil)
            ("sum" (apply #'+ numbers))
            ("average" (/ (float (apply #'+ numbers)) (length numbers)))
            ("median" (let* ((sorted (sort (copy-sequence numbers) #'<))
                             (n (length sorted)))
                        (/ (+ (nth (/ (1- n) 2) sorted) (nth (/ n 2) sorted)) 2.0))))))
    (concat function " "
            (or (md-view-expr-text (if (floatp result) (/ (fround (* result 100.0)) 100.0) result))
                "—"))))

(defun md-view--total-cells (totals columns rows)
  "Return the footer cells of COLUMNS for ROWS according to TOTALS, or nil."
  (when totals
    (cl-loop for col in columns
             for function = (cdr (assoc col totals))
             collect (if function (md-view--total function col rows) ""))))

(defun md-view--sections (rows all format spec limit)
  "Split ROWS into groups with at most LIMIT rows in total.
Pass each row to FORMAT.  ALL contains every matching row for the totals
in SPEC.  Later groups keep only their size."
  (let* ((columns (plist-get spec :columns))
         (groups (md-database--groups 0 50 rows))
         (members (when (plist-get spec :totals)
                    (seq-group-by #'md-database--group-value all)))
         (remaining limit))
    (list :total (cadr groups) :more (- (car groups) (length (cddr groups)))
          :sections
          (cl-loop for group in (cddr groups)
                   for key = (elt group 0)
                   for items = (when (> remaining 0)
                                 (let ((md-database-page-size remaining))
                                   (plist-get (md-database--slice key 0 rows) :rows)))
                   do (cl-decf remaining (length items))
                   collect (list :title (md-database--group-label key)
                                 :group (cons md-database--group key)
                                 :count (elt group 1)
                                 :rows (mapcar format items)
                                 :totals (md-view--total-cells
                                          (plist-get spec :totals) columns
                                          (cdr (assoc key members)))))
          :shown (- limit remaining))))

(defun md-view--listing (rows format spec columns limit)
  "Return the first LIMIT of ROWS for the table, list or cards of SPEC.
Pass each row to FORMAT and label its COLUMNS."
  (let* ((totals (plist-get spec :totals))
         (all (when totals
                (or rows
                    (and (md-store-db md-database--store)
                         (md-store-rows md-database--store (md-database--query-options))))))
         (page (if md-database--group (md-view--sections rows all format spec limit)
                 (let ((page (md-database--slice nil 0 rows)))
                   (list :total (plist-get page :total) :shown (length (plist-get page :rows))
                         :rows (mapcar format (plist-get page :rows)))))))
    (append (list :headers (mapcar (lambda (key) (string-remove-prefix "·" key)) columns)
                  :totals (md-view--total-cells totals columns all))
            page
            (when md-database--group
              (list :rows (mapcan (lambda (s) (copy-sequence (plist-get s :rows)))
                                  (plist-get page :sections)))))))

(defun md-view--nearest (name known)
  "Return the member of KNOWN that NAME most likely misspells, or nil."
  (let ((best (1+ (max 1 (/ (length name) 3)))) found)
    (dolist (other known found)
      (when (< (abs (- (length name) (length other))) best)
        (let ((distance (string-distance (downcase name) (downcase other))))
          (when (< distance best) (setq best distance found other)))))))

(defun md-view--notices (model spec data)
  "Explain names in SPEC that MODEL does not know and unexpectedly empty DATA."
  (let ((known (cl-loop for col in (md-view--model-columns model)
                        when (string-prefix-p "·" col) collect (substring col 1)))
        (store (md-view--model-store model)))
    (append
     (cl-loop
      for name in (plist-get spec :names)
      unless (member name known)
      collect
      (let ((near (md-view--nearest name known)))
        (concat (format "No property “%s”" name)
                (when near (format " · did you mean “%s”?" near)))))
     (when (eql 0 (plist-get data :total))
       (cl-loop
        for condition across (plist-get (plist-get spec :rules) :conditions)
        for count = (pcase condition
                      (`["links" ,key ,_ ,label]
                       (length (md-store-query store (list '= key label)))))
        when (and count (> count 0))
        collect (format "%s is plain text in %d · write it as [[%s]]"
                        (aref condition 3) count (aref condition 3)))))))

(defun md-view--results (model spec)
  "Query MODEL for a bounded first page of SPEC, without any UI side effects."
  (let* ((rules (plist-get spec :rules))
         (derived (plist-get spec :derive))
         (forms (plist-get spec :forms))
         (indexed (when derived
                    (cl-loop for condition across (plist-get rules :conditions)
                             unless (equal (aref condition 0) "satisfies")
                             collect (md-database--decode-condition condition))))
         (input (if derived
                    (md-view--model
                     (md-view--derive (md-view--model-store model) forms
                                      (plist-get spec :tests)
                                      (and indexed (cons 'and indexed))))
                  model)))
    (with-temp-buffer
      (setq md-database--store (md-view--model-store input)
            md-database--generation (md-view--model-generation input)
            md-database--total (md-store-count md-database--store)
            md-database--numeric (md-view--model-numeric input)
            md-database--rows (md-view--model-rows input))
      (md-database--apply-view rules)
      (let* ((md-database-page-size (plist-get spec :limit))
             (type (plist-get spec :type))
             (columns (or (plist-get spec :columns)
                          (if (equal type "table")
                              (seq-take (md-view--model-columns input) 5)
                            '("Note"))))
             (format (lambda (row)
                       (append (md-view--cells row columns forms derived)
                               (when-let* ((image (plist-get spec :image)))
                                 (list :image (md-database--value row image))))))
             (rows (unless (md-store-db md-database--store) (md-database--filtered-rows)))
             (data
              (pcase type
                ("summary"
                 (let ((groups (md-database--groups 0 md-database-page-size rows)))
                   (list :headers (md-database--summary-labels)
                         :total (car groups) :notes (cadr groups)
                         :shown (length (cddr groups))
                         :rows (cl-loop for group in (cddr groups)
                                        for entry = (md-database--summary-entry group)
                                        collect (list :group (car entry)
                                                      :cells (append (cadr entry) nil))))))
                ("kanban" (md-view--board rows format md-database-page-size))
                (_ (md-view--listing rows format spec columns md-database-page-size)))))
        (append (list :notices (md-view--notices model spec data)) data)))))

(defun md-view--query (model spec)
  "Reuse identical SPEC results within MODEL's snapshot."
  (let ((cache (md-view--model-cache model)))
    (or (gethash spec cache)
        (let* ((scope (plist-get spec :scope))
               (input (if (not scope) model
                        (or (gethash scope cache)
                            (puthash scope
                                     (md-view--model
                                      (md-property-projection (md-view--model-store model) scope))
                                     cache))))
               (result (md-view--results input spec)))
          (when (>= (hash-table-count cache) 64) (clrhash cache))
          (puthash spec result cache)))))

(provide 'md-view-query)
;;; md-view-query.el ends here
