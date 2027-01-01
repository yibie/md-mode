;;; md-store-sql.el --- Persist saved metadata and overlay live notes -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Part of md-store.  Main contains disk-derived rows only.  A private
;; in-memory database shadows whole paths before any predicate, ownership
;; check, ordering or limit.  Positive and negative keys never collide.
;; No SQL identifier or expression is taken from a note or a prompt.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'sqlite)
(require 'subr-x)

(defconst md-store-number-regexp "\\`[-+]?[0-9]+\\(?:\\.[0-9]+\\)?\\'"
  "Regexp for a complete signed decimal property value.")

(defconst md-store-sql--schema
  '("CREATE TABLE %s.notes (
       id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, stamp TEXT,
       digest TEXT, title TEXT, title_num NUMERIC, folded TEXT, relative TEXT,
       title_width INTEGER, path_width INTEGER, unsupported INTEGER, cells TEXT)"
    "CREATE INDEX %s.ordered ON notes(folded IS NULL,folded,path)"
    "CREATE INDEX %s.paths ON notes(relative,path)"
    "CREATE TABLE %s.fields (
       note INTEGER REFERENCES notes ON DELETE CASCADE, name TEXT,
       value TEXT, num NUMERIC, folded TEXT, width INTEGER,
       PRIMARY KEY(note,name)) WITHOUT ROWID"
    "CREATE INDEX %s.exact ON fields(name,value,note,width,num)"
    "CREATE INDEX %s.numeric_value ON fields(name,num,note) WHERE num IS NOT NULL"
    "CREATE TABLE %s.tags (
       note INTEGER REFERENCES notes ON DELETE CASCADE, tag TEXT,
       PRIMARY KEY(note,tag)) WITHOUT ROWID"
    "CREATE INDEX %s.tagged ON tags(tag,note)"
    "CREATE TABLE %s.blocks (
       note INTEGER REFERENCES notes ON DELETE CASCADE, pos INTEGER,
       kind TEXT, end_pos INTEGER, line INTEGER, bid TEXT,
       parent INTEGER, label TEXT, done INTEGER, unsupported INTEGER, metadata INTEGER,
       inline_tags TEXT, short_label TEXT,
       PRIMARY KEY(note,pos)) WITHOUT ROWID"
    "CREATE INDEX %s.owners ON blocks(bid,note) WHERE bid IS NOT NULL"
    "CREATE TABLE %s.block_fields (
       note INTEGER REFERENCES notes ON DELETE CASCADE, pos INTEGER,
       name TEXT, value TEXT, ordinal INTEGER,
       PRIMARY KEY(note,pos,name)) WITHOUT ROWID"
    "CREATE INDEX %s.block_values ON block_fields(name,value,note,pos)"
    "CREATE TABLE %s.schemas (
       note INTEGER REFERENCES notes ON DELETE CASCADE, pos INTEGER,
       body TEXT, PRIMARY KEY(note,pos)) WITHOUT ROWID"
    "CREATE TABLE %s.links (
       note INTEGER REFERENCES notes ON DELETE CASCADE,
       target TEXT, pos INTEGER, line INTEGER, context TEXT, kind TEXT,
       name TEXT)"
    "CREATE INDEX %s.outgoing ON links(note)"
    "CREATE INDEX %s.incoming ON links(target,note)")
  "DDL for one independent database.  Bump the cache filename on changes.")

(defconst md-store-sql--wiki-schema
  '("CREATE TEMP TABLE wiki(raw TEXT PRIMARY KEY, target TEXT NOT NULL) WITHOUT ROWID"
    "CREATE INDEX temp.wiki_targets ON wiki(target,raw)")
  "Session-only resolution of wiki links, see `md-store-link-resolve'.")

(defconst md-store-sql--raw "l.target>='[[' AND l.target<'[\\'"
  "Indexable test for a stored link l whose target is a wiki link.")

