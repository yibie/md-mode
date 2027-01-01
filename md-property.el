;;; md-property.el --- Edit Markdown properties in place -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Shared editing boundary for notes, headings and blocks.  Target a
;; checked source position, change just one field and verify the result.

;;; Code:

(require 'cl-lib)
(require 'crm)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'md-notes)
(require 'md-store)
(require 'md-block-ids)
(require 'md-property-source)
(require 'md-property-schema)

(declare-function md-mode-render "md-mode" ())
(declare-function md-mode-show-source "md-mode" ())

(defalias 'md-database--front #'md-store-front-matter)

(defun md-database--encode (value)
  "Encode VALUE as a single quoted string accepted by YAML and JSON."
  (with-temp-buffer (json-insert value) (buffer-string)))

(defun md-property--encode-list (list value)
  "Encode the text VALUE like the parsed front matter LIST it replaces."
  (pcase-let ((`(,key ,indent ,exact) list))
    (unless exact
      (user-error "A value of %s contains a separator; edit the source directly" key))
    (let ((items (mapcar #'md-database--encode (md-property-split key value))))
      (if (and indent items)
          (mapconcat (lambda (item) (concat "\n" indent "- " item)) items "")
        (concat " [" (string-join items ", ") "]")))))

(declare-function org-read-date "org" (&optional with-time to-time from-string prompt
                                                 default-time default-input inactive))

(defcustom md-property-inherit nil
  "Field names that inherit from enclosing headings and the note.
The nearest explicit value wins.  Type selectors never inherit."
  :type '(repeat string)
  :group 'md-block)

(defun md-property-positions (rows)
  "Index ROWS belonging to one file by local source position."
  (let ((map (make-hash-table :test #'eql)))
    (dolist (row rows) (puthash (plist-get row :position) row map))
    map))

(defun md-property--inherited (object scope)
  "Find inherited fields of OBJECT in its single-note SCOPE."
  (when (and md-property-inherit scope (not (eq (plist-get object :kind) 'note)))
    (let ((map (if (hash-table-p scope) scope (md-property-positions scope)))
          (row object) inherited)
      (while (and row (> (plist-get row :position) 0))
        (let ((pos (or (plist-get row :parent) 0)))
          (unless (< pos (plist-get row :position)) (user-error "Invalid property parent"))
          (setq row (gethash pos map)))
        (when (memq (plist-get row :kind) '(heading note))
          (pcase-dolist (`(,key . ,value) (plist-get row :fields))
            (when (and (member key md-property-inherit)
                       (not (member key '("type" "类型")))
                       (not (assoc key inherited)))
              (push (list key value row) inherited)))))
      (nreverse inherited))))

(defun md-property-cells (object schemas &optional scope)
  "Build field cells for OBJECT using SCHEMAS and optional note SCOPE."
  (let* ((specs (md-property-definitions object schemas))
         (fields (plist-get object :fields))
         (inherited (md-property--inherited object scope))
         (keys (delete-dups (append (seq-filter (lambda (k) (member k '("type" "类型")))
                                                (mapcar #'car fields))
                                    (mapcar #'car specs) (mapcar #'car fields)
                                    (mapcar #'car inherited)))))
    (cl-loop for key in keys
             for local = (assoc key fields)
             for parent = (unless local (assoc key inherited))
             for spec = (cdr (assoc key specs))
             for default = (plist-get spec :default)
             collect (list :key key :spec spec :value (or (cdr local) (cadr parent) default)
                           :from (nth 2 parent)
                           :origin (cond (local 'local) (parent 'inherited)
                                         (default 'default) (t 'empty))))))

(defun md-property--choose-type (store object key old)
  "Read a type from STORE for OBJECT using selector KEY and OLD value."
  (let* ((schemas (md-property-schemas store))
         (fields (plist-get object :fields))
         (other (if (equal key "type") "类型" "type")))
    (when (assoc other fields)
      (user-error "Use the existing type selector: %s" other))
    (let* ((name (completing-read "Type: " (mapcar #'car schemas) nil nil old))
           (specs (plist-get (cdr (assoc (string-remove-prefix "#" name) schemas)) :fields))
           (bad (cl-loop for (k . value) in fields
                         for spec = (cdr (assoc k specs))
                         unless (md-property-value-valid-p spec value) collect k)))
      (when (and bad (not (yes-or-no-p
                           (format "Incompatible fields: %s. Keep values and change type? "
                                   (string-join bad ", ")))))
        (user-error "Type change cancelled"))
      name)))

(defun md-property-read-value (cell store object)
  "Read one typed CELL for OBJECT using STORE's indexed suggestions."
  (let* ((key (plist-get cell :key))
         (old (plist-get cell :value))
         (spec (plist-get cell :spec))
         (prompt (format "%s: " key))
         (value
          (cond
           ((member key '("type" "类型"))
            (md-property--choose-type store object key old))
           (t
            (pcase (plist-get spec :kind)
              ('choice (completing-read prompt (plist-get spec :choices) nil t nil nil old))
              ('checkbox (if (equal old "true") "false" "true"))
              ('time (read-string "Time (09:00-11:30): " old))
              ('effort (read-string "Effort (150m or 2h): " old))
              ('date
               (require 'org)
               (let ((date (when (and old (md-property-date-p old)) old)))
                 (if (and date (eq (plist-get object :kind) 'task))
                     ;; Center the picker on the previous day.  Relative
                     ;; input like ++2d starts there, not at today's date.
                     (pcase-let ((`(,year ,month ,day)
                                  (mapcar #'string-to-number (split-string date "-"))))
                       (org-read-date nil nil nil prompt (encode-time 0 0 12 day month year)))
                   (org-read-date nil nil nil prompt nil date))))
              ('multi
               (let ((crm-separator " *; *"))
                 (string-join
                  (completing-read-multiple
                   prompt (delete-dups
                           (cl-mapcan #'md-property-values (md-store-property-choices store key)))
                   nil nil old) "; ")))
              ((or 'node 'nodes)
               (md-property-read-target store object spec old))
              (_ (completing-read prompt (md-store-property-choices store key)
                                  nil nil old)))))))
    (unless (md-property-value-valid-p spec value)
      (user-error "Invalid %s for %s: %s" (plist-get spec :kind) key value))
    value))

(defun md-property-edit (object store key &optional remove context)
  "Edit KEY on the checked OBJECT in STORE, or REMOVE its local value.
Use CONTEXT cells for inherited values.  Recheck after the prompt.
STORE can be nil for built-in task fields without a workspace type."
  (unless (or store (and (eq (plist-get object :kind) 'task)
                         (not (md-property-type object))
                         (member key md-property-task-keys)))
    (user-error "This property requires a workspace index"))
  (let* ((file (plist-get object :file))
         (digest (plist-get object :digest))
         (position (plist-get object :position))
         (source (md-notes--buffer file digest))
         (generation (and store (md-store-generation store)))
         (schemas (and store (md-property-schemas store)))
         (cells (or context (md-property-cells object schemas)))
         (cell (or (seq-find (lambda (c) (equal key (plist-get c :key))) cells)
                   (list :key key)))
         (value (unless remove
                  (unless (equal (plist-get cell :spec)
                                 (cdr (assoc key (md-property-definitions object schemas))))
                    (user-error "Field definition changed; refresh first"))
                  (md-property-read-value cell store object))))
    (unless (and (or (not store) (eq store (md-store-sync)))
                 (eq source (md-notes--buffer file digest)))
      (user-error "Workspace changed; refresh and retry"))
    (when store (md-store-check store generation))
    (with-current-buffer source (md-property-set position key value))))

(defun md-database--prompt (remove)
  "Read a property name and value, omitting the value for REMOVE."
  (let* ((file (md-block--file buffer-file-name))
         (source (md-block--source))
         (front (with-temp-buffer
                  (insert source)
                  (md-database--front)))
         (fields (plist-get front :fields))
         (store (unless remove (md-store-sync)))
         (generation (and store (md-store-generation store)))
         (key (completing-read (if remove "Remove property: " "Property: ")
                               (if remove fields (md-store-property-choices store))
                               nil remove))
         (object (list :fields fields :file file :position 0 :kind 'note))
         (value (unless remove
                  (md-property-read-value
                   (or (seq-find (lambda (c) (equal key (plist-get c :key)))
                                 (md-property-cells object (md-property-schemas store)))
                       (list :key key))
                   store object))))
    (unless (and (or remove (eq store (md-store-sync)))
                 (equal file (md-block--file buffer-file-name))
                 (equal source (md-block--source)))
      (user-error "Note changed during property input; try again"))
    (when store (md-store-check store generation))
    (list key value)))

(defun md-property-check-editable ()
  "Check that this draft is safe for a property edit."
  (unless (verify-visited-file-modtime (current-buffer))
    (user-error "Note changed on disk; reconcile it before editing"))
  ;; New drafts can acquire properties before their first save.
  ;; The stricter on-disk guard still applies to existing files.
  (if (and buffer-file-name (not (file-exists-p buffer-file-name))
           (not (buffer-base-buffer)) (not buffer-read-only)
           (not (or write-contents-functions write-file-functions))
           (verify-visited-file-modtime (current-buffer)))
      (md-block--file buffer-file-name)
    (md-block--editable)))

(defalias 'md-database--editable #'md-property-check-editable)

(defun md-property-field-change (object key value &optional new-key)
  "Plan (START END TEXT) for one field of parsed source OBJECT.
Set KEY to VALUE, or remove it for nil VALUE.  NEW-KEY renames a field
in place.  Callers must check the source revision before applying."
  (let* ((note (eq (plist-get object :kind) 'note))
         (range (assoc key (plist-get object :ranges)))
         (name (or new-key key))
         (list (and note (assoc key (plist-get object :lists))))
         (line (when value
                 (if note (concat name ":" (if list (md-property--encode-list list value)
                                             (concat " " (md-database--encode value))))
                   (concat (make-string (plist-get object :column) ?\s)
                           name ":: " value)))))
    (when (plist-get object :unsupported)
      (user-error "Ambiguous block or duplicate fields; edit the source directly"))
    (when (and new-key (or (not range) (not value)
                           (assoc new-key (plist-get object :fields))))
      (user-error "Cannot rename a missing field or replace an existing one"))
    (cond
     ((not (or range value)) (user-error "Property is absent: %s" key))
     ((and range line) (list (cadr range) (nth 2 range) line))
     (range (if note (list (cadr range) (1+ (nth 2 range)) "")
              (list (1- (cadr range)) (nth 2 range) "")))
     (note (if-let* ((close (plist-get object :close)))
               (list close close (concat line "\n"))
             (list 1 1 (concat "---\n" line "\n---\n\n"))))
     (t (let ((after (plist-get object :after)))
          (list after after (concat "\n" line)))))))

(defun md-property--replace-field (object key value)
  "Edit KEY on parsed OBJECT, removing it for nil VALUE."
  (pcase-let ((`(,start ,end ,text) (md-property-field-change object key value)))
    (goto-char start)
    (unless (= start end) (delete-region start end))
    (unless (string-empty-p text) (insert text))))

;;;###autoload
(defun md-notes-set-property (key value)
  "Set note property KEY to string VALUE, or remove it when VALUE is nil.
With a prefix argument, remove an existing field.  Leave the note unsaved."
  (interactive (md-database--prompt current-prefix-arg))
  (unless (and (string-match-p (concat "\\`" md-store-key-regexp "\\'") key)
               (or (null value) (and (stringp value)
                                     (not (string-match-p "[[:cntrl:]]" value)))))
    (user-error "Use a simple property key and a single-line value"))
  (unless (and (derived-mode-p 'md-mode) (not (buffer-narrowed-p)))
    (user-error "Open an unnarrowed Markdown note"))
  (let ((rendered (bound-and-true-p md-render-view-mode)))
    (when rendered (md-mode-show-source))
    (unwind-protect
        (save-excursion
          (md-database--editable)
          (let ((front (md-database--front)))
            (when (plist-get front :unsupported)
              (user-error "Complex or invalid front matter; edit the source directly"))
            (when (and value (assoc key (plist-get front :lists)))
              (setq value (string-join (md-property-split key value)
                                       (md-property-separator key))))
            (undo-boundary)
            (atomic-change-group
              (md-property--replace-field (append '(:kind note) front) key value)
              (let ((after (md-database--front)))
                (unless (and (not (plist-get after :unsupported))
                             (equal (cdr (assoc key (plist-get after :fields))) value))
                  (user-error "Property did not round-trip; cancelled"))))
            (md-block-ids-refresh)
            (undo-boundary)))
      (when rendered (md-mode-render)))))

(defun md-property-local-objects ()
  "Return note and block targets from the current complete Markdown source."
  (let* ((gc-cons-threshold (max gc-cons-threshold (* 16 1024 1024)))
         (nodes (md-syntax-blocks)))
    (cons (append (list :kind 'note :position 0 :label (buffer-name))
                  (md-store-front-matter))
          (seq-remove (lambda (block) (plist-get block :metadata))
                      (md-property-source-blocks nodes (and nodes (md-syntax-active-spans nodes)))))))

(defun md-property-object-at (position)
  "Locate the exact object at source POSITION, or the note at zero."
  (or (seq-find (lambda (row) (= position (plist-get row :position)))
                (md-property-local-objects))
      (user-error "No editable property owner at this position")))

(defun md-property--write-block (position key value)
  "Edit the continuation field KEY at POSITION, removing it for nil VALUE."
  (let ((object (md-property-object-at position)))
    (md-property--replace-field object key value)
    (let ((after (md-property-object-at position)))
      (unless (and (not (plist-get after :unsupported))
                   (eq (plist-get object :kind) (plist-get after :kind))
                   (equal (plist-get object :id) (plist-get after :id))
                   (equal value (cdr (assoc key (plist-get after :fields)))))
        (user-error "Block property did not round-trip; cancelled")))))

(defun md-property-set (position key value)
  "Set KEY to VALUE at source POSITION in the current Markdown draft.
Use position zero for the note.  Remove the field for nil VALUE.
The caller must resolve POSITION against the current source revision."
  (if (zerop position)
      (md-notes-set-property key value)
    (unless (and (derived-mode-p 'md-mode) (not (buffer-narrowed-p)))
      (user-error "Open an unnarrowed Markdown note"))
    (unless (and (stringp key) (string-match-p (concat "\\`" md-store-key-regexp "\\'") key)
                 (or (null value)
                     (and (stringp value) (equal (string-trim value) value)
                          (not (string-match-p "[[:cntrl:]]\\|<!--" value))
                          (not (md-syntax-bar-p value)))))
      (user-error "Use a simple key and a single plain line without surrounding spaces"))
    (let ((rendered (bound-and-true-p md-render-view-mode)))
      (when rendered (md-mode-show-source))
      (unwind-protect
          (save-excursion
            (md-database--editable)
            (undo-boundary)
            (atomic-change-group (md-property--write-block position key value))
            (md-block-ids-refresh)
            (undo-boundary))
        (when rendered (md-mode-render))))))

(defun md-property--check-task-edits (edits schemas)
  "Validate task EDITS for a single draft against SCHEMAS."
  (let ((digest (plist-get (caar edits) :digest))
        (builtins (md-property-definitions '(:kind task) nil))
        (seen (make-hash-table :test #'eql)))
    (pcase-dolist (`(,row . ,fields) edits)
      (let* ((object (plist-get row :object))
             (specs (md-property-definitions object schemas))
             (pos (plist-get row :position)))
        (unless (and fields (not (gethash pos seen))
                     (equal pos (plist-get object :position))
                     (equal (plist-get row :file) (plist-get object :file))
                     (equal digest (plist-get row :digest))
                     (equal digest (plist-get object :digest))
                     (eq (plist-get object :kind) 'task)
                     (not (plist-get object :unsupported)))
          (user-error "Unsafe or duplicate task; refresh first"))
        (puthash pos t seen)
        (pcase-dolist (`(,key . ,value) fields)
          (let ((spec (cdr (assoc key specs)))
                (cell (seq-find (lambda (c) (equal key (plist-get c :key)))
                                (plist-get row :cells))))
            (unless (and (assoc key builtins) (equal (plist-get cell :spec) spec)
                         (stringp value) (md-property-value-valid-p spec value)
                         (md-property-value-valid-p (cdr (assoc key builtins)) value))
              (user-error "Invalid %s or changed schema: %s" key value))))))))

(defun md-property--write-tasks (edits)
  "Apply descending task EDITS with just two parses of the current draft."
  (let ((before (md-property-positions (md-property-local-objects))) checks)
    (unwind-protect
        (save-excursion
          (pcase-dolist (`(,row . ,fields) edits)
            (let* ((pos (plist-get row :position))
                   (obj (gethash pos before))
                   (ranges (plist-get obj :ranges)))
              (unless (and (eq (plist-get obj :kind) 'task)
                           (not (plist-get obj :unsupported))
                           (equal (plist-get obj :fields)
                                  (plist-get (plist-get row :object) :fields)))
                (user-error "Task moved; refresh first"))
              (push (list (copy-marker pos) (plist-get obj :id) fields) checks)
              ;; Insert new lines at the original end, then replace
              ;; existing ranges bottom-up so offsets stay valid.
              (pcase-dolist (`(,key . ,value) (reverse fields))
                (unless (assoc key ranges)
                  (md-property--replace-field obj key value)))
              (dolist (range (reverse ranges))
                (when-let* ((field (assoc (car range) fields)))
                  (md-property--replace-field obj (car field) (cdr field))))))
          (let ((after (md-property-positions (md-property-local-objects))))
            (pcase-dolist (`(,marker ,id ,fields) checks)
              (let ((obj (gethash (marker-position marker) after)))
                (unless (and (eq (plist-get obj :kind) 'task)
                             (not (plist-get obj :unsupported))
                             (equal id (plist-get obj :id))
                             (cl-every (lambda (field) (member field (plist-get obj :fields)))
                                       fields))
                  (user-error "Task fields did not round-trip; cancelled"))))))
      (dolist (check checks) (set-marker (car check) nil)))))

(defun md-property-apply-task-changes (changes)
  "Apply CHANGES to checked task drafts, or roll back the entire batch.
Each element is (ROW . FIELDS) from a single projection.  FIELDS is
an alist of built-in task keys and non-nil values.  Undo once per
affected draft; never save buffers or write inherited fields upstream."
  (let* ((store (md-store-sync))
         (generation (md-store-generation store))
         (schemas (md-property-schemas store))
         (files (seq-group-by (lambda (edit) (plist-get (car edit) :file)) changes))
         drafts rendered group success)
    (unwind-protect
        (progn
          (pcase-dolist (`(,file . ,edits) files)
            (md-property--check-task-edits edits schemas)
            (let* ((digest (plist-get (caar edits) :digest))
                   (buffer (md-notes--buffer file digest)))
              (with-current-buffer buffer
                (unless (and (derived-mode-p 'md-mode) (not (buffer-narrowed-p)))
                  (user-error "Open the full Markdown draft: %s" file))
                (when (bound-and-true-p md-render-view-mode)
                  (md-mode-show-source)
                  (push buffer rendered))
                (md-database--editable)
                (push (cons buffer (sort edits (lambda (a b)
                                                 (> (plist-get (car a) :position)
                                                    (plist-get (car b) :position)))))
                      drafts))))
          ;; Visiting a later file can run hooks that edit an earlier draft.
          (md-store-check store generation)
          (pcase-dolist (`(,buffer . ,edits) drafts)
            (with-current-buffer buffer
              (unless (equal (secure-hash 'sha256 (md-block--source))
                             (plist-get (caar edits) :digest))
                (user-error "Task changed; refresh first"))
              (md-database--editable)
              (undo-boundary)
              (setq group (nconc (prepare-change-group) group))))
          (let ((undo-outer-limit nil) (undo-limit most-positive-fixnum)
                (undo-strong-limit most-positive-fixnum))
            (unwind-protect
                (progn
                  (activate-change-group group)
                  (pcase-dolist (`(,buffer . ,edits) drafts)
                    (with-current-buffer buffer
                      (md-property--write-tasks edits)
                      (md-block-ids-refresh)))
                  (setq success t))
              (if success (accept-change-group group) (cancel-change-group group))))
          (dolist (draft drafts) (with-current-buffer (car draft) (undo-boundary))))
      (dolist (buffer rendered) (with-current-buffer buffer (md-mode-render))))))

(defconst md-property-scopes '("objects" "headings" "blocks" "tasks" "notes")
  "Supported property projections, distinct from the plain notes database.")

(defun md-property-rows (store scope)
  "Return effective rows in STORE for SCOPE, ordered by file and position.
Never overwrite local fields with inherited values in the source records."
  (unless (member scope md-property-scopes) (user-error "Unknown scope: %s" scope))
  (let ((schemas (md-property-schemas store)) (root (md-store-root store))
        (map (make-hash-table :test #'eql)) rows)
    (dolist (object (md-store-objects store (equal scope "tasks")))
      (let ((pos (plist-get object :position)) (kind (plist-get object :kind)))
        (when (zerop pos) (clrhash map))
        (puthash pos object map)
        (when (and (equal scope "notes") (> pos 0))
          ;; Only a note projection aggregates its contents.  An object
          ;; result must take the reader to the tagged block itself.
          (dolist (path (append (plist-get object :inline-tags)
                                (md-tag-values (cdr (assoc "tags" (plist-get object :fields))))))
            (push path (plist-get (car rows) :tags))))
        (when (pcase scope
                ("objects" t) ("headings" (eq kind 'heading))
                ("tasks" (eq kind 'task)) ("notes" (eq kind 'note))
                ("blocks" (memq kind '(paragraph item task))))
          (let* ((file (plist-get object :file))
                 (cells (md-property-cells object schemas map))
                 (fields (cl-loop for cell in cells when (plist-get cell :value)
                                  collect (cons (plist-get cell :key) (plist-get cell :value))))
                 (tags (append (md-tag-values (cdr (assoc "tags" fields)))
                               (plist-get object :inline-tags))))
            (push (list :object object :position pos :file file :digest (plist-get object :digest)
                        :row-id (format "%s\0%d" file pos) :cells cells
                        :unsupported (plist-get object :unsupported)
                        :title (plist-get object :label) :fields fields
                        :tags (if (equal scope "notes") tags (md-tag-expand tags))
                        :path (format "%s:%d" (substring file (length root)) (plist-get object :line)))
                  rows)))))
    (when (equal scope "notes")
      (dolist (row rows)
        (setf (plist-get row :tags) (md-tag-expand (plist-get row :tags)))))
    (nreverse rows)))

(defun md-property-projection (store scope)
  "Project effective values in SCOPE from STORE's indexed objects."
  (md-store-project store (md-property-rows store scope)))

(provide 'md-property)
;;; md-property.el ends here
