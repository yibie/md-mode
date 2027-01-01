;;; md-store-map.el --- Windowed reads for note graphs -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Part of md-store.  Read current effective rows from the same index as
;; the workspace.  A graph request never calls `md-store-network' or reads
;; Markdown.  The SQL and in-memory paths share result and ordering rules.

;;; Code:

(require 'cl-lib)
(require 'md-store)
(require 'md-store-sql)
(require 'seq)
(require 'sqlite)
(require 'subr-x)

(defun md-store-map-note (store file)
  "Return title and revision of FILE in STORE, or nil if absent."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (when-let* ((row (car (sqlite-select db "SELECT title,digest FROM v_notes
                                               WHERE path=?" (list file)))))
        (list :file file :title (car row) :digest (cadr row)))
    (gethash file (md-store-notes store))))

(defconst md-store-map--destination
  "CASE WHEN l.kind='file' THEN (SELECT id FROM v_notes WHERE path=l.target)
    ELSE (SELECT b.note FROM v_blocks b WHERE b.bid=l.target AND NOT EXISTS
          (SELECT 1 FROM v_blocks other WHERE other.bid=b.bid
           AND (other.note<>b.note OR other.pos<>b.pos))) END"
  "Unique destination note of link l.  Duplicate block IDs resolve to NULL.")

(defun md-store-map--sql-neighbors (db file options)
  "Read one grouped page of relations in DB for FILE with OPTIONS."
  (let* ((kind (plist-get options :kind))
         (direction (plist-get options :direction))
         (query (plist-get options :query))
         (test (when query (md-store-sql--predicate query)))
         (clause (if kind " AND l.kind=?" ""))
         (arg (when kind (list (symbol-name kind))))
         incoming outgoing)
    (unless (eq direction 'out)
      (setq incoming
            (concat "SELECT l.note id,1 inc,0 outg FROM v_links l
                     WHERE l.target IN (" md-store-sql--targets ")" clause)))
    (unless (eq direction 'in)
      (setq outgoing
            (concat "SELECT " md-store-map--destination " id,0 inc,1 outg
                     FROM v_links l WHERE l.note=(SELECT id FROM v_notes WHERE path=?)"
                    clause)))
    (let* ((rows
            (sqlite-select
             db (concat "WITH edges AS ("
                        (string-join (delq nil (list incoming outgoing)) " UNION ALL ")
                        "), merged AS (SELECT id,sum(inc) i,sum(outg) o
                         FROM edges WHERE id IS NOT NULL GROUP BY id)
                         SELECT n.path,i,o,n.title,count(*) OVER ()
                         FROM merged CROSS JOIN v_notes n WHERE n.id=merged.id"
                        (when test (concat " AND (" (car test) ")"))
                        " ORDER BY n.path LIMIT ? OFFSET ?")
             (append (when incoming (append (list file file) arg))
                     (when outgoing (cons file arg)) (cdr test)
                     (list (plist-get options :limit) (plist-get options :offset))))))
      (list (or (nth 4 (car rows)) 0)
            (cl-loop for (path inc out title) in rows
                     collect (list :file path :in inc :out out :title title))))))

(defun md-store-map--memory-neighbors (store file options)
  "Read one grouped page for FILE in memory STORE with OPTIONS."
  (let* ((kind (plist-get options :kind))
         (direction (plist-get options :direction))
         (query (plist-get options :query))
         (test (when query (cdr (md-store--plan store query))))
         (notes (md-store-notes store))
         (groups (make-hash-table :test #'equal)))
    (cl-labels ((count-link
                  (edge path index)
                  (when (and path (or (not kind) (eq kind (plist-get edge :kind)))
                             (or (not test) (funcall test path)))
                    (cl-incf (aref (or (gethash path groups)
                                       (puthash path (vector 0 0) groups))
                                   index)))))
      (unless (eq direction 'out)
        (dolist (edge (md-store--incoming store file))
          (count-link edge (plist-get edge :from) 0)))
      (unless (eq direction 'in)
        (dolist (edge (md-store--outgoing store (gethash file notes)))
          (count-link edge (car (md-store--destination store (plist-get edge :target))) 1))))
    (list (hash-table-count groups)
          (cl-loop for path in (seq-take
                                (nthcdr (plist-get options :offset)
                                        (sort (hash-table-keys groups) #'string<))
                                (plist-get options :limit))
                   for pair = (gethash path groups)
                   collect (list :file path :in (aref pair 0) :out (aref pair 1)
                                 :title (plist-get (gethash path notes) :title))))))

(defun md-store-map-neighbors (store file options)
  "Return (TOTAL ROWS) of active links around FILE in STORE.
OPTIONS specifies :limit, :offset and optional :direction (in or out),
:kind (file, block or embed) and :query in `md-store-query' syntax.
Count occurrences, but paginate unique paths.  A self-link counts once
on each side.  An empty or past-end page returns no rows."
  (md-store-check store)
  (unless (and (natnump (plist-get options :offset))
               (natnump (plist-get options :limit)) (> (plist-get options :limit) 0))
    (user-error "Invalid graph page"))
  (if-let* ((db (md-store-db store)))
      (md-store-map--sql-neighbors db file options)
    (md-store-map--memory-neighbors store file options)))

