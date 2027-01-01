;;; md-view-expr-tests.el --- Test conditions, formulas and layouts -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; The language alone needs no index.  Queries run on both backends.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'seq)
(require 'md-mode)
(require 'md-view)
(require 'md-view-links-tests
         (expand-file-name "md-view-links-tests.el"
                           (file-name-directory
                            (or load-file-name buffer-file-name))))

(defconst md-view-expr-tests--row
  '(:file "/x/books/old/a.md" :path "books/old/a.md" :title "A Tale" :tags ("book" "book/old")
          :fields (("n" . "7") ("half" . "2.5") ("s" . "Long text") ("empty" . "")
                   ("done" . "true") ("open" . "false") ("day" . "2026-02-27")
                   ("time" . "2026-02-27T08:30") ("bad-day" . "2026-02-30")
                   ("list" . "novel; [[x/Ann|Ann]]; short novel") ("reading-time" . "3"))))

(defun md-view-expr-tests--value (source)
  "Compute the formula SOURCE for the example row."
  (md-view-expr-text (md-view-expr-value (md-view-expr-parse source) md-view-expr-tests--row)))

(defun md-view-expr-tests--true-p (source)
  "Check the condition SOURCE for the example row."
  (and (md-view-expr-true-p (md-view-expr-parse source t '(("rate" . "7") ("name" . "novel")))
                            md-view-expr-tests--row)
       t))

(ert-deftest md-view-expr-computes ()
  (cl-letf (((symbol-function 'format-time-string)
             (let ((original (symbol-function 'format-time-string)))
               (lambda (format &optional time zone)
                 (if time (funcall original format time zone) "2026-03-01")))))
    (pcase-dolist (`(,source ,expected)
                   '(("n * half + 1" "18.5") ("(n + 1) / 2" "4") ("n / 0" nil) ("missing + 1" nil)
                     ("s + 1" nil) ("n - -1" "8") ("2 - 3 - 4" "-5") ("10000000000 * 100" "1000000000000")
                     ("1 / 3" "0.3333333333") ("0.000000001 / 7" "0.000000000142857")
                     ("day + 2" "2026-03-01") ("day - 27" "2026-01-31") ("today - day" "2")
                     ("today-7" "2026-02-22") ("2026-12-31 + 1" "2027-01-01") ("bad-day + 1" nil)
                     ("time + 1" "2026-02-28") ("day * 2" nil) ("n - day" nil)
                     ("\"p. \" & n & missing" "p. 7") ("\"say \\\"hi\\\"\"" "say \"hi\"") ("'it''s'" "it's")
                     ("if(n > 5, \"big\", \"small\")" "big") ("if(n > 9, \"big\")" nil)
                     ("if(done, 1, 2)" "1") ("if(open or missing, 1, 2)" "2")
                     ("n > 5 and not open" "true") ("s = other" "false")
                     ("round(2.5)" "3") ("round(-2.5)" "-3") ("round(2.345, 2)" "2.35")
                     ("floor(-1.5)" "-2") ("ceil(1.2)" "2") ("abs(0 - n)" "7")
                     ("min(n, half, missing)" "2.5") ("max(day, 2026-03-05)" "2026-03-05")
                     ("max(n, s)" nil) ("length(s)" "9") ("count(list)" "3") ("first(list)" "novel")
                     ("upper(s)" "LONG TEXT") ("replace(s, \"text\", \"tale\")" "Long tale")
                     ("replace(s, \"\", \"x\")" "Long text")
                     ("year(day) * 100 + month(day)" "202602") ("weekday(day)" "5")
                     ("format(day, \"%Y/%m\")" "2026/02") ("format(s, \"%Y\")" nil)
                     ("prop(\"reading-time\") * 2" "6") ("title & file.folder & file.name" "A Talebooks/olda")))
      (ert-info (source) (should (equal expected (md-view-expr-tests--value source)))))))

(ert-deftest md-view-expr-decides ()
  (dolist (source '("n = 7" "n > 6.5" "n >= this.rate" "n <= 7 and half < 3" "n < 1 or half > 2"
                    "not n = 8" "n != 8" "missing != 8" "s = \"Long text\"" "(s = x or n = 7) and done"
                    "s contains TEXT" "s starts with \"long \"" "s ends with text"
                    "list has novel" "list has this.name" "list has Ann" "list has \"short novel\""
                    "missing is empty" "empty is empty" "n is not empty" "done" "not open"
                    "day < 2026-03-01" "day = (time)" "time > 2026-02-26" "time <= day"
                    "tags has book" "tags has \"#book/old\"" "file.folder has books"
                    "file.folder has books/" "file.folder = books/old" "file.name = a"
                    "path contains old" "title starts with a" "half * 2 = 5" "reading-time = 3"
                    "day + 1 = 2026-02-28" "n + 1 > half" "round(half) = 3.0"))
    (ert-info (source) (should (md-view-expr-tests--true-p source))))
  (dolist (source '("n = 7.0" "n < 7" "s = long" "missing = 8" "missing > 0" "s > 1" "open" "missing"
                    "bad-day < 2027-01-01" "bad-day > 2020-01-01" "day > n" "list has short"
                    "tags has boo" "file.folder has book" "s contains \"\"" "n is empty"))
    (ert-info (source) (should-not (md-view-expr-tests--true-p source)))))

(ert-deftest md-view-expr-rejects ()
  (dolist (source '("" "n" "n +" "(n" "n)" "n n" "1 2" "\"open" "f(n)" "delete(n)" "if(n)" "round()"
                    "prop(n)" "prop(\"a b\")" "file.size" "file.links" "this" "[[x]]" "n = " "2026-02-30"
                    "n = [[x]]" "this.none + 1" "n; n" "`n`" "n ! n" "\"a\nb\"" "a.b"))
    (unless (equal source "n")
      (ert-info (source) (should-error (md-view-expr-parse source) :type 'user-error))))
  (dolist (source '("n + 1" "1" "\"x\"" "n = 1 or 2" "n = two words" "n > \"abc\"" "n = b + 1"
                    "n and" "not" "file.links = x" "n contains [[x]]" "file.name has this" "n is"))
    (ert-info (source) (should-error (md-view-expr-parse source t) :type 'user-error)))
  (should-error (md-view-expr-parse (string-join (make-list 60 "n") "+")) :type 'user-error)
  (should-error (md-view-expr-tests--value "format(day, \"%-99999d\")") :type 'user-error)
  (should-error (md-view-expr-tests--value "format(day, \"%99999d\")") :type 'user-error)
  ;; Text cannot grow without a bound.
  (let ((source "s"))
    (dotimes (_ 4) (setq source (format "replace(%s, \"t\", \"%s\")" source (make-string 90 ?t))))
    (should (= md-view-expr--text-limit (length (md-view-expr-tests--value source)))))
  ;; Not even while computing it.
  (let ((long (make-string md-view-expr--text-limit ?t)))
    (should (<= (length (md-view-expr--replace long "t" long))
                (* 3 md-view-expr--text-limit)))
    (should (equal "axyxyb" (md-view-expr--replace "attb" "t" "xy")))))

;;;; Queries

(defconst md-view-expr-tests--notes
  '(("host.md" . "# Host\n")
    ("books/a.md" . "---\ntags: [book]\nstatus: done\nrating: 5\npages: 300\nread: 300\nbought: 2026-01-10\ngenres: [novel, war]\n---\n# A\n")
    ("books/b.md" . "---\ntags: [book]\nstatus: reading\nrating: 4\npages: 200\nread: 50\nbought: 2026-01-20\ngenres: [novel]\n---\n# B\n\nSee [[host]].\n")
    ("books/old/c.md" . "---\ntags: [book]\nstatus: done\nrating: 3\npages: 100\nread: 100\nbought: 2025-12-01\n---\n# C\n")
    ("d.md" . "---\ntags: [book]\npages: many\nauthor: \"[[host]]\"\n---\n# D\n")
    ("e.md" . "---\nstatus: done\n---\n# E\n")))

(defun md-view-expr-tests--data (query)
  "Return the result of QUERY in the note host.md."
  (let ((host (expand-file-name "host.md")))
    (md-view--query (md-view--model (md-store-sync))
                    (md-view--parse query nil (list :file host :target host :label "host")))))

(defun md-view-expr-tests--cells (query)
  "Return the rows of QUERY as text."
  (mapcar (lambda (row) (mapcar #'substring-no-properties (plist-get row :cells)))
          (plist-get (md-view-expr-tests--data query) :rows)))

(ert-deftest md-view-expr-filters-notes ()
  (md-wiki-tests--backends md-view-expr-tests--notes
    (pcase-dolist (`(,where . ,titles)
                   '(("status = reading or rating = 3" "B" "C")
                     ("tags has book and not (status = done)" "B" "D")
                     ("status != done and tags has book" "B" "D")
                     ("genres has novel" "A" "B") ("genres contains war" "A")
                     ("status is empty and tags has book" "D")
                     ("bought >= 2026-01-01" "A" "B") ("bought > 2026-01-10 - 7 and rating < 5" "B")
                     ("read < pages" "B") ("read = 50" "B")
                     ("file.folder has books" "A" "B" "C") ("file.folder = books" "A" "B")
                     ("file.modified >= today - 1 and rating > 4" "A")
                     ("file.modified < 2000-01-01")
                     ("file.links has this" "B" "D") ("author = this" "D")
                     ("author = this or rating = 5" "A" "D")
                     ("not file.links has [[host]] and tags has book" "A" "C")
                     ("title = E" "E") ("tags has book and rating > 3 and status = done" "A")))
      (ert-info (where)
        (should (equal titles (mapcar #'car (md-view-expr-tests--cells
                                             (concat "columns: title\nwhere: " where)))))))))

(ert-deftest md-view-expr-formulas-drive-the-query ()
  (md-wiki-tests--backends md-view-expr-tests--notes
    (let ((query "tags: book\nwhere: pages > 0\ncolumns: title, left\nformula: left = pages - read\n"))
      (should (equal '(("A" "0") ("B" "150") ("C" "0")) (md-view-expr-tests--cells query)))
      (should (equal '(("B" "150") ("C" "0") ("A" "0"))
                     (md-view-expr-tests--cells (concat query "sort: left desc"))))
      (should (equal '(("B" "150")) (md-view-expr-tests--cells (concat query "where: left > 0"))))
      ;; Later formulas can use earlier ones.
      (should (equal '(("B" "150" "75%"))
                     (md-view-expr-tests--cells
                      (concat query "where: left > 0\nformula: share = round(left / pages * 100) & \"%\"")))))
    (should (equal '(("2025-12" "1") ("2026-01" "2") ("No value" "1"))
                   (md-view-expr-tests--cells
                    "tags: book\ngroup-by: month\nformula: month = format(bought, \"%Y-%m\")")))
    (should (equal '(("books" "2") ("books/old" "1") ("No value" "1"))
                   (md-view-expr-tests--cells "tags: book\ngroup-by: file.folder")))
    (let ((rows (md-view-expr-tests--cells "tags: book\ncolumns: title, file.name\nsort: file.name desc")))
      (should (equal '(("D" "d") ("C" "c") ("B" "b") ("A" "a")) rows)))
    (let ((board (md-view-expr-tests--data
                  "tags: book\ntype: kanban\ngroup-by: good\nformula: good = rating >= 4")))
      (should (equal '(("false" 2) ("true" 2))
                     (mapcar (lambda (lane) (list (plist-get lane :title) (plist-get lane :count)))
                             (plist-get board :lanes)))))))

(ert-deftest md-view-expr-explains-empty-results ()
  (md-wiki-tests--backends (cons '("t.md" . "---\nauthor: host\n---\n# T\n")
                                 (remove (assoc "d.md" md-view-expr-tests--notes)
                                         md-view-expr-tests--notes))
    (cl-flet ((notices (query) (plist-get (md-view-expr-tests--data query) :notices)))
      (should (equal '("No property “ratting” · did you mean “rating”?") (notices "where: ratting > 3")))
      (should (equal '("No property “zzz”") (notices "columns: title, zzz")))
      (should (equal '("host is plain text in 1 · write it as [[host]]") (notices "where: author = this")))
      (should-not (notices "tags: book\nwhere: rating > 99\nformula: x = pages"))
      (should-not (notices "where: title = none\ncolumns: file.name, path")))))

(ert-deftest md-view-expr-groups-and-totals ()
  (md-wiki-tests--backends md-view-expr-tests--notes
    (dolist (type '("table" "list" "cards"))
      (let ((data (md-view-expr-tests--data
                   (concat "tags: book\ntype: " type "\ngroup-by: status desc\nsort: rating\n"
                           "columns: title, rating, pages, bought\nlimit: 2\n"
                           "totals: title count, rating average, pages sum, bought max"))))
        (should (equal '(4 2) (list (plist-get data :total) (plist-get data :shown))))
        (should (equal '("count 4" "average 4" "sum 600" "max 2026-01-20") (plist-get data :totals)))
        (should (equal '(("reading" 1 ("B") ("count 1" "average 4" "sum 200" "max 2026-01-20"))
                         ("done" 2 ("C") ("count 2" "average 4" "sum 400" "max 2026-01-10"))
                         ("No value" 1 nil ("count 1" "average —" "sum —" "max —")))
                       (mapcar (lambda (s)
                                 (list (plist-get s :title) (plist-get s :count)
                                       (mapcar (lambda (row) (car (plist-get row :cells)))
                                               (plist-get s :rows))
                                       (plist-get s :totals)))
                               (plist-get data :sections))))))
    (pcase-dolist (`(,function ,expected)
                   '(("median" "200") ("range" "200") ("unique" "4") ("empty" "0") ("min" "100")))
      (should (equal (concat function " " expected)
                     (cadr (plist-get (md-view-expr-tests--data
                                       (format "tags: book\ncolumns: title, pages\nlimit: 1\ntotals: pages %s"
                                               function))
                                      :totals)))))
    (dolist (bad '("totals: pages sum" "columns: title\ntotals: title most" "columns: pages\ntotals: pages"
                   "columns: pages\ntotals: pages sum, pages min" "type: kanban\ngroup-by: a\ntotals: a sum"
                   "type: table\nimage: cover" "type: list\ngroup-by: a b" "type: cards\nmeasure: a"))
      (ert-info (bad) (should-error (md-view--parse bad nil) :type 'user-error)))))

(ert-deftest md-view-expr-layouts-fit ()
  (md-wiki-tests--backends
      `(("host.md" . ,(concat "# Host\n\n"
                              (mapconcat (lambda (type)
                                           (format "```md-view\ntags: book\ntype: %s\ngroup-by: status\ncolumns: title, rating, left\nformula: left = pages - read\ntotals: left sum\n```\n" type))
                                         '("table" "list" "cards") "\n")))
        ,@(cdr md-view-expr-tests--notes))
    (with-current-buffer (md-view-links-tests--buffer "host.md")
      (md-mode-render)
      (md-view--update (point-min) (point-max) t)
      (should (= 3 (length md-view--sites)))
      (dolist (site md-view--sites)
        (should-not (overlay-get site 'md-view-failed))
        (dolist (width '(12 30 62 100))
          (let ((text (md-view--format (overlay-get site 'md-view-spec)
                                       (overlay-get site 'md-view-result) width)))
            (dolist (line (split-string text "\n"))
              (unless (string-match-p "Open ↗\\|widen window" line)
                (should (<= (string-width line) width))))
            (dolist (part '("done   2" "reading   1" "No value   1" "150"))
              (unless (and (= width 12) (equal part "150"))
                (ert-info ((format "%s in %s" part width)) (should (string-search part text)))))))))))

(ert-deftest md-view-expr-full-view-keeps-the-query ()
  (md-wiki-tests--backends
      `(("host.md" . "```md-view\ntags: book\nwhere: left > 0 or rating = 5\ncolumns: title, left\nformula: left = pages - read\nsort: left desc\n```\n")
        ,@(cdr md-view-expr-tests--notes))
    (save-window-excursion
      (switch-to-buffer (md-view-links-tests--buffer "host.md"))
      (md-mode-render)
      (md-view--update (point-min) (point-max) t)
      (goto-char (overlay-start (car md-view--sites)))
      (md-view-open)
      (should (equal '("B" "A") (mapcar (lambda (e) (substring-no-properties (aref (cadr e) 0)))
                                        tabulated-list-entries)))
      (should (string-search "150" (buffer-string)))
      (should (string-search "left > 0 or rating = 5" md-database--status))
      (should-error (md-database-save-view "x") :type 'user-error)
      ;; Without the condition, the other books are back.
      (md-database-pop-filter)
      (should (= 4 md-database--count))
      (md-database-refresh)
      (should (= 4 md-database--count))
      (kill-buffer))))

(ert-deftest md-view-expr-grouped-view-opens ()
  (md-wiki-tests--backends
      `(("host.md" . ,(concat "```md-view\ntags: book\ntype: table\ngroup-by: size desc\n"
                              "columns: title, size\nformula: size = if(pages > 150, \"long\", \"short\")\n```\n"))
        ,@(cdr md-view-expr-tests--notes))
    (save-window-excursion
      (switch-to-buffer (md-view-links-tests--buffer "host.md"))
      (md-mode-render)
      (md-view--update (point-min) (point-max) t)
      (let* ((site (car md-view--sites))
             (section (car (plist-get (overlay-get site 'md-view-result) :sections)))
             (titles (lambda () (mapcar (lambda (e) (substring-no-properties (aref (cadr e) 0)))
                                        tabulated-list-entries))))
        (should (equal "short" (plist-get section :title)))
        (save-current-buffer
          (md-view--open site)
          (should (equal '("short" "long") (funcall titles)))
          (kill-buffer))
        ;; A heading opens just its group.
        (save-current-buffer
          (md-view--visit site section)
          (should (equal '("C" "D") (sort (funcall titles) #'string<)))
          (kill-buffer))))))

(ert-deftest md-view-expr-cards-only-show-workspace-images ()
  (md-wiki-tests--backends '(("sub/a.md" . "# A\n"))
    (let* ((outside (make-temp-file (expand-file-name "x" md-store-cache-directory) nil ".png"))
           (row (list :file (expand-file-name "sub/a.md"))))
      (unwind-protect
          (cl-letf (((symbol-function 'display-images-p) (lambda (&rest _) t))
                    ((symbol-function 'md-render--displayable-image-p) #'file-exists-p)
                    ((symbol-function 'create-image) (lambda (file &rest _) file)))
            (dolist (name '("sub/a.png" "root.png" "sub/b c.png"))
              (write-region "x" nil (expand-file-name name) nil 'silent))
            (make-symbolic-link outside (expand-file-name "sub/link.png"))
            (cl-flet ((show (value) (md-view--image (append (list :image value) row) 20)))
              (pcase-dolist (`(,value ,file)
                             '(("a.png" "sub/a.png") ("[[a.png]]" "sub/a.png")
                               ("![[a.png|80]]" "sub/a.png") ("[[root.png]]" "root.png")
                               ("![x](b%20c.png)" "sub/b c.png") ("../root.png" "root.png")))
                (ert-info (value) (should (equal (expand-file-name file) (show value)))))
              (dolist (value (list "" "none.png" outside (file-relative-name outside "sub/")
                                   (concat "[x](" (file-relative-name outside "sub/") ")")
                                   "~/a.png" "https://example.org/a.png" "file:a.png" "link.png"
                                   "/ssh:host:/a.png" "sub" "[[a.png]] [[root.png]]"))
                (ert-info (value) (should-not (show value))))))
        (delete-file outside)))))

(ert-deftest md-view-expr-computed-values-are-not-written ()
  (skip-unless (require 'textui-tiles nil t))
  (require 'md-kanban)
  (md-wiki-tests--backends md-view-expr-tests--notes
    (with-temp-buffer
      (setq md-database--group "good"
            md-database--derive (list #'identity "good"))
      (let ((row (list :file (expand-file-name "d.md") :digest "x" :fields '(("good" . "true")))))
        (should-error (md-kanban--edit row "false") :type 'user-error)))))

(provide 'md-view-expr-tests)
;;; md-view-expr-tests.el ends here
