;;; md-store.el --- Index local Markdown note metadata -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Keep one workspace active.  Collect a note's properties, block
;; locations, tags and raw links together.  Resolve edges against current
;; owners, never a guessed first match.  An index is for browsing only:
;; editing, moves and jumps still validate their actual sources.
;; Only metadata decoded from disk may enter the private SQLite cache.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'md-block)
(require 'md-embed)
(require 'md-store-link)
(require 'md-store-sql)
(require 'md-property-source)
(require 'md-tag)

(cl-defstruct (md-store (:constructor md-store--make))
  "Metadata for one ROOT.  Treat records and index tables as read-only."
  root db cache revision
  ;; All rows for the memory backend; only live buffers when using SQL.
  (notes (make-hash-table :test #'equal))
  (fields (make-hash-table :test #'equal))
  (tags (make-hash-table :test #'equal))
  (owners (make-hash-table :test #'equal))
  (references (make-hash-table :test #'equal))
  (memory-block-count 0)
  (generation 0)
  ;; Where wiki links lead, see `md-store--resolve-links', and the stored
  ;; links by what they lead to.
  wiki mentions
  previous-live dirty graph object-cache task-cache palette-cache palette-directory
  tag-completions parent)

(defvar md-store--current nil
  "Most recently synchronized store, or nil before first use.")

;;;; Source extraction

(defalias 'md-store--value #'md-property-scalar)
(defalias 'md-store-front-matter #'md-property-front-matter)

(defun md-store--heading (file)
  "Return the first real heading in the current buffer or the base of FILE."
  (let ((node (seq-find (lambda (n) (eq 'heading (plist-get n :type)))
                        (md-syntax-nodes))))
    (if node
        (string-trim (replace-regexp-in-string
                      md-syntax-block-id-regexp "" (plist-get node :title)))
      (file-name-base file))))

(defun md-store-excerpt (position)
  "Return a single readable source line around POSITION."
  (save-excursion
    (goto-char position)
    (let* ((line (buffer-substring-no-properties (pos-bol) (pos-eol)))
           (start (max 0 (- position (pos-bol) 35))))
      (truncate-string-to-width
       (string-trim (md-embed--plain
                     (replace-regexp-in-string md-syntax-block-id-regexp ""
                                               (substring line start))))
       110 nil nil "…"))))

(defun md-store--file-links (directory spans)
  "Collect active, non-image Markdown note paths in DIRECTORY within SPANS."
  (goto-char 1)
  (let ((case-fold-search nil) links)
    (while (re-search-forward
            "\\[[^]\n]+\\](\\(?:<\\([^>\n]+\\.md\\)\\(?:#[^>\n]*\\)?>\\|\\([^() \n]+\\.md\\)\\(?:#[^)\n]*\\)?\\))"
            nil t)
      (let* ((pos (match-beginning 0))
             (end (match-end 0))
             (raw (or (match-string 1) (match-string 2)))
             (path (if (string-search "%" raw)
                       (decode-coding-string
                        (url-unhex-string (encode-coding-string raw 'utf-8)) 'utf-8)
                     raw)))
        (while (and spans (<= (cdar spans) pos)) (pop spans))
        (when (and spans (<= (caar spans) pos) (<= end (cdar spans))
                   (not (eq (char-before pos) ?!))
                   (not (string-match-p "\\`[/~]\\|[:\n\r\0]" path)))
          (push (cons (expand-file-name path directory) pos) links))))
    (nreverse links)))

(defun md-store--link-context (pos close)
  "Keep the field prefix of a link at POS, with front matter ending at CLOSE."
  (save-excursion
    (goto-char pos)
    (beginning-of-line)
    (skip-chars-forward " ")
    (cond
     ((and (< pos close) (looking-at md-store-key-regexp))
      (let ((name (match-string-no-properties 0)))
        (end-of-line)
        (skip-chars-backward " \t" pos)
        (concat name ":: " (truncate-string-to-width
                             (md-embed-plain-text
                              (buffer-substring-no-properties pos (1- (point))))
                             100 nil nil "…"))))
     ;; An excerpt normally starts at most 35 characters before the link.
     ;; Do not silently turn a long predicate into a different field name.
     ((and (> (- pos (point)) 35) (looking-at md-property-line-regexp)
           (eql pos (match-beginning 2)))
      (concat (match-string-no-properties 1) ":: "
              (truncate-string-to-width (md-embed-plain-text (match-string-no-properties 2))
                                        100 nil nil "…")))
     (t (md-store-excerpt pos)))))

(defun md-store--links (root file spans nodes front)
  "Collect active links from FILE under ROOT in SPANS and FRONT.
Use NODES for embeds."
  (let ((directory (file-name-directory (substring file (length root))))
        (embeds (md-embed-positions nodes))
        (spans (md-property-link-spans spans front))
        (close (or (plist-get front :close) 0)) links)
    (cl-labels ((record (target pos &optional kind)
                  (while (and embeds (< (car embeds) pos)) (pop embeds))
                  (push (list :from file :position pos :target target
                              :name (when (< pos close) (md-property-name-at front pos))
                              :kind (cond (kind)
                                          ((file-name-absolute-p target) 'file)
                                          ((eql pos (car embeds)) 'embed)
                                          (t 'block))
                              :line (line-number-at-pos pos)
                              :context (md-store--link-context pos close)) links)))
      (md-block--map-backlinks #'record spans)
      (pcase-dolist (`(,target . ,pos)
                     (md-store--file-links (file-name-directory file) spans))
        (record target pos))
      (pcase-dolist (`(,content ,pos ,_end ,embed)
                     (append (md-property-wiki-links front) (md-syntax-wiki-links)))
        (when-let* ((name (md-store-link-name content)))
          (record (md-store-link-raw (or directory "") name) pos
                  (if embed 'embed 'file)))))
    (nreverse links)))

(defun md-store--parse (root file source stamp)
  "Build a replacement record for FILE under ROOT from SOURCE and STAMP."
  (with-temp-buffer
    (insert source)
    (let* ((front (md-store-front-matter))
           (fields (plist-get front :fields))
           (title (or (cdr (assoc "title" fields)) (md-store--heading file)))
           (nodes (md-syntax-blocks))
           (spans (and nodes (md-syntax-active-spans nodes)))
           (blocks (md-property-source-blocks nodes spans))
           (paths (md-tag-index-blocks blocks (md-tag-occurrences spans))))
      (list :file file :path (substring file (length root))
            :stamp stamp :digest (if (stringp stamp) stamp (secure-hash 'sha256 source))
            :title title :unsupported (plist-get front :unsupported)
            :fields fields :tags (md-tag-expand
                                   (append (md-tag-values (cdr (assoc "tags" fields))) paths))
            :blocks blocks
            :schemas (md-property-source-schemas nodes)
            :links (md-store--links root file (md-syntax-link-spans nodes)
                                    nodes front)))))

;;;; Incremental indexing

(defun md-store--bucket (table key)
  "Return or create a small equal hash table at KEY in TABLE."
  (or (gethash key table)
      (puthash key (make-hash-table :test #'equal :size 1) table)))

(defun md-store-row-id (row)
  "Return an opaque table key for ROW, distinct even within the same file."
  (or (plist-get row :row-id) (plist-get row :file)))

(defun md-store--index (store row remove)
  "Index ROW in STORE, or remove its postings when REMOVE is non-nil."
  (let ((file (md-store-row-id row))
        (fields (md-store-fields store))
        (tags (md-store-tags store))
        (owners (md-store-owners store))
        (refs (md-store-references store)))
    (pcase-dolist (`(,key . ,value) (plist-get row :fields))
      (let* ((values (md-store--bucket fields key))
             (files (md-store--bucket values value)))
        (if remove
            (progn
              (remhash file files)
              (when (zerop (hash-table-count files)) (remhash value values))
              (when (zerop (hash-table-count values)) (remhash key fields)))
          (puthash file t files))))
    (dolist (tag (plist-get row :tags))
      (let ((files (md-store--bucket tags tag)))
        (if remove
            (progn
              (remhash file files)
              (when (zerop (hash-table-count files)) (remhash tag tags)))
          (puthash file t files))))
    (dolist (block (plist-get row :blocks))
      (cl-incf (md-store-memory-block-count store) (if remove -1 1))
      (when-let* ((id (plist-get block :id)))
        (if remove
            (let ((rest (cl-delete block (gethash id owners) :key #'cdr :test #'eq)))
              (if rest (puthash id rest owners) (remhash id owners)))
          (push (cons file block) (gethash id owners)))))
    (dolist (edge (plist-get row :links))
      (let ((key (plist-get edge :target)))
        (if remove
            (let ((rest (delq edge (gethash key refs))))
              (if rest (puthash key rest refs) (remhash key refs)))
          (push edge (gethash key refs)))))
    (if remove (remhash file (md-store-notes store))
      (puthash file row (md-store-notes store)))))

(defun md-store--stamp (file)
  "Identify a closed FILE by its filesystem revision, not just its size."
  (let ((attrs (file-attributes file)))
    (unless (and attrs (null (file-attribute-type attrs)) (file-readable-p file))
      (user-error "Missing, symbolic or unreadable note: %s" file))
    (list (file-attribute-modification-time attrs)
          (file-attribute-status-change-time attrs)
          (file-attribute-size attrs) (file-attribute-inode-number attrs)
          (file-attribute-device-number attrs))))

(defun md-store--replacement (store file buffer force)
  "Read FILE or live BUFFER if its revision in STORE changed or FORCE is set."
  (let* ((old (gethash file (md-store-notes store)))
         (source
          (when buffer
            (with-current-buffer buffer
              (unless (verify-visited-file-modtime buffer)
                (user-error "Note changed externally; reconcile first: %s" file))
              (md-block--source))))
         (stamp (if buffer (secure-hash 'sha256 source) (md-store--stamp file))))
    (when (or force (not (equal stamp (plist-get old (if buffer :digest :stamp)))))
      (unless buffer
        (setq source (plist-get (md-block--read-note file) :source))
        (unless (equal stamp (md-store--stamp file))
          (user-error "Note changed during indexing: %s" file)))
      (md-store--parse (md-store-root store) file source stamp))))

(defun md-store--sync (store full file)
  "Stage changes to STORE from live sources and optionally FILE.
If FULL, enumerate the root too.  Never publish a partially read batch."
  (let* ((live (md-block--live-notes))
         (open (mapcar #'car live))
         (buffers (make-hash-table :test #'equal))
         (notes (md-store-notes store))
         (seen (and full (make-hash-table :test #'equal)))
         (paths (if full (md-block--files)
                  (append (when file (list file)) (md-store-dirty store)
                          (md-store-previous-live store) nil)))
         changes deleted)
    (dolist (pair live) (puthash (car pair) (cdr pair) buffers))
    (dolist (path (delete-dups (append open paths)))
      (let ((buffer (gethash path buffers)))
        (when seen (puthash path t seen))
        (unless (or full buffer)
          ;; A closed draft's parent might have become a symbolic link.
          (md-block--file path))
        (if (or full buffer (file-exists-p path))
            (when-let* ((row (md-store--replacement store path buffer
                                                    (or (eq file t) (equal file path)))))
              (push row changes))
          (push path deleted))))
    (when seen
      (maphash (lambda (path _row)
                 (unless (gethash path seen) (push path deleted)))
               notes))
    ;; All potentially failing I/O and parsing finished before this point.
    (let ((inhibit-quit t))
      (when (or changes deleted)
        (setf (md-store-graph store) nil)
        (cl-incf (md-store-generation store))
        (dolist (path deleted)
          (when-let* ((old (gethash path notes))) (md-store--index store old t)))
        (dolist (row changes)
          (when-let* ((old (gethash (plist-get row :file) notes)))
            (md-store--index store old t))
          (md-store--index store row nil)))
      (when (or changes deleted (md-store--wiki-stale-p store))
        (md-store--publish-links store (md-store--resolve-links store)))
      (setf (md-store-previous-live store) open
            (md-store-dirty store) nil))
    store))

;;;; Wiki links

(defun md-store--concept-file (store)
  "Return the canonical path of the concept file in STORE."
  (expand-file-name md-store-concept-file (md-store-root store)))

(defun md-store--wiki-stale-p (store)
  "Return non-nil if STORE never resolved links with the current settings."
  (not (equal (plist-get (md-store-wiki store) :concepts)
              (md-store--concept-file store))))

(defun md-store--link-names (store)
  "Return (PATHS . CONCEPTS), the names a wiki link can lead to in STORE."
  (let ((db (md-store-db store))
        (concepts (md-store--concept-file store)))
    (if db
        (cons (mapcar #'car (sqlite-select db "SELECT path FROM v_notes"))
              (md-store-sql--concepts db concepts))
      (cons (hash-table-keys (md-store-notes store))
            (cl-loop for block in (plist-get (gethash concepts (md-store-notes store))
                                             :blocks)
                     when (and (eq (plist-get block :kind) 'heading)
                               (plist-get block :id))
                     collect (cons (plist-get block :label) (plist-get block :id)))))))

(defun md-store--wiki-links-p (store)
  "Return non-nil if any note in STORE contains a wiki link."
  (if-let* ((db (md-store-db store)))
      (md-store-sql--raw-p db)
    (cl-loop for target being the hash-keys of (md-store-references store)
             thereis (md-store-link-raw-p target))))

(defun md-store--link-table (store)
  "Return the names that wiki links in STORE can lead to, reading them if needed."
  (let ((state (md-store-wiki store)))
    (or (plist-get state :table)
        (let ((names (md-store--link-names store)))
          (setf (md-store-wiki store)
                (plist-put (plist-put state :names names) :table
                           (md-store-link-table (md-store-root store)
                                                (car names) (cdr names))))
          (plist-get (md-store-wiki store) :table)))))

(defun md-store--resolve-links (store &optional drafts)
  "Work out where the wiki links in STORE lead, without changing it.
Return (STATE . TARGETS) for `md-store--publish-links', where TARGETS is
an alist from stored links to what they lead to.  While the names stay
the same, only links not seen before need an answer.  With DRAFTS, no
saved note changed, so only drafts can contain any."
  (let* ((old (md-store-wiki store))
         ;; Without any links, do not read the names of every note.  A
         ;; reader that needs them asks `md-store--link-table'.
         (names (when (or (plist-get old :names) (md-store--wiki-links-p store))
                  (md-store--link-names store)))
         (same (and (not (md-store--wiki-stale-p store))
                    (equal names (plist-get old :names))))
         (state (if same old
                  (list :concepts (md-store--concept-file store) :names names
                        :table (when names
                                 (md-store-link-table (md-store-root store)
                                                      (car names) (cdr names)))
                        :targets (make-hash-table :test #'equal))))
         (known (plist-get state :targets))
         (raws (if-let* ((db (md-store-db store)))
                   (md-store-sql--raw-links db same drafts)
                 (cl-remove-if-not #'md-store-link-raw-p
                                   (hash-table-keys (md-store-references store))))))
    (cons state (cl-loop for raw in raws
                         unless (gethash raw known)
                         collect (cons raw (md-store-link-resolve
                                            (plist-get state :table) raw))))))

(defun md-store--publish-links (store resolved)
  "Make RESOLVED from `md-store--resolve-links' the links of STORE."
  (pcase-let* ((`(,state . ,targets) resolved)
               (same (eq state (md-store-wiki store)))
               (mentions (if same (md-store-mentions store)
                           (make-hash-table :test #'equal))))
    (pcase-dolist (`(,raw . ,target) targets)
      (puthash raw target (plist-get state :targets))
      (push raw (gethash target mentions)))
    (setf (md-store-wiki store) state
          (md-store-mentions store) mentions)))

(defun md-store--edge (store edge)
  "Return EDGE of the memory STORE with its current target and kind.
Never modify EDGE: postings are removed under the target as written."
  (if-let* (((md-store-link-raw-p (plist-get edge :target)))
            (wiki (md-store-wiki store))
            (target (gethash (plist-get edge :target) (plist-get wiki :targets))))
      (plist-put (plist-put (copy-sequence edge) :target target) :kind
                 (if (string-prefix-p "mb-" target) 'block 'file))
    edge))

(defun md-store--outgoing (store row)
  "Return the links of note ROW in the memory STORE with current targets."
  (mapcar (lambda (edge) (md-store--edge store edge)) (plist-get row :links)))

(defun md-store--links-to (store target)
  "Return all links in the memory STORE that currently lead to TARGET."
  (append (unless (md-store-link-raw-p target)
            (gethash target (md-store-references store)))
          (cl-loop for raw in (and (md-store-mentions store)
                                   (gethash target (md-store-mentions store)))
                   append (mapcar (lambda (edge) (md-store--edge store edge))
                                  (gethash raw (md-store-references store))))))

(defun md-store-resolve-name (store file name)
  "Return what a wiki link to NAME in FILE leads to in STORE.
This is a note path, the block ID of a concept, or an uncreated name as
returned by `md-store-link-unresolved'."
  (md-store-check store)
  (let ((directory (file-name-directory
                    (file-relative-name file (md-store-root store)))))
    (md-store-link-resolve (md-store--link-table store)
                           (md-store-link-raw (or directory "") name))))

(defun md-store-unresolved (store)
  "Return (NAME LINKS NOTES) for each uncreated name in STORE.
LINKS counts occurrences and NOTES the notes containing them.  Put the
most used name first.  Names differing in case are separate."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (md-store-sql--unresolved db)
    (let (rows)
      (maphash
       (lambda (target _raws)
         ;; An edited draft can leave behind a link that no note has.
         (when-let* (((md-store-link-raw-p target))
                     (edges (md-store--links-to store target)))
           (push (list (substring target 2) (length edges)
                       (length (delete-dups (mapcar (lambda (e) (plist-get e :from))
                                                    edges))))
                 rows)))
       (md-store-mentions store))
      (sort rows (lambda (a b)
                   (if (= (cadr a) (cadr b)) (string< (car a) (car b))
                     (> (cadr a) (cadr b))))))))

(defun md-store-mentions-of (store target)
  "Return jump rows for all links in STORE leading to TARGET.
TARGET is a value of `md-store-resolve-name'."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (md-store-sql--incoming db "?" (list target))
    (md-store--jump-rows store (md-store--links-to store target))))

;;;; Persistent index and session ownership

(defcustom md-store-backend 'auto
  "Backend for workspace indexes, selected on demand.
`auto' uses Emacs SQLite when available and warns before using memory
otherwise.  `sqlite' requires it.  `memory' never opens a database."
  :type '(choice (const auto) (const sqlite) (const memory))
  :group 'md-block)

(defcustom md-store-cache-directory
  (expand-file-name "md-mode/index/" user-emacs-directory)
  "Private directory outside note trees for rebuildable SQLite metadata.
Saved titles, fields, paths and short link contexts may be sensitive."
  :type 'directory
  :group 'md-block)

(defun md-store-cache-file ()
  "Return the versioned cache path for the configured workspace."
  (unless (and (file-name-absolute-p md-store-cache-directory)
               (not (file-remote-p md-store-cache-directory)))
    (user-error "Choose an absolute local md-store-cache-directory"))
  ;; Older indexes missed tags separated by ideographic spaces.
  ;; v6 also distinguishes file links, block links and standalone embeds.
  ;; v7 also indexes explicit single-link note properties.
  ;; v8 also indexes wiki links, as written.
  ;; v10 also indexes tasks with custom states.
  (expand-file-name (concat "v10-" (secure-hash 'sha256 (md-block--root)) ".sqlite")
                    md-store-cache-directory))

(defun md-store--cache ()
  "Return the requested database path or nil for an Elisp store."
  (cond
   ((eq md-store-backend 'memory) nil)
   ((sqlite-available-p) (md-store-cache-file))
   ((eq md-store-backend 'sqlite)
    (user-error "SQLite unavailable; set md-store-backend to memory"))
   ((not md-store--current)
    (display-warning 'md-mode "SQLite unavailable; using a session-only index")
    nil)))

(defun md-store--close (store)
  "Release STORE and invalidate attached table snapshots."
  (when store
    (when-let* ((db (md-store-db store)))
      (sqlite-close db)
      (setf (md-store-db store) nil))
    (cl-incf (md-store-generation store))))

(defun md-store--revision (db)
  "Return the revision of DB as seen by this connection."
  (caar (sqlite-select db "PRAGMA main.data_version")))

(defun md-store-check (store &optional generation)
  "Reject a closed STORE or a snapshot inconsistent with GENERATION."
  (unless (md-store-p store)
    (user-error "No index yet; wait for the scan or refresh with g"))
  (when (md-store-parent store)
    (md-store-check (md-store-parent store) (md-store-generation store)))
  (when (or (and generation (/= generation (md-store-generation store)))
            (and (md-store-cache store)
                 (or (not (md-store-db store))
                     (/= (md-store--revision (md-store-db store))
                         (md-store-revision store)))))
    (user-error "Index changed; refresh the view with g")))

(defun md-store--sync-disk (store paths full force)
  "Update saved rows for PATHS in STORE, within a transaction.
FULL reconciles directory membership.  FORCE rereads all or one path."
  (let* ((print-length nil) (print-level nil) (print-circle nil)
         (db (md-store-db store))
         (known (and full (make-hash-table :test #'equal)))
         (remove "DELETE FROM main.notes WHERE path=?")
         changed)
    (when full
      (dolist (pair (sqlite-select db "SELECT path,stamp FROM main.notes"))
        (puthash (car pair) (cadr pair) known)))
    (dolist (file paths)
      (unless full (md-block--file file))
      (let ((old (if full (prog1 (gethash file known) (remhash file known))
                   (caar (sqlite-select db "SELECT stamp FROM main.notes WHERE path=?"
                                        (list file))))))
        (if (or full (file-exists-p file))
            (let ((stamp (md-store--stamp file)))
              (when (or (eq force t) (equal force file)
                        (not (equal old (prin1-to-string stamp))))
                ;; Never source a durable record from a visiting buffer.
                (let ((text (plist-get (md-block--read-note file) :source)))
                  (unless (equal stamp (md-store--stamp file))
                    (user-error "Note changed during indexing: %s" file))
                  (when old (sqlite-execute db remove (list file)))
                  (md-store-sql--insert
                   db (md-store--parse (md-store-root store) file text stamp) nil)
                  (setq changed t))))
          (when old
            (sqlite-execute db remove (list file))
            (setq changed t)))))
    (when full
      (maphash (lambda (path _)
                 (sqlite-execute db remove (list path))
                 (setq changed t))
               known))
    changed))

(defun md-store--sync-live (store live)
  "Stage LIVE source projections for STORE, returning (CHANGED . NOTES).
Only effective sources differing from disk need a private SQL shadow."
  (let ((db (md-store-db store))
        (notes (make-hash-table :test #'equal))
        (remove "DELETE FROM live.notes WHERE path=?")
        (before (caar (sqlite-select (md-store-db store) "SELECT count(*) FROM live.notes")))
        changed)
    (pcase-dolist (`(,path . ,buffer) live)
      (let* ((old (gethash path (md-store-notes store)))
             (text (with-current-buffer buffer
                     (unless (verify-visited-file-modtime buffer)
                       (user-error "Note changed externally; reconcile first: %s" path))
                     (md-block--source)))
             (digest (secure-hash 'sha256 text))
             (saved (caar (sqlite-select db "SELECT digest FROM main.notes WHERE path=?"
                                         (list path))))
             (shadow (not (equal saved digest)))
             (same (and (equal digest (plist-get old :digest))
                        (eq shadow (plist-get old :shadow))))
             (row (if same old (list :file path :digest digest :shadow shadow))))
        (unless same
          (when (plist-get old :shadow) (sqlite-execute db remove (list path)))
          (when shadow
            (md-store-sql--insert
             db (md-store--parse (md-store-root store) path text digest) t))
          (when (or shadow (plist-get old :shadow)) (setq changed t)))
        (puthash path row notes)))
    (maphash (lambda (path old)
               (when (and (plist-get old :shadow) (not (gethash path notes)))
                 (sqlite-execute db remove (list path))
                 (setq changed t)))
             (md-store-notes store))
    (let ((after (caar (sqlite-select db "SELECT count(*) FROM live.notes"))))
      (unless (eq (zerop before) (zerop after))
        (md-store-sql--views db (> after 0))))
    (cons changed notes)))

(defvar md-store--worker-live nil
  "Lock owners known to a disk-only worker; contains no buffer contents.")

;;;; User-initiated directory scans

(defcustom md-store-background t
  "Run interactive SQLite directory scans in a separate batch Emacs.
Programmatic `md-store-sync' is always synchronous."
  :type 'boolean
  :group 'md-block)

(defvar md-store--job nil "Current directory scan process.")
(defvar-local md-store--waiting nil "Job expected by the current view.")
(defvar md-store--checked-root nil "Root reconciled just before a callback.")
(defvar md-store--pending-saves nil "Paths saved while a directory scan ran.")

(defun md-store-pending-p ()
  "Return non-nil while the current view is waiting for a scan."
  (and md-store--job (eq md-store--waiting md-store--job)))

(defun md-store--batch ()
  "Build or reconcile one private cache from disk, never from drafts."
  (let* ((coding-system-for-read 'utf-8-unix)
         (coding-system-for-write 'utf-8-unix)
         (request (json-parse-string (read-string "") :object-type 'plist
                                     :array-type 'list))
         (md-store-backend 'sqlite)
         (md-notes-directory (plist-get request :root))
         (md-store-cache-directory (plist-get request :directory))
         (md-store--worker-live (mapcar #'list (plist-get request :open))))
    (condition-case err
        (progn
          (md-store--acquire t (eq (plist-get request :rebuild) t))
          (md-store-clear)
          (princ "done"))
      (error (princ (error-message-string err))))))

(defun md-store--cancel ()
  "Discard the pending request and its private process buffer."
  (when-let* ((job md-store--job))
    (setq md-store--job nil)
    (set-process-sentinel job #'ignore)
    (delete-process job)
    (when-let* ((buffer (process-buffer job)))
      (kill-buffer buffer))))

(defun md-store--finished (job _event)
  "Deliver JOB only to still-current views of the same workspace."
  (when (and (eq job md-store--job) (memq (process-status job) '(exit signal)))
    (setq md-store--job nil)
    (let* ((output (process-buffer job))
           (root (process-get job 'root))
           (md-store--checked-root root)
           (md-store--pending-saves (process-get job 'saves))
           (result (when (buffer-live-p output)
                     (with-current-buffer output (string-trim (buffer-string))))))
      (when (buffer-live-p output) (kill-buffer output))
      (if (not (and (zerop (process-exit-status job)) (equal result "done")))
          (message "Markdown index failed: %s" (or result "worker stopped"))
        (pcase-dolist (`(,buffer . ,callback) (process-get job 'views))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (when (eq md-store--waiting job)
                (setq md-store--waiting nil)
                (condition-case err
                    (when (and (equal root (md-block--root))
                               (equal (process-get job 'cache) (md-store--cache)))
                      (funcall callback t))
                  (error (message "Markdown index: %s" (error-message-string err))))))))))))

(defun md-store--start (root cache rebuild)
  "Start a disk-only check of ROOT at CACHE, honoring REBUILD."
  (let* ((library (file-name-directory (locate-library "md-store")))
         (default-directory library)
         (request (json-serialize
                   (list :root root :directory (file-name-directory cache)
                         :rebuild (if rebuild t :false)
                         :open (vconcat (mapcar #'car (md-block--live-notes))))))
         (output (generate-new-buffer " *md-index*"))
         ready)
    (unwind-protect
        (progn
          (setq md-store--job
                (make-process
                 :name "md-index" :buffer output :connection-type 'pipe
                 :noquery t :coding 'utf-8-unix :sentinel #'md-store--finished
                 :command (list (expand-file-name invocation-name invocation-directory)
                                "-Q" "--batch" "-L" library "-l" "md-store"
                                "-f" "md-store--batch")))
          (process-put md-store--job 'root root)
          (process-put md-store--job 'cache cache)
          (process-send-string md-store--job (concat request "\n"))
          (process-send-eof md-store--job)
          (setq ready t))
      (unless ready
        (md-store--cancel)
        (when (buffer-live-p output) (kill-buffer output))))))

(defun md-store-request (callback warm &optional rebuild)
  "Call CALLBACK with WARM, deferring cold loads and full UI refreshes.
A worker always reconciles the directory before invoking CALLBACK with t.
REBUILD forces fresh extraction.  The callback reads current live sources."
  (let* ((root (md-block--root))
         (cache (md-store--cache)))
    (if (or noninteractive (not md-store-background) (not cache)
            (and warm (md-store--matching root cache) (not md-store--job)))
        (funcall callback warm)
      (when (and md-store--job
                 (or rebuild (not (equal cache (process-get md-store--job 'cache)))))
        (md-store--cancel))
      (unless md-store--job (md-store--start root cache rebuild))
      (setq md-store--waiting md-store--job)
      (process-put md-store--job 'views
                   (cons (cons (current-buffer) callback)
                         (assq-delete-all (current-buffer) (process-get md-store--job 'views))))
      (message "Checking Markdown index in background…")
      md-store--job)))

(defun md-store--sync-sql (store full force)
  "Synchronize STORE with drafts and disk, checking all paths when FULL.
FORCE is t for a rebuild or a single file to reread."
  (let* ((db (md-store-db store))
         (live (md-block--live-notes))
         (open (mapcar #'car live))
         (paths (if full (md-block--files)
                  (delete-dups (append open (md-store-previous-live store)
                                       (md-store-dirty store) md-store--pending-saves
                                       (when (stringp force) (list force))))))
         (revision (md-store--revision db))
         (external (not (equal revision (md-store-revision store))))
         ;; A disk-only worker reads no relations.
         (stale (and (not md-store--worker-live) (md-store--wiki-stale-p store)))
         disk staged wiki)
    (when (or full paths external stale)
      (md-store-sql--with-transaction db
        (setq disk (md-store--sync-disk store paths full force)
              staged (md-store--sync-live store live))
        (when (or stale (and (or disk external (car staged)) (not md-store--worker-live)))
          (setq wiki (md-store--resolve-links store (not (or disk external))))
          (md-store-sql--resolve
           db (cdr wiki) (unless (eq (car wiki) (md-store-wiki store))
                           (or (plist-get (md-store-wiki store) :targets)
                               (make-hash-table :test #'equal))))))
      (when wiki (md-store--publish-links store wiki))
      (setf (md-store-notes store) (cdr staged)
            (md-store-revision store) revision
            (md-store-previous-live store) open
            (md-store-dirty store) nil)
      (when (or disk external stale (car staged))
        (setf (md-store-graph store) nil)
        (cl-incf (md-store-generation store))))
    store))

(defun md-store--matching (root cache)
  "Return the active store if it matches ROOT and CACHE."
  (and md-store--current
       (equal root (md-store-root md-store--current))
       (equal cache (md-store-cache md-store--current))
       md-store--current))

(defun md-store--acquire (full force &optional checked)
  "Get the workspace, with FULL check or FORCE reread if requested.
CHECKED means a worker just completed directory reconciliation."
  (let* ((root (md-block--root))
         (cache (md-store--cache))
         (old (md-store--matching root cache))
         (scan (or full (not (or old checked))))
         (gc-cons-threshold (if scan (max gc-cons-threshold (* 32 1024 1024))
                              gc-cons-threshold))
         (store (or old (md-store--make :root root :cache cache)))
         ready)
    (unwind-protect
        (progn
          (if cache
              (progn
                (unless old
                  (setf (md-store-db store) (md-store-sql--open cache root)))
                (md-store--sync-sql store scan force))
            (md-store--sync store scan force))
          ;; Cache the vocabulary once per explicit snapshot, never from
          ;; a completion hook.  The disk-only worker has no editor UI.
          (unless (or md-store--worker-live
                      (eql (car (md-store-tag-completions store)) (md-store-generation store)))
            (setf (md-store-tag-completions store)
                  (cons (md-store-generation store)
                        (sort (md-store-choices store 'tag) #'string<))))
          (unless old (md-store--close md-store--current))
          (setq ready t md-store--current store))
      (unless (or old ready) (md-store--close store)))))

(defun md-store-sync (&optional full file)
  "Return the current root's index with drafts and local saves reconciled.
FULL also checks directory membership and disk revisions.  FILE requests
a fresh read of one local path.  A cold start always enumerates the root."
  (md-store--acquire full (and file (md-block--file file))
                     (and md-store--checked-root
                          (equal md-store--checked-root (md-block--root)))))

(defun md-store-update (file)
  "Refresh one FILE in the configured workspace, including live edits."
  (md-store-sync nil file))

(defvar md-store-changed-hook nil
  "Functions notified with a saved note path or changed workspace root.")

(defun md-store-note-saved ()
  "Queue a local save for the next query without reading the directory."
  (when buffer-file-name
    (run-hook-with-args 'md-store-changed-hook buffer-file-name))
  (when (and md-store--job buffer-file-name
             (string-prefix-p (process-get md-store--job 'root) buffer-file-name)
             (string-suffix-p ".md" buffer-file-name))
    (process-put md-store--job 'saves
                 (cons buffer-file-name (process-get md-store--job 'saves))))
  (when (and md-store--current buffer-file-name
             (string-prefix-p (md-store-root md-store--current) buffer-file-name)
             (string-suffix-p ".md" buffer-file-name))
    (cl-pushnew buffer-file-name (md-store-dirty md-store--current) :test #'equal)))

;;;###autoload
(defun md-store-clear ()
  "Close the active index without changing note buffers or the disk cache.
Cancel any pending scan and forget the in-memory draft index."
  (interactive)
  (md-store--cancel)
  (md-store--close md-store--current)
  (setq md-store--current nil))

(defun md-store-count (store)
  "Return the number of effective notes in STORE."
  (if-let* ((db (md-store-db store)))
      (caar (sqlite-select db "SELECT count(*) FROM v_notes"))
    (hash-table-count (md-store-notes store))))

(defun md-store-block-count (store)
  "Return the number of effective blocks in STORE."
  (if-let* ((db (md-store-db store)))
      (caar (sqlite-select db "SELECT count(*) FROM v_blocks"))
    (md-store-memory-block-count store)))

;;;###autoload
(defun md-store-refresh (&optional rebuild)
  "Reconcile the workspace, or REBUILD from scratch with a prefix."
  (interactive "P")
  (let ((started (float-time)))
    (md-store-request
     (lambda (warm)
       (let ((store (if warm (md-store-sync)
                      (md-store--acquire t (and rebuild t)))))
         (message "Indexed %d notes, %d blocks in %.3f s"
                  (md-store-count store) (md-store-block-count store)
                  (- (float-time) started))))
     nil rebuild)))

(defun md-store-columns (store)
  "Return cached column statistics for SQL STORE, nil for a memory index."
  (when-let* ((db (md-store-db store)))
    (md-store-sql--columns db)))

(defun md-store-page (store options)
  "Return the global count, offset and visible rows in SQL STORE for OPTIONS.
OPTIONS carries :size, :offset, :total, :sort and optional :numeric,
:filter, :query, :detail (field . value) and :selected entries."
  (let ((page (md-store-sql--page (md-store-db store) (md-store-root store)
                                  (md-store--bind-options store options))))
    (md-store-check store)
    page))

(defun md-store-rows (store options)
  "Return all rows of STORE matching :query and :filter in OPTIONS.
Unlike those of `md-store-page', they include :tags and :stamp.  Leave
a :filter to the caller for a memory STORE.  Order is unspecified."
  (md-store-check store)
  (let ((db (md-store-db store)) (query (plist-get options :query)))
    (cond (db (md-store-sql--rows db (md-store-root store)
                                  (md-store--bind-options store options)))
          (query (let ((notes (md-store-notes store)))
                   (mapcar (lambda (id) (gethash id notes)) (md-store-query store query))))
          (t (hash-table-values (md-store-notes store))))))

(defun md-store-summary-page (store options)
  "Return (GROUP-COUNT NOTE-COUNT . ROWS) for SQL STORE and table OPTIONS.
Accept :query and :filter, optional :group and :measure field names,
zero-based :order, :descending, :size and :offset.  Each row contains
the value, note count, numeric count, sum, average, minimum and maximum."
  (md-store-check store)
  (let ((page (md-store-sql--summary (md-store-db store)
                                     (md-store--bind-options store options))))
    (md-store-check store)
    page))

(defun md-store-choices (store kind &optional key)
  "Return indexed choices from STORE by KIND: tag, field or value for KEY."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (mapcar #'car
              (pcase kind
                ('tag (sqlite-select db "SELECT DISTINCT tag FROM v_tags"))
                ('field (sqlite-select db "SELECT DISTINCT name FROM v_fields"))
                ('value (sqlite-select db "SELECT DISTINCT value FROM v_fields WHERE name=?"
                                       (list key)))))
    (when-let* ((table (pcase kind
                        ('tag (md-store-tags store))
                        ('field (md-store-fields store))
                        ('value (gethash key (md-store-fields store))))))
      (hash-table-keys table))))


;;;; Shared property snapshots

(defun md-store-project (store rows)
  "Create a scoped in-memory projection of ROWS tied to STORE's generation."
  (md-store-check store)
  (let ((view (md-store--make :root (md-store-root store)
                              :parent (or (md-store-parent store) store)
                              :generation (md-store-generation store))))
    (dolist (row rows) (md-store--index view row nil))
    view))

(defun md-store-schema-sources (store)
  "Return explicit schema declarations as (FILE POSITION BODY) from STORE."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (sqlite-select db "SELECT n.path,s.pos,s.body FROM v_schemas s
                         JOIN v_notes n ON n.id=s.note ORDER BY n.path,s.pos")
    (cl-loop for file in (sort (hash-table-keys (md-store-notes store)) #'string<)
             append (cl-loop for (pos . body) in
                             (plist-get (gethash file (md-store-notes store)) :schemas)
                             collect (list file pos body)))))

(defun md-store-property-palette (store)
  "Return STORE's property names mapped to distinct nonempty values.
Collect once on explicit request, never during completion or redisplay."
  (md-store-check store)
  (let ((cache (md-store-palette-cache store))
        (revision (md-store-generation store)))
    (unless (equal (car cache) revision)
      (let ((map (make-hash-table :test #'equal)))
        (cl-labels ((add (key value)
                      (let ((values (md-store--bucket map key)))
                        (unless (string-empty-p value) (puthash value t values)))))
          (if-let* ((db (md-store-db store)))
              (pcase-dolist (`(,key ,value)
                              (sqlite-select
                               db "SELECT name,value FROM v_fields
                                   UNION SELECT name,value FROM v_block_fields"))
                (add key value))
            (maphash
             (lambda (_ row)
               (dolist (object (cons row (plist-get row :blocks)))
                 (pcase-dolist (`(,key . ,value) (plist-get object :fields))
                   (add key value))))
             (md-store-notes store))))
        (maphash (lambda (key values)
                   (puthash key (sort (hash-table-keys values) #'string<) map)) map)
        (md-store-check store revision)
        (setf cache (cons revision map) (md-store-palette-cache store) cache
              (md-store-palette-directory store) (expand-file-name md-notes-directory))))
    (cdr cache)))

(defun md-store-cached-palette ()
  "Return the current workspace's last completion map without I/O."
  (when (and md-store--current md-notes-directory buffer-file-name
             (equal (expand-file-name md-notes-directory)
                    (md-store-palette-directory md-store--current))
             (string-prefix-p (md-store-root md-store--current)
                              (expand-file-name buffer-file-name)))
    (cdr (md-store-palette-cache md-store--current))))

(defun md-store-cached (&optional file)
  "Return the active index if FILE is a note in its workspace.
FILE defaults to that of the current buffer.  Do not touch any file or
database.  The index may be out of date."
  (unless file (setq file buffer-file-name))
  (when (and md-store--current md-notes-directory file
             (equal (md-store-root md-store--current)
                    (file-name-as-directory (expand-file-name md-notes-directory)))
             (string-prefix-p (md-store-root md-store--current) (expand-file-name file)))
    md-store--current))

(defun md-store-wiki-status (content &optional file)
  "Return what the wiki link CONTENT in FILE led to last time.
FILE defaults to that of the current buffer.
This is `note', `concept', `uncreated', or nil if unknown.  Do not touch
any file or database, so that display code can ask."
  (when-let* ((store (md-store-cached file))
              (table (plist-get (md-store-wiki store) :table))
              (name (md-store-link-name content)))
    (let* ((directory (file-name-directory
                       (substring (expand-file-name (or file buffer-file-name))
                                  (length (md-store-root store)))))
           (target (md-store-link-resolve
                    table (md-store-link-raw (or directory "") name))))
      (cond ((md-store-link-raw-p target) 'uncreated)
            ((file-name-absolute-p target) 'note)
            (t 'concept)))))

(defun md-store-cached-tags ()
  "Return this workspace's last tag vocabulary without file or SQL access."
  (when-let* ((store (md-store-cached)))
    (cdr (md-store-tag-completions store))))

;;;###autoload
(defun md-property-refresh-completions ()
  "Prepare property completions from the configured workspace and drafts."
  (interactive)
  (md-block--file buffer-file-name)
  (md-store-request
   (lambda (warm)
     (let ((map (md-store-property-palette (md-store-sync (not warm)))))
       (message "Ready: %d Markdown property names" (hash-table-count map))))
   nil))

(defun md-store-property-choices (store &optional key)
  "Return STORE's field names or historical values of KEY at all scopes."
  (let ((map (md-store-property-palette store)))
    (if key (copy-sequence (gethash key map)) (sort (hash-table-keys map) #'string<))))

(defun md-store--object-rows (store tasks)
  "Read notes and blocks from STORE, limiting to files with TASKS if requested."
  (let ((notes (make-hash-table :test #'eql)) rows)
    (if-let* ((db (md-store-db store)))
        (let ((attrs (make-hash-table :test #'equal))
              (scope (when tasks " IN (SELECT note FROM v_blocks WHERE kind='task')")))
          (pcase-dolist (`(,id ,file ,title ,digest ,flag ,cells)
                          (sqlite-select db (concat "SELECT id,path,title,digest,unsupported,cells
                                             FROM v_notes" (when tasks " WHERE id") scope
                                             " ORDER BY path")))
            (let ((row (list :file file :title title :digest digest :unsupported (= flag 1)
                             :fields (cl-loop for (k v) in (json-parse-string cells :array-type 'list)
                                              collect (cons k v)) :blocks nil)))
              (puthash id row notes)
              (push row rows)))
          (pcase-dolist (`(,id ,pos ,key ,value)
                          (sqlite-select db (concat "SELECT note,pos,name,value FROM v_block_fields"
                                                    (when tasks " WHERE note") scope
                                                    " ORDER BY ordinal DESC")))
            (push (cons key value) (gethash (cons id pos) attrs)))
          (pcase-dolist (`(,id ,pos ,kind ,end ,line ,bid ,parent ,label ,done ,flag ,inline ,short)
                          (sqlite-select db (concat "SELECT note,pos,kind,end_pos,line,bid,parent,label,
                                             done,unsupported,inline_tags,short_label
                                             FROM v_blocks WHERE metadata=0"
                                                    (when tasks " AND note") scope
                                                    " ORDER BY note,pos DESC")))
            (push (list :kind (pcase kind ("heading" 'heading) ("task" 'task)
                                     ("item" 'item) ("paragraph" 'paragraph))
                        :position pos :end end :line line :id bid :parent parent
                        :label label :done (= done 1) :unsupported (= flag 1)
                        :inline-tags (and inline (json-parse-string inline :array-type 'list))
                        :short-label short
                        :fields (gethash (cons id pos) attrs))
                  (plist-get (gethash id notes) :blocks)))
          (setq rows (nreverse rows)))
      (setq rows (cl-loop for file in (sort (hash-table-keys (md-store-notes store)) #'string<)
                          for row = (gethash file (md-store-notes store))
                          when (or (not tasks)
                                   (seq-some (lambda (b) (eq (plist-get b :kind) 'task))
                                             (plist-get row :blocks)))
                          collect row)))
    (cl-loop for row in rows
             for common = (list :file (plist-get row :file) :digest (plist-get row :digest)
                                :title (plist-get row :title))
             collect (append (list :position 0 :kind 'note :line 1 :label (plist-get row :title)
                                   :fields (plist-get row :fields)
                                   :unsupported (plist-get row :unsupported)) common)
             append (cl-loop for b in (plist-get row :blocks)
                             unless (plist-get b :metadata) collect (append b common)))))

(defun md-store-objects (store &optional tasks)
  "Return read-only note, heading and block objects for STORE.
With TASKS, skip notes without tasks but retain task ancestors.
Position zero denotes the note itself.  Every source offset belongs to
the accompanying file digest.  Never write to an unchecked offset."
  (md-store-check store)
  (let ((revision (md-store-generation store))
        (cache (if tasks (md-store-task-cache store) (md-store-object-cache store))))
    (unless (equal (car cache) revision)
      (setq cache (cons revision (md-store--object-rows store tasks)))
      (md-store-check store revision)
      (if tasks (setf (md-store-task-cache store) cache)
        (setf (md-store-object-cache store) cache)))
    (cdr cache)))

;;;; Relationships

(defun md-store--destination (store target)
  "Return (FILE . BLOCK) for a unique TARGET in STORE, nil if unresolved."
  (if (gethash target (md-store-notes store))
      (cons target '(:position 1 :line 1))
    (let ((owners (gethash target (md-store-owners store))))
      (and (null (cdr owners)) (car owners)))))

(defun md-store--incoming (store file)
  "Collect links to FILE or its unique active blocks in STORE."
  (let* ((notes (md-store-notes store))
         (note (gethash file notes)))
    (when note
      (append (md-store--links-to store file)
              (cl-loop for block in (plist-get note :blocks)
                       for id = (plist-get block :id)
                       when (and id (md-store--destination store id))
                       append (md-store--links-to store id))))))

(defun md-store-relations (store file)
  "Return incoming and outgoing jump rows for FILE in STORE."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (md-store-sql--with-transaction db
        (md-store-check store)
        (md-store-sql--relations db file))
    (md-store--memory-relations store file)))

(defun md-store--jump-rows (store edges)
  "Return EDGES of the memory STORE as jump rows in source order."
  (sort (cl-loop for edge in edges
                 for from = (plist-get edge :from)
                 for note = (gethash from (md-store-notes store))
                 collect (append (list :file from :digest (plist-get note :digest)) edge))
        (lambda (a b)
          (let ((x (plist-get a :file)) (y (plist-get b :file)))
            (if (equal x y)
                (< (plist-get a :position) (plist-get b :position))
              (string< x y))))))

(defun md-store--memory-relations (store file)
  "Return incoming and outgoing jump rows for FILE in STORE."
  (let* ((notes (md-store-notes store))
         (outgoing
          (cl-loop for edge in (md-store--outgoing store (gethash file notes))
                   for (to . block) = (md-store--destination store (plist-get edge :target))
                   when to
                   collect (list :file to :digest (plist-get (gethash to notes) :digest)
                                 :position (plist-get block :position)
                                 :line (plist-get block :line)
                                 :context (plist-get edge :context)))))
    (list (md-store--jump-rows store (md-store--incoming store file))
          outgoing)))

(defun md-store--graph-projection (db)
  "Materialize only the titles, endpoints and edges needed for a graph of DB."
  (let* ((snapshot (md-store--make))
         (ids (make-hash-table :test #'eql))
         (notes (md-store-notes snapshot)))
    (pcase-dolist (`(,id ,file ,title) (sqlite-select db "SELECT id,path,title FROM v_notes"))
      (let ((row (list :file file :title title :links nil)))
        (puthash id row ids)
        (puthash file row notes)))
    (pcase-dolist (`(,note ,bid ,pos ,line)
                   (sqlite-select db "SELECT note,bid,pos,line FROM v_blocks
                                      WHERE bid IS NOT NULL"))
      (push (cons (plist-get (gethash note ids) :file) (list :position pos :line line))
            (gethash bid (md-store-owners snapshot))))
    (pcase-dolist (`(,note ,target ,pos ,line ,text)
                   (sqlite-select db "SELECT note,target,pos,line,context FROM v_links"))
      (let ((row (gethash note ids)))
        (push (list :from (plist-get row :file) :position pos :line line
                    :target target :context text)
              (plist-get row :links))))
    snapshot))


(defun md-store-network (store)
  "Return a graph snapshot of STORE, shared until the next delta."
  (md-store-check store)
  (or (md-store-graph store)
      (let* ((gc-cons-threshold (max gc-cons-threshold (* 32 1024 1024)))
             (data (if-let* ((db (md-store-db store)))
                       (md-store-sql--with-transaction db (md-store--graph-projection db))
                     store))
             (notes (copy-hash-table (md-store-notes data)))
             (neighbors (make-hash-table :test #'equal))
             (unresolved 0) edges)
        (md-store-check store)
        (maphash
         (lambda (file row)
           (dolist (edge (md-store--outgoing data row))
             (if-let* ((owner (md-store--destination data (plist-get edge :target)))
                       (to (car owner)) (block (cdr owner)))
                 (let ((resolved (append (list :to to
                                               :destination (plist-get block :position)
                                               :destination-line (plist-get block :line))
                                         edge)))
                   (push resolved edges)
                   (push resolved (gethash file neighbors))
                   (unless (equal file to) (push resolved (gethash to neighbors))))
               (cl-incf unresolved))))
         notes)
        (setf (md-store-graph store)
              (list :notes notes :edges (nreverse edges) :neighbors neighbors
                    :unresolved unresolved)))))

;;;; Query plans

(defun md-store--query-target (store target)
  "Return where TARGET of a links condition leads to in STORE.
A target as written by `md-store-link-raw' follows later changes."
  (if (string-match "\\`\\[\\[.*|" target)
      (md-store-link-resolve (md-store--link-table store) target)
    target))

(defun md-store--bind-query (store query)
  "Return QUERY with the targets of its links conditions resolved in STORE."
  (pcase query
    (`(links ,key ,(and target (pred stringp)) . ,_)
     (let ((target (md-store--query-target store target)))
       ;; Any link to a note includes the links to its blocks.
       (if (and (equal key "") (file-name-absolute-p target))
           (list 'links-to target)
         (list 'links key target))))
    (`(,(and op (or 'and 'or 'not)) . ,args)
     (cons op (mapcar (lambda (arg) (md-store--bind-query store arg)) args)))
    (_ query)))

(defun md-store--bind-options (store options)
  "Return table OPTIONS with the :query bound to STORE."
  (if-let* ((query (plist-get options :query)))
      (plist-put (copy-sequence options) :query (md-store--bind-query store query))
    options))

(defun md-store-value-target (store file item)
  "Return where the property value ITEM in FILE leads to in STORE, or nil."
  (if (string-match "\\`\\[\\[\\([^][]+\\)\\]\\]\\'" item)
      (when-let* ((name (md-store-link-name (match-string 1 item))))
        (md-store-resolve-name store file name))
    (md-property-link-key item file)))

(defun md-store--linking-rows (store query)
  "Return a table of the rows in the projection STORE from notes matching QUERY."
  (let ((files (md-store-query (md-store-parent store) query))
        (known (make-hash-table :test #'equal))
        (rows (make-hash-table :test #'equal)))
    (dolist (file files) (puthash file t known))
    (maphash (lambda (id row)
               (when (gethash (plist-get row :file) known) (puthash id t rows)))
             (md-store-notes store))
    rows))

(defun md-store--property-links (store key target)
  "Return a table of the rows in memory STORE whose property KEY links to TARGET.
An empty KEY stands for any link in the note."
  (let ((rows (make-hash-table :test #'equal))
        (parent (md-store-parent store)))
    (if (not parent)
        (dolist (edge (md-store--links-to store target))
          (when (member key (list "" (plist-get edge :name)))
            (puthash (plist-get edge :from) t rows)))
      ;; A projection has effective values, but no links of its own.
      (when-let* ((values (gethash key (md-store-fields store))))
        (maphash
         (lambda (value ids)
           (when (string-search "[" value)
             (let ((items (md-property-split nil value))
                   (known (make-hash-table :test #'equal)))
               (maphash
                (lambda (id _)
                  (let ((file (plist-get (gethash id (md-store-notes store)) :file)))
                    (when (eq (gethash file known 'new) 'new)
                      (puthash file
                               (seq-some (lambda (item)
                                           (equal target
                                                  (md-store-value-target parent file item)))
                                         items)
                               known))
                    (when (gethash file known) (puthash id t rows))))
                ids))))
         values)))
    rows))

(defun md-store--plan (store query)
  "Compile QUERY against STORE to a candidate table and a membership test.
Tables are borrowed, never mutated by a query.  A conjunction starts with
its smallest indexed subset; range checks only visit surviving rows."
  (let ((notes (md-store-notes store)))
    (cl-labels ((bucket (table)
                  (cons (or table (make-hash-table :test #'equal))
                        (lambda (file) (and table (gethash file table))))))
      (pcase query
        (`(= ,(and key (pred stringp)) ,(and value (pred stringp)))
         (bucket (when-let* ((values (gethash key (md-store-fields store))))
                   (gethash value values))))
        (`(tag ,(and tag (pred stringp)))
         (bucket (gethash tag (md-store-tags store))))
        (`(links-to ,(and path (pred stringp)))
         (bucket (if (md-store-parent store) (md-store--linking-rows store query)
                   (let ((files (make-hash-table :test #'equal)))
                     (dolist (edge (md-store--incoming store path))
                       (puthash (plist-get edge :from) t files))
                     files))))
        (`(links "" ,_ . ,(guard (md-store-parent store)))
         (bucket (md-store--linking-rows store query)))
        (`(satisfies ,(and label (pred stringp)))
         (cons notes (lambda (file)
                       (member label (plist-get (gethash file notes) :passes)))))
        (`(links ,(and key (pred stringp)) ,(and target (pred stringp)) . ,_)
         (bucket (md-store--property-links store key target)))
        (`(,(and op (or '< '<= '> '>=)) ,(and key (pred stringp))
           ,(and number (pred numberp)))
         (cons notes
               (lambda (file)
                 (let ((value (cdr (assoc key (plist-get (gethash file notes) :fields)))))
                   (and value (string-match-p md-store-number-regexp value)
                        (funcall op (string-to-number value) number))))))
        (`(not ,arg)
         (let ((test (cdr (md-store--plan store arg))))
           (cons notes (lambda (file) (not (funcall test file))))))
        (`(,(and op (or 'and 'or)) . ,(and args (pred consp)))
         (let ((plans (mapcar (lambda (arg) (md-store--plan store arg)) args)))
           (if (eq op 'and)
               (progn
                 (setq plans (sort plans (lambda (a b)
                                           (< (hash-table-count (car a))
                                              (hash-table-count (car b))))))
                 (cons (caar plans)
                       (lambda (file)
                         (let ((rest plans))
                           (while (and rest (funcall (cdar rest) file))
                             (setq rest (cdr rest)))
                           (null rest)))))
             (let ((union (make-hash-table :test #'equal)))
               (pcase-dolist (`(,table . ,test) plans)
                 (maphash (lambda (file _)
                            (when (funcall test file) (puthash file t union)))
                          table))
               (bucket union)))))
        (_ (user-error "Invalid note filter: %S" query))))))

(defun md-store-query (store query)
  "Return matching canonical paths from STORE without reading Markdown files.
QUERY is data; use (= KEY STRING), (< KEY NUMBER), (tag STRING) or
links with (links-to ABSOLUTE-PATH).  For (links KEY TARGET), a value of
the property KEY has to be a link to TARGET, which is a value of
`md-store-resolve-name' or `md-store-link-raw'.  Any further elements
only describe the target.  An empty KEY stands for any link in a note.
In a projection, (satisfies LABEL) selects rows with LABEL in :passes.
Combine using and, or and not.
Numeric tests also support <=, > and >=.  Text matches are exact.
Missing and nonnumeric values fail numeric tests.  Order is unspecified."
  (md-store-check store)
  (setq query (md-store--bind-query (or (md-store-parent store) store) query))
  (if-let* ((db (md-store-db store)))
      (md-store-sql--query db query)
    (pcase-let ((`(,table . ,test) (md-store--plan store query)))
      (let (files)
        (maphash (lambda (file _) (when (funcall test file) (push file files))) table)
        files))))

(provide 'md-store)
;;; md-store.el ends here
