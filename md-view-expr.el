;;; md-view-expr.el --- Conditions and formulas of note views -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; One small language serves both where: and formula: lines of an md-view.
;; Parse it into a bounded tree of data.  Evaluation only reads the values
;; of one index row; it never calls Lisp, a regexp or SQL from a note.
;;
;; A tree is a number or a list:
;;
;;   (text STRING)  (field NAME)  (file NAME)  (today)
;;   (links NAME TARGET LABEL)    a value of NAME, or with an empty NAME
;;                                anything in the note, links to TARGET
;;   (in TABLE)                   the same after `md-view-expr-bind'
;;   (not X) (and X Y) (or X Y) (empty X)
;;   (= X Y) (< X Y) (<= X Y) (> X Y) (>= X Y)
;;   (contains X Y) (has X Y) (starts X Y) (ends X Y)
;;   (+ X Y) (- X Y) (* X Y) (/ X Y) (& X Y) (call NAME ARG...)
;;
;; A value is a number, a string, or nil if missing.

;;; Code:

(require 'calendar)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'md-block)
(require 'md-property-source)
(require 'md-store)

(defconst md-view-expr-file-fields '("name" "path" "folder" "modified")
  "Names of the values in the file namespace.")

(defconst md-view-expr--conditions
  '(links in not and or empty = < <= > >= contains has starts ends)
  "Tree nodes that are either true or false.")

(defconst md-view-expr--token-limit 96
  "Largest number of tokens in one expression.")

(defconst md-view-expr--text-limit 4096
  "Longest text that an expression can compute.")

;;;; Dates and numbers

(defun md-view-expr-number (value)
  "Return VALUE as a number, or nil if it is not one."
  (cond ((numberp value) value)
        ((and (stringp value) (< (length value) 64)
              (string-match-p md-store-number-regexp value))
         (string-to-number value))))

(defun md-view-expr-date (value)
  "Return the absolute day of the date or timestamp in VALUE, or nil."
  (when (and (stringp value)
             (string-match-p "\\`[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9]\\(?:[T ].*\\)?\\'" value)
             (md-property-date-p (substring value 0 10)))
    (calendar-absolute-from-gregorian
     (list (string-to-number (substring value 5 7))
           (string-to-number (substring value 8 10))
           (string-to-number (substring value 0 4))))))

