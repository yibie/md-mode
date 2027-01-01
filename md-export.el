;;; md-export.el --- Export a Markdown note without editing it -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `md-export-typst' converts the note to Typst source using Pandoc.
;;
;; `md-export-hard-wrap' shows a copy of a note whose plain paragraphs are
;; broken at a column, and which has no block identity comments.  It never
;; changes the note.
;;
;; `md-syntax-blocks' decides what a paragraph is.  Paragraphs that hold
;; anything whose line breaks might matter stay as they are, and so do all
;; other blocks.  Within a paragraph:
;;
;; - Hard breaks stay.  Other line breaks are joined, then new ones are made.
;; - A new break replaces a single space, or separates two Chinese or Japanese
;;   characters.  `md-export--joint' says how a break is joined again, and
;;   breaks are only made where joining restores the text.  This keeps a
;;   second export identical.
;; - Links, code, math and URLs are not broken, even if they are too wide.
;;   As on GitHub, a bare URL goes on until the next space.
;; - No line starts with text that would begin another block.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-render-inline)
(require 'md-syntax)

(defvar md-mode--rendered-p)
(defvar md-render-typst-command)
(declare-function md-mode--kept-source "md-mode" ())
(declare-function md-mode-source-string "md-mode" ())

(defconst md-export--cjk
  "\u2e80-\u312f\u3190-\u9fff\uf900-\ufaff\ufe30-\ufe4f\uff00-\uff9f\uffe0-\uffe6\U00020000-\U0003ffff"
  "Characters, as in a regexp, of scripts written without spaces.")

(defconst md-export--quotes "“”‘’…—·"
  "Punctuation, as in a regexp, that Chinese shares with other scripts.")

(defconst md-export--no-line-start
  (concat "”’…—·　、。〃々〉》」』】〕〗〙〛〞〟ぁぃぅぇぉっゃゅょゎ゛゜ゝゞ"
          "ァィゥェォッャュョヮヵヶ・ーヽヾ！％），．：；？］｝～｠｡｣､･")
  "Characters that do not start a new line.")

(defconst md-export--no-line-end "“‘　〈《「『【〔〖〘〚〝（［｛｟｢"
  "Characters that do not end a line before a new break.")

(defconst md-export--block-start-regexp
  (concat
   ;; Lists, rules, underlines and other lone punctuation.
   "[]!-/:-@[\\^_`{|}~-]+\\(?:[ \n]\\|\\'\\)\\|[0-9]+[.)]\\(?:[ \n]\\|\\'\\)"
   ;; Headings, quotes, HTML, attributes, fences and containers.
   "\\|[#><{^]\\|```\\|~~~\\|:::\\|%%"
   ;; Definitions of links, footnotes and abbreviations, and LaTeX.
   "\\|\\[.*\\]:\\|\\*\\[\\|\\\\\\(?:begin\\|end\\){")
  "Regexp matching the start of a line that may not be plain text.")

(defconst md-export--line-regexp
  (concat "\\(?:" md-export--block-start-regexp "\\)\\|[ \t]"
          "\\|.*\\(?:[|\t\r\f\v]\\|{[{%]\\|\\$\\$\\)"
          "\\|[]\s!-/:-@[\\^_`{|}~-]*$")
  "Regexp matching a line that keeps its paragraph from being wrapped.")

;;;; Inline pieces

(defun md-export--skip-code (end)
  "Move after the code span that starts at point and ends before END.
Return non-nil, or move after the backticks if they start no code."
  (let* ((ticks (skip-chars-forward "`" end)) (after (point)) closed)
    (while (and (not closed) (re-search-forward "`+" end t))
      (setq closed (= ticks (- (match-end 0) (match-beginning 0)))))
    (unless closed (goto-char after))
    closed))

(defun md-export--skip-brackets (open close end)
  "Move after the balanced OPEN and CLOSE around text at point, before END.
OPEN and CLOSE are characters.  Return nil without a matching CLOSE."
  (let ((regexp (format "\\\\[[:punct:]]\\|`\\|%s\\|%s"
                        (regexp-quote (string open)) (regexp-quote (string close))))
        (depth 0) done)
    (while (and (not done) (re-search-forward regexp end 'move))
      (let ((char (char-before)))
        (cond
         ((> (- (match-end 0) (match-beginning 0)) 1))
         ((eql char ?`) (backward-char) (md-export--skip-code end))
         ((eql char open) (cl-incf depth))
         ((zerop (cl-decf depth)) (setq done t)))))
    done))

(defun md-export--skip-link (end)
  "Move after the bracketed text at point and its target, before END.
Return nil, without moving, if the brackets are not closed."
  (let ((begin (point)))
    (if (not (md-export--skip-brackets ?\[ ?\] end))
        (progn (goto-char begin) nil)
      (let ((after (point)))
        (unless (pcase (char-after)
                  (?\( (md-export--skip-brackets ?\( ?\) end))
                  (?\[ (md-export--skip-brackets ?\[ ?\] end)))
          (goto-char after)))
      t)))

(defun md-export--mark-pieces (begin end)
  "Mark text between BEGIN and END that must not be broken.
Give each piece a distinct `md-export-piece' property, a list of its kind.
Return nil if the text holds something that is not plain text."
  (let ((safe t))
    (remove-list-of-text-properties begin end '(md-export-piece))
    (goto-char begin)
    (while (and safe
                (re-search-forward
                 (concat "\\\\[[:punct:]]\\|`\\|!?\\[\\|\\$[^ $\n]\\|<[!/?A-Za-z]"
                         "\\|[A-Za-z][A-Za-z0-9+.-]\\{1,31\\}://[^ \n<]*")
                 end t))
      (let ((from (match-beginning 0)) kind)
        (pcase (char-after from)
          (?\\)
          (?< (setq safe nil))
          (?` (goto-char from)
              (when (md-export--skip-code end)
                (setq kind 'code)
                ;; A line break in code is not a place to join text.
                (when (string-search "\n" (buffer-substring from (point)))
                  (setq safe nil))))
          (?$ (goto-char (1+ from))
              (if (looking-at "[^$\n]*[^ $\n\\]\\$\\(?:[^0-9]\\|\\'\\)")
                  (progn (setq kind 'math)
                         (search-forward "$" end))
                (goto-char (1+ from))))
          ((or ?! ?\[)
           (when (eql (char-before) ?\[)
             (backward-char)
             (if (md-export--skip-link end)
                 (setq kind 'link)
               (forward-char))))
          (_ (setq kind 'url)))
        (when kind
          (put-text-property from (point) 'md-export-piece (list kind)))))
    safe))

;;;; Breaks

(defun md-export--cjk-p (char)
  "Return non-nil when CHAR belongs to a script written without spaces."
  (and char (string-match-p (format "[%s]" md-export--cjk) (string char))))

(defun md-export--edge (position direction)
  "Describe the text next to POSITION.
DIRECTION is 1 for the text after it and -1 for the text before it.
Return (CJK-P . MARKERS): whether that text is written without spaces, and
the emphasis markers and shared punctuation passed to find out."
  (let* ((forward (> direction 0))
         (skip (lambda (chars)
                 (let ((from (point)))
                   (if forward (skip-chars-forward chars)
                     (skip-chars-backward chars))
                   (buffer-substring-no-properties
                    (min from (point)) (max from (point))))))
         (next (lambda () (if forward (char-after) (char-before))))
         (shared (concat md-export--quotes "\"'()")))
    (save-excursion
      (goto-char position)
      (let* ((markers (funcall skip (concat "*_~" shared)))
             (at (if forward (point) (1- (point))))
             (piece (and (>= at (point-min))
                         (get-text-property at 'md-export-piece))))
        (pcase (car piece)
          ('nil)
          ('link
           ;; Look at the text in the brackets.
           (goto-char (previous-single-property-change
                       (1+ at) 'md-export-piece nil (point-min)))
           (skip-chars-forward "!")
           (let ((open (point)))
             (md-export--skip-brackets ?\[ ?\] (point-max))
             (if forward (goto-char (1+ open)) (backward-char)))
           (funcall skip (concat "*_~[]" shared)))
          (_ (goto-char (point-min)) (setq next #'ignore)))
        (cons (and (md-export--cjk-p (funcall next)) t) markers)))))

(defun md-export--joint (before after)
  "Return the text that joins a line ending at BEFORE to one at AFTER.
This is a space, or nothing within Chinese or Japanese text.  Return nil
when only a line break is sure to keep the meaning."
  (pcase-let* ((`(,left . ,left-markers) (md-export--edge before -1))
               (`(,right . ,right-markers) (md-export--edge after 1))
               (markers (concat left-markers right-markers)))
    (cond
     ((not (and left right)) " ")
     ;; Two pieces in brackets would become one link.
     ((and (eql (char-before before) ?\]) (memql (char-after after) '(?\[ ?\())) nil)
     ;; Without a space, a marker that opens emphasis could also close some,
     ;; or the reverse; see "flanking" in CommonMark.
     ((string-match-p "[*_~]" markers) nil)
     (t ""))))

(defun md-export--escaped-p (position)
  "Return non-nil when an odd number of backslashes ends at POSITION."
  (save-excursion
    (goto-char position)
    (cl-oddp (skip-chars-backward "\\\\"))))

(defun md-export--break-p (begin before after)
  "Return non-nil when a line from BEGIN may end at BEFORE.
The next line would start at AFTER, which is BEFORE unless there are spaces
between them.  Several spaces are no place for a break, because joining the
lines again would not restore them."
  (let ((left (char-before before)) (right (char-after after))
        (piece (get-text-property (1- before) 'md-export-piece)))
    (and (not (and piece (eq piece (get-text-property after 'md-export-piece))))
         (if (< before after)
             (and (= (1+ before) after)
                  (not (md-export--escaped-p before))
                  (equal (md-export--joint before after) " "))
           (and (or piece (md-export--cjk-p left)
                    (string-search (string left) md-export--quotes))
                (or (get-text-property after 'md-export-piece)
                    (md-export--cjk-p right)
                    (string-search (string right) md-export--quotes))
                (not (string-search (string left) md-export--no-line-end))
                (not (string-search (string right) md-export--no-line-start))
                (equal (md-export--joint before after) "")))
         (save-excursion
           (goto-char after)
           (not (looking-at-p md-export--block-start-regexp)))
         (not (string-match-p (concat "\\`\\(?:" md-export--line-regexp "\\)")
                              (buffer-substring-no-properties begin before))))))

;;;; Paragraphs

(defun md-export--join-lines ()
  "Join the lines of the accessible paragraph, except at hard breaks."
  (goto-char (point-min))
  (while (re-search-forward "\\( *\\)\n" nil t)
    (let ((before (match-beginning 0)) (after (point)))
      (unless (or (eobp)
                  (> (length (match-string 1)) 1)
                  (and (equal (match-string 1) "") (md-export--escaped-p before)))
        (when-let* ((joint (md-export--joint before after)))
          (delete-region before after)
          (insert joint))))))

(defun md-export--wrap-line (column)
  "Break the line at point into lines of at most COLUMN columns if possible."
  (let* ((begin (point)) best wide done
         (end (copy-marker (save-excursion (end-of-line)
                                           (skip-chars-backward " ")
                                           (point)))))
    (while (not done)
      (let* ((before (progn (when (< (point) end) (forward-char)) (point)))
             (after (progn (skip-chars-forward " " end) (point)))
             (possible (progn
                         ;; Measure only until the line is too wide.
                         (unless wide
                           (setq wide (> (string-width
                                          (buffer-substring-no-properties
                                           begin before))
                                         column)))
                         (and (< after end)
                              (not (and wide best))
                              (md-export--break-p begin before after)))))
        (when (and possible (or (not wide) (not best)))
          (setq best (cons before after)))
        (cond
         ((and wide best)
          (goto-char (car best))
          (delete-region (car best) (cdr best))
          (insert "\n")
          (setq begin (point) best nil wide nil))
         ((>= after end) (setq done t)))))
    (set-marker end nil)
    (forward-line 1)))

(defun md-export--wrap-paragraph (begin end column)
  "Wrap the paragraph from BEGIN to END at COLUMN if it is plain text."
  (save-restriction
    (narrow-to-region begin end)
    (when (and (md-export--mark-pieces begin end)
               (progn (goto-char begin)
                      (cl-loop until (eobp)
                               never (looking-at-p md-export--line-regexp)
                               do (forward-line 1))))
      (md-export--join-lines)
      ;; Joined lines may hold pieces that were not on one line before.
      (md-export--mark-pieces (point-min) (point-max))
      (goto-char (point-min))
      (while (not (eobp)) (md-export--wrap-line column)))))

(defun md-export--math-ranges (nodes)
  "Return the ranges of display math between pairs of \"$$\".
Ignore those in fences among NODES."
  (let (ranges open)
    (goto-char (point-min))
    (while (search-forward "$$" nil t)
      (unless (or (memql (char-before (- (point) 2)) '(?` ?\\))
                  (cl-some (lambda (node)
                             (and (eq (plist-get node :type) 'fence)
                                  (< (plist-get node :begin) (point)
                                     (plist-get node :end))))
                           nodes))
        (if open
            (progn (push (cons open (point)) ranges) (setq open nil))
          (setq open (point)))))
    ranges))

(defun md-export--remove-ids ()
  "Remove active block identity comments, and nothing else, from the buffer."
  (pcase-dolist (`(,begin ,end ,_) (nreverse (md-syntax-block-ids)))
    (delete-region begin end)
    (goto-char begin)
    ;; The spaces before the comment were no hard break, unlike those after.
    (delete-region (point) (progn (skip-chars-backward " ") (point)))
    (when (md-export--escaped-p (point)) (insert " "))))

(defun md-export--unlink-names ()
  "Replace wiki links in the buffer with their labels, escaped for Markdown.
Notes are not exported together, so there is nothing to link to."
  (pcase-dolist (`(,content ,begin ,end ,embed) (nreverse (md-syntax-wiki-links)))
    (goto-char begin)
    (delete-region (if embed (1- begin) begin) end)
    (insert (replace-regexp-in-string "[][\\`*_~<>$^|#@]" "\\\\\\&"
                                      (md-syntax-wiki-label content)))))

(defun md-export--convert-note-syntax ()
  "Remove comments and turn highlights into spans that Pandoc knows."
  (pcase-dolist (`(,begin . ,end)
                 (nreverse (md-render-comment-ranges (md-render-context))))
    (delete-region begin end))
  (let ((code (md-render-code-ranges (md-render-context))))
    (goto-char (or (md-render-front-matter-end) (point-min)))
    (while (re-search-forward md-render-highlight-regexp nil t)
      (let ((begin (match-beginning 1))
            (end (match-end 1)))
        (if (or (md-render-in-avoid-range-p begin (1+ begin) code)
                (md-render-in-avoid-range-p (1- end) end code))
            (goto-char (+ begin 2))
          (goto-char end)
          (delete-char -2)
          (insert "]{.mark}")
          (save-excursion
            (goto-char begin)
            (delete-char 2)
            (insert "[")))))))

(defun md-export--hard-wrap (column)
  "Remove identities and wrap plain paragraphs of the source at COLUMN."
  (md-export--remove-ids)
  (let* ((nodes (md-syntax-blocks))
         (math (md-export--math-ranges nodes)))
    ;; Work backward, so that earlier positions stay valid.
    (dolist (node (nreverse nodes))
      (let ((begin (plist-get node :begin)) (end (plist-get node :end)))
        (when (and (eq (plist-get node :type) 'paragraph)
                   (plist-get node :safe)
                   ;; With spaces after it, a Setext underline looks like an
                   ;; empty list item to `md-syntax-blocks'.
                   (not (progn (goto-char end)
                               (looking-at-p " \\{0,3\\}\\(?:=+\\|-+\\)[ \t]*$")))
                   (not (cl-some (lambda (range)
                                   (and (< begin (cdr range)) (< (car range) end)))
                                 math)))
          (md-export--wrap-paragraph begin end column))))))

;;;; Command

(defun md-export--source ()
  "Return the exact source of the current `md-mode' buffer."
  (unless (derived-mode-p 'md-mode) (user-error "Not in md-mode"))
  (when (and md-mode--rendered-p
             (not (save-restriction (widen) (md-mode--kept-source))))
    (user-error "The rendered view has no exact source; switch to the source view"))
  (md-mode-source-string))

(defun md-export--preview-buffer ()
  "Return an empty preview buffer for the current buffer."
  (let* ((name (format "*md hard wrap: %s*" (buffer-name)))
         (old (get-buffer name)))
    (if (or (null old)
            (and (not (buffer-file-name old))
                 (eq (buffer-local-value 'major-mode old) 'special-mode)))
        (get-buffer-create name)
      (generate-new-buffer name))))

;;;###autoload
(defun md-export-hard-wrap (column)
  "Show a copy of this note with plain paragraphs broken at COLUMN.
COLUMN counts displayed columns; a Chinese character takes two.  Ask for
it, with a default of 80.

Only paragraphs that are certainly plain text are wrapped.  Hard breaks,
all other blocks, and paragraphs with HTML or other special syntax stay as
they are.  Links, inline code and long words are never broken, so lines
that hold them can be wider.  The copy omits block identity comments.

The copy is the whole note as it is in the buffer, including unsaved edits
and text outside a narrowed region.  It appears in a read-only buffer that
visits no file and that the next export of this note replaces.  The note,
its file and the kill ring do not change.  Return the new buffer."
  (interactive (list (read-number "Wrap at column: " 80)))
  (unless (and (integerp column) (> column 0))
    (user-error "Column is not a positive integer: %S" column))
  (let* ((source (md-export--source))
         (buffer (md-export--preview-buffer))
         ;; Changes in other buffers must not deactivate this one's region.
         (deactivate-mark nil)
         (text (with-temp-buffer
                 (insert source)
                 (md-export--hard-wrap column)
                 (buffer-substring-no-properties (point-min) (point-max)))))
    (with-current-buffer buffer
      (special-mode)
      (setq buffer-undo-list t)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert text))
      (goto-char (point-min))
      (set-buffer-modified-p nil))
    (display-buffer buffer)
    buffer))

(defun md-export-typst-string (markdown)
  "Convert MARKDOWN to Typst source with Pandoc, without running Typst.
Disable raw input so Markdown examples cannot inject raw Typst directives."
  (let ((program (or (executable-find "pandoc")
                     (user-error "Typst conversion needs Pandoc with a Typst writer")))
        (coding-system-for-read 'utf-8)
        (coding-system-for-write 'utf-8)
        (default-directory temporary-file-directory))
    (with-temp-buffer
      (insert markdown)
      (unless (equal 0 (call-process-region
                        (point-min) (point-max) program t '(t nil) nil
                        "--sandbox" "--wrap=none" "--to=typst"
                        (concat "--from=markdown-raw_attribute-raw_html-raw_tex"
                                "+tex_math_single_backslash")))
        (user-error "Pandoc conversion failed; check its Typst writer"))
      (buffer-string))))

(defun md-export--typst-note ()
  "Return the current note as Typst without active block identities."
  (let ((source (md-export--source)))
    (with-temp-buffer
      (insert source)
      (md-export--remove-ids)
      (md-export--convert-note-syntax)
      (md-export--unlink-names)
      (md-export-typst-string (buffer-string)))))

;;;###autoload
(defun md-export-typst ()
  "Convert the whole current note to editable Typst source with Pandoc.
Use the unsaved Markdown in either view, including narrowed-out text.
Omit active block identity comments.  Fenced code remains example code;
no Typst is executed.  Display and return a fresh buffer visiting no file."
  (interactive)
  (let* ((deactivate-mark nil)
         (result (md-export--typst-note))
         (preview (generate-new-buffer (format "*Typst source: %s*" (buffer-name)))))
    (with-current-buffer preview
      (insert result)
      (goto-char (point-min))
      (set-buffer-modified-p nil))
    (display-buffer preview)
    preview))

;;;###autoload
(defun md-export-typst-pdf (file)
  "Compile this trusted Markdown note to a new local PDF named FILE.
Use the same Markdown conversion as `md-export-typst'.  Compile from
standard input in a disposable Typst project, without access to sibling
note assets.  Never overwrite an existing file.  Return the output path."
  (interactive
   (list (read-file-name "New Typst PDF: " nil nil nil
                         (concat (file-name-base (or buffer-file-name (buffer-name)))
                                 ".pdf"))))
  (setq file (expand-file-name file))
  (when (or (file-remote-p file) (not (string-equal-ignore-case
                                      (or (file-name-extension file) "") "pdf")))
    (user-error "Choose a local file ending in .pdf"))
  (when (or (file-exists-p file) (file-symlink-p file))
    (user-error "Refusing to overwrite %s" file))
  (let* ((program (or (executable-find md-render-typst-command)
                      (user-error "Cannot find Typst; check `md-render-typst-command'")))
         (source (md-export--typst-note))
         (root (make-temp-file "md-typst-pdf-" t))
         (output (expand-file-name "result.pdf" root)))
    (unwind-protect
        (with-temp-buffer
          (insert source)
          (let ((default-directory (file-name-as-directory root))
                (coding-system-for-write 'utf-8))
            (unless (and (equal 0 (call-process-region
                                   (point-min) (point-max) program t t nil
                                   "compile" "--root" root "-" output))
                         (file-regular-p output))
              (user-error "Typst PDF failed: %s"
                          (truncate-string-to-width (string-trim (buffer-string)) 500))))
          (copy-file output file nil))
      (delete-directory root t))
    (message "Exported %s" file)
    file))

(provide 'md-export)

;;; md-export.el ends here
