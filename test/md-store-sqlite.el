;;; md-store-sqlite.el --- Compare a disposable SQLite index -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Test fixture only, not loaded by md-mode.  The benchmark owns a fresh
;; temporary directory, with one private database for its closed files.
;; Use the same parser, file revisions and duplicate-ID policy as md-store.
;; Only implement the queries under test, not a second public query API.

;;; Code:

(require 'md-store)
(require 'sqlite)

(defconst md-store-sqlite--schema
  '("CREATE TABLE notes (
       id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, stamp TEXT,
       digest TEXT, title TEXT, sort_title TEXT, unsupported INTEGER, cells TEXT)"
    "CREATE INDEX ordered ON notes(sort_title, path)"
    "CREATE TABLE fields (
       note INTEGER REFERENCES notes ON DELETE CASCADE, name TEXT,
       value TEXT, num NUMERIC, PRIMARY KEY(note, name)) WITHOUT ROWID"
    "CREATE INDEX exact ON fields(name, value, note)"
    "CREATE INDEX numeric_value ON fields(name, num, note) WHERE num IS NOT NULL"
    "CREATE TABLE tags (
       note INTEGER REFERENCES notes ON DELETE CASCADE, tag TEXT,
       PRIMARY KEY(note, tag)) WITHOUT ROWID"
    "CREATE INDEX tagged ON tags(tag, note)"
    "CREATE TABLE blocks (
       note INTEGER REFERENCES notes ON DELETE CASCADE, pos INTEGER,
       kind TEXT, end_pos INTEGER, line INTEGER, bid TEXT, PRIMARY KEY(note, pos))"
    "CREATE INDEX owners ON blocks(bid, note) WHERE bid IS NOT NULL"
    "CREATE TABLE links (
       note INTEGER REFERENCES notes ON DELETE CASCADE,
       target TEXT, pos INTEGER, line INTEGER, context TEXT)"
    "CREATE INDEX outgoing ON links(note)"
    "CREATE INDEX incoming ON links(target, note)")
  "Schema for a new synthetic collection.")

(defun md-store-sqlite--open (file)
  "Open FILE, initializing the schema only on first creation."
  (unless (sqlite-available-p) (user-error "Emacs lacks SQLite support"))
  (let* ((new (not (file-exists-p file))) (db (sqlite-open file)) ready)
    (unwind-protect
        (progn
          (sqlite-execute db "PRAGMA foreign_keys = ON")
          (when new
            (dolist (sql md-store-sqlite--schema) (sqlite-execute db sql)))
          (setq ready db))
      (unless ready (sqlite-close db)))))

