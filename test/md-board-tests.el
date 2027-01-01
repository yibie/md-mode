;;; md-board-tests.el --- Exercise optional board integration -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Index reads run without any canvas.  Integration tests need excali-mode.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-board)

(defconst md-board-tests--id "mb-11111111111111111111111111111111")

(defun md-board-tests--isolated (name)
  "Run NAME in a clean Emacs with the optional canvas loaded.
Excali loads Org tables.  Keep the editor's dependency checks independent
of whether the canvas is installed and which ERT test ran first."
  (with-temp-buffer
    (unless (equal 0 (call-process
                      (expand-file-name invocation-name invocation-directory) nil t nil
                      "-Q" "--batch" "--eval" "(setq native-comp-jit-compilation nil)"
                      "-L" (file-name-directory (locate-library "md-board"))
                      "-L" (file-name-directory (locate-library "textui"))
                      "-L" (file-name-directory (locate-library "excali-board-object"))
                      "-l" "excali-board" "-l" (symbol-file 'md-board-tests--isolated 'defun)
                      "--eval" (format "(ert-run-tests-batch-and-exit '%S)" name)))
      (ert-fail (buffer-string)))))

(defmacro md-board-tests--native-test (name &rest body)
  "Define test NAME running BODY with the native board available."
  (declare (indent 1) (debug (symbolp body)))
  `(ert-deftest ,name ()
     (skip-unless (and (>= emacs-major-version 31) (locate-library "excali-board-object")))
     (if (featurep 'excali-board)
         (progn ,@body)
       (md-board-tests--isolated ',name))))

(defmacro md-board-tests--with (&rest body)
  "Run BODY with a disposable local index and visiting drafts."
  (declare (indent 0) (debug t))
  `(let* ((dir (file-truename (make-temp-file "md-board-" t)))
          (md-block-directory (expand-file-name "notes/" dir))
          (md-store-cache-directory (expand-file-name "cache/" dir))
          (md-store-background nil)
          (create-lockfiles nil)
          (a (expand-file-name "garden.md" md-block-directory))
          (b (expand-file-name "rain.md" md-block-directory))
          (id md-board-tests--id)
          (source (format "# Rain\n\nWater <!-- md-block:%s -->\n" id)))
     (make-directory md-block-directory)
     (with-temp-file a (insert "# Garden\n\nCollect:: [rain](md-block:" id ")\n"))
     (with-temp-file b (insert source))
     (unwind-protect
         (save-window-excursion ,@body)
       (md-store-clear)
       (dolist (buf (buffer-list))
         (when-let* ((file (buffer-file-name buf))
                     ((string-prefix-p dir file)))
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf)))
       (delete-directory dir t))))

(ert-deftest md-board-batch-unique-and-moved ()
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
     (let* ((keys (list a b id id))
            (rows (md-store-board-records (md-store-sync t) keys)))
       (should (= (hash-table-count rows) 3))
       (should (equal (plist-get (gethash a rows) :title) "Garden"))
       (should (equal (plist-get (gethash id rows) :label) "Water"))
       (with-current-buffer (find-file-noselect a)
         (goto-char (point-max)) (insert "\n" source))
       (should-not (gethash id (md-store-board-records (md-store-sync) keys)))
       (with-current-buffer (find-file-noselect b) (erase-buffer))
       (should (equal a (plist-get
                         (gethash id (md-store-board-records (md-store-sync) keys))
                         :file)))))))

