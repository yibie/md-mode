;;; md-syntax.el --- Read-only Markdown block nodes -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie

;; Author: yibie <https://github.com/yibie>
;; URL: https://github.com/yibie/md-mode
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; EXPERIMENTAL: names, node properties and behavior may change without
;; notice.
;;
;; A small read-only view of the block structure of a Markdown source
;; buffer.  `md-syntax-nodes' lists nodes in buffer order and
;; `md-syntax-node-at' finds the node at a position.  This is not a full
;; parser: only front matter, backtick fences, ATX headings and task items
;; are known.
;;
;; A node is a plist.  Read it with `plist-get' and never modify it, because
;; nodes are cached and shared between callers.  Every node has:
;;
;;   :type     `front-matter', `fence', `heading' or `task'
;;   :begin    start of its first line
;;   :end      start of the line after it, or the end of the buffer
;;   :heading  the heading node it belongs to, or nil
;;
;; For a heading, `:heading' is its parent, the nearest earlier heading of
;; a lower level; for other nodes it is the nearest earlier heading.
;; Following it repeatedly gives the outline path.  A heading node covers
;; its own line only, not its section.  Further properties by type:
;;
;;   heading   :level (1 to 6) and :title
;;   task      :done (t or nil), see `md-syntax-task-done-p', and :text,
;;             the rest of the task's line
;;   fence     :language, the first word after the opening backticks as
;;             written, or nil; and :closed (t or nil)
;;
;; Fences follow CommonMark: the closing fence has at least as many
;; backticks as the opening one and nothing after it, and an unclosed fence
;; runs to the end of the buffer.  Containers are not parsed, so there are
;; deliberate limits:
;;
;; - An opening fence may have any indentation, since it may be inside a
;;   list item.  A closing fence may be indented up to three columns more.
;; - A fence in a block quote is not recognized, and leaving a list item
;;   does not close its fence.
;; - An opening fence on a list marker's line is not recognized.  Its closing
;;   fence is then taken for an opening one, which hides what follows.
;; - Tilde fences, Setext headings and indented code are not recognized.
;;
;; Heading and task lines are matched as `md-mode' matches them, so a list
;; item that starts with a link such as "[x](url)" is a task.  Unlike
;; its heading commands, lines inside front matter are never headings.
;; `md-syntax-task-state-regexp' tells which characters a checkbox may hold.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defconst md-syntax-task-state-regexp "[^][0-9\\\t\n]"
  "Regexp for the character in a checkbox, such as a space, \"x\" or \"/\".
Like Obsidian, allow custom states.  Leave out digits, because a list of
references starts its items with \"[1]\".")

(defconst md-syntax-task-box-regexp
  (concat "\\[" md-syntax-task-state-regexp "\\] +")
  "Regexp for a checkbox and the spaces before the text of its task.")