(defun md-store-sqlite--insert (db row)
  "Insert the parsed ROW into DB within the caller's transaction."
  (let ((title (plist-get row :title)) (fields (plist-get row :fields)))
    ;; Keep a display projection alongside searchable values.  JSON arrays
    ;; preserve the order of fields and avoid interning user-defined keys.
    (sqlite-execute
     db "INSERT INTO notes(path,stamp,digest,title,sort_title,unsupported,cells)
         VALUES (?,?,?,?,?,?,?)"
     (list (plist-get row :file) (prin1-to-string (plist-get row :stamp))
           (plist-get row :digest) title (downcase title)
           (if (plist-get row :unsupported) 1 0)
           (json-serialize
            (vconcat (mapcar (lambda (p) (vector (car p) (cdr p))) fields)))))
    (let ((id (caar (sqlite-select db "SELECT last_insert_rowid()"))))
      (pcase-dolist (`(,name . ,value) fields)
        (sqlite-execute db "INSERT INTO fields VALUES (?,?,?,?)"
                        (list id name value
                              (when (string-match-p md-store-number-regexp value)
                                (string-to-number value)))))
      (dolist (tag (plist-get row :tags))
        (sqlite-execute db "INSERT INTO tags VALUES (?,?)" (list id tag)))
      (dolist (block (plist-get row :blocks))
        (sqlite-execute db "INSERT INTO blocks VALUES (?,?,?,?,?,?)"
                        (list id (plist-get block :position)
                              (symbol-name (plist-get block :kind))
                              (plist-get block :end) (plist-get block :line)
                              (plist-get block :id))))
      (dolist (edge (plist-get row :links))
        (sqlite-execute db "INSERT INTO links VALUES (?,?,?,?,?)"
                        (list id (plist-get edge :target)
                              (plist-get edge :position) (plist-get edge :line)
                              (plist-get edge :context)))))))

(defun md-store-sqlite--sync (db &optional file)
  "Refresh synthetic closed notes in DB, or just FILE.
Refuse open notes rather than persisting a draft or reporting stale results."
  (when (md-block--live-notes)
    (user-error "This benchmark only supports closed files"))
  (let* ((root (md-block--root))
         (gc-cons-threshold (if file gc-cons-threshold
                              (max gc-cons-threshold (* 32 1024 1024))))
         (paths (if file (list (md-block--file file t)) (md-block--files)))
         (known (make-hash-table :test #'equal))
         (remove "DELETE FROM notes WHERE path = ?")
         done)
    (sqlite-transaction db)
    (unwind-protect
        (progn
          (unless file
            (dolist (pair (sqlite-select db "SELECT path, stamp FROM notes"))
              (puthash (car pair) (cadr pair) known)))
          (dolist (path paths)
            (let ((stamp (md-store--stamp path)) (old (gethash path known)))
              (when old (remhash path known))
              (unless (and old (equal old (prin1-to-string stamp)))
                (let ((source (plist-get (md-block--read-note path) :source)))
                  (unless (equal stamp (md-store--stamp path))
                    (user-error "Note changed during indexing: %s" path))
                  (when (or file old)
                    (sqlite-execute db remove (list path)))
                  (md-store-sqlite--insert
                   db (md-store--parse root path source stamp))))))
          (maphash (lambda (path _) (sqlite-execute db remove (list path))) known)
          (sqlite-commit db)
          (setq done t))
      (unless done (sqlite-rollback db)))))

(defconst md-store-sqlite--conditions
  " FROM fields c
    JOIN fields s ON s.note=c.note AND s.name='status'
    JOIN fields r ON r.note=c.note AND r.name='rating'
    JOIN notes n ON n.id=c.note
    WHERE c.name='category' AND c.value=? AND s.value=? AND r.num>=?"
  "Same three predicates as the Elisp compound benchmark.")

(defun md-store-sqlite--query (db values)
  "Return paths in DB matching category, status and minimum rating VALUES."
  (mapcar #'car (sqlite-select db (concat "SELECT n.path"
                                          md-store-sqlite--conditions)
                               values)))

(defun md-store-sqlite--page (db root size &optional values)
  "Return (TOTAL . ROWS) in DB under ROOT, capped at SIZE after sorting.
With VALUES use the three benchmark conditions.  The count is global."
  (let* ((sql (concat "SELECT n.path,n.title,n.unsupported,n.cells,"
                      (if values
                          (concat "count(*) OVER()" md-store-sqlite--conditions)
                        "(SELECT count(*) FROM notes) FROM notes n")
                      " ORDER BY n.sort_title,n.path LIMIT ?"))
         (rows (sqlite-select db sql (append values (list size)))))
    (cons (or (nth 4 (car rows)) 0)
          (cl-loop for (path title flag cells) in rows
                   collect
                   (list :file path :path (substring path (length root))
                         :title title :unsupported (= flag 1)
                         :fields (cl-loop for (k v) in
                                          (json-parse-string cells :array-type 'list)
                                          collect (cons k v)))))))

(defun md-store-sqlite--aggregate (db)
  "Group open notes in DB by category, counting and averaging numeric ratings."
  (sqlite-select db
                 "SELECT c.value,count(*),avg(r.num) FROM fields s
                  JOIN fields c ON c.note=s.note AND c.name='category'
                  JOIN fields r ON r.note=s.note AND r.name='rating'
                  WHERE s.name='status' AND s.value='open' AND r.num IS NOT NULL
                  GROUP BY c.value ORDER BY c.value"))

(defun md-store-sqlite--incoming (db path)
  "Return distinct files in DB linking to PATH or its unique block IDs."
  (mapcar
   #'car
   (sqlite-select
    db "SELECT DISTINCT src.path FROM links l
        JOIN notes src ON src.id=l.note
        WHERE l.target IN (
          SELECT path FROM notes WHERE path=?1
          UNION ALL
          SELECT b.bid FROM blocks b JOIN notes n ON n.id=b.note
          WHERE n.path=?1 AND b.bid IS NOT NULL
          AND (SELECT count(*) FROM blocks WHERE bid=b.bid)=1)"
    (list path))))

(provide 'md-store-sqlite)
;;; md-store-sqlite.el ends here
