;;; md-view-tests.el --- Embedded database projections -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Disposable roots only.  Run the same assertions on both stores.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'sqlite)
(require 'md-database-views-tests)
(require 'md-view)

(defconst md-view-tests--files
  '(("a.md" . "---\nstatus: read\nproject: 星河\nprice: 10\nqty: 2\ntags: book\n---\n# A\n")
    ("b.md" . "---\nstatus: read\nproject: 星河\nprice: 2\nqty: 3\n---\n# B\n\nText #book\n")
    ("c.md" . "---\nstatus: next\nproject: Else\nprice: 3\n---\n# C\n\nText #book\n")
    ("host.md" . "---\nrate: 2\n---\n# 星河\n\n```md-view\nview: 书架\n```\n")))

(defmacro md-view-tests--workspace (&rest body)
  "Evaluate BODY in a note with a named view and a clean index."
  (declare (indent 0) (debug t))
  `(dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
     (md-block-tests--notes md-view-tests--files
                            (let ((md-database-view-directory (expand-file-name "views/" md-store-cache-directory)))
                              (with-temp-buffer
                                (md-database-mode)
                                (md-database-refresh)
                                (md-database-add-filter '= "status" "read")
                                (md-database-sort "·price")
                                (md-database-select-columns '("·price" "·qty"))
                                (md-database-save-view "书架"))
                              (with-current-buffer (md-block-tests--buffer "host.md")
                                ,@body)))))

(defun md-view-tests--render (query)
  "Render one QUERY in a fresh reading view and return its preview."
  (md-mode-show-source)
  (goto-char (point-min))
  (search-forward "```md-view\n")
  (delete-region (point) (point-max))
  (insert query "\n```")
  (md-mode-render)
  (md-view--update (point-min) (point-max))
  (overlay-get (car md-view--sites) 'display))

(ert-deftest md-view-saved-table-uses-active-rules-and-keeps-source ()
  (md-view-tests--workspace
   (let ((source (md-block--source)) (undo buffer-undo-list))
     (md-mode-render)
     (should (= 1 (length md-view--sites)))
     (md-view--update (point-min) (point-max))
     (let ((text (overlay-get (car md-view--sites) 'display)))
       (should (string-match-p "书架" text))
       (should (< (string-search "B " text) (string-search "A " text)))
       (should (string-match-p "qty" text)))
     (should (equal source (md-mode-source-string)))
     (should (equal source (md-render-reconstruct (point-min) (point-max))))
     (should-not (buffer-modified-p))
     (should (eq undo buffer-undo-list))
     (md-mode-show-source)
     (should (equal (buffer-string) source))
     (should-not md-view--sites)
     (should-not md-view--timer))))

(ert-deftest md-view-declarations-and-context ()
  (md-view-tests--workspace
   (let ((table (md-view-tests--render
                 "tags: book\nwhere: project = this.title\nwhere: price >= 2\nsort: price desc\ncolumns: title, price, total\nformula: total = (price + 1) * qty / this.rate\nlimit: 1")))
     (should (string-match-p "total" table))
     (should (string-match-p "11" table))
     (should (string-match-p "1 / 2" table))
     (should-not (string-match-p "B " table)))
   (should (string-match-p "B" (md-view-tests--render
                                "view: 书架\ntype: list\nwhere: price < 3")))
   (should (string-match-p "12" (md-view-tests--render
                                 "tags: book\ntype: summary\ngroup-by: status\nmeasure: price")))
   (let ((board (md-view-tests--render "tags: book\ntype: kanban\ngroup-by: status")))
     (should (string-match-p "read" board))
     (should (string-match-p "next" board)))))

(ert-deftest md-view-bad-queries-fail-closed ()
  (md-view-tests--workspace
   (dolist (query '("view: deleted" "type: elisp" "limit: 0" "limit: 500000"
                    "sort: price; drop table notes" "where: price = this.missing"
                    "where: qty < 2 or 1" "where: project = this.title;evil"
                    "sql: select *" "tags: book\nlimit: 2\nlimit: 3"
                    "formula: x = (delete-file \"test\")" "formula: x = 1 +"
                    "type: kanban" "columns: title,,price"))
     (should-error (md-view--parse query '(("title" . "星河"))) :type 'user-error))))

(ert-deftest md-view-literal-fences-stay-inert ()
  (md-view-tests--workspace
   (erase-buffer)
   (insert "````markdown\n```md-view\nview: 书架\n```\n````\n\n"
           "~~~example\n```md-view\nview: 书架\n```\n~~~\n\n"
           "<!--\n```md-view\nview: 书架\n```\n-->\n\n"
           "    ```md-view\n    tags: book\n    ```\n\n"
           "```md-view\nview: 书架\n")
   (let ((source (buffer-string)))
     (md-mode-render)
     (should-not md-view--sites)
     (md-mode-show-source)
     (should (equal source (buffer-string))))))

(ert-deftest md-view-visible-only-and-cache-by-generation ()
  (md-view-tests--workspace
   (goto-char (point-max))
   (dotimes (_ 9) (insert "\n```md-view\nview: 书架\n```\n"))
   (let ((calls 0) (results (symbol-function 'md-view--results)))
     (cl-letf (((symbol-function 'md-view--results)
                (lambda (&rest args) (cl-incf calls) (apply results args)))
               ((symbol-function 'md-block--files)
                (lambda (&rest _) (ert-fail "Unexpected disk scan"))))
       (md-mode-render)
       (should (= 10 (length md-view--sites)))
       (should (zerop calls))
       (let ((first (car md-view--sites)) (last (car (last md-view--sites))))
         (md-view--update (overlay-start first) (overlay-end first))
         (should (= 1 calls))
         (should-not (overlay-get last 'md-view-result))
         (cl-letf (((symbol-function 'md-store-sync)
                    (lambda (&rest _) (ert-fail "Do not resync on scroll"))))
           (md-view--update (point-min) (point-max))
           (should (eq (overlay-get first 'md-view-result)
                       (overlay-get last 'md-view-result)))
           (overlay-put first 'md-view-width 20)
           (md-view--update (point-min) (point-max))
           ;; A scale change can refit the rows even after cache eviction.
           (clrhash (md-view--model-cache md-view--model))
           (md-view--rescale)
           (should-not (overlay-get last 'md-view-width))
           (md-view--update (point-min) (point-max))
           (should (overlay-get last 'md-view-width))
           (should (= 1 calls)))
         (with-current-buffer (md-block-tests--buffer "c.md")
           (goto-char (point-min))
           (search-forward "status: next")
           (replace-match "status: read")
           (save-buffer))
         (should-not (overlay-get last 'md-view-result))
         (md-view--update (point-min) (point-max))
         (should (= calls 2))
         (should (= 3 (plist-get (overlay-get last 'md-view-result) :total)))
         (md-database--write-views nil (md-database--read-views))
         (md-view--update (point-min) (point-max))
         (should (overlay-get first 'md-view-failed))
         (should-not (overlay-get last 'md-view-result)))))))

(ert-deftest md-view-draft-refresh-and-guarded-visit ()
  (md-view-tests--workspace
   (md-mode-render)
   (md-view--update (point-min) (point-max))
   (let* ((site (car md-view--sites))
          (row (car (plist-get (overlay-get site 'md-view-result) :rows)))
          (draft (md-block-tests--buffer "b.md")))
     (goto-char (overlay-start site))
     (should (eq (key-binding (kbd "RET")) 'md-view-open))
     (should (eq (key-binding (kbd "r")) 'md-view-refresh))
     (should (eq (key-binding (kbd "o")) 'md-view-visit))
     (should (eq (key-binding (kbd "<mouse-1>")) 'md-view--click))
     (cl-letf (((symbol-function 'pop-to-buffer)
                (lambda (buffer &rest _) (should (eq draft buffer)))))
       (md-view--visit site row))
     (with-current-buffer draft
       (goto-char (point-max))
       (insert "\nunsaved\n")
       (goto-char (point-min))
       (search-forward "# B")
       (replace-match "# Revised"))
     (should-error (md-view--visit site row) :type 'user-error)
     (md-view-refresh)
     (should (string-search "Revised" (overlay-get site 'display)))
     (should-not (string-search "Revised" (md-block-tests--disk "b.md")))
     (should (buffer-modified-p draft)))))

(ert-deftest md-view-insert-undo-save-and-late-worker ()
  (md-view-tests--workspace
   (goto-char (point-max))
   (let ((old (buffer-string)) (before kill-ring) callback)
     (undo-boundary)
     (md-view-insert "书架")
     (undo-boundary)
     (let ((query (buffer-string)) (undo buffer-undo-list))
       (should (string-suffix-p "```md-view\nview: 书架\n```" query))
       (should-error (md-view-insert "书架") :type 'user-error)
       (md-mode-render)
       (cl-letf (((symbol-function 'md-store-request)
                  (lambda (fn &rest _) (setq callback fn))))
         (md-view--update (point-min) (point-max)))
       (should (buffer-modified-p))
       (should (eq undo buffer-undo-list))
       (md-mode-show-source)
       (funcall callback t)
       (should-not md-view--model)
       (should-not (memq (current-buffer) md-view--readers))
       (should (equal query (buffer-string)))
       (undo-only 1)
       (should (equal old (buffer-string)))
       (should (eq before kill-ring)))
     (goto-char (point-max))
     (insert "\n草稿正文\n")
     (let ((expected (buffer-string))
           (buffer-auto-save-file-name (expand-file-name "auto"))
           (coding-system-for-write 'utf-8-unix))
       (md-mode-render)
       (md-view--update (point-min) (point-max))
       (do-auto-save t t)
       (should (equal expected (md-block-tests--disk "auto")))
       (save-buffer)
       (should (equal expected (md-block-tests--disk "host.md")))
       (should (equal expected (md-mode-source-string)))
       (should-not (buffer-modified-p))))))

(ert-deftest md-view-one-invalid-query-cannot-break-its-neighbors ()
  (md-view-tests--workspace
   (goto-char (point-max))
   (insert "\n```md-view\nsql: DELETE FROM notes\n```\n\n"
           "```md-view\nwhere: status = absent\n```")
   (let ((old (buffer-string)))
     (md-mode-render)
     (md-view--update (point-min) (point-max))
     (pcase-let ((`(,good ,bad ,empty) md-view--sites))
       (should (overlay-get good 'md-view-result))
       (should (overlay-get bad 'md-view-failed))
       (should (string-search "Unknown view option" (overlay-get bad 'display)))
       (should (string-search "No matches" (overlay-get empty 'display))))
     (should (equal old (md-render-reconstruct (point-min) (point-max))))
     (md-mode-show-source)
     (should (equal old (buffer-string))))))

(ert-deftest md-view-scope-and-insertion-guard ()
  (md-view-tests--workspace
   (let ((md-block-directory nil))
     (md-mode-render)
     (should-not md-view--sites)
     (md-mode-show-source))
   (goto-char (point-max))
   (insert "\n````markdown\n\n````\n")
   (forward-line -2)
   (let ((old (buffer-string)))
     (should-error (md-view-insert "书架") :type 'user-error)
     (should (equal old (buffer-string))))
   (save-restriction
     (narrow-to-region (point) (point-max))
     (should-error (md-view-insert "书架") :type 'user-error))))

(ert-deftest md-view-open-full-table-and-drill-into-summary ()
  (md-view-tests--workspace
   (dolist (type '("table" "summary"))
     (md-view-tests--render
      (concat "tags: book\nlimit: 1\ntype: " type
              (if (equal type "summary") "\ngroup-by: status" "")))
     (let* ((site (car md-view--sites))
            (data (overlay-get site 'md-view-result))
            (row (car (plist-get data :rows))))
       (should (= 1 (plist-get data :shown)))
       (save-window-excursion
         (save-current-buffer
           (if (equal type "summary") (md-view--visit site row)
             (goto-char (overlay-start site))
             (md-view-open))
           (should (derived-mode-p 'md-database-mode))
           (unwind-protect
               (progn
                 (should (equal md-database--detail (plist-get row :group)))
                 (should (= md-database--count (if (equal type "table") 3 1))))
             (kill-buffer (current-buffer)))))))))

(ert-deftest md-view-formula-bounds-and-arithmetic ()
  (should (= 3.5 (md-view-expr-value (md-view-expr-parse "-1.5 + 10 / 2") nil)))
  (should-not (md-view-expr-value (md-view-expr-parse "3 / 0") nil))
  (should-not (md-view-expr-value (md-view-expr-parse "price + 2") nil))
  (should-error (md-view-expr-parse (make-string 50 ?-)) :type 'user-error)
  (should-error (md-view--parse (make-string 8193 ?a) nil) :type 'user-error)
  (dolist (query '("formula: net = 2" "formula: title = 5" "formula: x = net +"))
    (should-error (md-view--parse (concat "formula: net = cost * qty\n" query) nil)
                  :type 'user-error))
  (should (= 8 (plist-get (md-view--parse "type: list" nil) :limit))))


(ert-deftest md-view-host-title-comes-from-the-current-draft ()
  (md-view-tests--workspace
   (goto-char (point-min))
   (forward-line 1)
   (insert "title: Else\n")
   (let ((result (md-view-tests--render
                  "where: project = this.title\ncolumns: title, cost\nformula: cost = price / qty")))
     (should (string-search "C " result))
     (should (string-search "—" result))
     (should (string-search "1 / 1" result))
     (should-not (string-search "Else" (md-block-tests--disk "host.md"))))
   (md-mode-show-source)
   (goto-char (point-min))
   (search-forward "title: Else")
   (replace-match "title: 星河")
   (should (string-search "2 / 2"
                          (md-view-tests--render "where: project = this.title")))))

(ert-deftest md-view-closed-index-requires-explicit-refresh ()
  (md-view-tests--workspace
   (md-mode-render)
   (md-view--update (point-min) (point-max))
   (let ((site (car md-view--sites)))
     (md-store-clear)
     (cl-letf (((symbol-function 'md-store-request)
                (lambda (&rest _) (ert-fail "Do not rebuild a closed index on scroll"))))
       (md-view--update (point-min) (point-max))
       (should (overlay-get site 'md-view-failed))
       (should-not (overlay-get site 'md-view-result)))
     (md-view-refresh)
     (should (= 2 (plist-get (overlay-get site 'md-view-result) :total))))))

(ert-deftest md-view-bounded-board-summary-and-narrow-layout ()
  (md-view-tests--workspace
   (md-view-tests--render "type: kanban\ntags: book\ngroup-by: status\nlimit: 2")
   (let* ((site (car md-view--sites))
          (data (overlay-get site 'md-view-result))
          (lanes (plist-get data :lanes))
          (narrow (md-view--board-text data 20)))
     (should (= (length lanes) 2))
     (should (= 2 (plist-get data :shown)))
     (should (= 3 (plist-get data :total)))
     (should (string-search "\n\n" narrow))
     (should (seq-every-p (lambda (s) (<= (string-width s) 20))
                          (split-string narrow "\n"))))
   (md-view-tests--render "type: summary\ntags: book\nmeasure: price")
   (let* ((data (overlay-get (car md-view--sites) 'md-view-result))
          (row (car (plist-get data :rows))))
     (should (= 3 (plist-get data :notes)))
     (should (equal "15" (nth 3 (plist-get row :cells)))))))

(ert-deftest md-view-rejects-bad-data-before-store-access ()
  (md-view-tests--workspace
   (cl-letf (((symbol-function 'md-store-request)
              (lambda (&rest _) (ert-fail "Do not index for rejected declarations"))))
     (dolist (query '("view: absent" "where: status = this.missing"
                      "sql: SELECT * FROM notes" "formula: x = (shell-command \"x\")"))
       (md-view-tests--render query)
       (should (overlay-get (car md-view--sites) 'md-view-failed))))))

(defun md-view-tests--stops (line)
  "Return the absolute column stops in LINE, in display order."
  (cl-loop for i below (length line)
           for spec = (get-text-property i 'display line)
           when (eq (car-safe spec) 'space)
           collect (plist-get (cdr spec) :align-to)))

(ert-deftest md-view-graphical-mixed-width-columns ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "x")
      (let* ((site (make-overlay 1 2))
             (md-view--sites (list site))
             (spec '(:type "table" :rules (:name "Shelf")))
             (data '(:headers ("Note" "页数" "剩余") :total 2 :shown 2
                              :rows ((:cells ("中英 Mix" "132" "99"))
                                     (:cells ("第一缕晨光" "8" "0"))))))
        ;; A Han character is 14 pixels here, not two 8-pixel spaces.
        (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
                  ((symbol-function 'frame-char-width) (lambda (&optional _) 8))
                  ((symbol-function 'md-align-pixels)
                   (lambda (s &rest _)
                     (cl-loop for c across s sum (if (= (char-width c) 2) 14 8)))))
          (md-view--show site (md-view--format spec data 64))
          (let ((preview (overlay-get site 'before-string))
                (actions (overlay-get site 'display)))
            (should (stringp preview))
            (let ((lines (split-string preview "\n" t)))
              (should (= 4 (length lines)))
              (dolist (line (cdr lines))
                (should (equal '(20 42 64) (md-view-tests--stops line))))
              (should (get-text-property 0 'md-view-target (nth 2 lines))))
            (should (eq 'open (get-text-property 0 'md-view-action actions)))
            (should (text-property-any 0 (length actions) 'md-view-action 'refresh actions)))
          (dolist (line (split-string (md-view--list data 64) "\n"))
            (should (equal '(12 20) (md-view-tests--stops line))))
          (should-not (md-view-tests--stops (md-view--list data 16)))
          (cl-letf (((symbol-function 'md-align-pixels)
                     (lambda (s &rest _) (* 12 (string-width s)))))
            (dolist (line (split-string (md-view--table data 64) "\n"))
              (should (equal '(19 41 63) (md-view-tests--stops line))))
            (let ((items (md-view--list data 64)))
              (should (string-search "132" items))
              (should-not (string-search "…" items))))
          (md-view--expire)
          (should-not (overlay-get site 'before-string))
          (md-view--show site (md-view--format spec data 64))
          (md-view--failure site '(user-error "Invalid view"))
          (should-not (overlay-get site 'before-string))
          (should (equal "x" (buffer-string))))))))

(ert-deftest md-view-board-aligns-missing-cards-and-stacks ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let ((data '(:lanes ((:title "在读" :count 1 :rows ((:cells ("晨光"))))
                            (:title "Done" :count 2
                                    :rows ((:cells ("笔记 A")) (:cells ("B"))))))))
        (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
                  ((symbol-function 'frame-char-width) (lambda (&optional _) 8))
                  ((symbol-function 'string-pixel-width)
                   (lambda (s &optional _buffer) (* 8 (string-width s)))))
          (dolist (line (split-string (md-view--board-text data 64) "\n"))
            (should (equal '(31 64) (md-view-tests--stops line))))
          (dolist (line (split-string (md-view--board-text data 20) "\n" t))
            (should (equal '(20) (md-view-tests--stops line)))))
        (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) nil)))
          (dolist (line (split-string (md-view--board-text data 64) "\n"))
            (should-not (md-view-tests--stops line))
            (should (= (string-width line) 64))))))))

(provide 'md-view-tests)
;;; md-view-tests.el ends here