(defun md-store-map-topics (store offset limit)
  "Return (TOTAL ROWS) for tag communities in STORE from OFFSET up to LIMIT.
Each row is (TAG COUNT).  A nil TAG represents notes with no tags."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (let ((rows (sqlite-select
                   db "WITH groupset AS (
                       SELECT tag,count(*) n FROM v_tags GROUP BY tag
                       UNION ALL SELECT NULL,count(*) FROM v_notes
                         WHERE id NOT IN (SELECT note FROM v_tags) HAVING count(*)>0)
                       SELECT tag,n,count(*) OVER () FROM groupset
                       ORDER BY n DESC,tag LIMIT ? OFFSET ?" (list limit offset))))
        (list (or (nth 2 (car rows)) 0)
              (cl-loop for (tag n) in rows collect (list tag n))))
    (let* ((tags (md-store-tags store))
           (bare (cl-loop for row being the hash-values of (md-store-notes store)
                          count (null (plist-get row :tags))))
           (groups (cl-loop for name being the hash-keys of tags
                            collect (list name (hash-table-count (gethash name tags))))))
      (when (> bare 0) (push (list nil bare) groups))
      (setq groups
            (sort groups (lambda (a b)
                           (if (= (cadr a) (cadr b))
                               (string< (or (car a) "") (or (car b) ""))
                             (> (cadr a) (cadr b))))))
      (list (length groups) (seq-take (nthcdr offset groups) limit)))))

