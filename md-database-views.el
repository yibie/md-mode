;;; md-database-views.el --- Store named table definitions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Part of md-database.  View definitions are user data, not disposable
;; index entries.  Save only explicit rules, independently of the backend.
;; Parse JSON as data; never read Lisp or accept arbitrary query operators.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'md-block)
(require 'md-store)

(defcustom md-database-view-directory
  (expand-file-name "md-mode/views/" user-emacs-directory)
  "Private local directory outside note trees for named database views.
Explicit filter values and view names are stored here in plain text."
  :type 'directory
  :group 'md-block)

(defconst md-database--default-view "All notes"
  "Reserved choice for resetting to the unfiltered table.")

(defconst md-database--summary-columns
  '("Group" "Notes" "Numeric" "Sum" "Average" "Min" "Max")
  "Display and sort keys in the order returned by the summary query.")

(defvar md-database--catalogs (make-hash-table :test #'equal)
  "Validated (STAMP VIEWS NAME-INDEX) entries by absolute catalog path.")

(defun md-database--view-file ()
  "Return the private JSON file for the configured note directory."
  (let* ((root (md-block--root))
         (dir md-database-view-directory))
    (unless (and (file-name-absolute-p dir) (not (file-remote-p dir)))
      (user-error "Choose an absolute local md-database-view-directory"))
    (setq dir (directory-file-name (expand-file-name dir)))
    (let ((file (expand-file-name (concat (secure-hash 'sha256 root) ".json") dir)))
      (when (or (file-in-directory-p file root)
                (file-symlink-p dir) (file-symlink-p file)
                (and (file-exists-p dir)
                     (not (and (file-directory-p dir)
                               (zerop (logand #o077 (file-modes dir))))))
                (and (file-exists-p file)
                     (not (and (file-regular-p file)
                               (= 1 (file-attribute-link-number (file-attributes file)))
                               (zerop (logand #o077 (file-modes file)))))))
        (user-error "Use a private view directory (0700) outside notes: %s" file))
      file)))

(defun md-database--view-text-p (text)
  "Return non-nil for single-line TEXT without control characters."
  (and (stringp text) (not (string-match-p "[[:cntrl:]]" text))))

(defun md-database--view-name-p (name)
  "Check whether NAME can identify a saved view."
  (and (md-database--view-text-p name)
       (not (string-blank-p name))
       (equal name (string-trim name))
       (not (equal name md-database--default-view))))

(defun md-database--view-key-p (key)
  "Return non-nil for a supported property KEY or a field of the file."
  (and (stringp key)
       (string-match-p (concat "\\`\\(?:" md-store-key-regexp
                               "\\|file\\.\\(?:name\\|path\\|folder\\|modified\\)\\)\\'")
                       key)))

(defun md-database--view-column-p (column)
  "Return non-nil for a valid COLUMN even if it no longer has values."
  (and (stringp column)
       (or (member column '("Note" "Path"))
           (and (string-prefix-p "·" column)
                (md-database--view-key-p (substring column 1))))))

(defun md-database--decode-condition (term)
  "Translate a JSON TERM using only the table's supported operators."
  (pcase term
    (`["tag" ,(and tag (pred md-database--view-text-p))] (list 'tag tag))
    (`["=" ,(and key (pred md-database--view-key-p))
       ,(and value (pred md-database--view-text-p))]
     (list '= key value))
    (`["satisfies" ,(and label (pred md-database--view-text-p))] (list 'satisfies label))
    (`["links" ,(and key (or "" (pred md-database--view-key-p)))
       ,(and target (pred md-database--view-text-p))
       ,(and label (pred md-database--view-text-p))]
     (list 'links key target label))
    (`[,(and op (or "<" ">" "<=" ">="))
       ,(and key (pred md-database--view-key-p)) ,(and n (pred numberp))]
     (list (intern op) key n))
    (_ (user-error "Invalid saved view condition"))))

(defun md-database--validate-view (view)
  "Reject malformed VIEW data before applying or replacing it."
  (let ((columns (plist-get view :columns))
        (sort (plist-get view :sort))
        (filter (plist-get view :filter))
        (conditions (plist-get view :conditions)))
    (unless (and (listp view)
                 (= (length view) (if (plist-member view :summary) 12 10))
                 (md-database--view-name-p (plist-get view :name))
                 (vectorp columns)
                 (or (zerop (length columns)) (equal (aref columns 0) "Note"))
                 (seq-every-p #'md-database--view-column-p columns)
                 (= (length columns) (length (seq-uniq columns)))
                 (vectorp sort) (= (length sort) 2)
                 (md-database--view-column-p (aref sort 0))
                 (member (aref sort 1) '("asc" "desc"))
                 (vectorp filter)
                 (or (zerop (length filter))
                     (and (= (length filter) 2)
                          (md-database--view-column-p (aref filter 0))
                          (md-database--view-text-p (aref filter 1))
                          (not (string-empty-p (aref filter 1)))))
                 (vectorp conditions))
      (user-error "Invalid database view definition"))
    (when (plist-member view :summary)
      (pcase (plist-get view :summary)
        (`[,group ,measure ,column ,(or "asc" "desc")]
         (unless (and (or (equal group "") (md-database--view-key-p group))
                      (or (equal measure "") (md-database--view-key-p measure))
                      (not (and (equal group "") (equal measure "")))
                      (member column (if (equal measure "") '("Group" "Notes")
                                       md-database--summary-columns)))
           (user-error "Invalid summary fields or ordering")))
        (_ (user-error "Invalid saved summary"))))
    (seq-do #'md-database--decode-condition conditions)))

(defun md-database--view-stamp (file)
  "Return FILE's identity and change times, or nil when absent."
  (when-let* ((attrs (file-attributes file)))
    (list (file-attribute-device-number attrs) (file-attribute-inode-number attrs)
          (file-attribute-size attrs) (file-attribute-modification-time attrs)
          (file-attribute-status-change-time attrs))))

(defun md-database--catalog (&optional fresh)
  "Return the validated catalog, bypassing cached rules when FRESH.
Always check path safety and identity, even for a cache hit."
  (let* ((file (md-database--view-file))
         (stamp (md-database--view-stamp file))
         (cached (gethash file md-database--catalogs)))
    (cond
     ((not stamp) (remhash file md-database--catalogs) nil)
     ((and (not fresh) (equal (car cached) stamp)) cached)
     (t
      (remhash file md-database--catalogs)
      (let* ((gc-cons-threshold (max gc-cons-threshold (* 16 1024 1024)))
             (coding-system-for-read 'utf-8-unix)
             (data (with-temp-buffer
                     (insert-file-contents file)
                     (condition-case nil
                         (json-parse-string (buffer-string) :object-type 'plist)
                       (json-error (user-error "Invalid view file: %s" file)))))
             (views (plist-get data :views))
             (index (make-hash-table :test #'equal)))
        (unless (and (listp data) (= (length data) 6)
                     (eq (plist-get data :version) 1)
                     (equal (plist-get data :workspace) (file-name-base file))
                     (vectorp views))
          (user-error "Unsupported or mismatched view file: %s" file))
        (cl-loop for view across views do
                 (md-database--validate-view view)
                 (let ((name (plist-get view :name)))
                   (when (gethash name index)
                     (user-error "Duplicate view names in %s" file))
                   (puthash name view index)))
        (unless (equal stamp (md-database--view-stamp file))
          (user-error "View file changed while reading; retry"))
        (puthash file (list stamp (append views nil) index) md-database--catalogs))))))

(defun md-database--read-views ()
  "Return the current workspace's read-only view list, or nil if absent."
  (cadr (md-database--catalog)))

(defun md-database--write-views (views previous)
  "Write VIEWS atomically if the PREVIOUS definitions are still current."
  (seq-do #'md-database--validate-view views)
  (let* ((file (md-database--view-file))
         (dir (file-name-directory file))
         (coding-system-for-write 'utf-8-unix)
         (data (json-serialize (list :version 1 :workspace (file-name-base file)
                                     :views (vconcat views)))))
    (with-file-modes #o700 (make-directory dir t))
    (let ((tmp (make-temp-file (expand-file-name ".views-" dir))))
      (unwind-protect
          (progn
            (write-region (concat data "\n") nil tmp nil 'silent)
            ;; A confirmation prompt may have allowed another editor to save.
            (unless (equal previous (cadr (md-database--catalog t)))
              (user-error "Saved views changed; retry the operation"))
            (rename-file tmp file t)
            (remhash file md-database--catalogs)
            (run-hook-with-args 'md-store-changed-hook (md-block--root)))
        (when (file-exists-p tmp) (delete-file tmp))))))

(provide 'md-database-views)
;;; md-database-views.el ends here
