;;; md-property-schema.el --- Declarative field types and previews -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; An explicit type field opts an object in.  Neither an incidental tag
;; nor a field named after a type changes the editing rules.  Declarations
;; are plain data in md-schema fences; never read or execute Lisp.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'md-notes)
(require 'md-property-source)
(require 'md-store)

(defun md-property-type (object)
  "Return OBJECT's explicit type name without its optional hash prefix."
  (let* ((fields (plist-get object :fields))
         (name (or (cdr (assoc "type" fields)) (cdr (assoc "类型" fields)))))
    (when name (string-remove-prefix "#" name))))

(defun md-property-values (value)
  "Split VALUE into ordered nonempty items separated by semicolons."
  (split-string (or value "") ";" t " +"))

(defun md-property-value-valid-p (spec value)
  "Check VALUE against SPEC without dereferencing any links."
  (or (null value)
      (and (stringp value) (not (string-match-p "[[:cntrl:]]" value))
           (pcase (plist-get spec :kind)
             ('number (string-match-p md-store-number-regexp value))
             ('date (md-property-date-p value))
             ('time (md-property-time-range value))
             ('effort (md-property-effort value))
             ('checkbox (member value '("true" "false")))
             ('choice (member value (plist-get spec :choices)))
             ('url (string-match-p "\\`https?://[^ ]+\\'" value))
             ((or 'node 'nodes 'multi)
              (let ((items (md-property-values value)))
                (and items (not (string-match-p "\\` *;\\|; *;\\|; *\\'" value))
                     (= (length items) (length (delete-dups (copy-sequence items))))
                     (or (eq (plist-get spec :kind) 'multi)
                         (and (or (eq (plist-get spec :kind) 'nodes) (not (cdr items)))
                              (cl-every
                               (lambda (s)
                                 (string-match-p
                                  (concat "\\`\\(?:\\[\\[[^][]+\\]\\]\\|"
                                          "\\[[^][]+\\](\\(?:md-block:"
                                          md-syntax-block-token-regexp
                                          "\\|[^() :]+\\.md\\))\\)\\'") s))
                               items))))))
             (_ t)))))

(defun md-property-schema--name (name)
  "Validate the identifier NAME."
  (unless (and name (string-match-p (concat "\\`" md-store-key-regexp "\\'") name))
    (user-error "Invalid or missing schema name: %s" name))
  name)

(defun md-property-schema--spec (text)
  "Parse a single field declaration from TEXT."
  (let* ((parts (split-string text " += +"))
         (default (cadr parts))
         (words (split-string (car parts) " +" t))
         (kind (car words))
         (args (cdr words))
         (spec
          (pcase kind
            ("choice"
             (let ((choices (split-string (string-join args " ") "," nil " +")))
               (when (or (null args) (member "" choices)
                         (not (= (length choices) (length (delete-dups (copy-sequence choices))))))
                 (user-error "Missing or repeated choices: %s" text))
               (list :kind 'choice :choices choices)))
            ((or "node" "nodes")
             (when (cdr args) (user-error "Expected one target type: %s" text))
             (list :kind (if (equal kind "nodes") 'nodes 'node)
                   :target (when args (md-property-schema--name
                                       (string-remove-prefix "#" (car args))))))
            ((or "date" "checkbox" "text" "number" "url" "multi")
             (when args (user-error "Unexpected field options: %s" text))
             (list :kind (intern kind)))
            (_ (user-error "Unknown field type: %s" text)))))
    (when (or (cddr parts) (not (md-property-value-valid-p spec default))
              (and default (memq (plist-get spec :kind) '(node nodes))))
      (user-error "Invalid field default: %s" text))
    (if default (plist-put spec :default default) spec)))

(defun md-property-schema--parse (source)
  "Parse a single schema SOURCE into a named declaration."
  (let (name parents fields seen)
    (dolist (line (split-string source "\n" t " +"))
      (unless (string-match (concat "\\`\\(" md-store-key-regexp "\\): +\\(.+\\)\\'") line)
        (user-error "Malformed schema line: %s" line))
      (let ((key (match-string 1 line)) (value (match-string 2 line)))
        (when (member key seen) (user-error "Duplicate schema key: %s" key))
        (push key seen)
        (pcase key
          ("tag" (setq name (md-property-schema--name (string-remove-prefix "#" value))))
          ("extends"
           (setq parents (mapcar #'md-property-schema--name (split-string value "," nil " +"))))
          ((or "type" "类型") (user-error "The type selector is reserved: %s" key))
          (_ (push (cons key (md-property-schema--spec value)) fields)))))
    (cons (md-property-schema--name name) (list :parents parents :fields (nreverse fields)))))

(defun md-property-schemas (store)
  "Resolve STORE declarations with multiple parents and no implicit overrides.
Reject cycles and incompatible inherited definitions before any edit."
  (let (raw resolved)
    (pcase-dolist (`(,file ,pos ,body) (md-store-schema-sources store))
      (let ((schema (condition-case err (md-property-schema--parse body)
                      (user-error (user-error "%s:%d: %s" file pos (error-message-string err))))))
        (when (assoc (car schema) raw) (user-error "Duplicate type: %s" (car schema)))
        (push schema raw)))
    (cl-labels
     ((resolve (name path)
        (when (or (member name path) (> (length path) 32))
          (user-error "Cyclic or too deep schema hierarchy: %s" name))
        (or (cdr (assoc name resolved))
            (let* ((decl (or (cdr (assoc name raw)) (user-error "Unknown parent: %s" name)))
                   (parents (plist-get decl :parents))
                   fields ancestors)
              (cl-labels ((merge-field (entry)
                            (if-let* ((old (assoc (car entry) fields)))
                                (unless (equal old entry)
                                  (user-error "Conflicting definitions of %s on %s"
                                              (car entry) name))
                              (push entry fields))))
                         (dolist (parent parents)
                           (let ((base (resolve parent (cons name path))))
                             (push parent ancestors)
                             (setq ancestors (append (plist-get base :ancestors) ancestors))
                             (mapc #'merge-field (plist-get base :fields))))
                         (mapc #'merge-field (plist-get decl :fields)))
              (let ((result (list :fields (nreverse fields)
                                  :ancestors (delete-dups ancestors))))
                (push (cons name result) resolved)
                result)))))
     (dolist (entry raw) (resolve (car entry) nil)))
    (nreverse resolved)))

(defun md-property-definitions (object schemas)
  "Return ordered field definitions for OBJECT in resolved SCHEMAS."
  (let ((fields (plist-get (cdr (assoc (md-property-type object) schemas)) :fields)))
    (if (not (eq (plist-get object :kind) 'task)) fields
      (append fields
              (cl-loop for field in '(("scheduled" :kind date) ("deadline" :kind date)
                                      ("end" :kind date) ("time" :kind time)
                                      ("effort" :kind effort)
                                      ("priority" :kind choice :choices ("A" "B" "C")))
                       unless (assoc (car field) fields) collect field)))))

;;;; Typed links

(defun md-property--destinations (rows)
  "Index stable destinations from ROWS, suppressing duplicate IDs."
  (let ((targets (make-hash-table :test #'equal)))
    (dolist (row rows)
      (when-let* ((key (if (eq (plist-get row :kind) 'note) (plist-get row :file)
                         (plist-get row :id))))
        (puthash key (if (gethash key targets) 'duplicate row) targets)))
    targets))

(defun md-property-target-matches-p (target spec schemas)
  "Check that TARGET satisfies SPEC, including child types in SCHEMAS."
  (and (consp target)
       (let ((type (md-property-type target)) (name (plist-get spec :target)))
         (or (not name) (equal type name)
             (member name (plist-get (cdr (assoc type schemas)) :ancestors))))))

(defun md-property--destination (item file targets store)
  "Resolve link ITEM relative to FILE using TARGETS only, never opening it.
A wiki link leads wherever STORE resolves its name."
  (when-let* ((key (md-store-value-target store file item)))
    (gethash key targets)))

(defun md-property-targets (store object spec)
  "Return label/link pairs for OBJECT's typed SPEC in STORE.
Notes come first, then headings, then other blocks that have an ID,
each in the order of the notes.  A label has its group as the text
property `md-group'."
  (let* ((schemas (md-property-schemas store))
         (directory (file-name-directory (plist-get object :file)))
         (targets (md-property--destinations (md-store-objects store)))
         ;; Most blocks share a file with many others.
         (paths (make-hash-table :test #'equal))
         notes headings blocks)
    (maphash
     (lambda (_ row)
       (when (md-property-target-matches-p row spec schemas)
         (let* ((file (plist-get row :file))
                (path (or (gethash file paths)
                          (puthash file
                                   (let ((relative (file-relative-name file directory)))
                                     (cons relative
                                           (mapconcat #'url-hexify-string
                                                      (split-string relative "/") "/")))
                                   paths)))
                (name (replace-regexp-in-string "[][;\\\\]" " " (plist-get row :label)))
                (id (plist-get row :id))
                (kind (plist-get row :kind)))
           (unless (string-search ";" (car path))
             (let ((choice
                    (cons (propertize
                           (concat name "  ·  " (car path) "  ["
                                   (number-to-string (plist-get row :position)) "]")
                           'md-group (pcase kind ('note "Notes") ('heading "Headings")
                                       (_ "Blocks")))
                          (concat "[" name "](" (if id (concat "md-block:" id) (cdr path))
                                  ")"))))
               (pcase kind
                 ('note (push choice notes))
                 ('heading (push choice headings))
                 (_ (push choice blocks))))))))
     targets)
    (nconc (nreverse notes) (nreverse headings) (nreverse blocks))))

(defun md-property--target-table (choices)
  "Return a completion table of CHOICES in their order, with their groups."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        `(metadata (display-sort-function . identity)
                   (cycle-sort-function . identity)
                   (group-function
                    . ,(lambda (candidate transform)
                         (if transform candidate
                           (get-text-property 0 'md-group candidate)))))
      (complete-with-action action choices string predicate))))

(defun md-property-read-target (store object spec old)
  "Select typed links from STORE for OBJECT, respecting SPEC and OLD."
  (let* ((choices (md-property-targets store object spec))
         (table (md-property--target-table choices))
         (multiple (eq (plist-get spec :kind) 'nodes))
         (crm-separator " *; *")
         (defaults (delq nil (mapcar (lambda (s) (car (rassoc s choices)))
                                     (md-property-values old)))))
    (unless choices
      (user-error "No matching note or block that has an ID"))
    (let* ((selection (if multiple
                          (completing-read-multiple
                           "Targets (; separated): " table nil t
                           (when defaults (string-join defaults "; ")))
                        (list (completing-read "Target: " table nil t nil nil (car defaults)))))
           (links (mapcar (lambda (label) (or (cdr (assoc label choices))
                                              (user-error "Unknown target: %s" label)))
                          selection)))
      (string-join links "; "))))

(defun md-property-relations (store object &optional outgoing)
  "Return checked reverse relations to OBJECT in STORE.
With OUTGOING, show destinations instead of incoming sources."
  (let* ((schemas (md-property-schemas store))
         (rows (md-store-objects store))
         (targets (md-property--destinations rows))
         results)
    (cl-labels ((same (row)
                  (and (equal (plist-get row :file) (plist-get object :file))
                       (equal (plist-get row :position) (plist-get object :position)))))
               (dolist (row rows)
                 (when (or (not outgoing) (same row))
                   (pcase-dolist (`(,key . ,spec) (md-property-definitions row schemas))
                     (when (memq (plist-get spec :kind) '(node nodes))
                       (dolist (item (md-property-values (cdr (assoc key (plist-get row :fields)))))
                         (let ((target (md-property--destination
                                        item (plist-get row :file) targets store)))
                           (when (and (md-property-target-matches-p target spec schemas)
                                      (or outgoing (same target)))
                             (let ((other (if outgoing target row)))
                               (push (append (list :context (format "%s  ·  %s" key (plist-get other :label))
                                                   :position (max 1 (plist-get other :position))) other)
                                     results))))))))))
    (nreverse results)))

(defun md-property-conflicts (store)
  "Return incompatible local values in STORE without changing any source."
  (let* ((schemas (md-property-schemas store))
         (rows (md-store-objects store))
         (targets (md-property--destinations rows)) results)
    (dolist (object rows)
      (let ((specs (md-property-definitions object schemas)))
        (pcase-dolist (`(,key . ,value) (plist-get object :fields))
          (let ((spec (cdr (assoc key specs))))
            (unless (and (md-property-value-valid-p spec value)
                         (or (not (memq (plist-get spec :kind) '(node nodes)))
                             (cl-every
                              (lambda (item)
                                (md-property-target-matches-p
                                 (md-property--destination
                                  item (plist-get object :file) targets store)
                                 spec schemas))
                              (md-property-values value))))
              (push (list :file (plist-get object :file) :digest (plist-get object :digest)
                          :line (plist-get object :line) :position (max 1 (plist-get object :position))
                          :context (format "%s  ·  %s: %s  (%s)" (plist-get object :label)
                                           key value (plist-get spec :kind)))
                    results))))))
    (nreverse results)))

;;;###autoload
(defun md-property-check-types ()
  "Preview conflicts with current schema drafts without converting values."
  (interactive)
  (let* ((store (md-store-sync))
         (rows (md-property-conflicts store))
         (root (md-store-root store))
         (buffer (md-notes--view-buffer "*MD Property Check*" #'special-mode)))
    (with-current-buffer buffer
      (special-mode)
      (setq-local default-directory root md-notes-directory root)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (md-notes--section "Incompatible property values" rows)
        (insert "  Preview only. Edit a draft, then run the check again.\n")
        (goto-char (point-min))))
    (pop-to-buffer buffer)))

(provide 'md-property-schema)
;;; md-property-schema.el ends here