(defun md-view-expr--day (days)
  "Return the ISO date of the absolute day DAYS, or nil if out of range."
  (when (< 0 days 3652060)
    (pcase-let ((`(,month ,day ,year) (calendar-gregorian-from-absolute (floor days))))
      (format "%04d-%02d-%02d" year month day))))

(defun md-view-expr-text (value)
  "Return VALUE as text for a cell, or nil if missing."
  (cond
   ((not (numberp value)) value)
   ((and (= value (ftruncate (float value))) (< (abs value) 1.0e+15))
    (format "%d" value))
   (t (let ((text (format "%.10g" value)))
        ;; Keep to the notation that the index recognizes as a number.
        (if (string-search "e" text)
            (format (if (< (abs value) 1) "%.15f" "%.0f") value)
          text)))))

;;;; Parser

(defconst md-view-expr--functions
  '(("if" 2 3) ("round" 1 2) ("floor" 1 1) ("ceil" 1 1) ("abs" 1 1)
    ("min" 1 16) ("max" 1 16) ("length" 1 1) ("count" 1 1) ("first" 1 1)
    ("lower" 1 1) ("upper" 1 1) ("replace" 3 3) ("year" 1 1) ("month" 1 1)
    ("day" 1 1) ("weekday" 1 1) ("format" 2 2) ("prop" 1 1))
  "Functions with their least and largest number of arguments.")

(defun md-view-expr-parse (source &optional where context host)
  "Parse the formula SOURCE, or with WHERE a condition, into a tree.
Names of fields can contain hyphens only with WHERE.  CONTEXT is an alist
of the properties of the current note for this.field.  HOST is a plist
with the :file, :target and :label that a bare this stands for."
  (with-temp-buffer
    (insert (string-trim source))
    (goto-char (point-min))
    (let ((case-fold-search nil) (tokens 0)
          (name (if where md-store-key-regexp "[[:alpha:]_][[:alnum:]_]*")))
      (cl-labels
          ((next (regexp)
             (skip-chars-forward " \t")
             (when (looking-at regexp)
               (when (> (cl-incf tokens) (if where md-view-expr--token-limit 48))
                 (user-error "Expression is too long"))
               (goto-char (match-end 0))
               (match-string-no-properties 0)))
           (word (word) (next (concat word "\\_>")))
           ;; Also allow a calculation without spaces, as in today-7.
           (today-p () (looking-at-p "today\\(?:[^[:alnum:]_.]\\|\\'\\)"))
           (fail (message)
             (skip-chars-forward " \t")
             (user-error "%s%s" message
                         (if (eobp) "" (format ": %s" (buffer-substring (point) (point-max))))))
           (any ()
             (let ((left (all)))
               (while (word "or") (setq left (list 'or left (all))))
               left))
           (all ()
             (let ((left (negated)))
               (while (word "and") (setq left (list 'and left (negated))))
               left))
           (negated () (if (word "not") (list 'not (negated)) (comparison)))
           (comparison ()
             (let ((left (joined)))
               (pcase (next (concat "[<>]=?\\|!=\\|=\\|\\(?:contains\\|has\\|starts +with"
                                    "\\|ends +with\\|is +\\(?:not +\\)?empty\\)\\_>"))
                 ('nil left)
                 ((and op (or "<" "<=" ">" ">=")) (list (intern op) left (joined)))
                 ("=" (equality '= left))
                 ("!=" (list 'not (equality '= left)))
                 ("contains" (equality 'contains left))
                 ("has" (equality 'has left))
                 ((pred (string-prefix-p "starts")) (equality 'starts left))
                 ((pred (string-prefix-p "ends")) (equality 'ends left))
                 (op (let ((test (list 'empty left)))
                       (if (string-search "not" op) (list 'not test) test))))))
           (equality (op left)
             (let ((right (operand)))
               (cond
                ((eq (car-safe right) 'link)
                 (unless (memq op '(= has contains))
                   (user-error "Compare links with = or has"))
                 (cons 'links
                       (cons (pcase left
                               ('(file "links") "")
                               (`(field ,key) key)
                               (_ (user-error "Only a property can hold links")))
                             (cdr right))))
                ((equal left '(file "links"))
                 (user-error "Expected file.links has [[name]]"))
                (t (list op left right)))))
           (operand ()
             ;; A plain word after an equality is text, not a field.
             (skip-chars-forward " \t")
             (cond
              ((next "\\[\\[[^][\n]+\\]\\]")
               (link (string-trim (match-string-no-properties 0))))
              ((looking-at "this\\_>\\(?:[^.]\\|\\'\\)") (next "this") (link "this"))
              ((or (today-p) (looking-at "[\"'(]\\|\\(?:this\\|file\\)\\.\\|[a-z]+("))
               (joined))
              ((next "[[:alnum:]_./+%-]+")
               (prog1 (list 'text (match-string-no-properties 0))
                 (unless (looking-at-p "[ \t]*\\(?:\\'\\|[),]\\|\\(?:and\\|or\\)\\_>\\)")
                   (fail "Quote text and use parentheses around calculations"))))
              (t (fail "Expected a value"))))
           (link (raw)
             (unless host (user-error "No current note for %s" raw))
             (if (equal raw "this")
                 (list 'link (plist-get host :target) (plist-get host :label))
               (let* ((content (substring raw 2 -2))
                      (name (or (md-store-link-name content)
                                (user-error "Not a note link: %s" raw)))
                      (file (file-relative-name (plist-get host :file) (md-block--root))))
                 ;; Resolve it with each query, as the name may be created
                 ;; or move later.
                 (list 'link (md-store-link-raw (or (file-name-directory file) "") name)
                       name))))
           (joined ()
             (let ((left (sum)))
               (while (next "&") (setq left (list '& left (sum))))
               left))
           (sum ()
             (let ((left (product)) op)
               (while (setq op (next "[+-]"))
                 (setq left (list (intern op) left (product))))
               left))
           (product ()
             (let ((left (unary)) op)
               (while (setq op (next "[*/]"))
                 (setq left (list (intern op) left (unary))))
               left))
           (unary ()
             (if (not (next "-")) (primary)
               (let ((value (unary)))
                 (if (numberp value) (- value) (list '- 0 value)))))
           (primary ()
             (cond
              ((next "[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9]\\_>")
               (let ((date (match-string-no-properties 0)))
                 (unless (md-property-date-p date) (user-error "No such date: %s" date))
                 (list 'text date)))
              ((next "[0-9]+\\(?:\\.[0-9]+\\)?")
               (let ((number (match-string-no-properties 0)))
                 (when (> (length number) 40) (user-error "Number too long"))
                 (string-to-number number)))
              ((next "\"\\(?:[^\"\\\\]\\|\\\\.\\)*\"\\|'\\(?:[^']\\|''\\)*'")
               (let ((text (md-property-scalar (match-string-no-properties 0))))
                 (unless (and text (not (string-match-p "[[:cntrl:]]" text)))
                   (user-error "Use text on one line"))
                 (list 'text text)))
              ((next "(")
               (prog1 (any) (unless (next ")") (fail "Missing closing parenthesis"))))
              ((next (concat "this\\.\\(" md-store-key-regexp "\\)"))
               (list 'text (or (cdr (assoc (match-string-no-properties 1) context))
                               (user-error "Missing host property: %s"
                                           (match-string-no-properties 0)))))
              ((next "file\\.\\([a-z]+\\)")
               (let ((field (match-string-no-properties 1)))
                 (unless (member field (cons "links" md-view-expr-file-fields))
                   (user-error "Unknown file field: %s" field))
                 (list 'file field)))
              ((today-p) (next "today") '(today))
              ((looking-at-p "this\\_>") (fail "Use this only after = or has"))
              ((looking-at "\\([a-z]+\\)(") (call (match-string-no-properties 1)))
              ((next name) (list 'field (match-string-no-properties 0)))
              (t (fail "Missing operand"))))
           (call (function)
             (let ((arity (or (cdr (assoc function md-view-expr--functions))
                              (user-error "Unknown function: %s" function)))
                   args)
               (next "[a-z]+(")
               (unless (next ")")
                 (push (any) args)
                 (while (next ",") (push (any) args))
                 (unless (next ")") (fail "Missing closing parenthesis")))
               (setq args (nreverse args))
               (unless (<= (car arity) (length args) (cadr arity))
                 (user-error "Wrong number of values for %s" function))
               (if (not (equal function "prop")) (cl-list* 'call function args)
                 (pcase args
                   (`((text ,(and key (pred (string-match-p
                                             (concat "\\`" md-store-key-regexp "\\'"))))))
                    (list 'field key))
                   (_ (user-error "Expected prop(\"name\")")))))))
        (let ((tree (any)))
          (unless (progn (skip-chars-forward " \t") (eobp)) (fail "Unexpected text"))
          (when (or (and where (not (md-view-expr-condition-p tree)))
                    (md-view-expr--find (lambda (node) (equal node '(file "links"))) tree))
            (user-error "Expected field, comparison and value"))
          (md-view-expr--check tree)
          tree)))))

(defun md-view-expr-condition-p (tree)
  "Return non-nil if TREE can decide which notes to show.
A field alone stands for a checked checkbox."
  (pcase tree
    (`(,(or 'and 'or) ,x ,y) (and (md-view-expr-condition-p x) (md-view-expr-condition-p y)))
    (`(not ,x) (md-view-expr-condition-p x))
    (`(call "if" . ,rest) (cl-every #'md-view-expr-condition-p (cdr rest)))
    (`(field ,_) t)
    (_ (and (memq (car-safe tree) md-view-expr--conditions) t))))

(defun md-view-expr--find (predicate tree)
  "Return the first node of TREE for which PREDICATE holds."
  (cond ((atom tree) nil)
        ((funcall predicate tree) tree)
        ((not (memq (car tree) '(text field file today links in)))
         (seq-some (lambda (child) (md-view-expr--find predicate child)) (cdr tree)))))

(defun md-view-expr--check (tree)
  "Report comparisons in TREE that can never hold."
  (md-view-expr--find
   (lambda (node)
     (pcase node
       (`(,(or '< '<= '> '>=) . ,sides)
        (dolist (side sides)
          (when (and (eq (car-safe side) 'text)
                     (not (or (md-view-expr-number (cadr side))
                              (md-view-expr-date (cadr side)))))
            (user-error "Ordering comparisons require numbers or dates")))))
     nil)
   tree))

(defun md-view-expr-fields (tree)
  "Return the names of all properties that TREE reads."
  (let (names)
    (md-view-expr--find
     (lambda (node)
       (when (or (eq (car node) 'field)
                 (and (eq (car node) 'links) (not (equal (cadr node) ""))))
         (cl-pushnew (cadr node) names :test #'equal))
       nil)
     tree)
    (nreverse names)))

(defun md-view-expr-index-p (tree)
  "Return non-nil if TREE needs links or tags besides the fields of a row."
  (and (md-view-expr--find
        (lambda (node) (or (eq (car node) 'links)
                           (and (eq (car node) 'has) (equal (cadr node) '(field "tags")))))
        tree)
       t))

;;;; Evaluation

(defun md-view-expr-bind (tree store)
  "Return TREE with the rows of STORE that its links select."
  (pcase tree
    (`(links . ,_)
     (let ((rows (make-hash-table :test #'equal)))
       (dolist (id (md-store-query store tree)) (puthash id t rows))
       (list 'in rows)))
    ((or (pred atom) `(,(or 'text 'field 'file 'today 'in) . ,_)) tree)
    (`(,op . ,args)
     (cons op (mapcar (lambda (arg) (if (stringp arg) arg (md-view-expr-bind arg store)))
                      args)))))

(defun md-view-expr--modified (row)
  "Return when the file of ROW last changed on disk as text."
  (let* ((stamp (plist-get row :stamp))
         (time (cond ((consp stamp) (car stamp))
                     ;; The SQL index prints the same list.
                     ((and stamp (string-prefix-p "((" stamp)) (car (read stamp)))
                     (t (file-attribute-modification-time
                         (file-attributes (plist-get row :file)))))))
    (format-time-string "%Y-%m-%d %H:%M" time)))

(defun md-view-expr--file (name row)
  "Return the file field NAME of ROW."
  (let ((path (replace-regexp-in-string ":[0-9]+\\'" "" (plist-get row :path))))
    (pcase name
      ("name" (file-name-base path))
      ("path" path)
      ("folder" (directory-file-name (or (file-name-directory path) "")))
      ("modified" (md-view-expr--modified row)))))

(defun md-view-expr--field (name row)
  "Return the property NAME of ROW, or its effective title or path."
  (let ((cell (assoc name (plist-get row :fields))))
    (cond (cell (cdr cell))
          ((member name '("title" "path")) (plist-get row (intern (concat ":" name)))))))

(defun md-view-expr--equal-p (x y)
  "Compare the values X and Y, as numbers or days if one of them is computed."
  (cond ((or (null x) (null y)) nil)
        ((or (numberp x) (numberp y))
         (let ((a (md-view-expr-number x)) (b (md-view-expr-number y)))
           (and a b (= a b))))
        ((string= x y))
        ;; A day equals each time on it.
        ((/= (length x) (length y))
         (let ((a (md-view-expr-date x)) (b (md-view-expr-date y)))
           (and a b (= a b) (= 10 (min (length x) (length y))))))))

(defun md-view-expr--has-p (tree value row)
  "Return non-nil if one of the values of TREE in ROW equals VALUE."
  (when-let* ((value (md-view-expr-text value)))
    (pcase tree
      ('(field "tags")
       (member (string-remove-prefix "#" value) (plist-get row :tags)))
      ('(file "folder")
       (let ((folder (md-view-expr--file "folder" row))
             (parent (directory-file-name value)))
         (or (equal folder parent) (string-prefix-p (concat parent "/") folder))))
      (_
       (seq-some (lambda (item)
                   (or (string= item value) (string= (md-property-plain item) value)))
                 (md-property-split (when (eq (car-safe tree) 'field) (cadr tree))
                                    (md-view-expr-text (md-view-expr-value tree row))))))))

(defun md-view-expr-true-p (tree row)
  "Return non-nil if the condition TREE holds for ROW."
  (cl-flet ((value (x) (md-view-expr-value x row))
            (text (x) (downcase (or (md-view-expr-text (md-view-expr-value x row)) ""))))
    (pcase tree
      (`(not ,x) (not (md-view-expr-true-p x row)))
      (`(and ,x ,y) (and (md-view-expr-true-p x row) (md-view-expr-true-p y row)))
      (`(or ,x ,y) (or (md-view-expr-true-p x row) (md-view-expr-true-p y row)))
      (`(in ,rows) (gethash (md-store-row-id row) rows))
      (`(empty ,x) (member (value x) '(nil "")))
      (`(= ,x ,y) (md-view-expr--equal-p (value x) (value y)))
      (`(has ,x ,y) (md-view-expr--has-p x (value y) row))
      (`(contains ,x ,y)
       (let ((part (text y))) (and (/= (length part) 0) (string-search part (text x)) t)))
      (`(starts ,x ,y) (string-prefix-p (text y) (text x)))
      (`(ends ,x ,y) (string-suffix-p (text y) (text x)))
      (`(,(and op (or '< '<= '> '>=)) ,x ,y)
       (let* ((x (value x)) (y (value y))
              (dates (and (md-view-expr-date x) (md-view-expr-date y)))
              (a (if dates (md-view-expr-date x) (md-view-expr-number x)))
              (b (if dates (md-view-expr-date y) (md-view-expr-number y))))
         (and a b (funcall op a b))))
      (_ (not (member (md-view-expr-value tree row) '(nil "" "false" 0 0.0)))))))

(defun md-view-expr--arithmetic (op x y)
  "Apply OP to X and Y, or return nil without a meaningful result.
Subtracting dates counts days, and a number of days moves a date."
  (let ((a (md-view-expr-number x)) (b (md-view-expr-number y))
        (from (md-view-expr-date x)) (to (md-view-expr-date y)))
    (pcase op
      ('- (cond ((and a b) (- a b))
                ((and from to) (- from to))
                ((and from b (< (abs b) 1.0e+7)) (md-view-expr--day (- from b)))))
      ('+ (cond ((and a b) (+ a b))
                ((and from b (< (abs b) 1.0e+7)) (md-view-expr--day (+ from b)))
                ((and a to (< (abs a) 1.0e+7)) (md-view-expr--day (+ a to)))))
      ('* (and a b (* a b)))
      ('/ (and a b (/= b 0) (/ (float a) b))))))

(defun md-view-expr--extreme (op values)
  "Return the member of VALUES that is OP all others, ignoring missing ones."
  (let ((values (seq-remove (lambda (v) (member v '(nil ""))) values)))
    (when values
      (let ((key (cond ((cl-every #'md-view-expr-number values) #'md-view-expr-number)
                       ((cl-every #'md-view-expr-date values) #'md-view-expr-date))))
        (when key
          (seq-reduce (lambda (best v)
                        (if (funcall op (funcall key v) (funcall key best)) v best))
                      (cdr values) (car values)))))))

(defun md-view-expr--format-date (value format)
  "Format the date in VALUE using the `format-time-string' FORMAT."
  (when (or (> (length format) 40) (string-match-p "%[^[:alpha:]%-]\\|%-[^[:alpha:]]" format))
    (user-error "Unsupported date format: %s" format))
  (when (md-view-expr-date value)
    (replace-regexp-in-string
     "[[:cntrl:]]" " "
     (format-time-string
      format (encode-time (list 0 0 12 (string-to-number (substring value 8 10))
                                (string-to-number (substring value 5 7))
                                (string-to-number (substring value 0 4)) nil -1 nil))))))

(defun md-view-expr--replace (text from to)
  "Replace FROM with TO in TEXT, stopping once the result is too long."
  (if (string-empty-p from) text
    (let ((start 0) (size 0) parts next)
      (while (and (<= size md-view-expr--text-limit)
                  (setq next (string-search from text start)))
        (push (substring text start next) parts)
        (push to parts)
        (cl-incf size (+ (- next start) (length to)))
        (setq start (+ next (length from))))
      (push (substring text start) parts)
      (apply #'concat (nreverse parts)))))

(defun md-view-expr--call (name args)
  "Apply the function NAME to the values ARGS."
  (let* ((x (car args)) (n (md-view-expr-number x))
         (text (or (md-view-expr-text x) "")) (date (md-view-expr-date x)))
    (pcase name
      ("abs" (and n (abs n)))
      ("floor" (and n (ffloor (float n))))
      ("ceil" (and n (fceiling (float n))))
      ("round"
       (let ((scale (expt 10.0 (max -9 (min 9 (or (md-view-expr-number (cadr args)) 0))))))
         ;; Round halves away from zero, not to even.
         (and n (* (if (< n 0) -1 1) (/ (ffloor (+ (* (abs n) scale) 0.5)) scale)))))
      ("min" (md-view-expr--extreme #'< args))
      ("max" (md-view-expr--extreme #'> args))
      ("length" (length text))
      ("count" (length (md-property-split nil text)))
      ("first" (car (md-property-split nil text)))
      ("lower" (downcase text))
      ("upper" (upcase text))
      ("replace"
       (md-view-expr--replace text (or (md-view-expr-text (nth 1 args)) "")
                              (or (md-view-expr-text (nth 2 args)) "")))
      ("year" (and date (string-to-number (substring x 0 4))))
      ("month" (and date (string-to-number (substring x 5 7))))
      ("day" (and date (string-to-number (substring x 8 10))))
      ;; Monday is 1 and Sunday 7.
      ("weekday" (and date (1+ (mod (1- date) 7))))
      ("format" (md-view-expr--format-date x (or (md-view-expr-text (cadr args)) ""))))))

(defun md-view-expr-value (tree row)
  "Compute TREE for the index ROW, or return nil for a missing value."
  (let ((value
         (pcase tree
           ((pred numberp) tree)
           (`(text ,text) text)
           (`(field ,name) (md-view-expr--field name row))
           (`(file ,name) (md-view-expr--file name row))
           ('(today) (format-time-string "%Y-%m-%d"))
           (`(call "if" ,test ,then . ,else)
            (cond ((md-view-expr-true-p test row) (md-view-expr-value then row))
                  (else (md-view-expr-value (car else) row))))
           (`(call ,name . ,args)
            (md-view-expr--call name (mapcar (lambda (x) (md-view-expr-value x row)) args)))
           (`(& ,x ,y) (concat (md-view-expr-text (md-view-expr-value x row))
                               (md-view-expr-text (md-view-expr-value y row))))
           (`(,(and op (or '+ '- '* '/)) ,x ,y)
            (md-view-expr--arithmetic op (md-view-expr-value x row)
                                      (md-view-expr-value y row)))
           (_ (if (md-view-expr-true-p tree row) "true" "false")))))
    (cond ((stringp value) (if (> (length value) md-view-expr--text-limit)
                               (substring value 0 md-view-expr--text-limit)
                             value))
          ((and (numberp value) (< (abs value) 1.0e+100)) value))))

(provide 'md-view-expr)
;;; md-view-expr.el ends here
