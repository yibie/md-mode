;;; md-property-source.el --- Read local Markdown fields -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Block fields occupy contiguous continuation lines after the owner's
;; first line.  No synthetic ID is needed: positions belong to one source
;; revision.  Positions are never reused for writes across revisions.

;;; Code:

(require 'calendar)
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'url-util)
(require 'md-syntax)

(defconst md-store-key-regexp "[[:alpha:]_][[:alnum:]_-]*"
  "Regexp for a supported property name.")

(defconst md-property-line-regexp
  (concat "\\(" md-store-key-regexp "\\)::\\(?: +\\(.*\\)\\)?$")
  "Match a complete property after indentation, capturing key and value.")

(defconst md-property-task-keys '("priority" "scheduled" "time" "end" "deadline" "effort")
  "Built-in task field names in compact display order.")

(defun md-property-relation-key-p (key)
  "Return non-nil if KEY can name a link without changing built-in fields."
  (and (stringp key)
       (string-match-p (concat "\\`" md-store-key-regexp "\\'") key)
       (not (member key '("type" "类型" "title" "tags")))
       (not (member key md-property-task-keys))))

(defun md-property-time-range (value)
  "Return the half-open minute range in VALUE or nil if invalid.
Use local HH:MM-HH:MM; only the end may be 24:00."
  (when (and (stringp value)
             (string-match
              "\\`\\([0-2][0-9]\\):\\([0-5][0-9]\\)-\\([0-2][0-9]\\):\\([0-5][0-9]\\)\\'"
              value))
    (let* ((part (lambda (n) (string-to-number (match-string n value))))
           (start (+ (* 60 (funcall part 1)) (funcall part 2)))
           (end (+ (* 60 (funcall part 3)) (funcall part 4))))
      (and (< start end) (<= end 1440) (cons start end)))))

(defun md-property-effort (value)
  "Return estimated minutes from VALUE such as 90m or 2h, or nil."
  (let ((case-fold-search nil))
    (when (and (stringp value) (string-match-p "\\`[1-9][0-9]*[mh]\\'" value))
      (* (string-to-number value) (if (string-suffix-p "h" value) 60 1)))))

(defun md-property-date-p (text)
  "Return non-nil for a real Gregorian date in ISO form in TEXT."
  (and (string-match "\\`\\([0-9]\\{4\\}\\)-\\([0-9][0-9]\\)-\\([0-9][0-9]\\)\\'" text)
       (let ((year (string-to-number (match-string 1 text)))
             (month (string-to-number (match-string 2 text)))
             (day (string-to-number (match-string 3 text))))
         (and (> year 0) (calendar-date-is-valid-p (list month day year))))))

(defconst md-property--wiki-value-regexp "\\`\\[\\[[^][\n]+\\]\\]\\'"
  "Match a value that is one wiki link.")

(defconst md-property--link-value-regexp "\\`\\[[^][\n]+\\]([^() \t\n]+)\\'"
  "Match a value that is one Markdown link.")

(defun md-property-scalar (raw)
  "Decode a simple scalar RAW, returning nil for unsupported YAML.
Read an unquoted wiki link as text, although YAML makes it a nested list."
  (cond
   ((string-empty-p raw) "")
   ((string-prefix-p "\"" raw)
    (when (string-match-p "\\`\"\\(?:[^\"\\\\]\\|\\\\.\\)*\"\\'" raw)
      (condition-case nil (json-parse-string raw) (json-parse-error nil))))
   ((string-match "\\`'\\(\\(?:[^']\\|''\\)*\\)'\\'" raw)
    (replace-regexp-in-string "''" "'" (match-string 1 raw) t t))
   ((string-match-p md-property--wiki-value-regexp raw) raw)
   ((not (string-match-p
          "\\`[][{}#|>!*&'\"%@`]\\|\\`[-?:] \\|[ \t]#\\|:[ \t]\\|:\\'" raw))
    raw)))

(defun md-property-separator (key)
  "Return the text between the values of a list property KEY."
  (if (equal key "tags") ", " "; "))

(defun md-property-split (key value)
  "Return the ordered nonempty values in the text VALUE of a list property KEY."
  (split-string (or value "") (if (equal key "tags") "[,，]" ";") t "[ \t]+"))

(defun md-property-plain (value)
  "Return the property VALUE with its links replaced by their labels."
  (if (string-search "[" value)
      (replace-regexp-in-string "\\[\\([^][\n]+\\)\\]([^() \t\n]+)" "\\1"
                                (md-syntax-unlink-names value))
    value))

(defun md-property--item (beg end)
  "Return (BEG END VALUE) for the simple list item from BEG to END, or nil."
  (let ((value (md-property-scalar (buffer-substring-no-properties beg end))))
    (and value (not (string-match-p "[[:cntrl:]]" value)) (list beg end value))))

(defun md-property--flow-items (end)
  "Read a one-line YAML list from point to END.
Return its items, or `unsupported'."
  (let (items done)
    (forward-char)
    (skip-chars-forward " \t" end)
    (when (eq (char-after) ?\]) (forward-char) (setq done t))
    (while (and (not done)
                (looking-at (concat "\\(\\[\\[[^][\n]+\\]\\]\\|\"\\(?:[^\"\\\\\n]\\|\\\\.\\)*\""
                                    "\\|'\\(?:[^'\n]\\|''\\)*'\\|[^][{},\"'\n]+?\\)"
                                    "[ \t]*\\(?:,[ \t]*\\(\\]\\)?\\|\\(\\]\\)\\)")))
      (let ((next (match-end 0))
            (last (or (match-beginning 2) (match-beginning 3)))
            (item (md-property--item (match-beginning 1) (match-end 1))))
        (if item (push item items) (setq items '(unsupported) last t))
        (goto-char next)
        (setq done last)))
    (if (and done (not (memq 'unsupported items)) (= (point) end))
        (nreverse items)
      'unsupported)))

(defun md-property--block-items (end)
  "Read YAML list lines from point to END.
Return its items, or `unsupported'."
  (let (items)
    (while (and (listp items) (< (point) end))
      (if (not (looking-at "[ \t]*-\\(?:[ \t]+\\(.*?\\)\\)?[ \t]*$"))
          (setq items 'unsupported)
        ;; An item without a value adds nothing.
        (when (and (match-beginning 1) (< (match-beginning 1) (match-end 1)))
          (if-let* ((item (md-property--item (match-beginning 1) (match-end 1))))
              (push item items)
            (setq items 'unsupported))))
      (forward-line 1))
    (if (listp items) (nreverse items) items)))

(defun md-property--read-field (key)
  "Read the front matter field KEY at point and move past all its lines.
Return nil for a value that is not a string or a flat list of strings."
  (let* ((start (point)) (eol (pos-eol))
         (raw-start (progn (goto-char (+ start (length key) 1))
                           (skip-chars-forward " \t" eol) (point)))
         (raw-end (save-excursion (goto-char eol) (skip-chars-backward " \t" raw-start) (point)))
         (body (progn (goto-char start) (forward-line 1) (point)))
         (after (progn (while (looking-at-p "[ \t]+[^ \t\n]\\|-\\(?:[ \t]\\|$\\)")
                         (forward-line 1))
                       (point)))
         (end (if (= body after) eol (1- after)))
         (list (cond ((and (= body after) (eq (char-after raw-start) ?\[)
                           (not (md-property-scalar
                                 (buffer-substring-no-properties raw-start raw-end))))
                      (cons nil (progn (goto-char raw-start)
                                       (md-property--flow-items raw-end))))
                     ((and (< body after) (= raw-start raw-end))
                      (goto-char body)
                      (cons (buffer-substring-no-properties
                             body (progn (skip-chars-forward " \t") (point)))
                            (progn (goto-char body)
                                   (md-property--block-items after))))))
         (items (if list (cdr list)
                  (and (= body after)
                       (or (when-let* ((item (md-property--item raw-start raw-end)))
                             (list item))
                           'unsupported)))))
    (goto-char after)
    (when (and (listp items) (or list items))
      (let* ((values (mapcar #'caddr items))
             (value (if list (string-join values (md-property-separator key)) (car values))))
        (list :key key :value value :range (list key start end)
              :items (mapcar (lambda (item) (cons key item)) items)
              ;; Joining values loses their borders if one has a separator.
              :list (and list (list key (car list)
                                    (equal values (md-property-split key value)))))))))

(defun md-property-front-matter ()
  "Read fields and exact line ranges from the current widened source.
Return a plist, or nil without any front matter:

  :fields  alist from names to text, with the values of a list joined by
           `md-property-separator'
  :ranges  (NAME BEGIN END) for all lines of a field, last first
  :items   (NAME BEGIN END VALUE) for each single value in source order
  :lists   (NAME INDENT EXACT) for fields written as a list.  INDENT is nil
           for the one-line form.  Without EXACT, a value has a separator.
  :close   the start of the closing line

Leave out nested, multiline and repeated fields and set :unsupported.
Nothing may be written then.  Unclosed front matter has no fields."
  (save-excursion
    (save-match-data
      (goto-char (point-min))
      (when (looking-at-p "---[ \t]*$")
        (forward-line 1)
        (let (fields seen unsupported)
          (while (and (not (eobp))
                      (not (looking-at-p "\\(?:---\\|\\.\\.\\.\\)[ \t]*$")))
            (cond
             ((looking-at-p "[ \t]*\\(?:#.*\\)?$") (forward-line 1))
             ((looking-at (concat "\\(" md-store-key-regexp "\\):\\(?:[ \t]\\|$\\)"))
              (let* ((key (match-string-no-properties 1))
                     (field (md-property--read-field key)))
                (when (or (not field) (member key seen)) (setq unsupported t))
                (setq fields (cl-delete key fields :key (lambda (f) (plist-get f :key))
                                        :test #'equal))
                (when (and field (not (member key seen))) (push field fields))
                (push key seen)))
             (t
              ;; More lines of the last value, or a name with other characters.
              (when (looking-at-p "[ \t]\\|-\\(?:[ \t]\\|$\\)")
                (setq fields (cl-delete (car seen) fields :test #'equal
                                        :key (lambda (f) (plist-get f :key)))))
              (setq unsupported t)
              (forward-line 1))))
          (if (eobp) (list :unsupported t)
            (append
             (when unsupported (list :unsupported t))
             (list :ranges (mapcar (lambda (f) (plist-get f :range)) fields)
                   :fields (mapcar (lambda (f) (cons (plist-get f :key) (plist-get f :value)))
                                   (setq fields (nreverse fields)))
                   :items (mapcan (lambda (f) (plist-get f :items)) fields)
                   :lists (delq nil (mapcar (lambda (f) (plist-get f :list)) fields))
                   :close (point)))))))))

(defun md-property--link-items (front)
  "Return (NAME BEGIN END VALUE) for values of FRONT that are only links.
Text with several links between semicolons gives one entry for each.
Ignore links embedded in prose or escaped strings."
  (let ((case-fold-search nil))
    (save-excursion
      (cl-loop
       for (key start end value) in (plist-get front :items)
       when (and (md-property-relation-key-p key) (string-search "[" value))
       append
       (let ((parts (md-property-split nil value)))
         (when (cl-every (lambda (part)
                           (or (string-match-p md-property--wiki-value-regexp part)
                               (string-match-p md-property--link-value-regexp part)))
                         parts)
           (goto-char start)
           (cl-loop for part in parts
                    when (search-forward part end t)
                    collect (list key (- (point) (length part)) (point) part))))))))

(defun md-property-link-spans (spans front)
  "Prepend the Markdown links that are values of FRONT fields to SPANS.
Use only for link discovery, not for block IDs, tags, code or embeds."
  (nconc (cl-loop for (_ begin end value) in (md-property--link-items front)
                  when (string-match-p md-property--link-value-regexp value)
                  collect (cons begin end))
         spans))

(defun md-property-wiki-links (front)
  "Return the wiki links that are values of FRONT fields.
Use the format of `md-syntax-wiki-links', which leaves out front matter."
  (cl-loop for (_ begin end value) in (md-property--link-items front)
           when (string-match-p md-property--wiki-value-regexp value)
           collect (list (substring value 2 -2) begin end nil)))

(defun md-property-name-at (front position)
  "Return the name of the FRONT field with a value at POSITION, or nil."
  (cl-loop for (key start end) in (plist-get front :items)
           thereis (and (<= start position) (< position end) key)))

(defun md-property-link-key (item file)
  "Parse a property link ITEM relative to FILE without opening its target."
  (when (string-match "\\`\\[[^][]+\\](\\([^()]+\\))\\'" item)
    (let* ((raw (match-string 1 item))
           (path (decode-coding-string
                  (url-unhex-string (encode-coding-string raw 'utf-8)) 'utf-8)))
      (cond
       ((string-match-p (concat "\\`md-block:" md-syntax-block-token-regexp "\\'") raw)
        (substring raw 9))
       ((not (string-match-p "\\`[/~]\\|[:[:cntrl:]]\\|//" path))
        (expand-file-name path (file-name-directory file)))))))

(defun md-property-source--fields (column limit spans)
  "Read consecutive fields at COLUMN before LIMIT within active SPANS.
Return fields, their exact ranges, and whether they were ambiguous."
  (let (fields ranges invalid)
    (while (and (< (point) limit)
                (= (skip-chars-forward " ") column)
                (looking-at md-property-line-regexp)
                (progn
                  (while (and spans (<= (cdar spans) (point))) (pop spans))
                  (and spans (<= (caar spans) (point)))))
      (let ((key (match-string-no-properties 1))
            (value (string-trim-right (or (match-string-no-properties 2) ""))))
        (if (or (assoc key fields) (string-match-p "[[:cntrl:]]\\|<!--" value)
                (md-syntax-bar-p value))
            (setq invalid t)
          (push (cons key value) fields))
        (push (list key (pos-bol) (pos-eol) (point)) ranges))
      (forward-line 1))
    (list (unless invalid (nreverse fields)) (nreverse ranges) invalid)))

(defun md-property-source-label (kind text)
  "Return a short plain label for KIND from its first line TEXT."
  (let ((line (replace-regexp-in-string md-syntax-block-id-regexp "\\2" text)))
    (truncate-string-to-width
     (pcase kind
       ('heading (string-trim line "#+ +" " +#+ *"))
       ((or 'item 'task)
        (replace-regexp-in-string (concat "\\` *[-*+] +\\(?:" md-syntax-task-box-regexp "\\)?") "" line))
       (_ line))
     100 nil nil "…")))

(defun md-property-source-blocks (nodes spans)
  "Return local records in source order from structural NODES and SPANS.
Keep heading fields on the heading, not a second body record.  Skip
overlapping containers, comments and code.  The first line is the owner;
only immediately following lines can hold its properties."
  (let ((ids (and nodes (md-syntax-block-ids nodes)))
        (last (point-min)) (line 1) (claimed 0) blocks)
    (save-excursion
      (cl-loop
       for (node next) on nodes
       for kind = (plist-get node :type)
       for start = (plist-get node :begin)
       for end = (plist-get node :end)
       when (memq kind '(heading paragraph item task))
       do
       (goto-char start)
       (cl-incf line (count-lines last start))
       (setq last start)
       (while (and ids (< (caar ids) start)) (pop ids))
       (while (and spans (<= (cdar spans) start)) (pop spans))
       (let* ((text (plist-get node :text))
              (id (when (and ids (<= (caar ids) (pos-eol))) (nth 2 (pop ids))))
              (column (or (plist-get node :content-column) 0))
              (after (pos-eol))
              (heading (eq kind 'heading))
              (claimed-p (< start claimed))
              (limit (if heading
                         (if (and (eq (plist-get next :type) 'paragraph)
                                  (= (plist-get next :begin) (1+ after))
                                  (plist-get next :safe))
                             (plist-get next :end) after)
                       (min end (or (plist-get next :begin) end))))
              (safe (and (not claimed-p)
                         (if heading (not (string-match-p "<!--" (replace-regexp-in-string
                                                                  md-syntax-block-id-regexp "" text)))
                           (plist-get node :safe))))
              (data (when (and safe (< (1+ after) limit))
                      (forward-line 1)
                      (md-property-source--fields column limit spans)))
              (ranges (cadr data)))
         (when ranges
           (setq after (nth 2 (car (last ranges))))
           (when heading (setq claimed (1+ after))))
         (push (list :kind kind :position start :end end :parent (plist-get node :parent)
                     :line line :id id :label (md-property-source-label kind text)
                     :done (and (eq kind 'task)
                                (string-match "\\` *[-*+] +\\[\\(.\\)\\]" text)
                                (md-syntax-task-done-p (match-string 1 text)))
                     :fields (car data) :ranges ranges :after after :column column
                     :metadata claimed-p :unsupported (or (not safe) (nth 2 data)))
               blocks))))
    (nreverse blocks)))

(defun md-property-source-schemas (nodes)
  "Collect closed, top-level md-schema declarations from NODES."
  (let ((case-fold-search nil) sources)
    (save-excursion
      (dolist (node nodes)
        (when (and (eq (plist-get node :type) 'fence)
                   (string-match-p "\\````md-schema *\\'" (plist-get node :text)))
          (goto-char (plist-get node :begin))
          (forward-line 1)
          (let ((beg (point)))
            (when (re-search-forward "^```+ *$" (plist-get node :end) t)
              (push (cons (plist-get node :begin)
                          (buffer-substring-no-properties beg (match-beginning 0)))
                    sources))))))
    (nreverse sources)))

(provide 'md-property-source)
;;; md-property-source.el ends here
