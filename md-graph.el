;;; md-graph.el --- Navigate the neighborhood of a Markdown note -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A directed, local view of active note and block references.  The diagram
;; is optional.  The complete keyboard list works on terminals and narrow
;; windows.  Refocusing traverses a snapshot; only refresh reads notes again.

;;; Code:

(require 'button)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'svg)
(require 'text-property-search)
(require 'md-notes)
(require 'md-store-map)
(require 'md-graph-layout)

(declare-function md-board-add-reference "md-board" (key &optional board))
(declare-function md-graph--atlas-model "md-graph-atlas" (limit))
(declare-function md-graph--atlas-render "md-graph-atlas" (model width))
(declare-function md-graph--atlas-limit "md-graph-atlas" ())
(declare-function md-graph-zoom-in "md-graph-atlas" (&optional item))
(declare-function md-notes-global-graph "md-graph-atlas" ())
(autoload 'md-notes-global-graph "md-graph-atlas" nil t)
(autoload 'md-notes-block-graph "md-graph-atlas" nil t)
(autoload 'md-graph-focus-block "md-graph-atlas" nil t)

(defcustom md-graph-page-size 50
  "Maximum number of direct neighbors printed per page."
  :type 'natnum :group 'md-block)

(defcustom md-graph-expansion-limit 300
  "Maximum distinct neighbors to explore on a multi-hop request.
One-hop views are paginated, never truncated by this setting."
  :type 'natnum :group 'md-block)

(defvar-local md-graph--store nil "Shared index for this view.")
(defvar-local md-graph--generation nil "Index revision used by the view.")
(defvar-local md-graph--count 0 "Number of indexed notes.")
(defvar-local md-graph--focus nil "File at the center of the graph.")
(defvar-local md-graph--history nil "Previous view locations.")
(defvar-local md-graph--scene nil "Visible concept map and its hit targets.")
(defvar-local md-graph--rendered-page nil "Active entry in the graph page cache.")

(defvar-keymap md-graph--canvas-map
  :doc "Mouse gestures scoped to the concept map image."
  "<down-mouse-1>" #'md-graph--press
  "<mouse-1>" #'md-graph--click)

(defvar-local md-graph--depth 1 "Maximum distance from the center.")
(defvar-local md-graph--filters nil "Local filters or a block network anchor.")
(defvar-local md-graph--offset 0 "Start of the visible page.")
(defvar-local md-graph--level 'local "Local, topics, notes, blocks or network.")
(defvar-local md-graph--topic nil "Active global community.")
(defvar-local md-graph--pages nil "Bounded cache of recently visited pages.")
(defvar-local md-graph--model nil "Visible page, also used for resizing.")
(defvar-local md-graph--geometry nil "Last rendered window dimensions.")

(defun md-graph--check ()
  "Require the same workspace revision as the visible graph."
  (md-store-check md-graph--store md-graph--generation))

(defun md-graph--location ()
  "Return the current navigation state, independent of display properties."
  (list md-graph--level md-graph--topic md-graph--focus md-graph--depth
        md-graph--filters md-graph--offset))

(defun md-graph--restore (state)
  "Restore the view location STATE."
  (pcase-setq `(,md-graph--level ,md-graph--topic ,md-graph--focus
                                 ,md-graph--depth ,md-graph--filters ,md-graph--offset) state))

(defun md-graph--neighbors (file offset limit)
  "Read LIMIT neighbors of FILE from OFFSET with the chosen filters."
  (md-store-map-neighbors md-graph--store file
                          (append (list :limit limit :offset offset) md-graph--filters)))

(defun md-graph--expand ()
  "Explore shortest paths breadth first, keeping one witness per note."
  (let* ((cap (max 1 md-graph-expansion-limit))
         (seen (make-hash-table :test #'equal))
         (frontier (list (list :file md-graph--focus)))
         (left cap) rows clipped)
    (puthash md-graph--focus t seen)
    (catch 'full
      (cl-loop for hop from 1 to md-graph--depth
               while frontier do
               (let (next)
                 (dolist (parent frontier)
                   (let* ((file (plist-get parent :file))
                          (page (md-graph--neighbors file 0 (1+ cap))))
                     (dolist (row (cadr page))
                       (let ((key (plist-get row :file)))
                         (unless (gethash key seen)
                           (when (zerop left)
                             (setq clipped t)
                             (throw 'full nil))
                           (puthash key t seen)
                           (cl-decf left)
                           (let ((item (append (list :hop hop :parent parent) row)))
                             (push item next)
                             (push item rows)))))
                     (when (> (car page) (1+ cap))
                       (setq clipped t)
                       (throw 'full nil))))
                 (setq frontier (nreverse next)))))
    (list :total (length rows) :rows (nreverse rows) :partial clipped)))

(defun md-graph--local-model (limit)
  "Read up to LIMIT local rows.  Reuse the bounded multi-hop result."
  (let* ((file md-graph--focus)
         (center (or (md-store-map-note md-graph--store file)
                     (user-error "Focused note missing; reopen from another note")))
         (data (if (= md-graph--depth 1)
                   (pcase-let ((`(,total ,rows)
                                (md-graph--neighbors file md-graph--offset limit)))
                     (list :total total :rows rows))
                 (let* ((key (list 'paths file md-graph--depth md-graph--filters
                                   md-graph-expansion-limit))
                        (paths (md-graph--cached key #'md-graph--expand)))
                   (list :total (plist-get paths :total)
                         :partial (plist-get paths :partial)
                         :rows (seq-take (nthcdr md-graph--offset
                                                 (plist-get paths :rows)) limit))))))
    (cons :center (cons center data))))

(defun md-graph--title (file)
  "Return the visible title for FILE in the current page."
  (let* ((row (if (equal file md-graph--focus) (plist-get md-graph--model :center)
                (cl-find file (plist-get md-graph--model :rows)
                         :key (lambda (item) (plist-get item :file)) :test #'equal)))
         (title (plist-get row :title)))
    (if (string-empty-p (or title "")) (file-name-base file) title)))

(defun md-graph--page-info ()
  "Describe the visible range when the current graph spans multiple pages."
  (let ((total (plist-get md-graph--model :total)))
    (if (or (> md-graph--offset 0) (> total (plist-get md-graph--model :limit)))
        (format "   ·   %d–%d of %d" (1+ md-graph--offset)
                (+ md-graph--offset (length (plist-get md-graph--model :rows))) total)
      "")))

(defun md-graph--height ()
  "Reserve space for the graph header and the first keyboard targets."
  (md-graph--clamp (- (window-body-height nil t) (* 9 (frame-char-height))) 192 680))

(defun md-graph--slots (width)
  "Bound concept count by WIDTH and the visible height."
  (md-graph--clamp (/ (* width (md-graph--height)) 29000) 4 18))

(defun md-graph--sample (rows limit)
  "Pick at most LIMIT neighbors from ROWS, keeping paths connected."
  (let ((seen (list md-graph--focus)) selected)
    (dolist (row (if (= md-graph--depth 1) rows (reverse rows)))
      (let (branch)
        (while (and row (not (member (plist-get row :file) seen)))
          (push row branch)
          (setq row (plist-get row :parent)))
        (when (<= (length branch) limit)
          (dolist (item branch)
            (push (plist-get item :file) seen)
            (push item selected)
            (cl-decf limit)))))
    (nreverse selected)))

(defun md-graph--relation (link)
  "Name LINK using an explicit field prefix or its indexed relationship."
  (md-graph--relation-name (nth 3 link) (nth 4 link)))

(defun md-graph--relation-name (kind excerpt)
  "Name a relationship of KIND using the field in EXCERPT if present."
  (if (and excerpt (string-match "\\`\\([[:alpha:]_][[:alnum:]_-]*\\):: +" excerpt))
      (match-string 1 excerpt)
    (pcase kind
      ("block" 'references)
      ("embed" 'embeds)
      (_ 'links))))

(defun md-graph--local-concepts (rows limit)
  "Return visible concepts and directed links for ROWS within LIMIT.
Use actual links among the selected notes rather than just tree edges."
  (let* ((sample (md-graph--sample rows (1- limit)))
         (objects (cons (list md-graph--focus (md-graph--title md-graph--focus)
                              md-graph--focus)
                        (cl-loop for row in sample for file = (plist-get row :file)
                                 collect (list file (plist-get row :title) file))))
         (files (mapcar #'car objects))
         (direction (plist-get md-graph--filters :direction))
         (kind (plist-get md-graph--filters :kind))
         (parents (when direction
                    (cl-loop for row in sample
                             collect (cons (plist-get row :file)
                                           (or (plist-get (plist-get row :parent) :file)
                                               md-graph--focus)))))
         edges)
    (dolist (file files)
      (dolist (link (md-store-map-outgoing md-graph--store file files t))
        (let ((to (cadr link)))
          (when (and (or (not kind) (equal (nth 3 link) (symbol-name kind)))
                     (pcase direction
                       ('out (equal file (cdr (assoc to parents))))
                       ('in (equal to (cdr (assoc file parents))))
                       (_ t)))
            (push (list file to (md-graph--relation link)) edges)))))
    (list objects (nreverse edges))))

(defun md-graph--concept-map (concepts width)
  "Insert CONCEPTS as a movable map at pixel WIDTH."
  (pcase-let* ((`(,objects ,edges) concepts)
               (han (seq-some (lambda (o) (string-match-p "\\cc" (cadr o))) objects))
               (terms (if han '((links . "链接") (references . "引用") (embeds . "嵌入")
                                (contains . "包含") (under . "属于"))
                        '((links . "links to") (references . "cites") (embeds . "embeds")
                          (contains . "contains") (under . "part of"))))
               (links (cl-loop for (a b label) in edges
                               collect (list a b (or (alist-get label terms) label)))))
    (setq md-graph--scene (md-graph--layout objects links width (md-graph--height)))
    (insert "  ")
    (let ((start (point)))
      (insert-image (svg-image (md-graph--picture md-graph--scene) :scale 1 :ascent 'center))
      (add-text-properties start (point)
                           (list 'md-graph-canvas t 'keymap md-graph--canvas-map
                                 'pointer 'hand 'help-echo "Click to explore · Drag to move")))
    (insert "\n")))


(defun md-graph--select (file)
  "Center FILE from the current index, keeping a history."
  (if (equal file md-graph--focus)
      (md-graph-open-center)
    (md-graph--go (list 'local nil file md-graph--depth md-graph--filters 0))))

(defun md-graph--activate (item)
  "Act on the graph object ITEM from a button or image."
  (md-graph--check)
  (if (stringp item) (md-graph--select item)
    (md-graph-zoom-in item)))

(defun md-graph--select-button (button)
  "Select the graph item represented by BUTTON."
  (md-graph--activate (or (button-get button 'md-graph-item)
                          (button-get button 'md-file))))

(defun md-graph--repaint ()
  "Update just the map image, including the cached copy for this page."
  (let* ((pos (text-property-any (point-min) (point-max) 'md-graph-canvas t))
         (image (svg-image (md-graph--picture md-graph--scene) :scale 1 :ascent 'center))
         (text (plist-get md-graph--rendered-page :text)))
    (with-silent-modifications
      (put-text-property pos (1+ pos) 'display image))
    (put-text-property (1- pos) pos 'display image text)))

;;;###autoload
(defun md-graph-reset-layout ()
  "Restore the automatic layout on the current graph page."
  (interactive)
  (md-graph--check)
  (unless md-graph--scene (user-error "No concept map on this page"))
  (dolist (dot (md-graph--scene-dots md-graph--scene))
    (let ((home (md-graph--dot-home dot)))
      (md-graph--place md-graph--scene dot (car home) (cdr home))))
  (md-graph--repaint))

(defun md-graph--drag (dot start)
  "Track DOT from mouse position START, cancelling invalid drops.
Return non-nil for a click.  Do not query the index during motion."
  (let* ((scene md-graph--scene)
         (window (posn-window start))
         (origin (posn-x-y start))
         (x (md-graph--dot-x dot)) (y (md-graph--dot-y dot))
         (last 0) moved done keep)
    (unwind-protect
        (track-mouse
          (while (not done)
            (let* ((event (read-event))
                   (motion (mouse-movement-p event))
                   (release (and (mouse-event-p event)
                                 (eq (event-basic-type event) 'mouse-1)))
                   (end (and (or motion release) (event-end event)))
                   (xy (and end (eq window (posn-window end)) (posn-x-y end))))
              (setq done (not motion))
              (cond
               ((not (and (eq scene md-graph--scene) (eq (current-buffer)
                                                         (window-buffer window))))
                (setq done t))
               (xy
                (let ((dx (- (car xy) (car origin))) (dy (- (cdr xy) (cdr origin))))
                  (when (or moved (> (+ (abs dx) (abs dy)) 4))
                    (setq moved t)
                    (when (or release (> (- (float-time) last) 0.05))
                      (md-graph--place scene dot (+ x dx) (+ y dy))
                      (md-graph--repaint)
                      (setq last (float-time))))
                  (when release
                    (setq keep (md-graph--free-p dot (md-graph--scene-dots scene)
                                                 (md-graph--dot-x dot)
                                                 (md-graph--dot-y dot))))))
               ((not (or motion release))
                (push event unread-command-events))))))
      (when (and moved (not keep) (eq scene md-graph--scene))
        (md-graph--place scene dot x y)
        (md-graph--repaint)))
    (and keep (not moved))))

(defun md-graph--press (event)
  "Handle mouse-down EVENT on the image without starting region selection."
  (interactive "e")
  (let ((pos (event-start event)))
    (select-window (posn-window pos))
    (md-graph--check)
    (when-let* ((xy (posn-object-x-y pos))
                (dot (md-graph--hit md-graph--scene xy))
                ((md-graph--drag dot pos)))
      (md-graph--activate (md-graph--dot-item dot)))))

(defun md-graph--click (event)
  "Follow a diagram node or list button clicked by EVENT."
  (interactive "e")
  (let* ((pos (event-start event))
         (xy (posn-object-x-y pos)))
    (select-window (posn-window pos))
    (if (and (posn-image pos) xy md-graph--scene)
        (when-let* ((dot (md-graph--hit md-graph--scene xy)))
          (md-graph--activate (md-graph--dot-item dot)))
      (when-let* ((btn (button-at (posn-point pos)))) (button-activate btn)))))


(defun md-graph--local-render (model width)
  "Paint the local page MODEL with graphic WIDTH, or a list only."
  (let ((rows (plist-get model :rows)))
    (insert "\n  ")
    (insert-text-button (md-graph--title md-graph--focus)
                        'face '(:inherit bold :height 1.25) 'md-file md-graph--focus
                        'action #'md-graph--select-button 'follow-link t)
    (insert (propertize (format "     %d%s connected  ·  %d notes  ·  %d hop%s"
                                (plist-get model :total)
                                (if (plist-get model :partial) "+" "")
                                md-graph--count md-graph--depth
                                (if (> md-graph--depth 1) "s" ""))
                        'face 'shadow)
            (propertize (md-graph--page-info) 'face 'shadow) "\n")
    (when md-graph--filters
      (insert (propertize (format "  Filter   %S\n" md-graph--filters) 'face 'link)))
    (when (plist-get model :partial)
      (insert (propertize "  Partial exploration. Focus a branch or use one hop for all pages.\n"
                          'face 'warning)))
    (when width
      (insert (propertize "  Click to explore   ·   Drag to arrange   ·   M-x md-act for actions\n"
                          'face 'shadow))
      (md-graph--concept-map (md-graph--local-concepts rows (md-graph--slots width))
                             width))
    (insert (propertize (if (= md-graph--depth 1)
                            "\n  IN    OUT      CONNECTED NOTES\n\n"
                          "\n  IN    OUT      SHORTEST PATHS  ·  counts relative to previous hop\n\n")
                        'face 'shadow))
    (unless rows (insert "  No matching notes. Change filters or focus another note.\n"))
    (dolist (row rows)
      (let ((file (plist-get row :file)) (inc (plist-get row :in))
            (out (plist-get row :out)) (parent (plist-get row :parent)))
        (insert (propertize (format "%4s   %4s      " (if (> inc 0) inc "·")
                                    (if (> out 0) out "·")) 'face 'shadow))
        (when parent (insert (format "%d   " (plist-get row :hop))))
        (insert-text-button (if (string-empty-p (plist-get row :title))
                                (file-name-base file) (plist-get row :title))
                            'md-file file 'action #'md-graph--select-button
                            'face 'font-lock-function-name-face 'follow-link t)
        (when (plist-get parent :title)
          (insert (propertize (concat "  via " (plist-get parent :title))
                              'face 'font-lock-type-face
                              'help-echo (plist-get parent :file))))
        (insert (propertize (concat "    " (file-relative-name file default-directory))
                            'face 'shadow) "\n")))))

(defun md-graph--cached (key producer)
  "Return a page for KEY, calculating it once with PRODUCER."
  (or (cdr (assoc key md-graph--pages))
      (let ((page (funcall producer)))
        (setq md-graph--pages (cons (cons key page) (seq-take md-graph--pages 15)))
        page)))

(defun md-graph--tool-action (button)
  "Dispatch the command on BUTTON without interpreting a key."
  (call-interactively (button-get button 'md-command)))

(defun md-graph--more-p ()
  "Return non-nil when the graph has a next page."
  (if (eq md-graph--level 'network)
      (plist-get md-graph--model :more)
    (when-let* ((limit (plist-get md-graph--model :limit)))
      (< (+ md-graph--offset limit) (plist-get md-graph--model :total)))))

(defun md-graph--tools ()
  "Return the available graph-wide actions for buttons and completion."
  (let ((network (eq md-graph--level 'network)))
    (append
     (when md-graph--history '(("Back" md-graph-back)))
     (when (> md-graph--offset 0) '(("Previous page" md-graph-previous-page)))
     (when (md-graph--more-p) '(("Next page" md-graph-next-page)))
     '(("Find note" md-graph-choose))
     (cond ((not network) '(("Block graph" md-notes-block-graph)))
           (md-graph--filters '(("All block links" md-notes-block-graph))))
     (if (eq md-graph--level 'local)
         (append '(("Hops" md-graph-set-depth) ("Filter" md-graph-filter))
                 (when md-graph--filters '(("Clear filters" md-graph-clear-filters)))
                 '(("Global graph" md-notes-global-graph)))
       (append '(("All notes" md-graph-all-notes))
               (unless (memq md-graph--level '(topics network))
                 '(("Zoom out" md-graph-zoom-out)))
               (when network '(("Global graph" md-notes-global-graph)))
               (when md-graph--focus '(("Local graph" md-graph-local)))))
     (when md-graph--scene '(("Reset layout" md-graph-reset-layout)))
     '(("Refresh" md-graph-refresh)))))

(defun md-graph-focus ()
  "Center the graph on the neighbor at point."
  (interactive)
  (md-graph--check)
  (md-graph--select (or (get-text-property (point) 'md-file)
                        (user-error "Choose a note"))))

(defun md-graph--board-key (item)
  "Return the persistent key of ITEM, never a graph position or title."
  (if (stringp item) item
    (pcase (plist-get item :type)
      ('note (plist-get item :file))
      ('block (plist-get item :id)))))

(defun md-graph--choose-node (prompt predicate)
  "Use PROMPT to choose a visible note or block matching PREDICATE."
  (let ((choices
         (cl-loop for dot in (md-graph--scene-dots md-graph--scene)
                  for item = (md-graph--dot-item dot)
                  when (funcall predicate item) collect
                  (let ((file (if (stringp item) item (plist-get item :file)))
                        (line (and (consp item) (plist-get item :line))))
                    (cons (format "%s · %s%s" (md-graph--dot-title dot)
                                  (file-relative-name file default-directory)
                                  (if line (format ":L%d" line) ""))
                          item)))))
    (unless choices (user-error "No matching nodes in this diagram"))
    (cdr (assoc (completing-read prompt choices nil t) choices))))

;;;###autoload
(defun md-graph-send-to-board (&optional board)
  "Send the note or marked block at point to BOARD as one reference.
On the diagram, choose a visible node.  Prompt for BOARD when omitted.
Never create an ID, copy a neighborhood or modify a note."
  (interactive)
  (unless (derived-mode-p 'md-graph-mode) (user-error "Use this in a Markdown graph"))
  (md-graph--check)
  (let* ((item (or (get-text-property (point) 'md-file)
                   (get-text-property (point) 'md-graph-item)
                   (get-text-property (point) 'md-graph-link)
                   (and md-graph--scene (get-text-property (point) 'md-graph-canvas)
                        (md-graph--choose-node "Send node: " #'md-graph--board-key))))
         (key (md-graph--board-key item)))
    (unless key
      (if (eq (plist-get item :type) 'block)
          (user-error "No block ID; open the source and use md-board-add-block")
        (user-error "Choose a note or a marked block")))
    (md-graph--check)
    (require 'md-board)
    (md-board-add-reference key board)))

(defun md-graph-targets ()
  "Return graph action targets without querying the workspace."
  (let* ((file (get-text-property (point) 'md-file))
         (row (or (get-text-property (point) 'md-graph-item)
                  (get-text-property (point) 'md-graph-link)))
         (title (plist-get row :title))
         (object
          (if file
              (list 'md-graph-note (md-graph--title file)
                    (append (unless (equal file md-graph--focus)
                              '(("Focus" md-graph-focus)))
                            '(("Open note" md-graph-open))))
            (pcase (plist-get row :type)
              ('topic (list 'md-graph-topic title '(("Explore notes" md-graph-zoom-in))))
              ('note (list 'md-graph-note title '(("Explore blocks" md-graph-zoom-in)
                                                  ("Local graph" md-graph-local)
                                                  ("Open note" md-graph-open))))
              ('block (list 'md-graph-block title
                            (append '(("Open block" md-graph-open)
                                      ("Focus block" md-graph-focus-block))
                                    (when (plist-get row :links)
                                      '(("Follow link" md-graph-follow-block-link))))))))))
    (when md-graph--model
      (let ((canvas (and md-graph--scene (get-text-property (point) 'md-graph-canvas)))
            (view (list 'md-graph-view "Graph" (md-graph--tools)))
            (send '(("Send to board" md-graph-send-to-board))))
        (when (and canvas (memq md-graph--level '(blocks network)))
          (push '("Focus block" md-graph-focus-block) (nth 2 view)))
        (when (>= emacs-major-version 31)
          (cond
           ((and object (md-graph--board-key (or file row)))
            (setf (nth 2 object) (append (nth 2 object) send)))
           ((and canvas
                 (seq-some (lambda (dot) (md-graph--board-key (md-graph--dot-item dot)))
                           (md-graph--scene-dots md-graph--scene)))
            (setf (nth 2 view) (append (nth 2 view) send)))))
        (delq nil (list object view))))))

(defun md-graph--draw ()
  "Paint one bounded page of the current revision."
  (md-graph--check)
  (let* ((gc-cons-threshold (max gc-cons-threshold (* 8 1024 1024)))
         (local (eq md-graph--level 'local))
         (limit (if local (max 1 md-graph-page-size)
                  (let ((slots (md-graph--atlas-limit)))
                    (cond ((not (eq md-graph--level 'network)) slots)
                          (md-graph--filters (max 1 (1- slots)))
                          (t (max 1 (/ slots 2)))))))
         (key (list (md-graph--location) limit md-graph-expansion-limit))
         (page (md-graph--cached
                key (lambda ()
                      (list :data (if local (md-graph--local-model limit)
                                    (md-graph--atlas-model limit))
                            :layout nil :text nil :scene nil))))
         (data (plist-get page :data))
         (width (min 1200 (- (window-body-width nil t) (* 5 (frame-char-width)))))
         (graphic (and (display-graphic-p) (> width 495) (image-type-available-p 'svg) width))
         (layout (list graphic (window-body-height nil t)
                       (frame-parameter nil 'background-mode)))
         (inhibit-read-only t))
    (md-graph--check)
    (when (and (> md-graph--offset 0) (not (plist-get data :rows)))
      (user-error "No more results"))
    (setq md-graph--rendered-page page
          md-graph--model (append (list :limit limit) data)
          md-graph--geometry (cons (window-body-width nil t) (window-body-height nil t)))
    (erase-buffer)
    ;; Keep a single layout per page.  A resize replaces it; refresh drops
    ;; the page.  Buttons hold index objects, never live source markers.
    (if (equal (plist-get page :layout) layout)
        (progn
          (setq md-graph--scene (plist-get page :scene))
          (insert (plist-get page :text)))
      (setq md-graph--scene nil)
      (if local (md-graph--local-render data graphic)
        (md-graph--atlas-render data graphic))
      (setf (plist-get page :text) (buffer-substring (point-min) (point-max))
            (plist-get page :scene) md-graph--scene
            (plist-get page :layout) layout))
    ;; History-dependent controls are not part of the cached body.
    (insert "\n  ")
    (pcase-dolist (`(,label ,command) (md-graph--tools))
      (insert-text-button label 'face 'link 'md-command command
                          'action #'md-graph--tool-action 'follow-link t)
      (insert "    "))
    (insert "\n")
    (goto-char 1)
    (forward-button 1)
    (set-buffer-modified-p nil)))

(defun md-graph--resize (window)
  "Refit the current viewport when selected WINDOW changes size."
  (when (and (eq window (selected-window)) md-graph--model
             (not (equal md-graph--geometry
                         (cons (window-body-width window t) (window-body-height window t)))))
    (let* ((prop (if (eq md-graph--level 'local) 'md-file 'md-graph-item))
           (old (get-text-property (point) prop)))
      (condition-case nil
          (progn
            (md-graph--draw)
            (when old
              (let ((first (point)))
                (goto-char (point-min))
                (if-let* ((hit (text-property-search-forward
                                prop old (if (eq prop 'md-file) #'equal
                                           (lambda (a b)
                                             (equal (plist-get a :key)
                                                    (plist-get b :key)))))))
                    (goto-char (prop-match-beginning hit))
                  (goto-char first)))))
        (user-error (message "Index changed; refresh the graph"))))))

(defun md-graph--go (location &optional back)
  "Visit LOCATION and preserve the previous location unless going BACK."
  (md-graph--check)
  (let ((old (md-graph--location))
        (history md-graph--history)
        success)
    (unwind-protect
        (progn
          (md-graph--restore location)
          (setq md-graph--history (if back (cdr history) (cons old history)))
          (md-graph--draw)
          (setq success t))
      (unless success
        (md-graph--restore old)
        (setq md-graph--history history)))))

(defun md-graph--page (step)
  "Move STEP pages in the current view."
  (let* ((limit (plist-get md-graph--model :limit))
         (offset (max 0 (+ md-graph--offset (* step limit)))))
    (when (or (= offset md-graph--offset) (and (> step 0) (not (md-graph--more-p))))
      (user-error "No more pages in this direction"))
    (md-graph--go (append (butlast (md-graph--location)) (list offset)))))

(defun md-graph-next-page ()
  "Display the next page of the current graph."
  (interactive)
  (md-graph--page 1))

(defun md-graph-previous-page ()
  "Display the preceding page of the current graph."
  (interactive)
  (md-graph--page -1))

(defun md-graph-set-depth (depth)
  "Explore DEPTH hops from the current center, between one and three."
  (interactive (list (string-to-number (completing-read "Hops: " '("1" "2" "3") nil t))))
  (unless (and (eq md-graph--level 'local) (memq depth '(1 2 3)))
    (user-error "Choose one to three hops in a local graph"))
  (md-graph--go (list 'local nil md-graph--focus depth md-graph--filters 0)))

(defun md-graph-filter (direction kind tag field)
  "Filter each hop by DIRECTION, link KIND, TAG and FIELD.
FIELD is a (KEY . VALUE) pair.  Nil disables that test."
  (interactive
   (let* ((direction (completing-read "Direction: " '("both" "in" "out") nil t))
          (kind (completing-read "Relationship: " '("all" "file" "block" "embed") nil t))
          (tag (completing-read "Tag (blank for all): "
                                (md-store-choices md-graph--store 'tag) nil t))
          (key (completing-read "Property (blank for all): "
                                (md-store-choices md-graph--store 'field) nil t)))
     (list (unless (equal direction "both") (intern direction))
           (unless (equal kind "all") (intern kind))
           (unless (string-empty-p tag) tag)
           (unless (string-empty-p key)
             (cons key (completing-read "Value: "
                                        (md-store-choices md-graph--store 'value key) nil t))))))
  (unless (and (eq md-graph--level 'local) (memq direction '(nil in out))
               (memq kind '(nil file block embed)))
    (user-error "Invalid local graph filter"))
  (let* ((terms (append (when tag (list (list 'tag tag)))
                        (when field (list (list '= (car field) (cdr field))))))
         (filters (append (when direction (list :direction direction))
                          (when kind (list :kind kind))
                          (when terms (list :query (cons 'and terms))))))
    (md-graph--go (list 'local nil md-graph--focus md-graph--depth filters 0))))

(defun md-graph-clear-filters ()
  "Remove all local graph filters."
  (interactive)
  (md-graph-filter nil nil nil nil))

(defun md-graph-refresh (&optional warm)
  "Recompute the graph, reusing the file list when WARM."
  (interactive)
  (md-notes--request #'md-graph--refresh-now warm))

(defun md-graph--refresh-now (warm)
  "Reacquire the index, using the existing directory inventory if WARM."
  (let ((store (md-store-sync (not warm))))
    (when (and md-graph--focus (not (md-store-map-note store md-graph--focus)))
      (user-error "Focused note is missing; reopen graph from another note"))
    ;; A focus entered from source starts as a revision-checked position.
    ;; Once resolved, follow a unique ID even if the block moved to another file.
    (when-let* (((eq md-graph--level 'network))
                (id (plist-get (plist-get md-graph--model :center) :id)))
      (setq md-graph--filters (list :id id)))
    (setq md-graph--store store md-graph--generation (md-store-generation store)
          md-graph--count (md-store-count store) md-graph--history nil
          md-graph--pages nil md-graph--offset 0)
    (md-graph--draw)))

(defun md-graph-choose ()
  "Find a title or path, without building an all-notes completion list."
  (interactive)
  (md-graph--check)
  (let* ((term (read-string "Find in title or path: "))
         (rows (md-store-map-notes md-graph--store nil 0 81 term))
         (choices (cl-loop for row in (seq-take rows 80)
                           for file = (plist-get row :file)
                           collect (cons (format "%s   ·   %s"
                                                 (file-relative-name file default-directory)
                                                 (plist-get row :title)) file))))
    (unless choices (user-error "No matching note"))
    (let ((file (if (cdr choices)
                    (cdr (assoc (completing-read
                                 (if (> (length rows) 80) "First 80 matches: " "Focus: ")
                                 choices nil t) choices))
                  (cdar choices))))
      (when file
        (if (eq md-graph--level 'local)
            (unless (equal file md-graph--focus) (md-graph--select file))
          (md-graph--go (list 'blocks nil file 1 nil 0)))))))

(defun md-graph-back ()
  "Return to the preceding graph location."
  (interactive)
  (unless md-graph--history (user-error "No earlier note in graph history"))
  (md-graph--go (car md-graph--history) t))

(defun md-graph-open-center ()
  "Visit the focused note."
  (interactive)
  (md-graph--check)
  (unless md-graph--focus (user-error "Choose a note first"))
  (md-notes--visit md-graph--focus))

(defun md-graph-open ()
  "Visit the note or block at point, checking offsets against its revision."
  (interactive)
  (md-graph--check)
  (let ((item (or (get-text-property (point) 'md-graph-item)
                  (get-text-property (point) 'md-graph-link))))
    (if-let* ((file (or (get-text-property (point) 'md-file) (plist-get item :file))))
        (md-notes--visit file (plist-get item :digest) (plist-get item :position))
      (md-graph-open-center))))

(defvar-keymap md-graph-mode-map
  :doc "Navigate Markdown connections."
  :parent special-mode-map
  "RET" #'push-button
  "<mouse-1>" #'md-graph--click
  "o" #'md-graph-open
  "b" #'md-graph-back
  "g" #'md-graph-refresh
  "f" #'md-graph-choose
  "n" #'forward-button
  "p" #'backward-button)

(define-derived-mode md-graph-mode special-mode "MD Graph"
  "Follow note relationships by mouse or keyboard."
  (add-hook 'window-size-change-functions #'md-graph--resize nil t)
  (setq-local line-spacing 0.15
              header-line-format
              "  RET Focus   o Open   f Find   b Back   g Refresh   q Quit   ·   M-x md-act"))

(cl-defun md-graph--start (name mode level file &key anchor)
  "Prepare graph NAME with MODE, initial LEVEL, FILE and optional block ANCHOR."
  (let ((root (md-block--root))
        (shared (and (derived-mode-p 'md-graph-mode) md-graph--store)))
    (when shared (md-graph--check))
    (pop-to-buffer-same-window (md-notes--view-buffer name mode))
    (funcall mode)
    (setq-local default-directory root md-block-directory root
                md-graph--level level md-graph--focus file md-graph--filters anchor)
    (if shared
        (progn
          (setq md-graph--store shared md-graph--generation (md-store-generation shared)
                md-graph--count (md-store-count shared))
          (md-graph--draw))
      (md-graph-refresh t))))

;;;###autoload
(defun md-notes-graph ()
  "Open an interactive map of references around the current note."
  (interactive)
  (md-graph--start "*MD Graph*" #'md-graph-mode 'local
                   (md-block--file buffer-file-name)))

(provide 'md-graph)
;;; md-graph.el ends here