(defun md-store-map-topic-count (store topic)
  "Count notes in TOPIC after refreshing STORE, including draft tags."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (caar (if (eq topic 'untagged)
                (sqlite-select db "SELECT count(*) FROM v_notes WHERE id NOT IN
                                   (SELECT note FROM v_tags)")
              (sqlite-select db "SELECT count(*) FROM v_tags WHERE tag=?" (list topic))))
    (if (eq topic 'untagged)
        (cl-loop for row being the hash-values of (md-store-notes store)
                 count (null (plist-get row :tags)))
      (if-let* ((files (gethash topic (md-store-tags store))))
          (hash-table-count files)
        0))))

(defun md-store-map-notes (store topic offset limit &optional search)
  "Return notes in STORE for TOPIC starting at OFFSET, at most LIMIT.
TOPIC is a tag, `untagged' or nil for every note.  SEARCH is a literal
case-insensitive substring of the title or relative path."
  (md-store-check store)
  (let ((needle (and (not (string-empty-p (or search ""))) (downcase search))))
    (if-let* ((db (md-store-db store)))
        (cl-loop
         for (file title) in
         (sqlite-select
          db (concat "SELECT path,title FROM v_notes WHERE 1"
                     (cond ((eq topic 'untagged) " AND id NOT IN (SELECT note FROM v_tags)")
                           (topic " AND id IN (SELECT note FROM v_tags WHERE tag=?)"))
                     (when needle " AND (instr(relative,?) OR instr(folded,?))")
                     " ORDER BY path LIMIT ? OFFSET ?")
          (append (when (stringp topic) (list topic))
                  (when needle (list needle needle)) (list limit offset)))
         collect (list :file file :title title))
      (let* ((notes (md-store-notes store))
             (keys (if (stringp topic) (gethash topic (md-store-tags store)) notes))
             (paths (and keys (sort (hash-table-keys keys) #'string<)))
             (left offset) rows)
        (while (and paths (> limit 0))
          (let* ((file (pop paths)) (row (gethash file notes)))
            (when (and (or (not (eq topic 'untagged)) (not (plist-get row :tags)))
                       (or (not needle)
                           (string-search needle (downcase (plist-get row :path)))
                           (string-search needle (downcase (plist-get row :title)))))
              (if (> left 0) (cl-decf left)
                (push (list :file file :title (plist-get row :title)) rows)
                (cl-decf limit)))))
        (nreverse rows)))))

(defun md-store-map-outgoing (store file &optional visible context)
  "Read resolved links of FILE in STORE as (POS PATH DESTINATION KIND).
Restrict destinations to VISIBLE files if provided.  With CONTEXT, append
the indexed excerpt for each link.  DESTINATION is nil
for a file link and the target block offset for a block link or embed."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (sqlite-select
       db (concat "SELECT l.pos,n.path,
                   (SELECT pos FROM v_blocks WHERE bid=l.target AND note=n.id),
                   l.kind" (when context ",l.context")
                   " FROM v_links l CROSS JOIN v_notes n WHERE l.note=
                   (SELECT id FROM v_notes WHERE path=?) AND n.id="
                   md-store-map--destination
                   (when visible
                     (concat " AND n.path IN ("
                             (mapconcat (lambda (_) "?") visible ",") ")"))
                   " ORDER BY l.pos")
       (cons file visible))
    ;; The parser gathers block references and file links in separate passes.
    (sort (cl-loop for link in (md-store--outgoing
                                store (gethash file (md-store-notes store)))
                   for (path . block) = (md-store--destination store (plist-get link :target))
                   when (and path (or (not visible) (member path visible)))
                   collect (append (list (plist-get link :position) path
                                         (unless (eq (plist-get link :kind) 'file)
                                           (plist-get block :position))
                                         (symbol-name (plist-get link :kind)))
                                   (when context (list (plist-get link :context)))))
          (lambda (a b) (< (car a) (car b))))))

(defun md-store-map-blocks (store file offset limit)
  "Return (TOTAL ROWS) for indexed blocks of FILE in STORE at OFFSET, LIMIT.
Count inbound references only to uniquely owned block IDs.  Use the
following block's start as the end of a block's own text, not its subtree."
  (md-store-check store)
  (let* ((db (md-store-db store))
         (all (unless db (cl-remove-if
                          (lambda (b) (plist-get b :metadata))
                          (plist-get (gethash file (md-store-notes store)) :blocks))))
         (raw (if db
                  (sqlite-select
                   db "SELECT pos,kind,label,line,bid,end_pos,parent,count(*) OVER ()
                       FROM v_blocks WHERE note=(SELECT id FROM v_notes WHERE path=?)
                       AND metadata=0 ORDER BY pos LIMIT ? OFFSET ?"
                   (list file (1+ limit) offset))
                (cl-loop for obj in (seq-take (nthcdr offset all) (1+ limit))
                         collect (list (plist-get obj :position)
                                       (symbol-name (plist-get obj :kind))
                                       (plist-get obj :label) (plist-get obj :line)
                                       (plist-get obj :id) (plist-get obj :end)
                                       (plist-get obj :parent)))))
         (links (md-store-map-outgoing store file nil t)))
    (list (if db (or (nth 7 (car raw)) 0) (length all))
          (cl-loop for ((pos kind label line id end parent) next) on raw
                   repeat limit
                   for stop = (min end (or (car next) end))
                   for incoming = (cond
                                   ((not id) 0)
                                   (db (caar (sqlite-select
                                              db "SELECT count(*) FROM v_links
                                                  WHERE target=? AND
                                                  (SELECT count(*) FROM v_blocks WHERE bid=?)=1"
                                              (list id id))))
                                   ((md-store--destination store id)
                                    (length (md-store--links-to store id)))
                                   (t 0))
                   do (while (and links (< (caar links) pos)) (pop links))
                   collect (list :position pos :kind kind :title label :line line :id id
                                 :parent parent :in incoming :links
                                 (cl-loop while (and links (< (caar links) stop))
                                          collect (pop links)))))))

;;;; Block-to-block connections

(defun md-store-map--sql-endpoint (db key)
  "Read a block in DB by ID or by a (FILE . POSITION) KEY.
For a link position take its nearest preceding non-metadata start.
The next such start bounds the owner's own text, not its subtree."
  (let ((by-id (stringp key)))
    (car
     (sqlite-select
      db (concat
          "SELECT (SELECT path FROM v_notes WHERE id=b.note),
                  (SELECT digest FROM v_notes WHERE id=b.note),
                  b.pos,b.line,b.kind,b.label,
                  CASE WHEN b.bid IS NOT NULL AND NOT EXISTS
                    (SELECT 1 FROM v_blocks other WHERE other.bid=b.bid
                     AND (other.note<>b.note OR other.pos<>b.pos))
                  THEN b.bid END,
                  min(b.end_pos,coalesce((SELECT pos FROM v_blocks
                    WHERE note=b.note AND pos>b.pos AND metadata=0
                    ORDER BY pos LIMIT 1),b.end_pos))
           FROM v_blocks b WHERE b.metadata=0 AND "
          (if by-id "b.bid=?"
            "b.note=(SELECT id FROM v_notes WHERE path=?) AND b.pos<=?
             ORDER BY b.pos DESC")
          " LIMIT 1")
      (if by-id (list key) (list (car key) (cdr key)))))))

(defun md-store-map--memory-endpoint (store key)
  "Read a unique ID or (FILE . POSITION) KEY from memory STORE."
  (let* ((owner (and (stringp key) (md-store--destination store key)))
         (file (if (consp key) (car key) (car owner)))
         (pos (if (consp key) (cdr key) (plist-get (cdr owner) :position)))
         (note (gethash file (md-store-notes store)))
         (blocks (plist-get note :blocks))
         block stop)
    (while (and blocks (not stop))
      (let ((next (pop blocks)))
        (unless (plist-get next :metadata)
          (if (<= (plist-get next :position) pos)
              (setq block next)
            (setq stop (plist-get next :position))))))
    (when block
      (let ((id (plist-get block :id))
            (end (plist-get block :end)))
        (list file (plist-get note :digest) (plist-get block :position)
              (plist-get block :line) (symbol-name (plist-get block :kind))
              (plist-get block :label)
              (and id (md-store--destination store id) id)
              (min end (or stop end)))))))

(defun md-store-map--endpoint (store key)
  "Resolve KEY in STORE to a block, omitting ambiguous ID lookups."
  (pcase (if-let* ((db (md-store-db store)))
             (md-store-map--sql-endpoint db key)
           (md-store-map--memory-endpoint store key))
    (`(,file ,digest ,pos ,line ,kind ,label ,id ,end)
     (when (if (stringp key) (equal id key) (< (cdr key) end))
       (list :type 'block :file file :digest digest :position pos :end end
             :line line :kind kind :title label :id id :key (cons file pos))))))

