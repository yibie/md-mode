;;; md-embed.el --- Show live excerpts of linked blocks -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A standalone block link with an explicit comment remains a normal
;; Markdown link.  Mark only structurally valid sites before rendering.
;; The visual backlink worker resolves their bodies in the same snapshot.
;; The referenced text is rendered as Markdown, with its children, but its
;; own embeds and cards are not expanded, nothing is fetched and no code
;; in it is run.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-block)

;; The backlink worker loads this file in a bare Emacs, so the renderer
;; is loaded only when an embed is painted.
(defvar md-render-wiki-links)
(defvar md-render-embed-function)
(defvar md-render-card-function)
(declare-function md-render-replace-markup "md-render")

(declare-function md-backlinks--visit "md-backlinks" (hit))
(declare-function md-block-refresh-backlinks "md-backlinks" ())

(defconst md-embed--marker " <!-- md-embed -->")
(defconst md-embed--regexp
  (concat "\\`\\[[^][\n]+\\](md-block:\\(" md-block--id-regexp "\\))"
          (regexp-quote md-embed--marker)
          ;; The link may be a block with an ID of its own.
          "\\(?: <!-- md-block:" md-block--id-regexp " -->\\)?[ \t]*\\'"))

(defface md-embed-rule
  '((t :inherit font-lock-constant-face))
  "Rule beside the text of a referenced block."
  :group 'md-block)

(defface md-embed-origin
  '((t :inherit shadow :height 0.9))
  "Source attribution for a referenced block."
  :group 'md-block)

(defun md-embed--item-offset (node)
  "Return the text offset of the list item NODE when it is one line.
The line may be followed by nested items, not by more of its own text."
  (let ((offset (plist-get node :content-column))
        (text (plist-get node :text)))
    (and (<= offset (length text))
         (save-excursion
           (goto-char (plist-get node :begin))
           (forward-line 1)
           (or (>= (point) (plist-get node :end))
               (looking-at-p "[ \t]*\\(?:$\\|\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]\\)")))
         offset)))

(defun md-embed--source-sites (&optional nodes)
  "Find standalone embeds as (ID START MARKER END), reusing NODES.
One is a paragraph of its own or the whole text of a list item."
  (let ((case-fold-search nil))
    (save-excursion
      (goto-char (point-min))
      (when (search-forward md-embed--marker nil t)
        (cl-loop for node in (or nodes (md-syntax-blocks))
                 for text = (plist-get node :text)
                 for offset = (pcase (plist-get node :type)
                                ('paragraph
                                 (and (<= (plist-get node :end)
                                          (+ (plist-get node :begin)
                                             (length text) 1))
                                      0))
                                ('item (md-embed--item-offset node)))
                 for start = (and offset (+ (plist-get node :begin) offset))
                 when (and offset
                           (plist-get node :safe)
                           (string-match md-embed--regexp
                                         (substring text offset)))
                 collect (list (match-string 1 (substring text offset)) start
                               (+ start (match-end 1) 1)
                               (+ (plist-get node :begin) (length text))))))))

(defun md-embed-positions (nodes)
  "Return the source offsets of confirmed embed links in NODES."
  (mapcar #'cadr (md-embed--source-sites nodes)))

(defun md-embed-prepare-render ()
  "Mark the suffix of each confirmed embed before link markup is removed."
  (pcase-dolist (`(,id ,_ ,marker ,end) (md-embed--source-sites))
    (add-text-properties marker end (list 'md-embed-id id 'display ""))))

(defun md-embed--rendered-sites ()
  "Return (ID START END COLUMN) for sites after markup replacement.
COLUMN is where the text of the line starts, past a list marker."
  (save-excursion
    (let ((pos (point-min)) sites)
      (while (setq pos (text-property-not-all pos (point-max) 'md-embed-id nil))
        (goto-char pos)
        (push (list (get-text-property pos 'md-embed-id)
                    (previous-single-property-change
                     pos 'md-render-url nil (pos-bol))
                    (pos-eol)
                    (or (plist-get (get-text-property
                                    (pos-bol) 'md-render-line-context)
                                   :column)
                        0))
              sites)
        (setq pos (pos-eol)))
      (nreverse sites))))

(defun md-embed--ids ()
  "Collect requested targets from either view, without looking at other notes."
  (save-match-data
    (save-restriction
      (widen)
      (delete-dups
       (mapcar #'car (if (bound-and-true-p md-render-view-mode)
                         (md-embed--rendered-sites)
                       (md-embed--source-sites)))))))

(defun md-embed-plain-text (text)
  "Keep link labels in TEXT, without block addresses or embed markers."
  (md-syntax-unlink-names
   (replace-regexp-in-string
    (concat "\\[\\([^]\n]+\\)\\](md-block:" md-block--id-regexp ")"
            "\\(?:" (regexp-quote md-embed--marker) "\\)?")
    "\\1" text t)))

(defalias 'md-embed--plain #'md-embed-plain-text)

(defconst md-embed--lines 40
  "How many lines of a block an embed shows at most.
An embed is one overlay string, and Emacs cannot scroll inside a string
taller than its window, so the limit stays below a usual window height.")

(defun md-embed--excerpt (entries lines chars)
  "Return (TEXT . MORE) for the first block of ordered ENTRIES.
TEXT is its source, with its descendants when it is a heading or a list
item, cut after LINES lines or CHARS characters.  Only identity suffixes
the source parser confirmed are stripped.  MORE is non-nil when the
block goes on."
  (let* ((entry (car entries))
         (node (plist-get entry :node))
         (source (plist-get entry :source))
         (limit (1- (plist-get node :end)))
         (pos (1- (plist-get node :begin)))
         (end (min limit (+ pos chars)))
         (count 0) (line pos) parts)
    (while (and (< count lines) (< line end)
                (setq line (string-search "\n" source line)))
      (cl-incf line)
      (when (= (cl-incf count) lines) (setq end (min end line))))
    (cl-loop for item in entries
             for child = (plist-get item :node)
             for start = (1- (plist-get child :begin))
             while (< start end)
             when (plist-get item :id) do
             (let ((text (plist-get child :text)))
               (when (string-match md-syntax-block-id-regexp text)
                 (push (substring source pos (min end (+ start (match-beginning 0)))) parts)
                 (setq pos (min end (+ start (match-end 1) 4))))))
    (push (substring source pos end) parts)
    (cons (string-trim-right (apply #'concat (nreverse parts)))
          (< end limit))))

(defun md-embed--snapshot (entries)
  "Extract the first block of ordered ENTRIES for an embed.
Return its plain text, limited to twelve lines, and its Markdown,
limited to `md-embed--lines' lines."
  (pcase-let* ((entry (car entries))
               (node (plist-get entry :node))
               (`(,text . ,more) (md-embed--excerpt entries 12 2400))
               (`(,markdown . ,cut)
                (md-embed--excerpt entries md-embed--lines
                                   (* 200 md-embed--lines))))
    (list :id (plist-get entry :id) :position (plist-get node :begin)
          :heading (or (plist-get (plist-get node :heading) :title) "")
          :text (concat (string-trim-right (md-embed--plain text))
                        (if more " …" ""))
          :markdown (string-replace md-embed--marker "" markdown)
          :cut cut)))

(defvar md-embed--rendered (make-hash-table :test #'equal)
  "Rendered text of embedded blocks by their Markdown and note.")

(defun md-embed--indent-columns (columns)
  "Move the columns that spaces in the current buffer align to by COLUMNS."
  (let ((pos (point-min)))
    (while (< pos (point-max))
      (let ((next (next-single-property-change pos 'display nil (point-max))))
        (pcase (get-text-property pos 'display)
          (`(space :align-to (,column . width))
           (put-text-property
            pos next 'display
            `(space :align-to (,(+ column columns) . width)))))
        (setq pos next)))))

(defun md-embed--render (markdown file)
  "Return MARKDOWN of the note FILE as Rendered view displays it.
Its embeds and cards stay as written and nothing is fetched."
  (require 'md-render)
  (let ((key (cons markdown file)))
    (or (gethash key md-embed--rendered)
        (progn
          (when (> (hash-table-count md-embed--rendered) 200)
            (clrhash md-embed--rendered))
          (puthash
           key
           (with-temp-buffer
             (insert markdown)
             (setq default-directory (file-name-directory file))
             (let ((md-render-wiki-links file)
                   (md-render-embed-function nil)
                   (md-render-card-function nil))
               (md-render-replace-markup :force t))
             (md-embed--indent-columns 3)
             (buffer-string))
           md-embed--rendered)))))

(defun md-embed--body (block column)
  "Return the text of an embed for the resolved BLOCK from COLUMN."
  (or (when-let* ((markdown (plist-get block :markdown))
                  ((not (string-empty-p markdown))))
        (condition-case nil
            (concat (with-temp-buffer
                      (insert (md-embed--render
                               markdown
                               (expand-file-name (plist-get block :name)
                                                 (md-block--root))))
                      (md-embed--indent-columns column)
                      (buffer-string))
                    (and (plist-get block :cut)
                         (propertize "\n…" 'face 'shadow)))
          (error nil)))
      (plist-get block :text)))

(defun md-embed--card (block column)
  "Format a resolved BLOCK or an explicit error without selecting a fallback.
Each line starts at COLUMN, under the text of a list item."
  (let ((rule (concat (and (> column 0)
                           (propertize " " 'display
                                       `(space :align-to (,column . width))))
                      (propertize "│" 'face 'md-embed-rule)
                      (propertize " " 'display
                                  `(space :align-to (,(+ column 3) . width))))))
    (if (not (consp block))
        (concat rule (propertize (if (eq block 'duplicate)
                                     "Duplicate block ID" "Missing block ID")
                                 'face 'warning)
                (propertize (substitute-command-keys
                             "   ·   \\[embark-act]")
                            'face 'shadow))
      (let* ((name (file-name-sans-extension (plist-get block :name)))
             (heading (plist-get block :heading))
             (caption (concat "↗  " name
                              (unless (string-empty-p heading)
                                (concat "   ·   " heading)))))
        (concat rule
                (replace-regexp-in-string "\n" (concat "\n" rule)
                                          (md-embed--body block column) t t)
                "\n" rule (propertize caption 'face 'md-embed-origin))))))

(defun md-embed--visit (overlay)
  "Visit the source of OVERLAY, refusing unresolved or stale references."
  (let ((block (overlay-get overlay 'md-embed-block)))
    (unless (consp block)
      (user-error (substitute-command-keys
                   "Unresolved embed; refresh with \\[md-block-refresh-backlinks]")))
    (md-backlinks--visit block)))

(defun md-embed-at-point ()
  "Return the overlay of the rendered embed on the line at point, or nil.
The link that the embed replaces is not shown, so point is never in it."
  (cl-find-if (lambda (o) (overlay-get o 'md-embed-id))
              (overlays-in (pos-bol) (min (point-max) (1+ (pos-eol))))))

;;;###autoload
(defun md-block-visit-embed ()
  "Visit the source of the rendered block at point."
  (interactive)
  (if-let* ((overlay (md-embed-at-point)))
      (md-embed--visit overlay)
    (user-error "No rendered embed at point")))

(defun md-embed--click (event)
  "Visit the embedded block clicked in EVENT."
  (interactive "e")
  (let* ((pos (event-start event))
         (text (car (posn-string pos))))
    (select-window (posn-window pos))
    (when-let* ((overlay (and text (get-text-property 0 'md-embed-overlay text)))
                ((eq (overlay-buffer overlay) (current-buffer))))
      (md-embed--visit overlay))))

(defvar-keymap md-embed--map
  :doc "Actions on a read-only block embed."
  "RET" #'md-block-visit-embed
  "<mouse-1>" #'md-embed--click)

(defun md-embed--paint (blocks)
  "Return overlays for the rendered sites using cached BLOCKS."
  (when (and blocks (bound-and-true-p md-render-view-mode))
    (save-restriction
      (widen)
      (cl-loop for (id start end column) in (md-embed--rendered-sites)
               for block = (gethash id blocks 'unscanned)
               unless (eq block 'unscanned) collect
               (let ((o (make-overlay start end))
                     (text (md-embed--card block column)))
                 (add-text-properties
                  0 (length text)
                  (list 'md-embed-overlay o 'keymap md-embed--map
                        'help-echo (if (consp block) (plist-get block :name)
                                     "Unresolved block reference"))
                  text)
                 (overlay-put o 'md-embed-id id)
                 (overlay-put o 'md-embed-block block)
                 (overlay-put o 'keymap md-embed--map)
                 ;; The body holds bullets, aligned gaps and pictures,
                 ;; which show in a string after the link but not in one
                 ;; displayed in its place.
                 (overlay-put o 'display "")
                 (overlay-put o 'md-embed-card text)
                 (overlay-put o 'md-embed-column column)
                 (overlay-put o 'after-string text)
                 o)))))

;;;###autoload
(defun md-block-insert-embed ()
  "Insert a persistent block reference on an empty paragraph.
Use visual backlinks and rendered view to see the read-only excerpt."
  (interactive)
  (md-block--editable)
  (unless (and (= (pos-bol) (pos-eol))
               (let ((position (point))
                     (text (buffer-substring-no-properties (point-min) (point-max))))
                 (with-temp-buffer
                   (insert text)
                   (goto-char position)
                   (insert "[block](md-block:mb-" (make-string 32 ?0) ")"
                           md-embed--marker)
                   (cl-find position (md-embed--source-sites) :key #'cadr))))
    (user-error "Choose an empty, separate paragraph outside code"))
  (atomic-change-group
    (md-block-insert-link)
    (insert md-embed--marker))
  (if (bound-and-true-p md-block-backlinks-mode)
      (md-block-refresh-backlinks)
    (message (substitute-command-keys
              "Use \\[md-block-backlinks-mode] and \\[md-mode-toggle-markup] to preview the embedded block"))))

(defun md-embed--site-p (position)
  "Return non-nil when the line at POSITION would be a confirmed embed."
  (save-excursion
    (goto-char position)
    (cl-find-if (lambda (site) (<= (pos-bol) (cadr site) (pos-eol)))
                (md-embed--source-sites))))

;;;###autoload
(defun md-block-toggle-embed ()
  "Turn the block link on this line into an embed, or an embed into a link.
An embed shows the block with its children in Rendered view.  Only a
link that is a paragraph of its own or the whole text of a list item
can become one."
  (interactive)
  (pcase-let ((`(,_ ,end ,marker) (md-embed--link-site)))
    (if marker
        (progn (delete-region end marker)
               (message "Now a link to the block"))
      (save-excursion (goto-char end) (insert md-embed--marker))
      (message "Now an embed; it shows in Rendered view")))
  (when (bound-and-true-p md-block-backlinks-mode)
    (md-block-refresh-backlinks)))

(defun md-embed--link-site ()
  "Return (ID END MARKER) for the block link that is this whole line.
END is where the link ends and MARKER where its embed marker ends, or
nil for a plain link.  Signal a user error for any other line."
  (md-block--editable)
  (save-excursion
    (goto-char (pos-bol))
    (unless (re-search-forward
             (concat "\\[[^][\n]+\\](md-block:\\(" md-block--id-regexp "\\))")
             (pos-eol) t)
      (user-error "No block link on this line"))
    (let* ((id (match-string-no-properties 1))
           (end (point))
           (marker (and (looking-at-p (regexp-quote md-embed--marker))
                        (+ end (length md-embed--marker))))
           (text (buffer-substring-no-properties (point-min) (point-max))))
      (unless (with-temp-buffer
                (insert text)
                (goto-char end)
                (unless marker (insert md-embed--marker))
                (md-embed--site-p end))
        (user-error "Only a block link that is a whole paragraph or \
list item can do this"))
      (list id end marker))))

(defun md-embed--children (id)
  "Return the source below the first line of the block ID, or nil.
Block IDs are left out and the text starts at column zero."
  (md-block-resolve id)
  (let* ((entries
          (cl-loop for (file . source) in (md-block--documents (list id))
                   thereis (cl-member id (md-block--entries file source)
                                      :key (lambda (entry)
                                             (plist-get entry :id))
                                      :test #'equal)))
         (text (car (md-embed--excerpt entries most-positive-fixnum
                                       most-positive-fixnum)))
         (rest (and (string-search "\n" text)
                    (string-trim (substring text (string-search "\n" text))
                                 "\n+"))))
    (when (and rest (not (string-empty-p rest)))
      (with-temp-buffer
        (insert rest)
        (let ((indent most-positive-fixnum))
          (goto-char (point-min))
          (while (not (eobp))
            (unless (looking-at-p "[ \t]*$")
              (setq indent (min indent (current-indentation))))
            (forward-line 1))
          (indent-rigidly (point-min) (point-max) (- indent)))
        (buffer-string)))))

;;;###autoload
(defun md-block-copy-children ()
  "Copy what is below the block linked on this line to below the link.
The copy is separate text without block IDs.  The link stays, and an
embed becomes a plain link so its children do not show twice."
  (interactive)
  (pcase-let* ((`(,id ,end ,marker) (md-embed--link-site))
               (children (or (md-embed--children id)
                             (user-error "The block has nothing below it")))
               (column (save-excursion
                         (goto-char (pos-bol))
                         (and (looking-at "[ \t]*\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]+")
                              (- (match-end 0) (point))))))
    (atomic-change-group
      (save-excursion
        (goto-char end)
        (when marker (delete-region end marker))
        (goto-char (pos-eol))
        (insert (if column "\n" "\n\n")
                (with-temp-buffer
                  (insert children)
                  (let ((indent-tabs-mode nil))
                    (indent-rigidly (point-min) (point-max) (or column 0)))
                  (buffer-string)))))
    (message "Copied what is below the block"))
  (when (bound-and-true-p md-block-backlinks-mode)
    (md-block-refresh-backlinks)))

(provide 'md-embed)
;;; md-embed.el ends here
