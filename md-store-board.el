;;; md-store-board.el --- Batch reads for spatial views -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Read effective notes and blocks (including drafts).  Keys are canonical
;; note paths or unique block IDs.  Never persist offsets as identities.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'sqlite)
(require 'subr-x)
(require 'md-store)

(defun md-store-board--lookup (store keys notes)
  "Fetch rows for KEYS from STORE, selecting notes when NOTES is non-nil."
  (if-let* ((db (md-store-db store)))
      (cl-loop for batch in (seq-partition keys 300)
               append
               (sqlite-select
                db
                (concat
                 (if notes
                     "SELECT n.path,n.path,n.title,n.digest,0,
                       (SELECT label FROM v_blocks b WHERE b.note=n.id
                         AND b.metadata=0 AND b.kind!='heading'
                         ORDER BY b.pos LIMIT 1)
                      FROM v_notes n WHERE n.path IN ("
                   "SELECT b.bid,n.path,n.title,n.digest,b.pos,b.label
                      FROM v_blocks b JOIN v_notes n ON n.id=b.note
                      WHERE b.bid IN (")
                 (mapconcat (lambda (_) "?") batch ",") ")")
                batch))
    (cl-loop for key in keys
             for target = (md-store--destination store key)
             for file = (car target)
             for row = (gethash file (md-store-notes store))
             for block = (if notes
                             (seq-find
                              (lambda (b) (not (or (plist-get b :metadata)
                                                   (eq 'heading (plist-get b :kind)))))
                              (plist-get row :blocks))
                           (cdr target))
             when row collect
             (list key file (plist-get row :title) (plist-get row :digest)
                   (if notes 0 (plist-get block :position)) (plist-get block :label)))))

(defun md-store-board-records (store keys)
  "Resolve KEYS in STORE to a hash of notes and uniquely owned blocks.
Omit missing and ambiguous keys.  No files are visited by this read."
  (md-store-check store)
  (let* ((unique (delete-dups (copy-sequence keys)))
         (rows (make-hash-table :test #'equal))
         duplicates)
    (pcase-dolist
        (`(,key ,file ,title ,digest ,pos ,label)
         (append (md-store-board--lookup
                  store (seq-filter #'file-name-absolute-p unique) t)
                 (md-store-board--lookup
                  store (seq-remove #'file-name-absolute-p unique) nil)))
      (if (gethash key rows)
          (push key duplicates)
        (puthash key (list :file file :title title :digest digest
                           :position pos :label label
                           :id (unless (zerop pos) key)) rows)))
    (dolist (key duplicates) (remhash key rows))
    rows))

(defun md-store-board-relation-keys (store)
  "Return property names with link-shaped values in STORE.
Only fetch distinct names for completion, never the whole value palette."
  (md-store-check store)
  (if-let* ((db (md-store-db store)))
      (mapcar #'car
              (sqlite-select db "SELECT name FROM v_fields
                                 WHERE value LIKE '[%](%)' OR value LIKE '[[%]]'
                                 UNION SELECT name FROM v_block_fields
                                 WHERE value LIKE '[%](%)' OR value LIKE '[[%]]'"))
    (let ((names (make-hash-table :test #'equal)))
      (maphash
       (lambda (_ row)
         (dolist (object (cons row (plist-get row :blocks)))
           (pcase-dolist (`(,name . ,value) (plist-get object :fields))
             (when (string-match-p "\\`\\[\\(?:.*\\](.*)\\|\\[.*\\]\\]\\)\\'" value)
               (puthash name t names)))))
       (md-store-notes store))
      (hash-table-keys names))))

(provide 'md-store-board)
;;; md-store-board.el ends here