(defun md-store-map--sql-links (db center offset limit)
  "Read LIMIT active references from OFFSET in DB, optionally around CENTER."
  (let ((id (plist-get center :id)))
    ;; In the overview, drive the query from the ordered path index and
    ;; look up links per note.  A focused query instead starts at the
    ;; outgoing and incoming indexes.  EXISTS keeps both halves of the
    ;; draft overlay indexable; a correlated COUNT materializes all blocks.
    (sqlite-select
     db (concat
         (if center
             "SELECT (SELECT path FROM v_notes WHERE id=l.note) AS path,
                     l.pos,l.target,l.kind,l.context FROM v_links l"
           "SELECT n.path,l.pos,l.target,l.kind,l.context
            FROM v_notes n CROSS JOIN v_links l ON l.note=n.id")
         ;; A note field can point at a block without having a source
         ;; block.  Exclude these before LIMIT so they consume no slots.
         " WHERE l.kind IN ('block','embed')
             AND EXISTS (SELECT 1 FROM v_blocks s WHERE s.note=l.note
                          AND s.pos<=l.pos AND s.metadata=0)"
         (when center
           (concat " AND ((l.note=(SELECT id FROM v_notes WHERE path=?)
                     AND l.pos>=? AND l.pos<?)"
                   (when id " OR l.target=?") ")"))
         " AND EXISTS (SELECT 1 FROM v_blocks b WHERE b.bid=l.target AND b.metadata=0
                AND NOT EXISTS (SELECT 1 FROM v_blocks other WHERE other.bid=b.bid
                                AND (other.note<>b.note OR other.pos<>b.pos)))
           ORDER BY path,l.pos LIMIT ? OFFSET ?")
     (append (when center (list (plist-get center :file) (plist-get center :position)
                                (plist-get center :end)))
             (when id (list id)) (list limit offset)))))