(md-board-tests--native-test md-board-explicit-scope-and-cleanup
  (md-board-tests--with
   (md-board--require)
   (let ((draft (find-file-noselect b)))
     (with-temp-buffer
       (excali-board-mode)
       (md-board-mode 1)
       (md-board-insert-note a)
       (let ((ref (md-board--ref id)))
         (excali-board-insert-object ref)
         (should (equal (excali-board-object-selection) (list ref)))
         (should-not (md-board--key (md-board--ref (concat md-board--root "../other.md"))))
         (should-not (md-board--key (excali-board-object-reference
                                     "markdown" "foreign" "block" id)))
         (with-current-buffer draft (goto-char (point-min)) (insert "\n"))
         (should (timerp md-board--timer))
         (md-board-refresh)
         (save-window-excursion
           (excali-board-visit)
           (should (eq (current-buffer) draft))
           (should (looking-at-p "Water")))
         (md-board-mode -1)
         (should-not md-board--timer)
         (should-not (memq #'md-board--changed
                           (buffer-local-value 'after-change-functions draft)))
         (should-error (excali-board-visit) :type 'user-error))))))

(md-board-tests--native-test md-board-source-capture-and-cancel
  (md-board-tests--with
   (md-board--require)
   (with-temp-buffer
     (excali-board-mode)
     (let ((board (current-buffer))
           (garden (find-file-noselect a))
           (water (find-file-noselect b)))
       (with-current-buffer garden (md-board-add-note board))
       (should (equal (excali-board-object-selection) (list (md-board--ref a))))
       (should-not (buffer-modified-p garden))
       (with-current-buffer water
         (goto-char (point-min)) (forward-line 2)
         (md-board-add-block board))
       (should (equal (excali-board-object-selection) (list (md-board--ref id))))
       (should-not (buffer-modified-p water))
       (with-current-buffer garden
         (goto-char (point-min))
         (cl-letf (((symbol-function 'yes-or-no-p) #'ignore))
           (should-error (md-board-add-block board) :type 'user-error))
         (should-not (buffer-modified-p))
         (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
           (md-board-add-block board)))
       (should (buffer-modified-p garden))
       (should (equal (alist-get 'scope (car (excali-board-object-selection))) "block"))
       (should-not (string-search "<!--" (with-temp-buffer
                                           (insert-file-contents a)
                                           (buffer-string))))))))


(md-board-tests--native-test md-board-graph-explicit-references-only
  (require 'md-graph-atlas)
  (require 'md-actions)
  (md-board--require)
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
      (let ((board (generate-new-buffer " *md-board*"))
            (garden (find-file-noselect a))
            (water (find-file-noselect b))
            graph)
        (unwind-protect
            (progn
              (with-current-buffer board (excali-board-mode))
              (switch-to-buffer garden)
              (md-notes-graph)
              (setq graph (current-buffer))
              (goto-char (text-property-not-all (point-min) (point-max) 'md-file nil))
              (should (equal a (get-text-property (point) 'md-file)))
              (cl-letf (((symbol-function 'excali-board-target) (lambda () board))
                        ((symbol-function 'completing-read)
                         (lambda (_ choices &rest _)
                           (car (cl-find-if (lambda (choice)
                                              (string-suffix-p ": Send to board" (car choice)))
                                            choices)))))
                (md-act))
              (should (eq board (current-buffer)))
              (excali-select-all)
              (should (equal (excali-board-object-selection) (list (md-board--ref a))))
              (switch-to-buffer graph)
              (md-graph-all-notes)
              (goto-char (point-min))
              (should (text-property-search-forward
                       'md-graph-item b (lambda (file row) (equal file (plist-get row :file))) t))
              (backward-char)
              (should (assoc "Send to board" (nth 2 (car (md-action-targets)))))
              (md-graph-zoom-in)
              (goto-char (text-property-not-all (point-min) (point-max) 'md-graph-item nil))
              ;; Unmarked heading: no ID creation on the graph side.
              (should-not (assoc "Send to board" (nth 2 (car (md-action-targets)))))
              (should-error (md-graph-send-to-board board) :type 'user-error)
              (should (text-property-search-forward
                       'md-graph-item id (lambda (key row) (equal key (plist-get row :id))) t))
              (backward-char)
              (should (assoc "Send to board" (nth 2 (car (md-action-targets)))))
              (md-graph-send-to-board board)
              (should (equal (excali-board-object-selection) (list (md-board--ref id))))
              (excali-select-all)
              (should (= 2 (length (excali-board-object-selection))))
              (excali-board-connect "Only here")
              (should-not (buffer-modified-p garden))
              (should-not (buffer-modified-p water))
              (should (equal source (with-temp-buffer (insert-file-contents b) (buffer-string))))
              (let ((store (md-store-sync t)))
                (should (= 1 (length (md-store-map-outgoing store a))))
                (should-not (md-store-map-outgoing store b))))
          (when (buffer-live-p graph) (kill-buffer graph))
          (with-current-buffer board (set-buffer-modified-p nil))
          (kill-buffer board))))))

(defconst md-board-tests--garden "mb-22222222222222222222222222222222")

(defmacro md-board-tests--arrow (from to &rest body)
  "Connect FROM to TO on a disposable board, then run BODY."
  (declare (indent 2) (debug (form form body)))
  `(with-temp-buffer
     (excali-board-mode)
     (md-board-mode 1)
     (excali-board-insert-object (md-board--ref ,from))
     (excali-board-insert-object (md-board--ref ,to))
     (excali-select-all)
     (excali-board-connect "浇灌")
     (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
       ,@body)))

(defun md-board-tests--source (file)
  "Read the current source of FILE without switching views."
  (with-current-buffer (get-file-buffer file) (md-mode-source-string)))

(md-board-tests--native-test md-board-relation-life-cycle
  (require 'md-graph-atlas)
  (require 'md-actions)
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
      (let* ((garden (concat "香草菜园 <!-- md-block:" md-board-tests--garden " -->\n"))
             (link (concat "[香草菜园](md-block:" md-board-tests--garden ")")))
        (with-temp-file a (insert garden))
        (md-board-tests--arrow id md-board-tests--garden
          (should (assoc "Create knowledge relation" (nth 2 (car (md-action-targets)))))
          (should-not (plist-get (excali-board-connection) :token))
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (&rest args) (should (equal (nth 6 args) "浇灌")) "浇灌")))
            (md-board-write-relation))
          (should (equal (md-board-tests--source b)
                         (concat source "浇灌:: " link "\n")))
          (should (equal (md-board-tests--source a) garden))
          (should (equal source (with-temp-buffer (insert-file-contents b) (buffer-string))))
          (should (plist-get (excali-board-connection) :token))
          (should (assoc "Rename relation" (md-board-actions)))
          (should (= 1 (length (md-block-backlinks md-board-tests--garden))))
          (let* ((store (md-store-sync))
                 (row (car (plist-get (md-store-map-connections store nil 0 10) :rows))))
            (should (equal (plist-get (plist-get row :from) :id) id))
            (should (equal (plist-get (plist-get row :to) :id) md-board-tests--garden))
            (should (equal (md-graph--relation-name "block" (plist-get row :context)) "浇灌")))
          (md-board-rename-relation "改良")
          (should (equal (plist-get (excali-board-connection) :label) "改良"))
          (should (equal (md-board-tests--source b) (concat source "改良:: " link "\n")))
          (md-board-reverse-relation)
          (should (equal (md-board-tests--source b) source))
          (should (equal (md-board-tests--source a)
                         (concat garden "改良:: [Water](md-block:" id ")\n")))
          (should (equal (plist-get (excali-board-connection) :to) (md-board--ref id)))
          (md-board-undo-relation)
          (should (equal (md-board-tests--source a) garden))
          (should (equal (md-board-tests--source b) (concat source "改良:: " link "\n")))
          (should (equal (plist-get (excali-board-connection) :from) (md-board--ref id)))
          (md-board-remove-relation)
          (should-not (plist-get (excali-board-connection) :token))
          (should (equal (plist-get (excali-board-connection) :label) "改良"))
          (should (equal (md-board-tests--source b) source))
          (should-not (md-block-backlinks md-board-tests--garden))
          (md-board-undo-relation)
          (should (plist-get (excali-board-connection) :token))
          (should (equal (md-board-tests--source b) (concat source "改良:: " link "\n"))))))))

(md-board-tests--native-test md-board-relation-notes-and-drafts
  (require 'md-store-map)
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
      (let ((draft (find-file-noselect a)))
        (with-current-buffer draft
          (erase-buffer) (insert "# Draft\n") (md-mode-render))
        (md-board-tests--arrow a id
          (md-board-write-relation "供应")
          (should (buffer-local-value 'md-render-view-mode draft))
          (should (equal (md-board-tests--source a)
                         (concat "---\n供应: \"[Water](md-block:" id ")\"\n---\n\n# Draft\n")))
          (should (= 1 (length (md-block-backlinks id))))
          (let ((store (md-store-sync)))
            (should (equal (nth 1 (car (md-store-map-outgoing store a))) b))
            (should-not (plist-get (md-store-map-connections store nil 0 1) :rows)))
          (md-board-undo-relation)
          (should (equal "# Draft\n" (md-board-tests--source a)))
          (should (buffer-modified-p draft))
          (md-board-write-relation "供应")
          (md-board-reverse-relation)
          (should (equal (md-board-tests--source b) (concat source "供应:: [Draft](garden.md)\n")))
          (should-not (md-block-backlinks id))
          (should (equal (nth 1 (car (md-store-map-outgoing (md-store-sync) b))) a)))))))

(md-board-tests--native-test md-board-relation-cancel-conflicts-and-rollback
  (require 'md-store-map)
  (md-board-tests--with
    (md-board-tests--arrow id a
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil)))
        (should-error (md-board-write-relation "浇灌") :type 'user-error))
      (should (equal source (md-board-tests--source b)))
      (with-current-buffer (get-file-buffer b) (setq buffer-read-only t))
      (should-error (md-board-write-relation "浇灌") :type 'user-error)
      (with-current-buffer (get-file-buffer b) (setq buffer-read-only nil))
      (should-not (buffer-modified-p (get-file-buffer b)))
      (dolist (key '("type" "priority" "bad name" "title" "不行\nxxx"))
        (should-error (md-board-write-relation key) :type 'user-error))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_)
                   (with-current-buffer (get-file-buffer a)
                     (goto-char (point-max)) (insert "\nOther\n"))
                   t)))
        (should-error (md-board-write-relation "浇灌") :type 'user-error))
      (should-not (plist-get (excali-board-connection) :token))
      (md-board-write-relation "浇灌")
      (let ((x (md-board-tests--source a)) (y (md-board-tests--source b))
            (stamp (md-board-selection-stamp)))
        (cl-letf (((symbol-function 'excali-board-update-connection)
                   (lambda (&rest _) (error "Board busy"))))
          (should-error (md-board-reverse-relation)))
        (should (equal x (md-board-tests--source a)))
        (should (equal y (md-board-tests--source b)))
        (should (= 1 (length (md-store-map-outgoing (md-store-sync) b))))
        (should (equal stamp (md-board-selection-stamp)))
        (with-current-buffer (get-file-buffer b)
          (goto-char (point-min)) (search-forward "[Garden]") (replace-match "[Other]"))
        (should-error (md-board-remove-relation) :type 'user-error)
        (should-error (md-board-undo-relation) :type 'user-error)
        (let ((changed (md-board-tests--source b)))
          (md-board-detach-relation)
          (should (equal changed (md-board-tests--source b)))
          (should-not (plist-get (excali-board-connection) :token))
          (should-error (md-board-write-relation "浇灌") :type 'user-error))))))

(md-board-tests--native-test md-board-relation-same-file-save-and-rebuild
  (require 'md-store-map)
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
      (let ((bed (concat "\n## Herbs <!-- md-block:" md-board-tests--garden " -->\n")))
        (with-temp-file b (insert source bed))
        (md-board-tests--arrow id md-board-tests--garden
          (excali-board-reverse-connection)
          (should (equal (plist-get (excali-board-connection) :from)
                         (md-board--ref md-board-tests--garden)))
          (should-not (md-store-map-outgoing (md-store-sync) b))
          (md-board-write-relation "需要")
          (let ((initial (md-board-tests--source b)))
            (should (equal initial (concat source bed "需要:: [Water](md-block:" id ")\n")))
            (md-board-reverse-relation)
            (should (equal (md-board-tests--source b)
                           (concat source "需要:: [Herbs](md-block:" md-board-tests--garden ")\n" bed)))
            (md-board-undo-relation)
            (should (equal initial (md-board-tests--source b)))
            (md-board-rename-relation "供给")
            (let ((saved (md-board-tests--source b)))
              (with-current-buffer (get-file-buffer b) (save-buffer))
              (should-error (md-board-undo-relation) :type 'user-error)
              (md-store-clear)
              (with-current-buffer (get-file-buffer b)
                (goto-char (point-max)) (insert "!") (delete-char -1))
              ;; Even the same contents must not restore a pre-save clean bit.
              (should-error (md-board-undo-relation) :type 'user-error)
              (should (equal saved (md-board-tests--source b)))
              (should (equal saved (with-temp-buffer (insert-file-contents b) (buffer-string))))
              (should (member "供给" (md-store-board-relation-keys (md-store-sync t))))
              (md-board-remove-relation)
              (should (equal (md-board-tests--source b) (concat source bed))))))))))

(md-board-tests--native-test md-board-relation-schema-and-destination-conflict
  (require 'md-property-schema)
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
      (with-temp-file a
        (insert "---\ntype: Garden\n浇灌: keep\n---\n# Garden\n\n"
                "```md-schema\ntag: System\n浇灌: node Garden\n错: node Tool\n数字: number\n```\n"))
      (with-temp-file b (insert source "type:: System\n"))
      (md-board-tests--arrow id a
        (should-error (md-board-write-relation "数字") :type 'user-error)
        (should-error (md-board-write-relation "错") :type 'user-error)
        (md-board-write-relation "浇灌")
        (let* ((store (md-store-sync))
               (db (md-store-db store))
               (target (list :file a :position 0)))
          (should (= 1 (length (md-property-relations store target))))
          (when db
            (should-not (sqlite-select db "SELECT 1 FROM main.block_fields WHERE name='浇灌'"))
            (should (sqlite-select db "SELECT 1 FROM live.block_fields WHERE name='浇灌'"))))
        (let ((owner (md-board-tests--source b))
              (target (md-board-tests--source a)))
          (should-error (md-board-rename-relation "type") :type 'user-error)
          (should-error (md-board-reverse-relation) :type 'user-error)
          (should (equal (md-board-tests--source b) owner))
          (should (equal (md-board-tests--source a) target))
          (with-current-buffer (get-file-buffer a)
            (goto-char (point-max)) (insert "\n" source))
          (should-error (md-board-remove-relation) :type 'user-error)
          (should-error (md-board-undo-relation) :type 'user-error)
          (should (equal (md-board-tests--source b) owner)))))))

(md-board-tests--native-test md-board-relation-linked-note-path-and-selection
  (require 'md-store-map)
  (md-board-tests--with
    (let* ((path (expand-file-name "雨 水/林间 草地.md" md-block-directory))
           (name "这个属性名足够长以至于普通的上下文片段会错误地截掉前面的文字产生另一种关系"))
      (make-directory (file-name-directory path))
      (with-temp-file path (insert "# 庭院\n"))
      (md-board-tests--arrow id path
        (md-board-write-relation name)
        (let* ((store (md-store-sync))
               (edge (car (md-store-map-outgoing store b nil t)))
               (text (md-board-tests--source b)))
          (should (equal path (nth 1 edge)))
          (should (string-prefix-p (concat name ":: ") (nth 4 edge)))
          (should (string-search "%20" text))
          (should-error (excali-board-reverse-connection) :type 'user-error)
          (cl-letf (((symbol-function 'yes-or-no-p)
                     (lambda (_) (excali-select-all) t)))
            (should-error (md-board-remove-relation) :type 'user-error))
          (should (equal text (md-board-tests--source b)))
          (md-board-insert-note a)
          (should-not (assoc "Undo last relation edit" (md-board-actions)))
          (should-error (md-board-undo-relation) :type 'user-error)
          (should (equal text (md-board-tests--source b))))))))

(ert-deftest md-board-relation-plain-front-matter-only ()
  (require 'md-store-map)
  (dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
    (md-board-tests--with
      (with-temp-file a
        (insert "---\nUses: \"[rain](rain.md)\"\nFeeds: \"[water](md-block:" id ")\"\n"
                "title: \"[rain](rain.md)\"\n# [also](rain.md)\n"
                "description: \"Example [ex](md-block:" id ")\"\n---\n# Garden\n"))
      (let* ((store (md-store-sync t))
             (links (md-store-map-outgoing store a nil t)))
        (should (= 2 (length links)))
        (should (string-prefix-p "Uses:: " (nth 4 (car links))))
        (should (string-prefix-p "Feeds:: " (nth 4 (cadr links))))
        (should (= 1 (length (md-block-backlinks id))))
        (should-not (plist-get (md-store-map-connections store nil 0 1) :more)))
      (with-temp-file a
        (insert "---\nFeeds: \"[water](md-block:" id ")\"\nFeeds: unknown\n---\n# Garden\n"))
      (should-not (md-store-map-outgoing (md-store-sync t) a))
      (should-not (md-block-backlinks id)))))

(provide 'md-board-tests)
;;; md-board-tests.el ends here
