;;; md-view.el --- Embed live note views in rendered Markdown -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; A complete top-level md-view fence in a workspace note becomes one
;; source-preserving anchor.  Results live on display overlays, never in
;; Markdown.  Redisplay hooks schedule work; they do not query the index.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'text-property-search)
(require 'md-view-query)
(require 'url-util)
(require 'md-render-media)
(require 'md-render-table)

(defface md-view-heading
  '((((background dark)) :foreground "#92d9d2" :weight bold)
    (t :foreground "#226465" :weight bold))
  "Title and column headings of an embedded view."
  :group 'md-block)

(defface md-view-stripe
  '((((background dark)) :background "#26303d")
    (t :background "#e8eef1"))
  "Alternate table rows and board headers."
  :group 'md-block)

(defface md-view-total
  '((t :inherit shadow :slant italic))
  "Totals below the columns of an embedded view."
  :group 'md-block)

(defvar-local md-view--sites nil)
(defvar-local md-view--model nil)
(defvar-local md-view--timer nil)
(defvar-local md-view--session nil)
(defvar-local md-view--root nil)
(defvar-local md-view--context nil)
(defvar-local md-view--declarations nil)
(defvar-local md-view--loaded nil)

(defvar-keymap md-view--map
  "RET" #'md-view-open
  "o" #'md-view-visit
  "e" #'md-view-edit
  "r" #'md-view-refresh
  "<mouse-1>" #'md-view--click)

(defun md-view--fences ()
  "Return complete standalone view fences, last first, in Markdown source."
  (let ((case-fold-search nil) sites)
    (save-excursion
      (dolist (node (md-syntax-blocks))
        (when (and (eq (plist-get node :type) 'fence)
                   (string-match "\\`\\(`\\{3,\\}\\) *md-view *\\'"
                                 (plist-get node :text)))
          (let ((start (plist-get node :begin))
                (end (plist-get node :end))
                (length (length (match-string 1 (plist-get node :text)))))
            (goto-char start)
            (forward-line 1)
            (let ((body (point)))
              (when (re-search-forward (format "^`\\{%d,\\} *$" length) end t)
                (when (= (min (point-max) (1+ (match-end 0))) end)
                  (push (list start (match-end 0)
                              (buffer-substring-no-properties body (match-beginning 0)))
                        sites))))))))
    sites))

(defun md-view--entries (file)
  "Return the headings of the current source in reverse if FILE holds concepts."
  (when (equal (md-block--file file)
               (expand-file-name md-store-concept-file (md-block--root)))
    (let* ((nodes (md-syntax-blocks))
           (blocks (md-property-source-blocks
                    nodes (and nodes (md-syntax-active-spans nodes)))))
      (cl-loop for node in nodes
               for block = (and (eq (plist-get node :type) 'heading)
                                (seq-find (lambda (b) (eql (plist-get b :position)
                                                           (plist-get node :begin)))
                                          blocks))
               when block
               collect (append (list :level (plist-get node :level)) block) into found
               finally return (nreverse found)))))

(defun md-view--entry-at (entries position)
  "Return the innermost concept of ENTRIES containing POSITION, or nil.
Headings without an identity belong to the concept above them."
  (cl-loop with level = 7
           for entry in entries
           when (and (< (plist-get entry :position) position)
                     (< (plist-get entry :level) level))
           if (plist-get entry :id) return entry
           else do (setq level (plist-get entry :level))))

;;;###autoload
(defun md-view-insert (name)
  "Insert a reference to a saved view NAME on a blank source line."
  (interactive
   (list (let ((views (md-database--read-views)))
           (unless views (user-error "Save a database view with V first"))
           (completing-read "Embed view: "
                            (mapcar (lambda (v) (plist-get v :name)) views) nil t))))
  (unless (and (derived-mode-p 'md-mode) (not (bound-and-true-p md-render-view-mode))
               (not (buffer-narrowed-p)) (bolp) (eolp))
    (user-error "Use an empty line in an unnarrowed Markdown source note"))
  (md-block--file buffer-file-name)
  (unless (md-database--view-name-p name) (user-error "Choose a named view"))
  (md-database--choose-view name)
  (let ((start (point)))
    (atomic-change-group
      (insert "```md-view\nview: " name "\n```")
      (unless (assq start (md-view--fences))
        (user-error "Cannot embed a view inside another block")))))

(defun md-view-prepare-render (file)
  "Replace valid view fences in FILE by inert, reversible reading anchors.
Return non-nil when there are anchors to activate after rendering.
In the concept file, each anchor also keeps the entry it belongs to."
  (when (and file (not (file-remote-p file))
             (condition-case nil (md-block--file file) (user-error nil)))
    (let* ((sites (md-view--fences))
           (entries (and sites (md-view--entries file))))
      (save-excursion
        (pcase-dolist (`(,start ,end ,body) sites)
          (let ((entry (md-view--entry-at entries start))
                (source (buffer-substring-no-properties start end)))
            (goto-char start)
            (delete-region start end)
            (insert (propertize "▤" 'md-render-source source 'md-render-frozen t
                                'md-view-query body 'md-view-entry entry
                                'rear-nonsticky t)))))
      (and sites t))))

;;;; Presentation

(defun md-view--clean (value)
  "Return VALUE as plain, single-line preview text."
  (replace-regexp-in-string "[[:cntrl:]]" " " (substring-no-properties value)))

(defun md-view--extent (text)
  "Return the frame columns needed for TEXT, including scaled separators."
  (let ((window (md-align-window))
        (columns (string-width text)))
    (if window
        (max columns (ceiling (md-align-pixels text window) (md-align-unit window)))
      columns)))

(defun md-view--fit (text width &optional end face)
  "Fit TEXT to WIDTH cells, optionally padding to column END with FACE.
Use absolute stops so fractional cell widths never accumulate across a row."
  (let* ((window (md-align-window))
         (text (md-view--clean text))
         (text (if face (propertize text 'face face) text))
         (text (if window
                   (md-align-fit text (* width (md-align-unit window)) window)
                 (truncate-string-to-width text width nil nil "…"))))
    (if end
        (let ((padding (if window (propertize " " 'display `(space :align-to ,end))
                         (make-string (max 0 (- width (string-width text))) ?\s))))
          (concat text (if face (propertize padding 'face face) padding)))
      text)))

(defun md-view--target (label row)
  "Associate LABEL with ROW for mouse navigation."
  (propertize label 'md-view-target row 'mouse-face 'highlight
              'help-echo (or (plist-get row :file) "Open group")))

(defun md-view--section-title (section)
  "Return the clickable heading line of SECTION, or nil outside groups."
  (when-let* ((title (plist-get section :title)))
    (md-view--target
     (concat (propertize (md-view--clean title) 'face 'md-view-heading)
             (propertize (format "   %d" (plist-get section :count)) 'face 'shadow))
     section)))

(defun md-view--sectioned (data body)
  "Join what BODY returns for the rows of DATA, or for each of its groups.
BODY takes a plist with :rows and :totals."
  (if-let* ((sections (plist-get data :sections)))
      (concat
       (mapconcat (lambda (section)
                    (string-join
                     (delete "" (delq nil (list (md-view--section-title section)
                                                (funcall body section))))
                     "\n"))
                  sections "\n\n")
       (when (> (plist-get data :more) 0)
         (propertize (format "\n+%d groups" (plist-get data :more)) 'face 'shadow))
       (let ((overall (funcall body (list :totals (plist-get data :totals)))))
         (unless (string-empty-p overall) (concat "\n\n" overall))))
    (funcall body data)))

(defun md-view--table (data width)
  "Render tabular DATA in WIDTH, keeping the first columns on narrow screens."
  (let* ((headers (plist-get data :headers))
         (n (min (length headers) (max 1 (/ width 10))))
         (gap "  ")
         (spacing (md-view--extent gap))
         (cell (max 3 (/ (- width (* spacing (1- n))) n)))
         (row-index 0))
    (cl-labels ((line (values &optional face)
                  (string-join
                   (cl-loop for v in values repeat n
                            for end from cell by (+ cell spacing)
                            collect (md-view--fit v cell end face))
                   gap))
                (body (part)
                  (string-join
                   (append
                    (mapcar
                     (lambda (row)
                       (let ((text (line (plist-get row :cells))))
                         (when (cl-oddp (cl-incf row-index))
                           (add-face-text-property 0 (length text) 'md-view-stripe t text))
                         (md-view--target text row)))
                     (plist-get part :rows))
                    (when-let* ((totals (plist-get part :totals)))
                      (list (line totals 'md-view-total))))
                   "\n")))
      (concat
       (line headers 'md-view-heading) "\n"
       (md-view--sectioned data #'body)
       (when (< n (length headers))
         (propertize (format "\n+%d columns · widen window" (- (length headers) n))
                     'face 'shadow))))))

(defun md-view--totals-line (data part width)
  "Return the totals of PART in one line of WIDTH, using the headers of DATA."
  (when-let* ((totals (plist-get part :totals)))
    (md-view--fit (string-join
                   (cl-loop for name in (plist-get data :headers)
                            for total in totals
                            unless (string-empty-p total) collect (concat name " " total))
                   "  ·  ")
                  width nil 'md-view-total)))

(defun md-view--list (data width)
  "Render list DATA in WIDTH."
  (md-view--sectioned
   data (lambda (part)
          (string-join
           (delq nil (list (and (plist-get part :rows) (md-view--list-rows part width))
                           (md-view--totals-line data part width)))
           "\n"))))

(defun md-view--list-rows (data width)
  "Render the rows of DATA as a list in WIDTH."
  (let* ((rows (plist-get data :rows))
         (bullet "• ")
         (indent (md-view--extent bullet))
         (gap "  ·  ")
         (spacing (md-view--extent gap))
         (fields (mapcar (lambda (row) (plist-get row :cells)) rows))
         ;; Keep the compact list when padding would crowd out a value.
         (sizes (when (cdar fields)
                  (apply #'cl-mapcar
                         (lambda (&rest values)
                           (cl-loop for v in values
                                    maximize (if (> (string-width v) width) (1+ width)
                                               (max 1 (md-view--extent v)))))
                         fields)))
         (align (and sizes (<= (+ indent (apply #'+ sizes)
                                  (* (1- (length sizes)) spacing))
                               width))))
    (mapconcat
     (lambda (row)
       (let* ((cells (plist-get row :cells))
              (line
               (if align
                   (string-join
                    (cl-loop for tail on cells for size in sizes
                             for end = (+ indent size) then (+ end spacing size)
                             collect (md-view--fit (car tail) size (and (cdr tail) end)))
                    gap)
                 (md-view--fit (string-join cells gap) (max 1 (- width indent))))))
         (md-view--target (concat bullet (string-trim-right line)) row)))
     rows "\n")))

(defun md-view--decode (name)
  "Return the file NAME with its URL escapes decoded."
  (decode-coding-string (url-unhex-string (encode-coding-string name 'utf-8)) 'utf-8))

(defun md-view--image (row width)
  "Return a picture for the card of ROW at most WIDTH cells wide, or nil.
Only show existing files of the workspace; never fetch anything."
  (when-let* (((display-images-p))
              (value (plist-get row :image))
              ((string-match (concat "\\`!?\\(?:\\[\\[\\([^][|#]+\\)[^][]*\\]\\]"
                                     "\\|\\[[^][]*\\](\\([^() ]+\\))\\|\\([^][()]+\\)\\)\\'")
                             value))
              (name (md-view--decode
                     (or (match-string 1 value) (match-string 2 value)
                         (match-string 3 value))))
              ((not (string-match-p "\\`[/~]\\|:" name)))
              (root (md-block--root))
              (file (seq-find (lambda (file)
                                (and (file-in-directory-p file root) (file-regular-p file)
                                     (md-render--displayable-image-p file)))
                              (list (expand-file-name name (file-name-directory
                                                            (plist-get row :file)))
                                    (expand-file-name name root)))))
    (ignore-errors
      (create-image file nil nil :ascent 'center :max-height 140
                    :max-width (* width (frame-char-width))))))

(defun md-view--card (row headers width end)
  "Return the lines of the card for ROW, WIDTH cells wide and up to column END.
Label all values but the first with HEADERS."
  (let ((cells (plist-get row :cells)))
    (mapcar
     (lambda (text) (md-view--target text row))
     (cons (md-view--fit (concat " " (car cells)) width end '(bold md-view-stripe))
           (cl-loop for name in (cdr headers) for value in (cdr cells)
                    unless (member value '("" "—"))
                    collect (md-view--fit (concat " " name "  " value) width end
                                          'md-view-stripe))))))

(defun md-view--card-rows (data headers width)
  "Render the rows of DATA with HEADERS as a grid of cards in WIDTH."
  (let* ((gap "  ") (spacing (md-view--extent gap))
         (n (max 1 (/ (+ width spacing) (+ 26 spacing))))
         (cell (- (/ (+ width spacing) n) spacing)))
    (mapconcat
     (lambda (rows)
       (let* ((ends (number-sequence cell (* n (+ cell spacing)) (+ cell spacing)))
              (images (mapcar (lambda (row) (md-view--image row cell)) rows))
              (cards (cl-loop for row in rows for end in ends
                              collect (md-view--card row headers cell end)))
              (height (apply #'max (mapcar #'length cards))))
         (string-join
          (append
           (when (delq nil (copy-sequence images))
             (list (string-join
                    (cl-loop for image in images for row in rows for end in ends
                             collect
                             (if (not image) (md-view--fit "" cell end 'md-view-stripe)
                               (md-view--target
                                (concat (propertize " " 'display image)
                                        (propertize " " 'face 'md-view-stripe
                                                    'display (list 'space :align-to end)))
                                row)))
                    gap)))
           (cl-loop for i below height
                    collect (string-join
                             (cl-loop for card in cards for end in ends
                                      collect (or (nth i card)
                                                  (md-view--fit "" cell end 'md-view-stripe)))
                             gap)))
          "\n")))
     (seq-partition (plist-get data :rows) n) "\n\n")))

(defun md-view--cards (data width)
  "Render DATA as cards in WIDTH."
  (md-view--sectioned
   data (lambda (part)
          (string-join
           (delete "" (list (md-view--card-rows part (plist-get data :headers) width)
                            (or (md-view--totals-line data part width) "")))
           "\n"))))

(defun md-view--board-text (data width)
  "Render board DATA as columns within WIDTH or stacks on narrow screens."
  (let* ((lanes (plist-get data :lanes))
         (stack (< width (* 16 (length lanes))))
         (gap "  ")
         (spacing (md-view--extent gap))
         (cell (if stack width (- (/ (+ width spacing) (length lanes)) spacing)))
         (step (if stack 0 (+ cell spacing)))
         (blocks
          (cl-loop for lane in lanes
                   for end from cell by step
                   collect
                   (cons
                    (md-view--fit (format "  %s  %s" (plist-get lane :title)
                                          (plist-get lane :count))
                                  cell end '(md-view-heading md-view-stripe))
                    (cl-loop for row in (plist-get lane :rows)
                             collect (md-view--target
                                      (md-view--fit
                                       (concat "  " (string-join (plist-get row :cells) " · "))
                                       cell end)
                                      row))))))
    (if stack
        (mapconcat (lambda (lines) (string-join lines "\n")) blocks "\n\n")
      (string-join
       (cl-loop for i below (apply #'max (mapcar #'length blocks))
                collect (string-join
                         (cl-loop for lines in blocks
                                  for end from cell by step
                                  collect (or (nth i lines) (md-view--fit "" cell end)))
                         gap))
       "\n"))))

(defun md-view--format (spec data width)
  "Format SPEC and DATA as an interactive preview of WIDTH cells."
  (let* ((type (plist-get spec :type))
         (name (plist-get (plist-get spec :rules) :name))
         (count (format "%d / %d" (plist-get data :shown) (plist-get data :total)))
         (name-limit (max 4 (- width (length count) 4))))
    (concat
     (propertize (truncate-string-to-width (md-view--clean name) name-limit nil nil "…")
                 'face 'md-view-heading)
     (propertize (concat "   " count) 'face 'shadow)
     "\n"
     (cond ((zerop (plist-get data :shown)) (propertize "No matches" 'face 'shadow))
           ((equal type "kanban") (md-view--board-text data width))
           ((equal type "list") (md-view--list data width))
           ((equal type "cards") (md-view--cards data width))
           (t (md-view--table data width)))
     "\n"
     (mapconcat (lambda (notice)
                  (concat (md-view--fit notice width nil 'warning) "\n"))
                (plist-get data :notices) "")
     (propertize "Open ↗" 'md-view-action 'open 'mouse-face 'highlight 'face 'link
                 'help-echo "RET: open the full view")
     "   "
     (propertize "Refresh" 'md-view-action 'refresh 'mouse-face 'highlight 'face 'link
                 'help-echo "r: refresh all views in this note")
     (when-let* ((notes (plist-get data :notes)) ((> width 32)))
       (propertize (format "   %s notes" notes) 'face 'shadow)))))

;;;; Viewport and snapshot lifetime

(defvar md-view--readers nil
  "Live reading buffers containing at least one embedded view.")

(defun md-view--width ()
  "Return the narrowest visible preview width in cells."
  (max 12 (- (or (cl-loop for window in (get-buffer-window-list (current-buffer) nil t)
                          minimize (window-body-width window))
                 80) 3)))

(defun md-view--show (site text)
  "Display TEXT on SITE without changing a buffer character."
  ;; Emacs ignores display properties nested inside a replacement string.
  ;; Put aligned rows in a before-string and keep the actions on the
  ;; anchor, so point, key bindings and click targets still refer to SITE.
  (let* ((label (propertize text 'keymap md-view--map))
         (split (and (text-property-not-all 0 (length label) 'display nil label)
                     (text-property-any 0 (length label) 'md-view-action 'open label))))
    (overlay-put site 'before-string (when split (substring label 0 split)))
    (overlay-put site 'display (if split (substring label split) label)))
  (overlay-put site 'md-view-width (md-view--width)))

(defun md-view--failure (site err)
  "Show ERR on SITE instead of stale data."
  (overlay-put site 'md-view-result nil)
  (overlay-put site 'md-view-failed t)
  (md-view--show site (propertize
                       (concat "View · " (md-view--clean (error-message-string err)))
                       'face 'warning)))

(defun md-view--context ()
  "Return the current note's properties and effective title."
  (let ((source (md-block--source)) (file buffer-file-name))
    (with-temp-buffer
      (insert source)
      (let ((fields (plist-get (md-store-front-matter) :fields)))
        (if (assoc "title" fields) fields
          (cons (cons "title" (md-store--heading file)) fields))))))

(defun md-view--host (entry)
  "Return what this stands for in the current note or its concept ENTRY."
  (let ((file (md-block--file buffer-file-name)))
    (list :file file :target (or (plist-get entry :id) file)
          :label (or (plist-get entry :label) (file-name-base file)))))

(defun md-view--resolve (body &optional entry)
  "Resolve identical BODY strings once per snapshot, including named views.
ENTRY is the concept that contains them, if any."
  (let ((key (cons body (plist-get entry :id))))
    (or (gethash key md-view--declarations)
        (let ((context
               (cond ((not (string-search "this." body)) nil)
                     (entry (cons (cons "title" (plist-get entry :label))
                                  (assoc-delete-all
                                   "title" (copy-sequence (plist-get entry :fields)))))
                     (t (or md-view--context
                            (setq md-view--context (md-view--context)))))))
          (puthash key (md-view--parse body context (md-view--host entry))
                   md-view--declarations)))))

(defun md-view--paint (site)
  "Resolve SITE in the active snapshot, insulating adjacent views from errors."
  (condition-case err
      (let* ((spec (overlay-get site 'md-view-spec))
             (data (or (overlay-get site 'md-view-result)
                       (md-view--query md-view--model spec))))
        (md-view--show site (md-view--format spec data (md-view--width)))
        (overlay-put site 'md-view-result data)
        (overlay-put site 'md-view-failed nil))
    (error (md-view--failure site err))))

(defun md-view--visible ()
  "Return only anchors in live window viewports."
  (let (visible)
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (dolist (site (overlays-in (window-start window) (window-end window t)))
        (when (overlay-get site 'md-view-body)
          (cl-pushnew site visible))))
    (sort visible (lambda (a b) (< (overlay-start a) (overlay-start b))))))

(defun md-view--ready (session sites warm)
  "Install the WARM snapshot for SITES still owned by SESSION."
  (when (and md-view--session (bound-and-true-p md-render-view-mode))
    ;; A save or a second render may have invalidated the request in flight.
    (if (not (eq session md-view--session))
        (md-view--schedule)
      (condition-case err
          (progn
            (setq md-view--model (md-view--model (md-store-sync (not warm)))
                  md-view--loaded t)
            (if noninteractive
                (dolist (site sites) (md-view--paint site))
              ;; The viewport can move while the index worker is running.
              (md-view--update nil nil)))
        (error (dolist (site sites) (md-view--failure site err)))))))

(defun md-view--expire ()
  "Invalidate this buffer's snapshot and detach all previously resolved data."
  (setq md-view--model nil md-view--session (list (current-buffer))
        md-view--declarations (make-hash-table :test #'equal))
  (let ((loading (propertize "View · …" 'face 'shadow)))
    (dolist (site md-view--sites)
      (overlay-put site 'md-view-spec nil)
      (overlay-put site 'md-view-result nil)
      (overlay-put site 'md-view-failed nil)
      (overlay-put site 'before-string nil)
      (overlay-put site 'display loading))))

(defun md-view--update (beg end &optional full)
  "Resolve sites from BEG to END or all visible sites when BEG is nil.
FULL requests a new inventory rather than reusing the current index."
  (let ((sites (if beg
                   (seq-filter (lambda (ov) (overlay-get ov 'md-view-body))
                               (overlays-in beg end))
                 (md-view--visible)))
        (width (md-view--width))
        (deadline (unless (or noninteractive beg) (+ (float-time) 0.015)))
        pending)
    (when (or full
              (and md-view--model
                   (let ((store (md-view--model-store md-view--model)))
                     (or (not (eq store md-store--current))
                         (/= (md-store-generation store)
                             (md-view--model-generation md-view--model))))))
      (md-view--expire))
    (while sites
      (let ((site (pop sites)))
        (unless (or (overlay-get site 'md-view-failed)
                    (and (overlay-get site 'md-view-result)
                         (equal width (overlay-get site 'md-view-width))))
          (condition-case err
              (progn
                (unless (and (equal md-view--root (md-block--root))
                             (md-block--file buffer-file-name))
                  (user-error "Workspace changed; reopen the note"))
                (unless (overlay-get site 'md-view-spec)
                  (overlay-put site 'md-view-spec
                               (md-view--resolve (overlay-get site 'md-view-body)
                                                 (overlay-get site 'md-view-entry))))
                (if md-view--model (md-view--paint site) (push site pending)))
            (error (md-view--failure site err)))
          ;; Yield between queries.  Recompute the viewport on the next
          ;; pass: a table can displace the anchors that followed it.
          (when (and sites deadline (> (float-time) deadline))
            (setq sites nil)
            (unless (or pending md-view--timer)
              (setq md-view--timer
                    (run-at-time 0.02 nil #'md-view--idle (current-buffer) t)))))))
    (when pending
      (let ((session md-view--session))
        (condition-case err
            (if (and (not full) md-view--loaded
                     (not (md-store--matching md-view--root (md-store--cache))))
                (user-error "Index closed; press r to refresh")
              (md-store-request (lambda (warm) (md-view--ready session pending warm))
                                (not full)))
          (error (dolist (site pending) (md-view--failure site err))))))))

(defun md-view--idle (buffer &optional continued)
  "Update live reading BUFFER after redisplay or resume a CONTINUED pass."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq md-view--timer nil)
      (when (and (eq buffer (car md-view--session)) (bound-and-true-p md-render-view-mode)
                 (not (md-store-pending-p)))
        (if (and continued (or (input-pending-p) (not (current-idle-time))))
            (md-view--schedule)
          (md-view--update nil nil))))))

(defun md-view--schedule (&rest _ignored)
  "Coalesce scroll and size notifications without doing I/O."
  (when (and md-view--session (not noninteractive) (not md-view--timer))
    (setq md-view--timer (run-with-idle-timer 0.09 nil #'md-view--idle (current-buffer)))))

(defun md-view--rescale ()
  "Refit visible rows after a change of font or scale, keeping the results."
  (dolist (site md-view--sites)
    (overlay-put site 'md-view-width nil))
  (md-view--schedule))

(defun md-view--invalidate (file)
  "Schedule a fresh projection after a note or catalog change at FILE."
  (dolist (reader md-view--readers)
    (when (buffer-live-p reader)
      (with-current-buffer reader
        (when (and md-view--root (string-prefix-p md-view--root file))
          (md-view--expire)
          (md-view--schedule))))))

(defun md-view-stop ()
  "Cancel only this reading session's work and remove its display overlays."
  (when (eq (car md-view--session) (current-buffer))
    (when (timerp md-view--timer) (cancel-timer md-view--timer))
    (mapc #'delete-overlay md-view--sites))
  (setq md-view--timer nil md-view--model nil md-view--sites nil
        md-view--context nil md-view--declarations nil md-view--loaded nil
        md-view--session nil md-view--root nil
        md-view--readers (delq (current-buffer) md-view--readers))
  (unless md-view--readers
    (remove-hook 'md-store-changed-hook #'md-view--invalidate))
  (remove-hook 'window-scroll-functions #'md-view--schedule t)
  (remove-hook 'text-scale-mode-hook #'md-view--rescale t)
  (remove-hook 'buffer-face-mode-hook #'md-view--rescale t)
  (remove-hook 'window-configuration-change-hook #'md-view--schedule t)
  (remove-hook 'kill-buffer-hook #'md-view-stop t)
  (remove-hook 'change-major-mode-hook #'md-view-stop t))

(defun md-view-start ()
  "Find render anchors and arrange deferred, viewport-local display."
  (md-view-stop)
  (setq md-view--root (md-block--root))
  (save-excursion
    (goto-char (point-min))
    (while-let ((match (text-property-search-forward 'md-view-query)))
      (let ((site (make-overlay (prop-match-beginning match) (prop-match-end match))))
        (overlay-put site 'md-view-body (prop-match-value match))
        (overlay-put site 'md-view-entry
                     (get-text-property (prop-match-beginning match) 'md-view-entry))
        (overlay-put site 'keymap md-view--map)
        (overlay-put site 'help-echo "RET: open view   o: visit row   e: edit   r: refresh")
        (push site md-view--sites))))
  (setq md-view--sites (nreverse md-view--sites))
  (md-view--expire)
  (cl-pushnew (current-buffer) md-view--readers)
  (add-hook 'md-store-changed-hook #'md-view--invalidate)
  (add-hook 'kill-buffer-hook #'md-view-stop nil t)
  (add-hook 'change-major-mode-hook #'md-view-stop nil t)
  (add-hook 'window-scroll-functions #'md-view--schedule nil t)
  (add-hook 'text-scale-mode-hook #'md-view--rescale nil t)
  (add-hook 'buffer-face-mode-hook #'md-view--rescale nil t)
  (add-hook 'window-configuration-change-hook #'md-view--schedule nil t)
  (md-view--schedule))

;;;; Actions

(defun md-view--at-point ()
  "Return the preview at point or report that it is unavailable."
  (or (seq-find (lambda (ov) (overlay-get ov 'md-view-body)) (overlays-at (point)))
      (user-error "No embedded view at point")))

(defun md-view-refresh ()
  "Refresh embedded views in this note, including external disk changes."
  (interactive)
  (unless md-view--sites (user-error "No embedded views"))
  (md-view--update (and noninteractive (point-min)) (point-max) t))

(defun md-view--open (site &optional group)
  "Open the full database projection for SITE, optionally drilling into GROUP."
  (let* ((spec (or (overlay-get site 'md-view-spec) (user-error "View not ready")))
         (rules (plist-get spec :rules))
         (derive (md-view--deriver spec))
         (root (md-block--root)))
    (unless (equal root md-view--root) (user-error "Workspace changed"))
    (if (equal (plist-get spec :type) "kanban")
        (progn
          (unless (require 'textui-tiles nil t) (user-error "Kanban needs TextUI tiles"))
          (md-kanban-open (aref (plist-get rules :summary) 0) rules (plist-get spec :scope)
                          derive))
      (let ((buffer (generate-new-buffer "*MD View*")))
        (pop-to-buffer-same-window buffer)
        (md-database-mode)
        (setq-local md-block-directory root default-directory root
                    md-database--scope (plist-get spec :scope)
                    md-database--derive derive)
        (md-database--apply-view rules)
        (setq md-database--view (plist-get spec :base)
              md-database--detail group)
        (md-database-refresh t)))))

(defun md-view-open ()
  "Open the full database or board behind the preview at point."
  (interactive)
  (md-view--open (md-view--at-point)))

(defun md-view--visit (site row)
  "Visit ROW from SITE, checking the original note's digest."
  (if-let* ((file (plist-get row :file)))
      (md-notes--visit file (plist-get row :digest)
                       (when (plist-get row :position) (max 1 (plist-get row :position))))
    (md-view--open site (plist-get row :group))))

(defun md-view--choose-row (site prompt)
  "Select an actual result from SITE using PROMPT."
  (let* ((data (overlay-get site 'md-view-result))
         (rows (or (plist-get data :rows)
                   (cl-loop for lane in (plist-get data :lanes)
                            append (plist-get lane :rows))))
         (choices (cl-loop for row in rows for n from 1
                           collect (cons (format "%d  %s" n (car (plist-get row :cells)))
                                         row))))
    (unless choices (user-error "No preview rows"))
    (cdr (assoc (completing-read prompt choices nil t) choices))))

(defun md-view-visit ()
  "Choose a displayed note or group from the view at point."
  (interactive)
  (let ((site (md-view--at-point)))
    (md-view--visit site (md-view--choose-row site "Open: "))))

(defun md-view-edit (remove)
  "Edit a displayed source row, or REMOVE a local field with a prefix."
  (interactive "P")
  (let* ((site (md-view--at-point))
         (snapshot md-view--model)
         (row (plist-get (md-view--choose-row site "Edit row: ") :source-row)))
    (unless row (user-error "Open a group before editing its members"))
    (unless (and snapshot (eq snapshot md-view--model) (equal (md-block--root) md-view--root))
      (user-error "Preview changed; refresh first"))
    (md-store-check (md-view--model-store snapshot) (md-view--model-generation snapshot))
    (md-database-edit-row row remove)
    (when md-view--sites
      (md-view--expire)
      (md-view--update (and noninteractive (point-min)) (point-max)))))

(defun md-view--click (event)
  "Follow a displayed row or action in mouse EVENT."
  (interactive "e")
  (let* ((pos (event-end event)) (hit (posn-string pos)))
    (select-window (posn-window pos))
    (when (integer-or-marker-p (posn-point pos)) (goto-char (posn-point pos)))
    (let ((site (md-view--at-point)))
      (cond
       ((and hit (eq (get-text-property (cdr hit) 'md-view-action (car hit)) 'refresh))
        (md-view-refresh))
       ((and hit (get-text-property (cdr hit) 'md-view-target (car hit)))
        (md-view--visit site (get-text-property (cdr hit) 'md-view-target (car hit))))
       (t (md-view--open site))))))

(provide 'md-view)
;;; md-view.el ends here
