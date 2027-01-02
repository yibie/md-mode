;;; md-store-sqlite-benchmark.el --- Compare two note indexes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run one backend per fresh Emacs, with the original md-store fixtures.
;; All files, including the database, are disposable.  Timings include
;; materializing paths or page records, not just executing SQL.

;;; Code:

(require 'md-store-benchmark)
(require 'md-store-sqlite)

(defconst md-store-sqlite-benchmark--query
  '(and (= "category" "c0") (= "status" "open") (>= "rating" 4)))

(defconst md-store-sqlite-benchmark--values '("c0" "open" 4))

(defun md-store-sqlite-benchmark--aggregate (store)
  "Compute the SQL grouping in Elisp on STORE's open-note posting list."
  (let ((groups (make-hash-table :test #'equal)) sums)
    (dolist (path (md-store-query store '(= "status" "open")))
      (let* ((row (gethash path (md-store-notes store)))
             (fields (plist-get row :fields))
             (k (cdr (assoc "category" fields)))
             (rating (cdr (assoc "rating" fields))))
        (when (and k rating (string-match-p md-store-number-regexp rating))
          (let ((acc (or (gethash k groups) (puthash k (cons 0 0) groups))))
            (cl-incf (car acc))
            (cl-incf (cdr acc) (string-to-number rating))))))
    (maphash (lambda (k v)
               (push (list k (car v) (/ (float (cdr v)) (car v))) sums))
             groups)
    (sort sums (lambda (a b) (string< (car a) (car b))))))

(defun md-store-sqlite-benchmark--draw (db root total filtered)
  "Render the same first page under ROOT from DB or Elisp.
TOTAL is the fixture size.  FILTERED selects the compound query."
  (let* ((gc-cons-threshold (max gc-cons-threshold (* 16 1024 1024)))
         (size md-database-page-size)
         (md-database--conditions
          (when filtered (cdr md-store-sqlite-benchmark--query)))
         (page
          (if db
              (md-store-sqlite--page
               db root size (when filtered md-store-sqlite-benchmark--values))
            (let ((matches (md-database--ordered (md-database--matching-rows))))
              (cons (length matches)
                    (append (seq-take matches size) nil)))))
         (count (car page)))
    (setq tabulated-list-entries
          (cl-loop for row in (cdr page)
                   collect (list (plist-get row :file)
                                 (vconcat
                                  (mapcar (lambda (key)
                                            (md-database--cell row key))
                                          md-database--columns))))
          mode-name (format "Notes %d/%d" count total))
    (let (tabulated-list-sort-key) (tabulated-list-print t))
    count))

(defun md-store-sqlite-benchmark--table (db store root count hits)
  "Test first-page rendering with DB or STORE in ROOT for COUNT notes and HITS."
  (with-temp-buffer
    (md-database-mode)
    (when (display-graphic-p) (switch-to-buffer (current-buffer)))
    ;; Use the same known maximum widths for both fixtures outside the timers.
    (let* ((cols '("category" "rating" "status" "tags"))
           (sample (list :title (format "笔记 %d" (1- count)) :path "n00000.md"
                         :file "sample" :fields '(("category" . "c0")
                                                  ("rating" . "5")
                                                  ("status" . "closed")
                                                  ("tags" . "topic29"))))
           (md-database--store (md-store--make)))
      (md-store--index md-database--store sample nil)
      (md-database--layout cols (list sample)))
    (when store
      (setq md-database--store store
            md-database--generation (md-store-generation store)
            md-database--rows (hash-table-values (md-store-notes store))))
    (dolist (filtered '(nil t))
      (let* ((name (if filtered "compound+redraw" "all+redraw"))
             (expected (if filtered hits count))
             (actual (md-store-benchmark--measure
                      name (if filtered 21 7)
                      (lambda ()
                        (md-store-sqlite-benchmark--draw db root count filtered)))))
        (unless (and (= actual expected)
                     (= (length tabulated-list-entries)
                        (min expected md-database-page-size)))
          (error "Wrong page size: %s" name))
        (princ (format "%s visible=%d digest=%s\n" name
                       (length tabulated-list-entries)
                       (secure-hash 'sha256 (buffer-substring-no-properties
                                             (point-min) (point-max)))))))))

(defun md-store-sqlite-benchmark--paths (db store)
  "Fetch matching paths from SQL DB or Elisp STORE."
  (if db (md-store-sqlite--query db md-store-sqlite-benchmark--values)
    (md-store-query store md-store-sqlite-benchmark--query)))

(defun md-store-sqlite-benchmark--restart (root path hits)
  "Measure a fresh process opening PATH under ROOT, expecting HITS.
A nil PATH means rebuild the nonpersistent Elisp store."
  (let ((md-notes-directory root) (md-store-backend 'memory)
        (gc-cons-percentage 0.1) db store)
    (dolist (check (if path '(nil t) '(t)))
      (garbage-collect)
      (unwind-protect
          (md-store-benchmark--measure
           (if check "restart-checked+query" "restart-unchecked+query") 1
           (lambda ()
             (if path
                 (progn
                   (setq db (md-store-sqlite--open path))
                   (when check (md-store-sqlite--sync db)))
               (setq store (md-store-sync)))
             (unless (= hits (length (md-store-sqlite-benchmark--paths db store)))
               (error "Wrong restart result"))))
        (when db (sqlite-close db))))))

(defun md-store-sqlite-benchmark--child (root path hits)
  "Start a clean batch process for the restart test of ROOT, PATH and HITS."
  (let ((args (cl-loop for lib in '("md-mode" "textui" "md-store-sqlite-benchmark")
                       append (list "-L" (file-name-directory (locate-library lib)))))
        (expr (list 'md-store-sqlite-benchmark--restart root path hits)))
    (with-temp-buffer
      (let ((rc (apply #'call-process
                       (expand-file-name invocation-name invocation-directory)
                       nil t nil "-Q" "--batch"
                       (append args (list "--eval" "(setq native-comp-jit-compilation nil)"
                                          "-l" "md-store-sqlite-benchmark"
                                          "--eval" (prin1-to-string expr))))))
        (unless (equal rc 0) (error "Restart failed: %s" (buffer-string)))
        (princ (buffer-string))))))

(defun md-store-sqlite-benchmark--queries (db store file count hits)
  "Measure DB or STORE for FILE, checking COUNT and HITS."
  (let* ((measure #'md-store-benchmark--measure)
         (paths (funcall measure "compound" 101
                         (lambda () (md-store-sqlite-benchmark--paths db store))))
         (groups (funcall measure "group" 21
                          (lambda ()
                            (if db (md-store-sqlite--aggregate db)
                              (md-store-sqlite-benchmark--aggregate store))))))
    (unless (= hits (length paths)) (error "Wrong filtered count"))
    (princ (format "hits=%d digest=%s\ngroups=%S\n" hits
                   (secure-hash 'sha256
                                (mapconcat #'file-name-nondirectory
                                           (sort paths #'string<) "\n"))
                   groups))
    (unless (equal (list (expand-file-name (format "n%05d.md" (1- count))))
                   (funcall measure "incoming" 101
                            (lambda ()
                              (if db (md-store-sqlite--incoming db file)
                                (md-store-query store (list 'links-to file))))))
      (error "Invalid backlink"))
    (let ((i 0))
      (funcall measure "change-one-including-write" 31
               (lambda ()
                 (write-region
                  (concat (md-store-benchmark--note 0 count)
                          (make-string (cl-incf i) ?x))
                  nil file nil 'silent)
                 (if db (md-store-sqlite--sync db file)
                   (md-store-update file)))))))

(defun md-store-sqlite-benchmark-run (count backend)
  "Measure COUNT synthetic notes with BACKEND, either elisp or sqlite.
Use a fresh disposable Emacs process, never an existing note collection."
  (unless (and (integerp count) (> count 0) (memq backend '(elisp sqlite)))
    (user-error "Expected a positive count and elisp or sqlite"))
  (let* ((root (file-name-as-directory
                (file-truename (make-temp-file "md-compare-" t))))
         (default-directory root)
         (md-notes-directory root)
         (md-store-backend 'memory)
         (md-store--current nil)
         (gc-cons-percentage 0.1)
         (coding-system-for-write 'utf-8-unix)
         (file (expand-file-name "n00000.md" root))
         (path (and (eq backend 'sqlite) (expand-file-name "cache.db" root)))
         (measure #'md-store-benchmark--measure)
         (hits (cl-loop for i below count by 30
                        count (>= (1+ (% (/ i 10) 5)) 4)))
         db store initial)
    (unwind-protect
        (progn
          (princ (format "Emacs %s backend=%s count=%d GUI=%s SQLite=%s\n"
                         emacs-version backend count window-system (sqlite-version)))
          (dotimes (i count)
            (write-region (md-store-benchmark--note i count)
                          nil (format "n%05d.md" i) nil 'silent))
          (md-store-benchmark--type "gui-before")
          (garbage-collect)
          (setq initial (md-store-benchmark--rss))
          (funcall measure "cold" 1
                   (lambda ()
                     (if path
                         (progn
                           (setq db (md-store-sqlite--open path))
                           (md-store-sqlite--sync db))
                       (setq store (md-store-sync)))))
          (funcall measure "forced-gc" 3 #'garbage-collect)
          (princ (format "rss-delta=%.1f MiB disk=%.1f MiB\n"
                         (- (md-store-benchmark--rss) initial)
                         (if path (/ (file-attribute-size (file-attributes path))
                                     1048576.0) 0.0)))
          (unless (and (= count (if db (caar (sqlite-select db "SELECT count(*) FROM notes"))
                                  (hash-table-count (md-store-notes store))))
                       (= (* count (+ 2 md-store-benchmark-extra-paragraphs))
                          (if db (caar (sqlite-select db "SELECT count(*) FROM blocks"))
                            (md-store-block-count store))))
            (error "Wrong index size"))
          (when db
            (princ (format "journal=%S synchronous=%S\n"
                           (sqlite-select db "PRAGMA journal_mode")
                           (sqlite-select db "PRAGMA synchronous"))))
          (funcall measure "full-reconcile" 1
                   (lambda () (if db (md-store-sqlite--sync db) (md-store-sync t))))
          (md-store-sqlite-benchmark--queries db store file count hits)
          (garbage-collect)
          (md-store-benchmark--type "gui-indexed")
          (md-store-sqlite-benchmark--table db store root count hits)
          (when db
            (sqlite-close db)
            (setq db nil))
          (unless (display-graphic-p)
            (md-store-sqlite-benchmark--child root path hits)))
      (when db (sqlite-close db))
      (delete-directory root t))))

(provide 'md-store-sqlite-benchmark)
;;; md-store-sqlite-benchmark.el ends here
