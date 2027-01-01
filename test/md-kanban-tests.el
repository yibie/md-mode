;;; md-kanban-tests.el --- Board projections and safe edits -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Never use a real note directory or index.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'md-database-groups-tests)
(require 'md-kanban)

(defmacro md-kanban-tests--board (&rest body)
  "Run BODY on two isolated backend snapshots."
  (declare (indent 0) (debug t))
  `(md-database-groups-tests--table
    (md-database-group-by "状态")
    (let ((view (md-database--definition "Sample")))
      (with-temp-buffer
        (md-kanban--mode)
        (md-database--apply-view view)
        (md-kanban--refresh-now t)
        ,@body))))

(ert-deftest md-kanban-filters-and-navigation-use-the-snapshot ()
  (md-kanban-tests--board
   (should (= 4 (length md-kanban--lanes)))
   (should (equal (textui-tiles-selected) (expand-file-name "a.md")))
   (cl-letf (((symbol-function 'md-store-sync) #'ert-fail)
             ((symbol-function 'md-store-page) #'ert-fail)
             ((symbol-function 'md-block--files) #'ert-fail))
     (textui-tiles-down)
     (should (equal (textui-tiles-selected) (expand-file-name "b.md")))
     (textui-tiles-right)
     (should (equal (textui-tiles-selected) (expand-file-name "d.md")))
     (textui-tiles-refresh))
   (md-database-add-filter 'tag "blue")
   (should (= 1 (length md-kanban--lanes)))
   (md-kanban-sort "Note")
   (should (equal (textui-tiles-selected) (expand-file-name "c.md")))
   (md-database-filter "Note" "absent")
   (should-not (textui-tiles-selected))
   (should-error (md-kanban-move "New") :type 'user-error)
   (md-database-clear-filter)
   (should (= 4 (length md-kanban--lanes)))))

(ert-deftest md-kanban-move-and-undo-are-local-and-exact ()
  (md-kanban-tests--board
   (let* ((target (md-block-tests--buffer "a.md"))
          (file (buffer-file-name target))
          (before (with-current-buffer target (md-block--source))))
     (md-kanban-move "已读")
     (should (equal file (textui-tiles-selected)))
     (should (equal "已读" (plist-get (aref md-kanban--lanes
                                            (car (textui-tiles-location))) :value)))
     (with-current-buffer target
       (should (buffer-modified-p))
       (should (string-match-p "状态: \"已读\"" (md-block--source))))
     (should (equal before (with-temp-buffer
                             (insert-file-contents file) (buffer-string))))
     (md-kanban-undo)
     (should (equal before (with-current-buffer target (md-block--source))))
     (should-error (md-kanban-undo) :type 'user-error)
     (md-kanban-move nil)
     (with-current-buffer target
       (goto-char (point-max))
       (insert "New draft\n"))
     (should-error (md-kanban-undo) :type 'user-error)
     (should-error (md-kanban-move "Stale") :type 'user-error)
     (should (string-suffix-p "New draft\n"
                              (with-current-buffer target (md-block--source)))))))

(ert-deftest md-kanban-page-and-track-after-move ()
  (let ((md-database-page-size 1))
    (md-kanban-tests--board
     (md-kanban-next-page)
     (should (equal (textui-tiles-selected) (expand-file-name "b.md")))
     (md-kanban-next-page)
     (should-error (md-kanban-next-page) :type 'user-error)
     (md-kanban-previous-page)
     (md-kanban-move "已读")
     (should (equal (textui-tiles-selected) (expand-file-name "b.md")))
     (md-kanban-undo)
     (should (equal (textui-tiles-selected) (expand-file-name "b.md"))))))

(ert-deftest md-kanban-untouched-draft-and-rendered-identity ()
  (md-kanban-tests--board
   (let ((target (md-block-tests--buffer "a.md"))
         (other (md-block-tests--buffer "b.md"))
         source)
     (with-current-buffer target
       (goto-char (point-max))
       (insert "\nText <!-- md-block:" md-block-tests--id " -->\n")
       (setq source (md-block--source))
       (md-mode-render))
     (with-current-buffer other
       (goto-char (point-max))
       (insert "Unrelated"))
     (md-kanban--refresh-now t)
     (md-kanban-move "New lane")
     (with-current-buffer target
       (should md-render-view-mode)
       (should (string-match-p md-block-tests--id (md-block--source))))
     (md-kanban-undo)
     (with-current-buffer target
       (should md-render-view-mode)
       (should (equal (md-block--source) source)))
     (should (string-suffix-p "Unrelated"
                              (with-current-buffer other (md-block--source)))))))

(ert-deftest md-kanban-open-filtered-table-without-changing-table ()
  (md-database-groups-tests--table
   (md-database-add-filter 'tag "blue")
   (md-database-sort "Note")
   (md-database-group-by "状态")
   (let ((table (current-buffer)) board)
     (save-window-excursion
       (unwind-protect
           (progn
             (setq board (md-notes-kanban))
             (with-current-buffer board
               (should (equal md-database--group "状态"))
               (should (equal (textui-tiles-selected) (expand-file-name "c.md")))
               (should (eq (key-binding (kbd "m")) #'md-kanban-move))
               (should (eq (key-binding (kbd "U")) #'md-kanban-undo))
               (let ((before (textui-tiles-selected)))
                 (cl-letf (((symbol-function 'completing-read)
                            (lambda (_prompt choices &rest _args)
                              (should (member "已读" choices))
                              "已读")))
                   (call-interactively #'md-kanban-move))
                 (should (equal before (textui-tiles-selected)))
                 (md-kanban-undo))
               (md-database-clear-filter)
               (should (= 4 (length md-kanban--lanes)))
               (should-not (buffer-modified-p))))
         (when (buffer-live-p board) (kill-buffer board))))
     (with-current-buffer table
       (should (equal '((tag "blue")) md-database--conditions))
       (should (= 1 md-database--count))))))

(ert-deftest md-kanban-new-draft-front-matter-roundtrip ()
  (md-block-tests--notes nil
                         (let* ((file (expand-file-name "new.md" md-block-directory))
                                (note (find-file-noselect file))
                                (original "# Unsaved\n\nA paragraph without a final newline"))
                           (with-current-buffer note (insert original))
                           (with-temp-buffer
                             (md-kanban--mode)
                             (setq md-database--group "status")
                             (md-kanban--refresh-now t)
                             (should (equal (textui-tiles-selected) file))
                             (md-kanban-move "review")
                             (should-not (file-exists-p file))
                             (md-kanban-undo)
                             (should (equal original (with-current-buffer note (md-block--source))))
                             (should-not (file-exists-p file))))))

(ert-deftest md-kanban-refuses-unsafe-writes ()
  (md-block-tests--notes '(("a.md" . "---\nstate: [a, b]\n---\nData\n"))
                         (with-temp-buffer
                           (md-kanban--mode)
                           (setq md-database--group "state")
                           (md-kanban--refresh-now t)
                           ;; Moving would drop the other value.
                           (should-error (md-kanban-move "test") :type 'user-error)
                           (should-not (buffer-modified-p (md-block-tests--buffer "a.md")))))
  (md-kanban-tests--board
   (let ((target (md-block-tests--buffer "a.md")))
     (with-current-buffer target (setq buffer-read-only t))
     (should-error (md-kanban-move "test") :type 'user-error)
     (with-current-buffer target
       (setq buffer-read-only nil)
       (narrow-to-region 2 (point-max)))
     (should-error (md-kanban-move "test") :type 'user-error)
     (with-current-buffer target (widen))
     (should-not (buffer-modified-p target))
     (with-current-buffer target
       (write-region "External replacement\n" nil buffer-file-name nil 'silent)
       (set-file-times buffer-file-name (seconds-to-time 1)))
     (should-error (md-kanban-move "test") :type 'user-error)
     (should-not (buffer-modified-p target))
     (should (equal "External replacement\n" (md-block-tests--disk "a.md"))))))

(ert-deftest md-kanban-pages-groups-and-hides-filtered-out-card ()
  (let ((md-kanban--group-limit 2))
    (md-kanban-tests--board
     (should (= 2 (length md-kanban--lanes)))
     (md-kanban-next-page t)
     (should (equal (textui-tiles-selected) (expand-file-name "g.md")))
     (should-error (md-kanban-next-page t) :type 'user-error)
     (md-kanban-previous-page t)
     (md-database-add-filter '= "状态" "在读")
     (md-kanban-move "归档")
     (should (= 2 md-database--summary-total))
     (should-not (equal (textui-tiles-selected) (expand-file-name "a.md")))
     (md-kanban-undo)
     (should (= 3 md-database--summary-total))
     (should (equal (textui-tiles-selected) (expand-file-name "a.md"))))))

(provide 'md-kanban-tests)
;;; md-kanban-tests.el ends here