(defun md-syntax-task-done-p (state)
  "Return non-nil if the checkbox character STATE closes its task.
These are \"x\" and \"-\", which means canceled.  Tasks in any other state
are open."
  (and (member state '("x" "X" "-")) t))

(defconst md-syntax--line-regexp
  (concat "^[ \t]*\\(?:"
          ;; 1: opening backticks, 2: info string.
          "\\(`\\{3,\\}\\)\\([^`\n]*\\)$"
          ;; 3: heading marker.
          "\\|\\(#\\{1,6\\}\\)[ \t]+"
          ;; 4: task state.
          "\\|\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]+\\[\\(?:\\(?4:[ xX]\\)\\]"
          ;; A custom state needs text after it: "[a](url)" is a link.
          "\\|\\(?4:" md-syntax-task-state-regexp "\\)\\]\\(?:[ \t]\\|$\\)\\)"
          "\\)")
  "Regexp matching the first line of a fence, heading or task.")

(defvar-local md-syntax--cache nil
  "Cons of a `buffer-chars-modified-tick' value and the nodes found then.")

(defun md-syntax--indentation ()
  "Return the current line's indentation with CommonMark tab stops."
  (let ((tab-width 4))
    (current-indentation)))

(defun md-syntax--front-matter-end ()
  "Return the end of front matter starting at point, or nil."
  (save-excursion
    (when (and (looking-at-p "---[ \t]*$")
               (zerop (forward-line 1))
               (re-search-forward "^\\(?:---\\|\\.\\.\\.\\)[ \t]*$" nil t))
      (forward-line 1)
      (point))))

(defun md-syntax--close-fence (ticks indentation)
  "Move past the fence opened with TICKS backticks at INDENTATION.
Point must be after the opening line.  Return non-nil when a closing
fence exists; otherwise move to the end of the buffer."
  (let ((regexp (format "^[ \t]*`\\{%d,\\}[ \t]*$" ticks))
        closed)
    (while (and (not closed) (re-search-forward regexp nil 'move))
      (setq closed (<= (md-syntax--indentation) (+ indentation 3))))
    (forward-line 1)
    closed))

(defun md-syntax--scan ()
  "Return the nodes of the accessible buffer in order.
Point and match data are not preserved."
  (goto-char (point-min))
  (let ((front-matter-end (md-syntax--front-matter-end))
        nodes headings)
    (when front-matter-end
      (push (list :type 'front-matter :begin (point) :end front-matter-end
                  :heading nil)
            nodes)
      (goto-char front-matter-end))
    (while (re-search-forward md-syntax--line-regexp nil t)
      (let ((begin (match-beginning 0))
            (ticks (match-string 1))
            (info (match-string-no-properties 2))
            (marker (match-string 3))
            (state (match-string 4))
            (rest (string-trim
                   (buffer-substring-no-properties (point) (pos-eol))))
            properties)
        (cond
         (ticks
          (let ((indentation (md-syntax--indentation)))
            (forward-line 1)
            (setq properties
                  (list :type 'fence
                        :language (car (split-string info "[ \t]+" t))
                        :closed (md-syntax--close-fence
                                 (length ticks) indentation)))))
         (marker
          (let ((level (length marker)))
            (while (and headings
                        (>= (plist-get (car headings) :level) level))
              (pop headings))
            (setq properties
                  (list :type 'heading :level level :title rest)))
          (forward-line 1))
         (t
          (setq properties
                (list :type 'task :done (md-syntax-task-done-p state)
                      :text rest))
          (forward-line 1)))
        (let ((node (append properties
                            (list :begin begin :end (point)
                                  :heading (car headings)))))
          (push node nodes)
          (when marker
            (push node headings)))))
    (nreverse nodes)))

(defun md-syntax--all-nodes ()
  "Return the shared list of nodes in the whole buffer."
  (let ((tick (buffer-chars-modified-tick)))
    (if (eql tick (car md-syntax--cache))
        (cdr md-syntax--cache)
      (save-excursion
        (save-restriction
          (widen)
          (when (text-property-not-all (point-min) (point-max)
                                       'md-render-source nil)
            (user-error "Buffer shows rendered Markdown, not its source"))
          (let ((nodes (save-match-data (md-syntax--scan))))
            ;; A labeled restriction survives `widen', and its partial
            ;; result must not outlive it.
            (unless (buffer-narrowed-p)
              (setq md-syntax--cache (cons tick nodes)))
            nodes))))))

(defun md-syntax-nodes (&optional type)
  "Return the block nodes of the current buffer in buffer order.
With TYPE, return only nodes of that type: `front-matter', `fence',
`heading' or `task'.  The Commentary of md-syntax.el describes nodes;
do not modify them.

Under narrowing, return the nodes that overlap the accessible portion.
They are still those of the whole buffer: their positions are not
clipped, and `:heading' may name a heading outside the restriction.

Signal a `user-error' when rendering has replaced any source in the
buffer, as in the rendered view of `md-mode'.  Markup is missing there,
so nodes would be wrong."
  (let ((min (point-min))
        (max (point-max)))
    (seq-filter (lambda (node)
                  (and (or (null type) (eq (plist-get node :type) type))
                       (< (plist-get node :begin) max)
                       (> (plist-get node :end) min)))
                (md-syntax--all-nodes))))

(defun md-syntax-node-at (&optional position)
  "Return the block node on the line at POSITION, or nil.
POSITION defaults to point.  Any position on a node's lines counts,
including the end of its last line, and so does the end of the buffer
after an unclosed fence.  Text under a heading is not on its node; use
`:heading' of the nodes there instead.

Narrowing is ignored.  Do not modify the node.  Signal a `user-error'
in rendered Markdown, as `md-syntax-nodes' does."
  (let ((nodes (md-syntax--all-nodes))
        (line (save-excursion
                (save-restriction
                  (widen)
                  (goto-char (or position (point)))
                  (pos-bol)))))
    (seq-find (lambda (node)
                (let ((end (plist-get node :end)))
                  (and (<= (plist-get node :begin) line)
                       (or (< line end)
                           (and (= line end)
                                (eq (plist-get node :type) 'fence)
                                (not (plist-get node :closed)))))))
              nodes)))

;;;; Conservative source blocks for editing

(defconst md-syntax-block-token-regexp "mb-[0-9a-f]\\{32\\}"
  "Regexp for the identity token shared by block links and comments.")

(defconst md-syntax-block-id-regexp
  (concat " <!-- md-block:\\(" md-syntax-block-token-regexp
          "\\) -->\\([ \t]+#+\\)?[ \t]*$")
  "Regexp for an identity suffix on the first line of a source block.")

(defun md-syntax-inline-spans (begin end)
  "Return active inline spans between BEGIN and END of one source block.
Exclude escaped punctuation, code spans and HTML comments.  Return pairs
of buffer positions.  Unclosed comments protect the remainder; unmatched
backticks are literal Markdown, not code delimiters."
  (save-excursion
    (goto-char begin)
    (let ((start begin) spans)
      (while (re-search-forward "\\\\[[:punct:]]\\|`+\\|<!--" end t)
        (let ((from (match-beginning 0)) (token (match-string 0))
              (after (point)) (protected t))
          (cond
           ((equal token "<!--") (search-forward "-->" end 'move))
           ((string-prefix-p "`" token)
            (let (closed)
              (while (and (not closed) (re-search-forward "`+" end 'move))
                (setq closed (= (length token) (- (match-end 0)
                                                  (match-beginning 0)))))
              (unless closed (goto-char after) (setq protected nil))))
           (t nil))
          (when protected
            (when (< start from) (push (cons start from) spans))
            (setq start (point)))))
      (when (< start end) (push (cons start end) spans))
      (nreverse spans))))

(defconst md-syntax-footnote-regexp "\\[\\^\\([^]^[ \t\n]+\\)\\]"
  "Regexp for a footnote reference, or the start of a definition.
Group 1 is the name of the footnote.")

(defun md-syntax-footnote-definition-p (begin end)
  "Return non-nil if the footnote markup from BEGIN to END opens a definition."
  (and (eq (char-after end) ?:)
       (save-excursion
         (goto-char begin)
         (skip-chars-backward " ")
         (and (bolp) (<= (- begin (point)) 3)))))

(defun md-syntax-footnotes ()
  "Return the footnote marks of the source buffer in order.
Each is (TARGET BEGIN END).  TARGET is \"[^name]\" for a reference and
\"[^name]:\" for a definition.  Leave out code and front matter."
  (let ((skip (seq-filter (lambda (node)
                            (memq (plist-get node :type) '(fence front-matter)))
                          (md-syntax-nodes)))
        marks)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward md-syntax-footnote-regexp nil t)
        (let ((begin (match-beginning 0))
              (end (match-end 0))
              (mark (match-string-no-properties 0)))
          (while (and skip (<= (plist-get (car skip) :end) begin))
            (pop skip))
          (cond
           ((and skip (<= (plist-get (car skip) :begin) begin))
            (goto-char (plist-get (car skip) :end)))
           ((save-match-data
              (seq-some (lambda (span) (<= (car span) begin end (cdr span)))
                        (md-syntax-inline-spans (pos-bol) (pos-eol))))
            (push (if (md-syntax-footnote-definition-p begin end)
                      (list (concat mark ":") begin (1+ end))
                    (list mark begin end))
                  marks))))))
    (nreverse marks)))

(defun md-syntax--past-comment-line ()
  "Advance one line, including the rest of an unclosed inline comment."
  (let ((end (pos-eol)) open (complete t))
    (while (and (not open)
                (re-search-forward "\\\\[[:punct:]]\\|`+\\|<!--" end t))
      (let ((token (match-string 0)))
        (cond
         ((equal token "<!--")
          (unless (search-forward "-->" end t) (setq open t)))
         ((string-prefix-p "`" token)
          (let ((after (point)) closed)
            (while (and (not closed) (re-search-forward "`+" end t))
              (setq closed (= (length token) (- (match-end 0) (match-beginning 0)))))
            (unless closed (goto-char after)))))))
    (when open (setq complete (search-forward "-->" nil 'move)))
    (forward-line 1)
    complete))

(defun md-syntax--flow-line ()
  "Describe the current source line without moving point."
  (let* ((case-fold-search nil)
         (begin (pos-bol))
         (end (min (point-max) (1+ (pos-eol))))
         (text (buffer-substring-no-properties begin (pos-eol)))
         (plain (replace-regexp-in-string md-syntax-block-id-regexp "\\2" text))
         (active (mapconcat
                  (lambda (span) (buffer-substring-no-properties
                                  (car span) (cdr span)))
                  (md-syntax-inline-spans begin (pos-eol)) " "))
         (base (list :begin begin :end end :text text
                     :safe (not (string-match-p "<[!/A-Za-z]\\|\t" active))
                     :heading nil :parent nil)))
    (append
     (cond
      ((string-match-p "\\`[ \t]*\\'" plain) (list :type 'blank))
      ((string-match-p "\\` *<!--" plain) (list :type 'opaque :reason 'comment))
      ((string-match-p "\\` *\\([-*_]\\)\\(?: *\\1\\)\\{2,\\} *\\'" plain)
       (list :type 'opaque))
      ((string-match "\\` \\{0,3\\}\\(`\\{3,\\}\\|~\\{3,\\}\\)" plain)
       (list :type 'fence :delimiter (match-string 1 plain)))
      ((string-match "\\`\\(#\\{1,6\\}\\)[ \t]+\\(.*\\)" plain)
       (list :type 'heading :level (length (match-string 1 plain))
             :title (match-string 2 plain)))
      ((string-match "\\`\\( *\\)[-+*]\\( +\\)\\(.*\\)" plain)
       (let ((indent (length (match-string 1 plain)))
             (width (+ 1 (length (match-string 2 plain))))
             (body (match-string 3 plain)))
         (list :type (if (string-match-p (concat "\\`" md-syntax-task-box-regexp)
                                         body)
                         'task 'item)
               :indent indent :content-column (+ indent width))))
      ((string-match-p "\\`\\(?:    \\|\t\\)" plain)
       (list :type 'opaque :reason 'code))
      ((or (string-match-p "\\`[ \t]" plain)
           (and (string-prefix-p "#" plain)
                (not (string-match-p "\\`#[[:alnum:]_-]" plain)))
           (string-match-p "\\`\\(?:[><]\\|[0-9]+[.)] \\|\\[.*\\]:\\)" plain)
           (string-match-p "\\`[=*_~-]+[ \t]*\\'" plain)
           (md-syntax-bar-p plain))
       (list :type 'opaque :reason 'container))
      (t (list :type 'paragraph)))
     base)))

(defun md-syntax--flow-list ()
  "Read a conservative unordered list at point and return its nodes.
Leave point after the list.  Unknown continuation syntax marks all open
ancestors unsafe instead of guessing their ranges."
  (let (nodes stack done)
    (while (and (not done) (< (point) (point-max)))
      (let* ((line (md-syntax--flow-line))
             (type (plist-get line :type))
             (begin (point)))
        (cond
         ((memq type '(item task))
          (let ((indent (plist-get line :indent)))
            (while (and stack (<= indent (plist-get (car stack) :indent)))
              (let ((closed (pop stack)))
                (setf (plist-get closed :end) begin)))
            (unless (and (<= (- (plist-get line :content-column) indent) 4)
                         (if stack
                             (= indent (plist-get (car stack) :content-column))
                           (= indent 0)))
              (setf (plist-get line :safe) nil)
              (dolist (parent stack) (setf (plist-get parent :safe) nil)))
            (when stack
              (setf (plist-get line :parent) (plist-get (car stack) :begin)))
            (push line nodes)
            (push line stack)
            (unless (md-syntax--past-comment-line)
              (dolist (parent stack) (setf (plist-get parent :safe) nil)))))
         ((or (eq type 'blank) (eq type 'heading)) (setq done t))
         (t
          (let* ((column (current-indentation))
                 (body (string-trim-left (plist-get line :text)))
                 (safe (and stack
                            (= column (plist-get (car stack) :content-column))
                            (not (string-match-p "\\`[><#`~|[0-9]\\|<!--" body))
                            (not (md-syntax-bar-p body)))))
            (unless safe
              (dolist (parent stack) (setf (plist-get parent :safe) nil)))
            (md-syntax--past-comment-line))))))
    ;; A blank followed by indentation may be a loose item or code block.
    ;; Neither is a safe split point for this first editing interface.
    (when (save-excursion
            (skip-chars-forward " \t\n")
            (and (< (point) (point-max)) (> (current-indentation) 0)))
      (dolist (node nodes) (setf (plist-get node :safe) nil)))
    (dolist (node stack) (setf (plist-get node :end) (point)))
    (nreverse nodes)))

(defun md-syntax-blocks ()
  "Return conservative editable source blocks in buffer order.
Extend the read-only node interface without changing `md-syntax-nodes'.
Nodes are fresh plists with :type, :begin, :end, :heading, :parent and
:safe.  Heading ranges include their subtree; unordered `item' and `task'
ranges include safely recognizable continuation lines and child items.
:parent is a list parent's start position, or the containing heading's
start position.  :heading is a heading node as in `md-syntax-nodes'.
Opaque nodes, unsupported containers and ambiguous list items have a nil
:safe value.  Never use their boundaries for structural editing.
Narrowed or rendered source is rejected, rather than clipped."
  (when (buffer-narrowed-p) (user-error "Block editing rejects narrowed source"))
  (let ((legacy (md-syntax-nodes))
        nodes headings)
    (save-excursion
      (goto-char (point-min))
      (when-let* ((front (car legacy))
                  ((eq (plist-get front :type) 'front-matter)))
        (push (list :type 'opaque :begin (point)
                    :end (plist-get front :end) :safe nil :heading nil :parent nil) nodes)
        (goto-char (plist-get front :end)))
      (while (< (point) (point-max))
        (let* ((line (md-syntax--flow-line))
               (type (plist-get line :type)))
          (pcase type
            ('blank (forward-line 1))
            ('fence
             (let* ((delimiter (plist-get line :delimiter))
                    (regexp (format "^ \\{0,3\\}%c\\{%d,\\}[ \t]*$"
                                    (aref delimiter 0) (length delimiter))))
               (forward-line 1)
               (when (re-search-forward regexp nil 'move) (forward-line 1))
               (setf (plist-get line :end) (point)
                     (plist-get line :safe) nil)
               (push line nodes)))
            ((or 'item 'task)
             (if (>= (plist-get line :indent) 4)
                 (progn
                   (setf (plist-get line :type) 'opaque
                         (plist-get line :safe) nil)
                   (push line nodes)
                   (forward-line 1))
               (setq nodes (append (reverse (md-syntax--flow-list)) nodes))))
            ('heading
             (unless (md-syntax--past-comment-line)
               (setf (plist-get line :safe) nil))
             (push line nodes))
            (_
             (if (eq (plist-get line :reason) 'code)
                 (forward-line 1)
               (unless (md-syntax--past-comment-line)
                 (setf (plist-get line :safe) nil)))
             (when (and (eq type 'opaque)
                        (string-prefix-p "<!--" (string-trim-left
                                                 (plist-get line :text))))
               (goto-char (plist-get line :begin))
               (search-forward "-->" nil 'move)
               (forward-line 1))
             (when (and (eq type 'opaque)
                        (eq (plist-get line :reason) 'container))
               ;; Raw HTML is deliberately opaque to EOF.  Its container
               ;; lifetime cannot safely be inferred by this small parser.
               (when (string-prefix-p "<" (string-trim-left
                                           (plist-get line :text)))
                 (goto-char (point-max)))
               ;; Never promote apparent blocks inside an unknown container.
               (while (and (< (point) (point-max))
                           (not (looking-at-p "^[ \t]*$")))
                 (forward-line 1)))
             (when (eq type 'paragraph)
               (while (and (< (point) (point-max))
                           (eq (plist-get (md-syntax--flow-line) :type)
                               'paragraph))
                 (unless (md-syntax--past-comment-line)
                   (setf (plist-get line :safe) nil)))
               ;; Setext and table continuation lines invalidate the paragraph.
               (when (and (< (point) (point-max))
                          (eq (plist-get (md-syntax--flow-line) :type) 'opaque))
                 (setf (plist-get line :safe) nil)))
             (when (eq type 'opaque) (setf (plist-get line :safe) nil))
             (setf (plist-get line :end) (point))
             (push line nodes)))))
      (setq nodes (nreverse nodes))
      (dolist (node nodes)
        (when (eq (plist-get node :type) 'heading)
          (while (and headings (>= (plist-get (car headings) :level)
                                   (plist-get node :level)))
            (let ((closed (pop headings)))
              (setf (plist-get closed :end) (plist-get node :begin)))))
        (setf (plist-get node :heading) (car headings))
        (unless (plist-get node :parent)
          (setf (plist-get node :parent) (plist-get (car headings) :begin)))
        (when (eq (plist-get node :type) 'heading) (push node headings)))
      (dolist (node headings) (setf (plist-get node :end) (point-max)))
      ;; A container with an unsafe descendant cannot be moved as a whole.
      (let ((by-position (make-hash-table :test #'eql)))
        (dolist (node nodes) (puthash (plist-get node :begin) node by-position))
        (dolist (node nodes)
          (unless (plist-get node :safe)
            (let ((parent (gethash (plist-get node :parent) by-position)))
              (while parent
                (setf (plist-get parent :safe) nil)
                (setq parent (gethash (plist-get parent :parent) by-position)))))))
      nodes)))

(defun md-syntax-link-spans (&optional nodes)
  "Return the inline spans of optional NODES in which a link is a link.
Add to those of `md-syntax-active-spans' the text of quotations,
numbered lists, tables and indented paragraphs, which are no blocks to
edit but are text to read.  Raw HTML and code stay out."
  (md-syntax-active-spans nodes t))

(defun md-syntax-active-spans (&optional nodes containers)
  "Return structurally active inline spans for optional precomputed NODES.
Parse inline syntax within each leaf's source extent, never across block
boundaries or inside fences, indented code and opaque containers.
With CONTAINERS, include the text of containers other than raw HTML."
  (let ((nodes (or nodes (md-syntax-blocks))) spans)
    (while nodes
      (let* ((node (pop nodes)) (type (plist-get node :type))
             (begin (plist-get node :begin))
             (end (min (plist-get node :end)
                       (or (plist-get (car nodes) :begin) (point-max)))))
        (when (memq type '(heading paragraph item task))
          ;; Where a list item with a code block, a quotation or a loose
          ;; paragraph ends is not known, but its first line is.
          (when (or (eq type 'heading)
                    (and (memq type '(item task)) (not (plist-get node :safe))))
            (setq end (min end (+ begin (length (plist-get node :text)) 1))))
          (dolist (span (md-syntax-inline-spans begin end))
            (push span spans)))
        (when (and containers (eq (plist-get node :reason) 'container)
                   (not (string-prefix-p
                         "<" (string-trim-left (plist-get node :text)))))
          (dolist (span (md-syntax-inline-spans begin end))
            (push span spans)))))
    (nreverse spans)))

(defun md-syntax-block-ids (&optional nodes)
  "Return the active identity comments of the source in buffer order.
Reuse NODES from a current call to `md-syntax-blocks' when available.
Each entry is (BEGIN END ID), where BEGIN is the space before the comment.
Comments in code, other comments and opaque containers are not active.
Reject narrowed and rendered source, as `md-syntax-blocks' does."
  (when (save-excursion
          (goto-char (point-min))
          (search-forward " <!-- md-block:mb-" nil t))
    (let ((case-fold-search nil))
      (cl-loop
       for (node next) on (or nodes (md-syntax-blocks))
       for text = (plist-get node :text)
       when (and (memq (plist-get node :type) '(heading paragraph item task))
                 (string-match md-syntax-block-id-regexp text))
       append
       (let ((begin (+ (plist-get node :begin) (match-beginning 0)))
             ;; The closing " -->" is outside the regexp's ID group.
             (end (+ (plist-get node :begin) (match-end 1) 4))
             (id (match-string-no-properties 1 text)))
         ;; NEXT bounds NODE's own inline text.
         (when (seq-some (lambda (span)
                           (and (<= (car span) begin) (< begin (cdr span))))
                         (md-syntax-active-spans
                          (if next (list node next) (list node))))
           (list (list begin end id))))))))

(defun md-syntax-block-at (&optional position)
  "Return the innermost source block at POSITION, defaulting to point.
A heading selected on its own line still covers its complete subtree."
  (let ((position (or position (point))) found)
    (dolist (node (md-syntax-blocks))
      (when (and (<= (plist-get node :begin) position)
                 (< position (plist-get node :end)))
        (setq found node)))
    found))

;;;; Wiki links

(defconst md-syntax-wiki-regexp "\\[\\[\\(\\(?:[^]\n]\\|\\][^]\n]\\)+\\)\\]\\]"
  "Match a wiki link on one line, capturing its content.")

(defun md-syntax-wiki-parts (content)
  "Split wiki link CONTENT into (NAME FRAGMENT LABEL).
FRAGMENT follows the first number sign and LABEL the first bar, which a
table escapes.  Either is nil if absent.  NAME is empty for this note."
  (let* ((bar (string-search "|" content))
         (path (if bar (string-remove-suffix "\\" (substring content 0 bar)) content))
         (hash (string-search "#" path)))
    (list (string-trim (substring path 0 hash))
          (and hash (string-trim (substring path (1+ hash))))
          (and bar (string-trim (substring content (1+ bar)))))))

(defun md-syntax-wiki-label (content)
  "Return the text a reader sees for wiki link CONTENT."
  (pcase-let ((`(,name ,fragment ,label) (md-syntax-wiki-parts content)))
    (cond ((not (string-empty-p (or label ""))) label)
          ((not (string-empty-p (or fragment "")))
           (if (string-empty-p name) fragment (concat name " > " fragment)))
          (t name))))

(defun md-syntax-unlink-names (text)
  "Replace each wiki link in TEXT with its label."
  (if (string-search "[[" text)
      (replace-regexp-in-string
       md-syntax-wiki-regexp
       (lambda (link) (md-syntax-wiki-label (substring link 2 -2))) text t t)
    text))

(defun md-syntax--paragraph-end ()
  "Return the end of the paragraph containing point."
  (save-excursion
    (if (re-search-forward "\n[ \t>]*$" nil t) (match-beginning 0) (point-max))))

(defun md-syntax--skip-run (run limit)
  "Move past the next backtick or dollar RUN of the same length before LIMIT.
Return nil and leave point alone if there is none."
  (let ((from (point)) (regexp (format "[%c]+" (aref run 0))) closed)
    (while (and (not closed) (re-search-forward regexp limit t))
      (setq closed (= (length run) (- (match-end 0) (match-beginning 0)))))
    (or closed (progn (goto-char from) nil))))

(defun md-syntax--track-lists (state)
  "Advance STATE to the line at point and return non-nil if it is code.
STATE is (LINE COLUMNS BLANK CODE): the next line to read, the content
columns of the open list items from the innermost, and whether the line
before was blank or indented code.  Text in a list item is indented from
its content, so four columns alone do not make code.  Reading each line
once keeps long outlines fast."
  (let ((stop (pos-bol)))
    (save-excursion
      (goto-char (car state))
      (pcase-let ((`(,_ ,columns ,blank ,code) state))
        (while (and (<= (point) stop) (not (eobp)))
          (if (looking-at-p "[ \t]*$")
              (setq blank t)
            (let* ((indent (md-syntax--indentation))
                   (item (looking-at "[ \t]*\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]+"))
                   (end (match-end 0)))
              ;; Other text right below an item continues it lazily.
              (when (or item blank)
                (while (and columns (< indent (car columns))) (pop columns)))
              (setq code (and (or blank code)
                              (>= (- indent (or (car columns) 0)) 4))
                    blank nil)
              (when (and item (< (- indent (or (car columns) 0)) 4))
                (let ((tab-width 4))
                  (push (save-excursion (goto-char end) (current-column)) columns)))))
          (forward-line 1))
        (setcar state (max (car state) (point)))
        (setcdr state (list columns blank code))
        code))))

(defun md-syntax--skip-literal ()
  "Move past the literal text whose opening the last search matched."
  (let ((token (match-string 0)) (begin (match-beginning 0)))
    (pcase (aref token 0)
      ((or ?` ?~ ?$)
       (let ((fence (and (>= (length token) 3) (/= (aref token 0) ?$)
                         (save-excursion
                           (goto-char begin)
                           (skip-chars-backward " \t>")
                           (or (bolp) (looking-back "^[ \t>]*\\(?:[-+*]\\|[0-9]+[.)]\\)"
                                                    (pos-bol))))
                         (not (and (eq (aref token 0) ?`)
                                   (search-forward "`" (pos-eol) t))))))
         (cond
          (fence
           (unless (re-search-forward (format "^[ \t>]*%c\\{%d,\\}[ \t]*$"
                                              (aref token 0) (length token))
                                      nil 'move)
             (goto-char (point-max))))
          ((eq (aref token 0) ?`)
           (goto-char (+ begin (length token)))
           (md-syntax--skip-run token (md-syntax--paragraph-end)))
          ((equal token "$$") (search-forward "$$" nil t))
          ((equal token "$")
           ;; A price is not math: no space inside, no digit after.
           (when (looking-at "[^$ \t\n]\\(?:[^$\n]*[^$ \t\n]\\)?\\$\\(?:[^0-9]\\|$\\)")
             (goto-char (1+ (save-excursion (search-forward "$")
                                            (match-beginning 0)))))))))
      (?<
       (cond
        ((save-excursion (goto-char begin) (skip-chars-backward " ") (bolp))
         ;; An HTML block ends at a blank line, a comment only when closed.
         (if (equal token "<!--")
             (search-forward "-->" nil 'move)
           (goto-char (md-syntax--paragraph-end))))
        ((equal token "<!--")
         (search-forward "-->" (md-syntax--paragraph-end) t)))))))

(defun md-syntax-wiki-links ()
  "Return the wiki links of the source after its front matter, in order.
Each is (CONTENT BEGIN END EMBED), where BEGIN skips the exclamation mark
of an EMBED.  Unlike block links, these also count in tables, quotes and
any list.  Code, math, HTML blocks and closed comments never hold links.
The results recorded from Obsidian are in test/wiki-links/contexts.json."
  (save-excursion
    (save-match-data
      (goto-char (point-min))
      (when (search-forward "[[" nil t)
        (goto-char (point-min))
        (goto-char (or (md-syntax--front-matter-end) (point-min)))
        (let ((regexp (concat "\\\\[[:punct:]]\\|`+\\|~~~+\\|\\$\\$?\\|<!--"
                              "\\|^ \\{0,3\\}</?[[:alpha:]]"
                              "\\|\\(!?\\)" md-syntax-wiki-regexp))
              (lists (list (point) nil t nil))
              links)
          (while (re-search-forward regexp nil t)
            (cond
             ((match-beginning 2)
              (let ((content (match-string-no-properties 2))
                    (begin (match-end 1)) (end (match-end 0))
                    (embed (< (match-beginning 1) (match-end 1))))
                (unless (md-syntax--track-lists lists)
                  (push (list content begin end embed) links))
                (goto-char end)))
             ((eq (char-after (match-beginning 0)) ?\\))
             ((memq (char-after (match-beginning 0)) '(?` ?~ ?$ ?<))
              (let ((line (pos-bol)))
                (save-match-data (md-syntax--track-lists lists))
                (md-syntax--skip-literal)
                ;; Fenced text is not part of any list outside it.
                (when (and (> (pos-bol) line) (> (pos-bol) (car lists)))
                  (setcar lists (pos-bol)))))
             (t (goto-char (md-syntax--paragraph-end)))))
          (nreverse links))))))

(defun md-syntax-bar-p (text)
  "Return non-nil if TEXT has a bar outside its wiki links.
Such a bar may start a table; the one before a label does not."
  (string-search "|" (if (string-search "[[" text)
                         (replace-regexp-in-string md-syntax-wiki-regexp "" text t t)
                       text)))

(provide 'md-syntax)

;;; md-syntax.el ends here