(defun md-store-sql--wiki-p (db)
  "Return non-nil if DB resolves any wiki links."
  (and (sqlite-select db "SELECT 1 FROM temp.wiki LIMIT 1") t))

(defun md-store-sql--link-view (overlay wiki)
  "Return the query for current links, with OVERLAY drafts and WIKI links.
A wiki link has the kind of what it leads to, not of how it is written."
  (mapconcat
   (lambda (schema)
     (let ((visible (if (and overlay (equal schema "main"))
                        "l.note NOT IN (SELECT n.id FROM live.notes d
                           CROSS JOIN main.notes n WHERE n.path=d.path)"
                      "1")))
       (concat
        (format "SELECT l.note,l.target,l.pos,l.line,l.context,l.kind,l.name
                 FROM %s.links l WHERE %s" schema visible)
        (when wiki
          (format " AND NOT (%s) UNION ALL
                   SELECT l.note,w.target,l.pos,l.line,l.context,
                          CASE WHEN w.target LIKE 'mb-%%' THEN 'block' ELSE 'file' END,l.name
                   FROM %s.links l JOIN temp.wiki w ON w.raw=l.target WHERE %s"
                  md-store-sql--raw schema visible)))))
   (if overlay '("main" "live") '("main")) " UNION ALL "))

(defmacro md-store-sql--with-transaction (db &rest body)
  "Commit the changes of BODY to DB, or none of them if it fails.
Return the value of BODY.  Before Emacs 30, `with-sqlite-transaction'
commits whatever was done before an error."
  (declare (indent 1) (debug (form body)))
  `(md-store-sql--transact ,db (lambda () ,@body)))

(defun md-store-sql--transact (db function)
  "Call FUNCTION in a transaction of DB and return its value.
Roll back on any nonlocal exit, including a failed commit."
  (let (committed)
    (unwind-protect
        (progn
          (sqlite-transaction db)
          (prog1 (funcall function)
            (setq committed (sqlite-commit db))))
      (unless committed (sqlite-rollback db)))))

(defun md-store-sql--views (db overlay)
  "Expose one consistent projection in DB, including OVERLAY if non-nil."
  (sqlite-execute db "DROP VIEW IF EXISTS temp.v_links")
  (sqlite-execute db (concat "CREATE TEMP VIEW v_links(note,target,pos,line,context,kind,name) AS "
                             (md-store-sql--link-view overlay (md-store-sql--wiki-p db))))
  (dolist (name '("notes" "fields" "tags" "blocks" "block_fields" "schemas"))
    (sqlite-execute db (format "DROP VIEW IF EXISTS temp.v_%s" name))
    (sqlite-execute
     db (concat (format "CREATE TEMP VIEW v_%s AS SELECT * FROM main.%s" name name)
                (when overlay
                  (format " WHERE %s NOT IN (SELECT n.id FROM live.notes d
                            CROSS JOIN main.notes n WHERE n.path=d.path)
                            UNION ALL SELECT * FROM live.%s"
                          (if (equal name "notes") "id" "note") name))))))