(defun md-store-map--memory-links (store center offset limit)
  "Read LIMIT references from memory STORE at OFFSET around optional CENTER."
  (let* ((notes (md-store-notes store))
         (file (plist-get center :file))
         (id (plist-get center :id))
         (incoming (and id (md-store--links-to store id)))
         (paths (if center
                    (delete-dups (cons file (mapcar (lambda (l) (plist-get l :from))
                                                    incoming)))
                  (hash-table-keys notes)))
         rows)
    (catch 'enough
      (dolist (path (sort paths #'string<))
        (let* ((note (gethash path notes))
               (start (plist-get (car (plist-get note :blocks)) :position)))
          (dolist (link (md-store--outgoing store note))
            (let ((pos (plist-get link :position))
                  (target (plist-get link :target)))
              (when (and start (<= start pos) (memq (plist-get link :kind) '(block embed))
                         (or (not center) (equal target id)
                             (and (equal file path) (<= (plist-get center :position) pos)
                                  (< pos (plist-get center :end))))
                         (when-let* ((owner (md-store--destination store target)))
                           (not (plist-get (cdr owner) :metadata))))
                (if (> offset 0) (cl-decf offset)
                  (push (list path pos target (symbol-name (plist-get link :kind))
                              (plist-get link :context)) rows)
                  (when (zerop (cl-decf limit)) (throw 'enough nil)))))))))
    (nreverse rows)))

(defun md-store-map-connections (store anchor offset limit)
  "Read up to LIMIT block links in STORE from OFFSET, ordered by source.
ANCHOR is nil for the workspace, or a block with :id or a revision-checked
:file, :position and :digest.  Return :rows with both endpoints, :more
for a further page and :center for a resolved anchor.  Never substitute
a file, a title or a nearby block for a missing anchor."
  (md-store-check store)
  (unless (and (natnump offset) (natnump limit) (> limit 0))
    (user-error "Invalid block graph page"))
  (let* ((id (plist-get anchor :id))
         (center (when anchor
                   (md-store-map--endpoint
                    store (or id (cons (plist-get anchor :file)
                                       (plist-get anchor :position))))))
         (cache (make-hash-table :test #'equal)))
    (if (and anchor (not (and center (or id (equal (plist-get center :digest)
                                                   (plist-get anchor :digest))))))
        (list :unavailable t)
      ;; Fetch one extra occurrence instead of counting the whole workspace.
      (let ((raw (if-let* ((db (md-store-db store)))
                     (md-store-map--sql-links db center offset (1+ limit))
                   (md-store-map--memory-links store center offset (1+ limit)))))
        (cl-labels ((endpoint (key)
                      (or (gethash key cache)
                          (puthash key (md-store-map--endpoint store key) cache))))
          (list :center center :more (> (length raw) limit)
                :rows
                (cl-loop for (file pos target kind context) in raw
                         repeat limit
                         for from = (endpoint (cons file pos))
                         for to = (endpoint target)
                         when (and from to)
                         collect (list :from from :to to :position pos
                                       :kind kind :context context))))))))

(provide 'md-store-map)
;;; md-store-map.el ends here
