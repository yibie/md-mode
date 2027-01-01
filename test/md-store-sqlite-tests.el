;;; md-store-sqlite-tests.el --- Check the SQL experiment -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Only temporary notes and a disposable database.  No configured vault.

;;; Code:

(require 'ert)
(require 'md-store-sqlite-benchmark)

(defmacro md-store-sqlite-tests--with-db (&rest body)
  "Run BODY with a fresh temporary DB in ROOT."
  (declare (indent 0) (debug t))
  `(progn
     (skip-unless (sqlite-available-p))
     (let* ((root (file-name-as-directory
                   (file-truename (make-temp-file "md-sql-test-" t))))
            (md-block-directory root)
            (default-directory root)
            (md-store-backend 'memory)
            (md-store--current nil)
            (coding-system-for-write 'utf-8-unix)
            (cache (expand-file-name "cache.db"))
            db)
       (unwind-protect
           (progn (setq db (md-store-sqlite--open cache)) ,@body)
         (when db (sqlite-close db))
         (delete-directory root t)))))

(ert-deftest md-store-sqlite-parity ()
  (md-store-sqlite-tests--with-db
    (dotimes (i 150)
      (write-region (md-store-benchmark--note i 150)
                    nil (format "n%05d.md" i) nil 'silent))
    (md-store-sqlite--sync db)
    (let* ((store (md-store-sync))
           (values md-store-sqlite-benchmark--values)
           (paths (md-store-query store md-store-sqlite-benchmark--query))
           (page (md-store-sqlite--page db root 1 values)))
      (should (equal (sort (md-store-sqlite--query db values) #'string<)
                     (sort (copy-sequence paths) #'string<)))
      (should (equal (md-store-sqlite--aggregate db)
                     (md-store-sqlite-benchmark--aggregate store)))
      (should (= (car page) (length paths) 2))
      (should (= 1 (length (cdr page))))
      (should (equal (plist-get (cadr page) :title) "笔记 30"))
      (should (equal (plist-get (cadr page) :fields)
                     (plist-get (gethash (expand-file-name "n00030.md")
                                         (md-store-notes store)) :fields)))
      (should (equal (md-store-sqlite--page db root 1 '("absent" "open" 0))
                     '(0))))))

(ert-deftest md-store-sqlite-values-and-restart ()
  (md-store-sqlite-tests--with-db
    (let* ((key "明天's 100%_")
           (query (list key "open" -2))
           (file (expand-file-name "书.md")))
      (dolist (value '("-1.5" "no" ""))
        (write-region (format "---\ncategory: %s\nrating: %s\nstatus: open\n---\n"
                              key value)
                      nil (if (equal value "-1.5") file (concat "n" value ".md"))
                      nil 'silent))
      (md-store-sqlite--sync db)
      (sqlite-close db)
      (setq db nil)
      (setq db (md-store-sqlite--open cache))
      (cl-letf (((symbol-function 'md-store--parse)
                 (lambda (&rest _) (ert-fail "Reparsed unchanged notes"))))
        (md-store-sqlite--sync db))
      (should (equal (md-store-sqlite--query db query) (list file)))
      (should-not (md-store-sqlite--query db '("' OR 1=1 --" "open" -2)))
      (should (equal (md-store-sqlite--aggregate db) (list (list key 1 -1.5)))))))

(ert-deftest md-store-sqlite-owners-and-deletions ()
  (md-store-sqlite-tests--with-db
    (let ((file (expand-file-name "a.md"))
          (other (expand-file-name "b.md"))
          (renamed (expand-file-name "renamed.md")))
      (write-region (md-store-benchmark--note 0 2) nil file nil 'silent)
      (write-region (md-store-benchmark--note 1 2) nil other nil 'silent)
      (md-store-sqlite--sync db)
      (should (equal (md-store-sqlite--incoming db file) (list other)))
      (copy-file file renamed)
      (md-store-sqlite--sync db)
      (should-not (md-store-sqlite--incoming db file))
      (delete-file file)
      (md-store-sqlite--sync db)
      (should (equal (md-store-sqlite--incoming db renamed) (list other)))
      (write-region "[file](renamed.md)\n" nil other nil 'silent)
      (md-store-sqlite--sync db other)
      (should (equal (md-store-sqlite--incoming db renamed) (list other)))
      (should-not (sqlite-select db "SELECT * FROM tags WHERE tag='topic1'"))
      (delete-file other)
      (md-store-sqlite--sync db)
      (should-not (md-store-sqlite--incoming db renamed))
      (should-not (sqlite-select db "PRAGMA foreign_key_check")))))

(ert-deftest md-store-sqlite-failed-batch-rolls-back ()
  (md-store-sqlite-tests--with-db
    (write-region "# Original\n" nil "a.md" nil 'silent)
    (md-store-sqlite--sync db)
    (write-region "# Replacement title\n" nil "a.md" nil 'silent)
    (write-region "bad\0note" nil "z.md" nil 'silent)
    (should-error (md-store-sqlite--sync db) :type 'user-error)
    (should (equal (sqlite-select db "SELECT title FROM notes") '(("Original"))))
    (delete-file "z.md")
    (md-store-sqlite--sync db)
    (should (equal (sqlite-select db "SELECT title FROM notes")
                   '(("Replacement title"))))))

(ert-deftest md-store-sqlite-refuses-live-drafts ()
  (md-store-sqlite-tests--with-db
    (write-region "# Saved\n" nil "draft.md" nil 'silent)
    (md-store-sqlite--sync db)
    (with-temp-buffer
      (insert "# Unsaved\n")
      (setq buffer-file-name (expand-file-name "draft.md"))
      (should-error (md-store-sqlite--sync db) :type 'user-error)
      (should (equal (buffer-string) "# Unsaved\n"))
      (should (buffer-modified-p))
      (should (equal (sqlite-select db "SELECT title FROM notes") '(("Saved")))))))

(provide 'md-store-sqlite-tests)
;;; md-store-sqlite-tests.el ends here