(defun md-store-sql--open (file root)
  "Open the private cache FILE belonging to ROOT or signal an error."
  (let ((dir (file-name-directory file)) db ready)
    (when (or (file-remote-p file)
              (file-symlink-p file)
              (file-in-directory-p file root)
              (and (file-exists-p file)
                   (not (and (file-regular-p file)
                             (= 1 (file-attribute-link-number (file-attributes file)))))))
      (user-error "Unsafe cache path; choose a private directory outside notes: %s" file))
    (with-file-modes #o700 (make-directory dir t))
    (when (or (file-in-directory-p file root)
              (not (zerop (logand (file-modes dir) #o077))))
      (user-error "Use a private cache directory outside notes (mode 0700): %s" dir))
    (unwind-protect
        (progn
          (setq db (with-file-modes #o600 (sqlite-open file)))
          (sqlite-execute db "PRAGMA foreign_keys=ON")
          (sqlite-execute db "PRAGMA temp_store=MEMORY")
          (sqlite-execute db "PRAGMA trusted_schema=OFF")
          (unless (equal (sqlite-select db "PRAGMA temp_store") '((2)))
            (user-error "SQLite cannot guarantee in-memory temporary tables"))
          (md-store-sql--with-transaction db
            (unless (sqlite-select db "SELECT name FROM sqlite_master LIMIT 1")
              (sqlite-execute db "CREATE TABLE workspace(root TEXT NOT NULL)")
              (sqlite-execute db "INSERT INTO workspace VALUES (?)" (list root))
              (dolist (ddl md-store-sql--schema)
                (sqlite-execute db (format ddl "main"))))
            (unless (equal (sqlite-select db "SELECT root FROM workspace")
                           (list (list root)))
              (user-error "Wrong workspace cache: %s" file)))
          (sqlite-execute db "ATTACH DATABASE ':memory:' AS live")
          (dolist (ddl md-store-sql--schema)
            (sqlite-execute db (format ddl "live")))
          (mapc (lambda (ddl) (sqlite-execute db ddl)) md-store-sql--wiki-schema)
          (md-store-sql--views db nil)
          (setq ready db))
      (when (and db (not ready)) (sqlite-close db)))))

(defun md-store-sql--number (value)
  "Return the SQLite numeric representation of VALUE, or nil for nonnumbers."
  (when (string-match-p md-store-number-regexp value)
    (let ((n (string-to-number value)))
      (if (and (integerp n) (not (fixnump n))) (float n) n))))

(defun md-store-sql--insert (db row live)
  "Index ROW in DB.  LIVE rows must never reach the main database."
  (let* ((schema (if live "live" "main"))
         (title (plist-get row :title))
         (label (if (plist-get row :unsupported) (concat "! " title) title))
         (path (plist-get row :path))
         (fields (plist-get row :fields)))
    (unless (eq (and live t) (stringp (plist-get row :stamp)))
      (error "Mismatched note origin"))
    (sqlite-execute
     db (format "INSERT INTO %s.notes VALUES (%s,?,?,?,?,?,?,?,?,?,?,?)"
                schema (if live "(SELECT coalesce(min(id),0)-1 FROM live.notes)" "NULL"))
     (list (plist-get row :file) (unless live (prin1-to-string (plist-get row :stamp)))
           (plist-get row :digest) title (md-store-sql--number label)
           (unless (string-empty-p label) (downcase label)) (downcase path)
           (string-width label) (string-width path)
           (if (plist-get row :unsupported) 1 0)
           (json-serialize (vconcat (mapcar (lambda (p) (vector (car p) (cdr p)))
                                            fields)))))
    (let ((id (caar (sqlite-select db "SELECT last_insert_rowid()"))))
      (pcase-dolist (`(,key . ,value) fields)
        (sqlite-execute db (format "INSERT INTO %s.fields VALUES (?,?,?,?,?,?)" schema)
                        (list id key value (md-store-sql--number value)
                              (downcase value) (string-width value))))
      (dolist (tag (plist-get row :tags))
        (sqlite-execute db (format "INSERT INTO %s.tags VALUES (?,?)" schema)
                        (list id tag)))
      (dolist (b (plist-get row :blocks))
        (sqlite-execute db (format "INSERT INTO %s.blocks VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)" schema)
                        (list id (plist-get b :position) (symbol-name (plist-get b :kind))
                              (plist-get b :end) (plist-get b :line) (plist-get b :id)
                              (plist-get b :parent) (plist-get b :label)
                              (if (plist-get b :done) 1 0)
                              (if (plist-get b :unsupported) 1 0)
                              (if (plist-get b :metadata) 1 0)
                              (when-let* ((tags (plist-get b :inline-tags)))
                                (json-serialize (vconcat tags)))
                              (plist-get b :short-label)))
        (cl-loop for (key . value) in (plist-get b :fields) for index from 0
                 do (sqlite-execute
                     db (format "INSERT INTO %s.block_fields VALUES (?,?,?,?,?)" schema)
                     (list id (plist-get b :position) key value index))))
      (pcase-dolist (`(,pos . ,body) (plist-get row :schemas))
        (sqlite-execute db (format "INSERT INTO %s.schemas VALUES (?,?,?)" schema)
                        (list id pos body)))
      (dolist (link (plist-get row :links))
        (sqlite-execute db (format "INSERT INTO %s.links VALUES (?,?,?,?,?,?,?)" schema)
                        (list id (plist-get link :target) (plist-get link :position)
                              (plist-get link :line) (plist-get link :context)
                              (symbol-name (plist-get link :kind))
                              (plist-get link :name)))))))

(defun md-store-sql--raw-p (db)
  "Return non-nil if any note in DB contains a wiki link."
  (cl-some (lambda (schema)
             (sqlite-select db (format "SELECT 1 FROM %s.links l WHERE %s LIMIT 1"
                                       schema md-store-sql--raw)))
           '("live" "main")))

(defun md-store-sql--raw-links (db &optional new drafts)
  "Return each distinct wiki link stored in DB.
With NEW, omit those already resolved.  With DRAFTS, only read drafts."
  (mapcar #'car
          (sqlite-select
           db (mapconcat
               (lambda (schema)
                 (concat (format "SELECT DISTINCT target FROM %s.links l WHERE %s"
                                 schema md-store-sql--raw)
                         (when new
                           " AND NOT EXISTS (SELECT 1 FROM temp.wiki WHERE raw=l.target)")))
               (if (and new drafts) '("live") '("main" "live")) " UNION "))))

(defun md-store-sql--concepts (db file)
  "Return (TITLE . ID) for the headings of FILE in DB in source order."
  (cl-loop for (title id) in
           (sqlite-select db "SELECT label,bid FROM v_blocks WHERE note=(
                              SELECT id FROM v_notes WHERE path=?)
                              AND kind='heading' AND bid IS NOT NULL ORDER BY pos"
                          (list file))
           collect (cons title id)))

(defun md-store-sql--resolve (db targets old)
  "Record the alist TARGETS of wiki links in DB.
A hash table OLD holds all earlier targets to replace, nil to keep them.
Write only what changed."
  (let ((before (md-store-sql--wiki-p db))
        (kept (and old (make-hash-table :test #'equal))))
    (pcase-dolist (`(,raw . ,target) targets)
      (when old (puthash raw t kept))
      (unless (and old (equal target (gethash raw old)))
        (sqlite-execute db "INSERT OR REPLACE INTO temp.wiki VALUES (?,?)"
                        (list raw target))))
    (when old
      (maphash (lambda (raw _)
                 (unless (gethash raw kept)
                   (sqlite-execute db "DELETE FROM temp.wiki WHERE raw=?" (list raw))))
               old))
    (unless (eq before (md-store-sql--wiki-p db))
      (md-store-sql--views db (and (sqlite-select db "SELECT 1 FROM live.notes LIMIT 1") t)))))

(defun md-store-sql--unresolved (db)
  "Return (NAME LINKS NOTES) for each uncreated name in DB, most used first."
  (sqlite-select db (concat "SELECT substr(l.target,3) AS name,count(*),
                             count(DISTINCT l.note) FROM v_links l WHERE "
                            md-store-sql--raw
                            " GROUP BY l.target ORDER BY 2 DESC,name")))

(defconst md-store-sql--targets
  "SELECT path FROM v_notes WHERE path=?
   UNION ALL
   SELECT b.bid FROM v_blocks b WHERE b.note=(SELECT id FROM v_notes WHERE path=?)
   AND b.bid IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM v_blocks other WHERE other.bid=b.bid
       AND (other.note<>b.note OR other.pos<>b.pos))"
  "File path and uniquely owned block IDs for two equal path parameters.")

(defun md-store-sql--predicate (query &optional probe)
  "Compile QUERY to SQL and bound values, optionally as a per-note PROBE.
Start an intersection with an indexed equality; probe other predicates
against those candidates instead of expanding every matching posting."
  (pcase query
    (`(= ,(and key (pred stringp)) ,(and value (pred stringp)))
     (list (if probe
               "EXISTS (SELECT 1 FROM v_fields WHERE note=n.id AND name=? AND value=?)"
             "n.id IN (SELECT note FROM v_fields WHERE name=? AND value=?)")
           key value))
    (`(tag ,(and tag (pred stringp)))
     (list (if probe
               "EXISTS (SELECT 1 FROM v_tags WHERE note=n.id AND tag=?)"
             "n.id IN (SELECT note FROM v_tags WHERE tag=?)")
           tag))
    (`(links-to ,(and path (pred stringp)))
     (list (concat "n.id IN (SELECT note FROM v_links WHERE target IN ("
                   md-store-sql--targets "))") path path))
    (`(links "" ,(and target (pred stringp)) . ,_)
     (list "n.id IN (SELECT note FROM v_links WHERE target=?)" target))
    (`(links ,(and key (pred stringp)) ,(and target (pred stringp)) . ,_)
     (list "n.id IN (SELECT note FROM v_links WHERE target=? AND name=?)" target key))
    (`(,(and op (or '< '<= '> '>=)) ,(and key (pred stringp))
        ,(and value (pred numberp)))
     (list (concat (if probe
                       "EXISTS (SELECT 1 FROM v_fields WHERE note=n.id AND "
                     "n.id IN (SELECT note FROM v_fields WHERE ")
                   (format "name=? AND num%s?)" op))
           key (if (and (integerp value) (not (fixnump value))) (float value) value)))
    (`(not ,child)
     (let ((test (md-store-sql--predicate child probe)))
       (cons (concat "NOT (" (car test) ")") (cdr test))))
    (`(,(and op (or 'and 'or)) . ,(and args (pred consp)))
     (let* ((first (and (eq op 'and)
                        (seq-find (lambda (term) (memq (car-safe term) '(= tag)))
                                  args)))
            (tests (mapcar (lambda (term)
                             (md-store-sql--predicate
                              term (or probe (and first (not (eq first term))))))
                           args)))
       (cons (concat "(" (mapconcat #'car tests (if (eq op 'and) " AND " " OR ")) ")")
             (apply #'append (mapcar #'cdr tests)))))
    (_ (user-error "Invalid note filter: %S" query))))


(defun md-store-sql--query (db query)
  "Return matching paths from DB for QUERY."
  (let ((test (md-store-sql--predicate query)))
    (mapcar #'car (sqlite-select db (concat "SELECT n.path FROM v_notes n WHERE "
                                           (car test)) (cdr test)))))

(defun md-store-sql--columns (db)
  "Return (COLUMN WIDTH NUMERIC) definitions in DB without loading whole notes."
  (pcase-let ((`((,title ,path ,numeric-title))
               (sqlite-select db "SELECT max(title_width),max(path_width),
                                 min(folded IS NULL OR title_num IS NOT NULL) FROM v_notes")))
    (append (list (list "Note" title (eq numeric-title 1)))
            (cl-loop for (name width numeric) in
                     (sqlite-select db "SELECT name,max(width),
                       min(value='' OR num IS NOT NULL) FROM v_fields
                       WHERE name<>'title' GROUP BY name ORDER BY name")
                     collect (list (concat "·" name) width (= numeric 1)))
            (list (list "Path" path nil)))))

(defun md-store-sql--where (options)
  "Return a shared WHERE fragment and bound parameters for table OPTIONS."
  (let* ((filter (plist-get options :filter))
         (query (plist-get options :query))
         (detail (plist-get options :detail))
         (test (if query (md-store-sql--predicate query) '("1"))))
    (cons
     (concat " WHERE " (car test)
             (when filter
               (pcase (car filter)
                 ("Note" " AND instr(n.folded,?)>0")
                 ("Path" " AND instr(n.relative,?)>0")
                 (_ " AND n.id IN (SELECT note FROM v_fields
                                  WHERE name=? AND instr(folded,?)>0)")))
             (when (car detail)
               (if (cdr detail)
                   " AND n.id IN (SELECT note FROM v_fields WHERE name=? AND value=?)"
                 " AND n.id NOT IN (SELECT note FROM v_fields WHERE name=? AND value<>'')")))
     (append (cdr test)
             (when (and filter (string-prefix-p "·" (car filter)))
               (list (substring (car filter) 1)))
             (when filter (list (downcase (cdr filter))))
             (when (car detail) (list (car detail)))
             (when (cdr detail) (list (cdr detail)))))))

(defun md-store-sql--summary (db options)
  "Aggregate filtered notes in DB before ordering and paging by OPTIONS."
  (let* ((group (plist-get options :group))
         (measure (plist-get options :measure))
         (where (md-store-sql--where options))
         (order (aref ["bucket" "notes" "samples" "amount" "mean" "lo" "hi"]
                      (plist-get options :order)))
         ;; Indexed scalar probes preserve missing fields and cannot multiply
         ;; notes.  Keep the projection separate so aggregates reuse each x.
         (sql (concat
               "WITH source AS (SELECT "
               (if group
                   "(SELECT nullif(value,'') FROM v_fields WHERE note=n.id AND name=?)"
                 "NULL")
               " AS bucket,"
               (if measure "(SELECT num FROM v_fields WHERE note=n.id AND name=?)" "NULL")
               " AS x FROM v_notes n" (car where) " LIMIT -1 OFFSET 0),
                grouped AS (SELECT bucket,count(*) AS notes,count(x) AS samples,
                CASE WHEN count(x)>0 THEN total(x) END AS amount,
                avg(x) AS mean,min(x) AS lo,max(x) AS hi FROM source"
               (when group " GROUP BY bucket")
               ") SELECT count(*) OVER(),sum(notes) OVER(),grouped.* FROM grouped
                ORDER BY " order " IS NULL," order
               (if (plist-get options :descending) " DESC" " ASC")
               ",bucket IS NULL,bucket LIMIT ? OFFSET ?"))
         (rows (sqlite-select
                db sql (append (when group (list group)) (when measure (list measure))
                               (cdr where)
                               (list (plist-get options :size) (plist-get options :offset))))))
    (cl-list* (or (caar rows) 0) (or (cadar rows) 0) (mapcar #'cddr rows))))

(defun md-store-sql--row (root columns)
  "Return a row from its leading COLUMNS, with paths relative to ROOT."
  (pcase-let ((`(,path ,title ,digest ,flag ,cells) columns))
    (list :file path :path (substring path (length root))
          :title title :digest digest :unsupported (= flag 1)
          :fields (cl-loop for (k v) in (json-parse-string cells :array-type 'list)
                           collect (cons k v)))))

(defun md-store-sql--rows (db root options)
  "Return all rows in DB under ROOT that match OPTIONS, with tags and stamps."
  (let ((where (md-store-sql--where options))
        (tags (make-hash-table :test #'eql)))
    (pcase-dolist (`(,id ,tag) (sqlite-select db "SELECT note,tag FROM v_tags"))
      (push tag (gethash id tags)))
    (cl-loop for row in
             (sqlite-select db (concat "SELECT n.path,n.title,n.digest,n.unsupported,n.cells,
                                        n.stamp,n.id FROM v_notes n" (car where))
                            (cdr where))
             collect (nconc (list :stamp (nth 5 row) :tags (gethash (nth 6 row) tags))
                            (md-store-sql--row root row)))))

(defun md-store-sql--page (db root options)
  "Return (COUNT OFFSET . ROWS) from DB under ROOT using table OPTIONS.
Sort the complete effective result before limiting the decoded rows."
  (let* ((sort (plist-get options :sort))
         (key (car sort))
         (dir (if (cdr sort) " DESC" " ASC"))
         (size (plist-get options :size))
         (offset (plist-get options :offset))
         (selected (plist-get options :selected))
         (where (md-store-sql--where options))
         (order-key (pcase key
                      ("Note" (if (plist-get options :numeric) "n.title_num" "n.folded"))
                      ("Path" "n.relative")
                      (_ (if (plist-get options :numeric) "f.num" "nullif(f.folded,'')"))))
         (property (string-prefix-p "·" key))
         (from (concat " FROM v_notes n"
                       (when property
                         " LEFT JOIN v_fields f ON f.note=n.id AND f.name=?")
                       (car where)))
         (args (append (when property (list (substring key 1))) (cdr where)))
         (order (concat " ORDER BY "
                        (unless (equal key "Path") (concat order-key " IS NULL" dir ","))
                        order-key dir ",n.path" dir))
         (filtered (or (plist-get options :query) (plist-get options :filter)
                       (car (plist-get options :detail))))
         (tally (if filtered "count(*) OVER()" "NULL")))
    (when selected
      (let ((pos (caar (sqlite-select
                        db (concat "SELECT pos FROM (SELECT n.path,row_number() OVER ("
                                   order ")-1 AS pos" from ") WHERE path=?")
                        (append args (list selected))))))
        (setq offset (if pos (* size (/ pos size)) 0))))
    ;; Project the order terms too: SQLite can then merge the two ordered
    ;; indexes instead of sorting the entire UNION when one draft exists.
    (let* ((sql (concat "SELECT n.path,n.title,n.digest,n.unsupported,n.cells,"
                        tally (unless property
                                (concat "," order-key " IS NULL," order-key))
                        from order " LIMIT ? OFFSET ?"))
           (rows (sqlite-select db sql (append args (list size offset)))))
      (when (or (< offset 0) (and (> offset 0) (not rows)))
        (user-error "No more results in this direction"))
      (cons (or (nth 5 (car rows)) (unless filtered (plist-get options :total)) 0)
            (cons offset
                  (mapcar (lambda (row) (md-store-sql--row root row)) rows))))))

(defun md-store-sql--incoming (db targets args)
  "Return ordered jump rows in DB for links to the SQL TARGETS with ARGS."
  (cl-loop for (from digest pos line text target) in
           (sqlite-select
            db (concat "SELECT n.path,n.digest,l.pos,l.line,l.context,l.target
                        FROM v_links l JOIN v_notes n ON n.id=l.note
                        WHERE l.target IN (" targets ")
                        ORDER BY n.path,l.pos")
            args)
           collect (list :file from :from from :digest digest :position pos
                         :line line :context text :target target)))

(defun md-store-sql--relations (db file)
  "Return ordered incoming and outgoing jump rows for FILE in DB."
  (let* ((outgoing
          (sqlite-select
           db "SELECT target,context FROM v_links WHERE note=(
               SELECT id FROM v_notes WHERE path=?) ORDER BY pos" (list file)))
         (seen (make-hash-table :test #'equal)))
    (list
     (md-store-sql--incoming db md-store-sql--targets (list file file))
     (cl-loop for (target text) in outgoing
              for rows = (or (gethash target seen)
                             (puthash
                              target
                              (sqlite-select
                               db "SELECT path,digest,1,1 FROM v_notes WHERE path=?
                                   UNION ALL
                                   SELECT n.path,n.digest,b.pos,b.line
                                   FROM v_blocks b JOIN v_notes n ON n.id=b.note
                                   WHERE b.bid=? LIMIT 2" (list target target))
                              seen))
              when (and rows (not (cdr rows)))
              collect (pcase-let ((`(,path ,digest ,pos ,line) (car rows)))
                        (list :file path :digest digest :position pos
                              :line line :context text))))))


(provide 'md-store-sql)
;;; md-store-sql.el ends here
