;;; md-graph-atlas.el --- Semantic zoom for the Markdown graph -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; The global view has a separate buffer and history.  Topics are real
;; hierarchical tags, not guessed classifications.  Note and block arrows
;; are resolved links, not similarities.  Only the current viewport is laid
;; out, with an equivalent list of clickable objects on every display.

;;; Code:

(require 'cl-lib)
(require 'md-graph)
(require 'md-syntax)
(require 'md-store-map)
(require 'seq)
(require 'subr-x)

(defun md-graph--atlas-limit ()
  "Return the number of concepts fitting the current window."
  (md-graph--slots (min 1200 (- (window-body-width nil t) (* 5 (frame-char-width))))))

(defun md-graph--topics (limit)
  "Show up to LIMIT topics, including untagged notes."
  (pcase-let* ((`(,total ,tags)
                (md-store-map-topics md-graph--store md-graph--offset limit))
               (rows
                (cl-loop for (tag count) in tags
                         for parent = (and tag (string-match "/[^/]+\\'" tag)
                                           (substring tag 0 (match-beginning 0)))
                         collect (list :type 'topic :topic (or tag 'untagged)
                                       :key (or tag 'untagged)
                                       :title (if tag (concat "#" tag) "Untagged")
                                       :count count :caption (format "%d notes" count)
                                       :peers (when parent (list parent))))))
    (list :total total :rows rows :title "Topics" :legend "Child to parent tag")))

(defun md-graph--topic-name (topic)
  "Return the readable name of TOPIC."
  (cond ((eq topic 'untagged) "Untagged")
        (topic (concat "#" topic))
        (t "All notes")))

(defun md-graph--notes (limit)
  "Read LIMIT note concepts and their induced subgraph."
  (let* ((notes (md-store-map-notes md-graph--store md-graph--topic
                                    md-graph--offset limit))
         (files (mapcar (lambda (row) (plist-get row :file)) notes)))
    (list :total (if md-graph--topic
                     (md-graph--cached
                      (list 'count md-graph--topic)
                      (lambda () (md-store-map-topic-count md-graph--store md-graph--topic)))
                   md-graph--count)
          :title (md-graph--topic-name md-graph--topic)
          :legend "Links between visible notes"
          :rows
          (cl-loop for row in notes
                   for file = (plist-get row :file)
                   for links = (md-store-map-outgoing md-graph--store file files t)
                   collect (append row
                                   (list :type 'note :key file :links links
                                         :caption (file-relative-name file default-directory)
                                         :peers (delete-dups (mapcar #'cadr links))))))))

(defun md-graph--block-caption (text)
  "Use link labels in TEXT even when the index truncated the address."
  (replace-regexp-in-string
   "\\[\\([^]\n]+\\)\\](md-block:[^)]*\\(?:)\\(?: <!-- md-embed -->\\)?\\|\\'\\)"
   "\\1" text))

(defun md-graph--blocks (limit)
  "Read LIMIT block concepts and the targets of their direct links."
  (let ((note (or (md-store-map-note md-graph--store md-graph--focus)
                  (user-error "Note absent from graph"))))
    (pcase-let ((`(,total ,blocks) (md-store-map-blocks md-graph--store md-graph--focus
                                                        md-graph--offset limit)))
      (list :total total :title (plist-get note :title)
            :legend "Outline and block links on this page   ·   counts include other notes"
            :rows
            (cl-loop for row in blocks
                     for links = (plist-get row :links)
                     for peers = (cl-loop for (_ path dest) in links
                                          when (and dest (equal path md-graph--focus))
                                          collect dest)
                     collect
                     (append
                      (list :type 'block :file md-graph--focus
                            :title (md-graph--block-caption (plist-get row :title))
                            :digest (plist-get note :digest)
                            :key (plist-get row :position)
                            :caption (format "L%d   %s     %d in   %d out"
                                             (plist-get row :line) (plist-get row :kind)
                                             (plist-get row :in) (length links))
                            :peers (delete-dups peers))
                      row))))))

(defun md-graph--network-model (limit)
  "Read LIMIT connections with both endpoints in the current snapshot."
  (let* ((model (md-store-map-connections md-graph--store md-graph--filters
                                          md-graph--offset limit))
         (center (plist-get model :center))
         (nodes (when center (list (cons (plist-get center :key) center))))
         (names (make-hash-table :test #'equal))
         links)
    (dolist (row (plist-get model :rows))
      (dolist (block (list (plist-get row :from) (plist-get row :to)))
        (let ((key (plist-get block :key)))
          (unless (assoc key nodes) (push (cons key block) nodes))))
      (push (list (plist-get (plist-get row :from) :key)
                  (plist-get (plist-get row :to) :key)
                  (md-graph--relation-name (plist-get row :kind)
                                           (plist-get row :context)))
            links))
    ;; Display labels never participate in node identity.  Disambiguate
    ;; repeated labels on both the diagram and its corresponding list.
    (dolist (node nodes)
      (let ((label (md-graph--block-caption (plist-get (cdr node) :title))))
        (when (string-empty-p label) (setq label "Untitled"))
        (setf (plist-get (cdr node) :title) label)
        (cl-incf (gethash label names 0))))
    (let* ((objects (cl-loop for (key . block) in (nreverse nodes)
                             for title = (plist-get block :title)
                             for i from ?A
                             collect (list key (if (> (gethash title names) 1)
                                                   (format "%c · %s" i title)
                                                 title)
                                           block)))
           (concepts (if center (list objects (nreverse links))
                       (md-graph--rank-concepts objects (nreverse links)))))
      (cons :concepts (cons concepts model)))))

(defun md-graph--network-button (block objects)
  "Insert a source button for BLOCK among visible OBJECTS."
  (let* ((object (assoc (plist-get block :key) objects))
         (title (cadr object))
         (item (nth 2 object))
         (path (file-relative-name (plist-get item :file) default-directory)))
    (insert-text-button (truncate-string-to-width title 32 nil nil "…")
                        'md-graph-item item 'action #'md-graph--select-button
                        'help-echo (plist-get item :title)
                        'follow-link t 'face 'font-lock-function-name-face)
    (insert (propertize (format "  %s:%d" path (plist-get item :line)) 'face 'shadow))))

(defun md-graph--network-render (model width)
  "Draw the block network MODEL and its link list at optional WIDTH."
  (let* ((concepts (plist-get model :concepts))
         (objects (car concepts))
         (center (plist-get model :center))
         (rows (plist-get model :rows)))
    (insert "\n  " (propertize "Block graph" 'face '(:inherit bold :height 1.25)))
    (when center
      (insert "    ")
      (md-graph--network-button center objects))
    (when rows
      (insert (propertize (format "    %d blocks   ·   links %d–%d%s"
                                  (length objects) (1+ md-graph--offset)
                                  (+ md-graph--offset (length rows))
                                  (if (plist-get model :more) "  …" ""))
                          'face 'shadow)))
    (insert "\n  " (propertize "Click to open source   ·   M-x md-act to focus a block"
                               'face 'shadow)
            "\n\n")
    (when (and width objects) (md-graph--concept-map concepts width))
    (insert "\n")
    (cond
     ((plist-get model :unavailable)
      (insert "  Block unavailable or changed. Choose All block links or reopen from source.\n"))
     ((not rows)
      (insert "  No resolved block references or embeds. File links belong to the note graph.\n"))
     (t
      (cl-loop for edge in rows
               for (_ _ relation) in (cadr concepts)
               do (insert "  ")
               (md-graph--network-button (plist-get edge :from) objects)
               (insert (propertize (format "   %s   " (pcase relation
                                                         ('embeds "embeds")
                                                         ('references "cites")
                                                         (_ relation)))
                                   'face 'shadow))
               (md-graph--network-button (plist-get edge :to) objects)
               (insert "\n"))))))

(defun md-graph--network (anchor)
  "Show block links at ANCHOR, or all links for nil, retaining atlas history."
  (if (derived-mode-p 'md-global-graph-mode)
      (md-graph--go (list 'network nil nil 1 anchor 0))
    (md-graph--start "*MD Block Graph*" #'md-global-graph-mode 'network nil :anchor anchor)))

;;;###autoload
(defun md-notes-block-graph ()
  "Explore block references and embeds across the Markdown workspace."
  (interactive)
  (md-graph--network nil))

;;;###autoload
(defun md-graph-focus-block ()
  "Explore incoming and outgoing links of the block at point.
Use a graph entry or a Markdown source block.  Never allocate an ID."
  (interactive)
  (let ((item
         (cond
          ((derived-mode-p 'md-graph-mode)
           (md-graph--check)
           (let ((row (or (get-text-property (point) 'md-graph-item)
                          (get-text-property (point) 'md-graph-link)
                          (and md-graph--scene (memq md-graph--level '(blocks network))
                               (get-text-property (point) 'md-graph-canvas)
                               (md-graph--choose-node "Focus block: " #'consp)))))
             (when (eq (plist-get row :type) 'block) row)))
          ((and (derived-mode-p 'md-mode) buffer-file-name
                (not (bound-and-true-p md-render-view-mode)) (not (buffer-narrowed-p))
                (not (save-excursion (beginning-of-line) (looking-at-p "[ \t]*$"))))
           (let ((node (md-syntax-block-at
                        (if (and (eobp) (not (bolp))) (1- (point)) (point)))))
             (when (memq (plist-get node :type) '(heading paragraph item task))
               (list :file (md-block--file buffer-file-name)
                     :position (plist-get node :begin)
                     :digest (secure-hash 'sha256 (md-block--source)))))))))
    (unless item (user-error "Choose a graph block or a block in widened Markdown source"))
    (md-graph--network
     (if-let* ((id (plist-get item :id)))
         (list :id id)
       (list :file (plist-get item :file) :position (plist-get item :position)
             :digest (plist-get item :digest))))))

(defun md-graph--atlas-model (limit)
  "Project the current zoom level into LIMIT concepts."
  (pcase md-graph--level
    ('network (md-graph--network-model limit))
    ('topics (md-graph--topics limit))
    ('notes (md-graph--notes limit))
    ('blocks (md-graph--blocks limit))))

(defun md-graph--topic-label (row rows)
  "Show the leaf of ROW unless it needs a parent to distinguish it in ROWS."
  (let* ((path (plist-get row :topic))
         (parts (when (stringp path) (reverse (split-string path "/"))))
         (leaf (car parts))
         (duplicate (and (cdr parts)
                         (cl-loop for other in rows
                                  for tag = (plist-get other :topic)
                                  thereis (and (not (eq other row)) (stringp tag)
                                               (equal leaf (car (last (split-string tag "/"))))))))
         (name (cond (duplicate (concat "#" (cadr parts) "/" leaf))
                     (leaf (concat "#" leaf))
                     (t "Untagged"))))
    (format "%s · %d" name (plist-get row :count))))

(defun md-graph--atlas-concepts (rows)
  "Build a concept map of ROWS from active links and explicit hierarchy."
  (let (objects links)
    (dolist (row rows)
      (let* ((key (plist-get row :key))
             (title (plist-get row :title))
             (label (if (eq md-graph--level 'topics)
                        (md-graph--topic-label row rows)
                      title)))
        (push (list key label row) objects)
        (pcase md-graph--level
          ('topics
           (dolist (parent (plist-get row :peers))
             (push (list key parent 'under) links)))
          ('notes
           (dolist (link (plist-get row :links))
             (push (list key (cadr link) (md-graph--relation link)) links)))
          ('blocks
           (when-let* ((parent (plist-get row :parent)))
             (push (list parent key 'contains) links))
           (dolist (link (plist-get row :links))
             (when (and (nth 2 link) (equal (cadr link) md-graph--focus))
               (push (list key (nth 2 link) (md-graph--relation link)) links)))))))
    (md-graph--rank-concepts (nreverse objects) (nreverse links))))

(defun md-graph--rank-concepts (objects links)
  "Order OBJECTS by visible degree without modifying LINKS."
  ;; Prefer a visible hub, not whichever filename sorts first.
  (let ((degree (make-hash-table :test #'equal)))
    (dolist (edge links)
      (when (and (assoc (car edge) objects) (assoc (cadr edge) objects))
        (cl-incf (gethash (car edge) degree 0))
        (cl-incf (gethash (cadr edge) degree 0))
        (pcase (nth 2 edge)
          ('under (cl-decf (gethash (car edge) degree) (length objects)))
          ('contains (cl-decf (gethash (cadr edge) degree) (length objects))))))
    (list (cl-stable-sort objects #'>
                          :key (lambda (o) (gethash (car o) degree 0)))
          links)))

(defun md-graph--atlas-render (model width)
  "Display MODEL with an optional diagram at WIDTH."
  (if (eq md-graph--level 'network)
      (md-graph--network-render model width)
    (md-graph--atlas-list model width)))

(defun md-graph--atlas-list (model width)
  "Render a topic, note or outline MODEL at optional WIDTH."
  (let ((rows (plist-get model :rows)))
    (insert "\n  " (propertize (plist-get model :title) 'face '(:inherit bold :height 1.25))
            (propertize (format "     %d %s   ·   %d notes in workspace"
                                (plist-get model :total) md-graph--level md-graph--count)
                        'face 'shadow)
            (propertize (md-graph--page-info) 'face 'shadow)
            "\n  " (propertize (plist-get model :legend) 'face 'shadow)
            (if (and width rows) (propertize "   ·   Drag to arrange" 'face 'shadow) "")
            "\n\n")
    (when (and rows width) (md-graph--concept-map (md-graph--atlas-concepts rows) width))
    (insert "\n")
    (unless rows (insert "  Nothing indexed at this level.\n"))
    (dolist (item rows)
      (insert "  ")
      (insert-text-button (if (string-empty-p (plist-get item :title)) "Untitled"
                            (plist-get item :title))
                          'md-graph-item item 'action #'md-graph--select-button
                          'follow-link t 'face 'font-lock-function-name-face)
      (insert (propertize (concat "    " (plist-get item :caption)) 'face 'shadow))
      (when (and (eq md-graph--level 'blocks) (plist-get item :links))
        (insert "    ")
        (insert-text-button "Follow link" 'md-graph-link item 'face 'link
                            'action #'md-graph--follow-button 'follow-link t))
      (insert "\n"))))

(defun md-graph--follow-button (button)
  "Follow a reference attached to BUTTON."
  (md-graph-follow-block-link (button-get button 'md-graph-link)))

(defun md-graph-follow-block-link (&optional item)
  "Follow a resolved link on block ITEM, or the block at point."
  (interactive)
  (md-graph--check)
  (let* ((row (or item (get-text-property (point) 'md-graph-item)
                  (get-text-property (point) 'md-graph-link)))
         (links (or (plist-get row :links) (user-error "No outbound link here")))
         (choices (cl-loop for link in links for i from 1
                           collect (cons (format "%d  %s   %s" i (nth 3 link)
                                                 (file-relative-name (cadr link)
                                                                     default-directory))
                                         link)))
         (link (if (cdr choices)
                   (cdr (assoc (completing-read "Target: " choices nil t) choices))
                 (car links)))
         (file (cadr link)))
    (md-graph--check)
    (let ((note (or (md-store-map-note md-graph--store file)
                    (user-error "Target no longer available"))))
      (md-notes--visit file (plist-get note :digest) (nth 2 link)))))

(defun md-graph-zoom-in (&optional item)
  "Explore ITEM or the object at point one level deeper."
  (interactive)
  (md-graph--check)
  (let ((row (or item (get-text-property (point) 'md-graph-item))))
    (pcase (plist-get row :type)
      ('topic (md-graph--go (list 'notes (plist-get row :topic) nil 1 nil 0)))
      ('note (md-graph--go (list 'blocks md-graph--topic (plist-get row :file) 1 nil 0)))
      ('block (md-notes--visit (plist-get row :file)
                               (plist-get row :digest) (plist-get row :position)))
      (_ (user-error "Choose a topic, note or block")))))

(defun md-graph-all-notes ()
  "Browse all notes, including isolated and untagged files."
  (interactive)
  (md-graph--go '(notes nil nil 1 nil 0)))

(defun md-graph-zoom-out ()
  "Return to the enclosing level, preserving its page where possible."
  (interactive)
  (let* ((level (pcase md-graph--level
                  ('blocks 'notes) ('notes 'topics)
                  (_ (user-error "Already at the top level"))))
         (topic (when (eq level 'notes) md-graph--topic))
         (previous (seq-find (lambda (state)
                               (and (eq level (car state)) (equal topic (cadr state))))
                             md-graph--history)))
    (md-graph--go (or previous (list level topic nil 1 nil 0)))))

(defun md-graph-local ()
  "Open the selected note's local graph, keeping the global buffer."
  (interactive)
  (md-graph--check)
  (let ((file (or (plist-get (get-text-property (point) 'md-graph-item) :file)
                  md-graph--focus (user-error "Choose a note first"))))
    (md-graph--start "*MD Graph*" #'md-graph-mode 'local file)))

(define-derived-mode md-global-graph-mode md-graph-mode "MD Atlas"
  "Zoom from topics into notes and individual blocks."
  (setq-local header-line-format
              '(:eval (if (eq md-graph--level 'network)
                          "  Block graph    ·    RET Open   b Back   g Refresh   M-x md-act"
                        "  Global graph    ·    Topics   /   Notes   /   Blocks       M-x md-act"))))

;;;###autoload
(defun md-notes-global-graph ()
  "Open the global graph for the current Markdown workspace."
  (interactive)
  (if (and (derived-mode-p 'md-global-graph-mode) (eq md-graph--level 'network))
      (md-graph--go '(topics nil nil 1 nil 0))
    (md-graph--start "*MD Global Graph*" #'md-global-graph-mode 'topics nil)))

(provide 'md-graph-atlas)
;;; md-graph-atlas.el ends here
