;;; md-block-ids.el --- Hide and protect block identities -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Block identity comments are hidden with an `invisible' text property that
;; `buffer-invisibility-spec' switches on and off.  Only comments that
;; `md-syntax-block-ids' recognizes are hidden; the text itself, and thus
;; the saved file, never changes for display.
;; Source links use temporary overlays instead: their addresses belong in
;; copied Markdown, and point reveals both delimiters of just one link.
;;
;; An identity only works at the end of its block's first line, so command
;; hooks keep it there while text is written around it, and copies omit it,
;; whether it is shown or not.  After a command, a displaced or damaged
;; comment is put back.  Undo, `fill-paragraph' and changes outside commands
;; are left alone.
;;
;; The rest depends on visibility.  Around a hidden comment, point moves to
;; the side on which a command should act, cutting a whole block moves its
;; identity, and newly pasted duplicates are removed.  A shown comment is
;; ordinary text to cutting, pasting and filling.  A command that changes or
;; copies only characters of a shown comment is meant for the comment itself,
;; so its result stands.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'md-syntax)

(defvar md-mode--rendered-p)

(defvar md-block-ids-updated-hook nil
  "Hook run after identity properties are rebuilt in either view.
Ordinary edits that preserve the existing markers do not run this hook.")

(defvar md-block-ids-visibility-hook nil
  "Hook run when markup visibility is toggled, including in rendered view.")

(defcustom md-block-hide-ids t
  "Non-nil means hide identity comments and source block link addresses.
Moving point into a folded link reveals its full Markdown temporarily.
Use `md-block-toggle-ids' to show or hide them in the current buffer."
  :type 'boolean
  :group 'md)

(defconst md-block-ids--immediate-size 100000
  "Largest buffer size, in characters, parsed immediately for structural edits.
Larger buffers are parsed when Emacs becomes idle.")

(defconst md-block-ids--forward-command-regexp
  (concat "forward\\|right\\|newline\\|delete-char\\|"
          "\\`kill-\\(?:line\\|visual-line\\|word\\|sentence\\|paragraph\\)\\'\\|"
          "\\`\\(?:upcase\\|downcase\\|capitalize\\)-\\(?:word\\|dwim\\)\\'")
  "Regexp matching names of commands that act on the text after point.
Names that also contain \"backward\" or \"left\" do not count.")

(defvar-local md-block-ids--cache nil
  "Cons of a `buffer-chars-modified-tick' value and the identities then.
The `invisible' properties match these identities.  The tail is :tracked
when the protection markers are also current, or numeric ranges between
recognition and tracking.")

(defvar-local md-block-ids--plain-change nil
  "Bounds of a possible plain edit, then its verified character tick.
A second change in the same command invalidates the shortcut.")

(defvar-local md-block-ids--tracked nil
  "Identities to protect, as (ID HOME BEGIN END) with three markers.
HOME is on the first line of the block; BEGIN and END enclose the comment.")

(defvar-local md-block-ids--tracked-tick nil
  "The `buffer-chars-modified-tick' value of the last protection check.")

(defvar-local md-block-ids--undone-p nil
  "Non-nil when the current command undid a change.")

(defvar-local md-block-ids--inserted-p nil
  "Non-nil when the current command inserted text with an identity comment.")

(defvar-local md-block-ids--edited nil
  "IDs whose shown comments the current command changed from within.")

(defvar-local md-block-ids--body-changed-p nil
  "Non-nil when the current command also changed other text.")

(defvar-local md-block-ids--cut-p nil
  "Non-nil when the current command cut text while identities were shown.")

(defvar-local md-block-ids--shifted nil
  "Cons of point before and after `md-block-ids--pre-command' moved it.")

(defvar-local md-block-ids--timer nil
  "Idle timer that refreshes this buffer, or nil.")

(defvar-local md-block-ids--open-link nil
  "Delimiter overlays of the source link currently revealed at point.")

(defconst md-block-ids--link-regexp
  (concat "\\[\\([^][\n]+\\)\\](md-block:" md-syntax-block-token-regexp ")")
  "Regexp for a simple block link, capturing its label.")

(defun md-block-ids--comment (id)
  "Return the source text of the identity comment for ID."
  (concat " <!-- md-block:" id " -->"))

(defun md-block-ids--hidden-p ()
  "Return non-nil when the current buffer hides identities."
  (and (consp buffer-invisibility-spec)
       (memq 'md-block-id buffer-invisibility-spec)))

;;;; Recognition and display

(defun md-block-ids--update-link ()
  "Expose only the source link whose opening bracket point has passed."
  (let ((parts (get-char-property (point) 'md-block-link-parts)))
    (unless (eq parts md-block-ids--open-link)
      (dolist (part md-block-ids--open-link)
        (overlay-put part 'invisible t))
      (dolist (part parts)
        (overlay-put part 'invisible nil))
      (setq md-block-ids--open-link parts))))

(defun md-block-ids--clear-links ()
  "Remove source-only link display without touching other overlays."
  (setq md-block-ids--open-link nil)
  (remove-overlays (point-min) (point-max) 'md-block-link t))

(defun md-block-ids--fold-links (nodes)
  "Fold simple block links in active inline spans of source NODES.
Leave the label itself intact for Font Lock, mouse and keyboard actions."
  (let ((case-fold-search nil))
    (pcase-dolist (`(,begin . ,end) (md-syntax-active-spans nodes))
      (goto-char begin)
      (while (re-search-forward md-block-ids--link-regexp end t)
        (unless (eq (char-before (match-beginning 0)) ?!)
          (let* ((start (match-beginning 1))
                 (stop (match-end 0))
                 (parts (list (make-overlay (1- start) start nil t)
                              (make-overlay (match-end 1) stop nil t)))
                 (link (make-overlay start stop)))
            (overlay-put link 'md-block-link t)
            (overlay-put link 'md-block-link-parts parts)
            (dolist (part parts)
              (overlay-put part 'md-block-link t)
              (overlay-put part 'invisible t))))))))

(defun md-block-ids--clear ()
  "Remove the `invisible' properties of identities from the buffer."
  (md-block-ids--clear-links)
  (with-silent-modifications
    (let ((position (point-min)))
      (while (setq position (text-property-any position (point-max)
                                               'invisible 'md-block-id))
        (let ((end (next-single-property-change
                    position 'invisible nil (point-max))))
          (remove-list-of-text-properties
           position end '(invisible rear-nonsticky syntax-table))
          (setq position end))))))

(defun md-block-ids-syntax-propertize (begin end)
  "Give hidden identities between BEGIN and END whitespace syntax.
Word commands then pass over them instead of stopping inside."
  (when (md-block-ids--hidden-p)
    (while (setq begin (text-property-any begin end 'invisible 'md-block-id))
      (let ((after (next-single-property-change begin 'invisible nil end)))
        (put-text-property begin after 'syntax-table (string-to-syntax "-"))
        (setq begin after)))))

(defun md-block-ids--current ()
  "Return the source's identities, marking their text as invisible.
Reuse the last result while the text is unchanged.  The buffer must be
widened and show source."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eql tick (car md-block-ids--cache))
      (let* ((nodes (and (md-block-ids--hidden-p)
                         (save-excursion
                           (goto-char (point-min))
                           (search-forward "](md-block:mb-" nil t))
                         (md-syntax-blocks)))
             (ids (md-syntax-block-ids nodes)))
        (md-block-ids--clear)
        (when nodes (save-excursion (md-block-ids--fold-links nodes)))
        (with-silent-modifications
          (pcase-dolist (`(,begin ,end ,_) ids)
            (add-text-properties
             begin end '(invisible md-block-id
                                   rear-nonsticky (invisible syntax-table))))
          (md-block-ids-syntax-propertize (point-min) (point-max)))
        (setq md-block-ids--cache (cons tick ids))))
    ;; Markers moved with the text.  Do not expose old integer positions,
    ;; or let callers keep markers that the next refresh will detach.
    (if (eq (cdr md-block-ids--cache) :tracked)
        (cl-loop for (id _ begin end) in md-block-ids--tracked
                 collect (list (marker-position begin) (marker-position end) id))
      (cdr md-block-ids--cache))))

(defun md-block-ids--tracking-current-p ()
  "Return non-nil if both identity properties and markers are up to date."
  (and (eq (cdr md-block-ids--cache) :tracked)
       (eql (buffer-chars-modified-tick) (car md-block-ids--cache))))

(defun md-block-ids--untrack ()
  "Release the markers of all protected identities."
  (pcase-dolist (`(,_ . ,markers) md-block-ids--tracked)
    (dolist (marker markers) (set-marker marker nil)))
  (setq md-block-ids--tracked nil))

(defmacro md-block-ids--in-source (&rest body)
  "Evaluate BODY in the widened source, keeping point and match data.
Do nothing in a rendered view or when a labeled restriction remains."
  (declare (indent 0) (debug (body)))
  `(unless md-mode--rendered-p
     (save-excursion
       (save-match-data
         (save-restriction
           (widen)
           (unless (buffer-narrowed-p)
             ,@body))))))

(defun md-block-ids-refresh (&optional rendering)
  "Update hidden identities after the source of this buffer changed.
Before RENDERING, discard link overlays: the renderer replaces the markup."
  (md-block-ids--in-source
    (let ((ids (md-block-ids--current)))
      (md-block-ids--untrack)
      (setq md-block-ids--tracked-tick (buffer-chars-modified-tick)
            ;; Do not carry a cut made outside commands over to the next one.
            md-block-ids--cut-p nil
            md-block-ids--tracked
            (cl-loop for (begin end id) in ids
                     collect (list id
                                   (copy-marker (progn (goto-char begin)
                                                       (pos-bol))
                                                t)
                                   ;; Text typed on either side stays outside.
                                   (copy-marker begin t)
                                   (copy-marker end))))
      (setcdr md-block-ids--cache :tracked)
      (when rendering (md-block-ids--clear-links))
      (run-hooks 'md-block-ids-updated-hook)))
  (unless (or rendering md-mode--rendered-p)
    (md-block-ids--update-link)))

(defun md-block-ids--refresh-when-idle (buffer)
  "Refresh BUFFER from its idle timer."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq md-block-ids--timer nil)
      (unless (md-block-ids--tracking-current-p)
        (md-block-ids-refresh)))))

;;;###autoload
(defun md-block-toggle-ids ()
  "Toggle block identity comments and source link addresses in this buffer.
Rendered links always show their labels.  Only the display changes.
Either way, writing around a comment keeps it in place and copies omit it.
Cutting, pasting and filling treat a shown comment as ordinary text."
  (interactive)
  (unless (derived-mode-p 'md-mode) (user-error "Not in md-mode"))
  (if (md-block-ids--hidden-p)
      (remove-from-invisibility-spec 'md-block-id)
    (add-to-invisibility-spec 'md-block-id))
  (setq md-block-ids--cache nil)
  (md-block-ids-refresh)
  (run-hooks 'md-block-ids-visibility-hook)
  (force-window-update (current-buffer))
  (message "Block IDs are %s" (if (md-block-ids--hidden-p) "hidden" "shown")))

;;;; Protection

(defun md-block-ids--refilled-p (text comment)
  "Return non-nil when TEXT is COMMENT with other whitespace or case."
  (string-equal-ignore-case
   (string-trim (replace-regexp-in-string "[ \t\n]+" " " text))
   (string-trim comment)))

(defun md-block-ids--remnant-p (text comment)
  "Return non-nil when TEXT is what an edit left of COMMENT.
That is COMMENT without a contiguous part, or refilled or recased."
  (let* ((size (length text))
         (prefix (or (cl-mismatch text comment) size))
         (suffix (- size (or (cl-mismatch text comment :from-end t) 0))))
    (or (and (< size (length comment)) (>= (+ prefix suffix) size))
        (md-block-ids--refilled-p text comment))))

(defun md-block-ids--edited-p (id text)
  "Return non-nil when the command meant to turn ID's comment into TEXT.
Automatic filling while typing is not meant for the comment, even if it
breaks the line there."
  (and (member id md-block-ids--edited)
       (not (and md-block-ids--body-changed-p
                 (md-block-ids--refilled-p text (md-block-ids--comment id))))))

(defun md-block-ids--literal-p ()
  "Return non-nil when the current command's result stands as it is.
Cutting and filling treat a shown identity as ordinary text."
  (and (not (md-block-ids--hidden-p))
       (or md-block-ids--cut-p
           (and (symbolp this-command)
                (string-match-p "fill" (symbol-name this-command))))))

(defun md-block-ids--place (id)
  "Insert the comment for ID at the end of the current line.
Keep it before the optional closing hashes of a heading.  Return the
comment's start."
  (let ((heading (progn (beginning-of-line)
                        (looking-at-p "#\\{1,6\\}[ \t]"))))
    (end-of-line)
    (when (and heading (re-search-backward "[ \t]+#+[ \t]*$" (pos-bol) t))
      (skip-chars-backward " \t")))
  (prog1 (point) (insert (md-block-ids--comment id))))

(defun md-block-ids--repair ()
  "Return displaced or damaged identities to their blocks' first lines.
An identity whose whole first line was deleted is gone.  When two
identified blocks were joined, the first identity stays in place and the
other becomes a visible, inactive comment."
  (let (lines joined)
    (pcase-dolist (`(,id ,home ,begin ,end) md-block-ids--tracked)
      (let* ((comment (md-block-ids--comment id))
             (text (if (< begin end)
                       (buffer-substring-no-properties begin end)
                     "")))
        (when (and (not (equal text comment))
                   (not (md-block-ids--edited-p id text))
                   (or (not (equal text ""))
                       (and (< home begin)
                            (not (string-blank-p
                                  (buffer-substring-no-properties
                                   home begin)))))
                   (md-block-ids--remnant-p text comment)
                   (not (cl-find id (md-block-ids--current)
                                 :key #'caddr :test #'equal)))
          (let ((start (marker-position begin)))
            (delete-region start (max start end))
            (goto-char start)
            (insert comment)
            (set-marker begin start)
            (set-marker end (point))
            (setq text comment)))
        (when (equal text comment)
          (goto-char home)
          (let ((first (pos-bol))
                (line (progn (goto-char begin) (pos-bol))))
            (cond
             ((memql first lines) (setq joined t))
             ((or (and (< first line)
                       (progn (goto-char first)
                              (not (looking-at-p "[ \t]*$"))))
                  (and (= first line)
                       (progn (goto-char end)
                              (not (looking-at-p
                                    "\\(?:[ \t]+#+\\)?[ \t]*$")))))
              (delete-region begin end)
              (goto-char first)
              (let ((start (md-block-ids--place id)))
                (set-marker begin start)
                (set-marker end (+ start (length comment))))))
            (goto-char begin)
            (set-marker home (pos-bol))
            (push (pos-bol) lines)))))
    (when joined
      (message "Joined two blocks; the second ID is now an inactive comment"))))

(defun md-block-ids--elsewhere-p (id)
  "Return non-nil when another live `md-mode' buffer has a block with ID."
  (let ((comment (md-block-ids--comment id))
        (text (or (buffer-base-buffer) (current-buffer))))
    (cl-some
     (lambda (buffer)
       ;; Indirect buffers share one text and thus one identity.
       (and (not (eq (or (buffer-base-buffer buffer) buffer) text))
            (with-current-buffer buffer
              (and (derived-mode-p 'md-mode)
                   (if md-mode--rendered-p
                       (md-block-ids--rendered-id-p comment)
                     (md-block-ids--in-source
                       (goto-char (point-min))
                       (and (search-forward comment nil t)
                            (cl-find id (md-syntax-block-ids)
                                     :key #'caddr :test #'equal))))))))
     (buffer-list))))

(defun md-block-ids--rendered-id-p (comment)
  "Return non-nil when an identity in the rendered view equals COMMENT."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (cl-loop while (search-forward comment nil t)
               thereis (eq (get-text-property (match-beginning 0) 'invisible)
                           'md-block-id)))))

(defun md-block-ids--inserted ()
  "Return copies of real identities among the comments in the buffer.
Text properties tell them from literal examples even where the copy is not
active, such as on a later line of a paragraph.  While identities are shown,
omit pasted ones: pasting drops the `invisible' property, unlike commands
that duplicate text within Emacs.  Entries are like those of
`md-syntax-block-ids', but BEGIN and END are markers."
  (goto-char (point-min))
  (cl-loop
   while (re-search-forward " <!-- md-block:\\(mb-[0-9a-f]\\{32\\}\\) -->" nil t)
   for begin = (match-beginning 0)
   when (or (and (md-block-ids--hidden-p)
                 (get-text-property begin 'md-block-cut))
            (eq (get-text-property begin 'invisible) 'md-block-id))
   collect (list (copy-marker begin) (copy-marker (match-end 0))
                 (match-string-no-properties 1))))

(defun md-block-ids--drop-duplicates (inserted)
  "Remove new identities that already belong to another block.
Check INSERTED, from `md-block-ids--inserted', and, while identities are
hidden, all active ones.  A cut block keeps its identity where it is pasted
first."
  (let (duplicates)
    (pcase-dolist (`(,begin ,end ,id)
                   (cl-remove-duplicates
                    (append inserted (and (md-block-ids--hidden-p)
                                          (md-block-ids--current)))
                    :key #'car :test #'=))
      (let ((known (cl-remove-if-not
                    (lambda (entry)
                      (and (equal (car entry) id)
                           (< (nth 2 entry) (nth 3 entry))))
                    md-block-ids--tracked))
            (landing (get-text-property begin 'md-block-cut)))
        (unless (cl-find begin known :key #'caddr :test #'=)
          (if (or known
                  (and (car landing) (not (buffer-live-p (car landing))))
                  (md-block-ids--elsewhere-p id))
              (push (cons (copy-marker begin) (copy-marker end)) duplicates)
            (when landing
              (setcar landing (current-buffer))
              (with-silent-modifications
                (remove-list-of-text-properties
                 begin end '(md-block-cut))))))))
    (pcase-dolist (`(,begin . ,end) duplicates)
      (delete-region begin end)
      (set-marker begin nil)
      (set-marker end nil))
    (pcase-dolist (`(,begin ,end ,_) inserted)
      (set-marker begin nil)
      (set-marker end nil))
    (when duplicates
      (message "Removed %d duplicate block ID%s from the inserted text"
               (length duplicates) (if (cdr duplicates) "s" "")))))

(defun md-block-ids--accept-pasted ()
  "Keep all pasted identities, also when they are hidden later.
Record this buffer as the one where a cut identity landed."
  (let ((position (point-min)))
    (with-silent-modifications
      (while (setq position (text-property-not-all position (point-max)
                                                   'md-block-cut nil))
        (let ((landing (get-text-property position 'md-block-cut))
              (end (next-single-property-change
                    position 'md-block-cut nil (point-max))))
          (unless (car landing) (setcar landing (current-buffer)))
          (remove-list-of-text-properties position end '(md-block-cut))
          (setq position end))))))

(defconst md-block-ids--structural-chars "[\n\r\t<>|`\\\\]"
  "Characters that can change block boundaries or inline protection.")

(defun md-block-ids--link-edit-p (begin end)
  "Return non-nil if editing BEGIN to END could change a block link.
Edits inside a label normally just move the delimiter overlays.  Check
the empty label and image boundaries, and incomplete destinations too."
  (when (md-block-ids--hidden-p)
    (save-excursion
      (goto-char begin)
      (beginning-of-line)
      (when (search-forward "](md-block:mb-" (pos-eol) t)
        (goto-char begin)
        (or (re-search-forward "[][]" end t)
            (and (eq (char-before begin) ?\[) (eq (char-after end) ?\]))
            (and (eq (char-after end) ?\[)
                 (or (eq (char-before begin) ?!) (eq (char-before end) ?!)))
            (eq (char-before begin) ?\])
            (re-search-backward "]([^()\n]*\\=" (pos-bol) t))))))

(defun md-block-ids--plain-body-p (begin end)
  "Return non-nil if BEGIN to END is strictly within plain body text.
Keep the line prefix and at least the first letter intact.  This rules
out changing indentation, the block kind, or a first-line home marker.
Reject inline delimiters even outside the edit: deleting a letter might
otherwise join two halves of a comment or a run of backticks."
  (and (memq this-command '(self-insert-command delete-char
                            delete-forward-char delete-backward-char
                            backward-delete-char-untabify))
       (not (or undo-in-progress (buffer-narrowed-p)))
       (md-block-ids--tracking-current-p)
       (save-match-data
         (save-excursion
           (goto-char begin)
           (let* ((bol (pos-bol))
                  (eol (pos-eol))
                  (limit (or (text-property-any bol eol 'invisible 'md-block-id)
                             eol)))
             (goto-char bol)
             (and (<= end limit)
                  (not (md-block-ids--link-edit-p begin end))
                  (looking-at (concat "\\(?:#\\{1,6\\} +\\| *[-+*] +"
                                      "\\(?:" md-syntax-task-box-regexp "\\)?\\)?[[:alpha:]]"))
                  (<= (match-end 0) begin)
                  (not (re-search-forward md-block-ids--structural-chars
                                          limit t))))))))

(defun md-block-ids--before-change (begin end)
  "Note whether changing BEGIN to END edits a shown comment from within.
Text inserted right before or after the comment belongs to the block."
  (setq md-block-ids--plain-change
        (and (not md-mode--rendered-p)
             (md-block-ids--plain-body-p begin end)
             (cons begin end)))
  (unless (or md-mode--rendered-p (md-block-ids--hidden-p))
    (if-let* (((not md-block-ids--plain-change))
              (entry (cl-find-if
                      (pcase-lambda (`(,_ ,_ ,from ,to))
                        (if (= begin end)
                            (< from begin to)
                          (<= from begin end to)))
                      md-block-ids--tracked)))
        (cl-pushnew (car entry) md-block-ids--edited :test #'equal)
      (setq md-block-ids--body-changed-p t))))

(defun md-block-ids--after-change (begin end old-length)
  "Note what replaced OLD-LENGTH characters between BEGIN and END."
  (unless md-mode--rendered-p
    (when undo-in-progress (setq md-block-ids--undone-p t))
    (save-excursion
      (save-match-data
        (goto-char begin)
        (setq md-block-ids--plain-change
              (and (consp md-block-ids--plain-change)
                   (= begin (car md-block-ids--plain-change))
                   (= (+ begin old-length) (cdr md-block-ids--plain-change))
                   (not (text-property-any begin end 'invisible 'md-block-id))
                   (not (md-block-ids--link-edit-p begin end))
                   (not (re-search-forward md-block-ids--structural-chars end t))
                   (buffer-chars-modified-tick)))
        (goto-char begin)
        (when (search-forward "<!-- md-block:" end t)
          (setq md-block-ids--inserted-p t))))
    (unless md-block-ids--timer
      (setq md-block-ids--timer
            (run-with-idle-timer 0.2 nil #'md-block-ids--refresh-when-idle
                                 (current-buffer))))))

(defun md-block-ids--transpose-chars ()
  "Run `transpose-chars' as if the comment at point were absent.
`md-block-ids--post-command' puts the comment back."
  (interactive "*")
  (pcase-dolist (`(,_ ,_ ,begin ,end) md-block-ids--tracked)
    (when (<= begin (point) end) (delete-region begin end)))
  (call-interactively #'transpose-chars))

(defun md-block-ids--pre-command ()
  "Move point to the side of a hidden identity where the command acts.
Both sides look the same, but deleting or typing on the wrong one would
damage the comment or separate it from its block."
  (setq md-block-ids--shifted nil)
  (when (and (md-block-ids--hidden-p) (not md-mode--rendered-p))
    (let ((after (eq (get-text-property (point) 'invisible) 'md-block-id))
          (before (and (> (point) (point-min))
                       (eq (get-text-property (1- (point)) 'invisible)
                           'md-block-id)))
          (origin (point))
          (name (if (symbolp this-command) (symbol-name this-command) "")))
      (when (and (or before after) (eq this-command 'transpose-chars))
        (setq this-command #'md-block-ids--transpose-chars))
      (if (and (string-match-p md-block-ids--forward-command-regexp name)
               (not (string-match-p "backward\\|left" name)))
          (when after
            (goto-char (next-single-property-change
                        (point) 'invisible nil (point-max))))
        (when before
          (goto-char (previous-single-property-change
                      (point) 'invisible nil (point-min)))))
      (unless (= (point) origin)
        (setq md-block-ids--shifted (cons origin (point)))))))

(defun md-block-ids--post-command ()
  "Protect identities after a command changed the source."
  (when (and md-block-ids--shifted
             (= (point) (cdr md-block-ids--shifted))
             (eql (buffer-chars-modified-tick) md-block-ids--tracked-tick))
    (goto-char (car md-block-ids--shifted)))
  (setq md-block-ids--shifted nil)
  ;; Emacs moves point one character further when a command only crossed
  ;; invisible text.  Both sides of a hidden identity are fine as they are.
  (when (and (md-block-ids--hidden-p)
             (not (eq (eq (get-char-property (point) 'invisible) 'md-block-id)
                      (and (> (point) (point-min))
                           (eq (get-char-property (1- (point)) 'invisible)
                               'md-block-id)))))
    (setq disable-point-adjustment t))
  (unless (or md-mode--rendered-p
              (eql (buffer-chars-modified-tick) md-block-ids--tracked-tick))
    (when (and (not (eql md-block-ids--plain-change (buffer-chars-modified-tick)))
               (not md-block-ids--undone-p)
               (not buffer-read-only)
               ;; Filling with M-q is native, whatever it does to comments.
               (not (eq this-command 'fill-paragraph))
               ;; Reverting and completed moves leave a saved buffer.
               (buffer-modified-p))
      (md-block-ids--in-source
        ;; Look before a new parse clears the inserted text's properties.
        (let ((inserted (when md-block-ids--inserted-p
                          (md-block-ids--inserted))))
          (unless (md-block-ids--literal-p) (md-block-ids--repair))
          (when md-block-ids--inserted-p
            (md-block-ids--drop-duplicates inserted)
            (unless (md-block-ids--hidden-p)
              (md-block-ids--accept-pasted))))))
    (setq md-block-ids--undone-p nil
          md-block-ids--inserted-p nil
          md-block-ids--edited nil
          md-block-ids--body-changed-p nil
          md-block-ids--cut-p nil
          md-block-ids--tracked-tick (buffer-chars-modified-tick))
    (cond
     ((eql md-block-ids--plain-change md-block-ids--tracked-tick)
      ;; Both the text properties and all three markers per ID are still
      ;; correct.  Neither this command nor its idle timer needs a parse.
      (setcar md-block-ids--cache md-block-ids--tracked-tick))
     ((<= (buffer-size) md-block-ids--immediate-size)
      (md-block-ids-refresh))))
  (unless md-mode--rendered-p (md-block-ids--update-link)))

(defun md-block-ids--strip (text cut)
  "Return TEXT without its identities.
When CUT is non-nil, keep them as movable instead."
  (let ((position 0))
    (while (setq position (text-property-any position (length text)
                                             'invisible 'md-block-id text))
      (let ((end (next-single-property-change
                  position 'invisible text (length text))))
        (if (not cut)
            (setq text (concat (substring text 0 position)
                               (substring text end)))
          (remove-list-of-text-properties
           position end '(invisible rear-nonsticky syntax-table) text)
          ;; Pasting records the first landing buffer in this list.
          (put-text-property position end 'md-block-cut (list nil) text)
          (setq position end))))
    text))

(defun md-block-ids--run-at (position)
  "Return the bounds of the identity that has characters around POSITION."
  (when (and (> position (point-min))
             (eq (get-text-property position 'invisible) 'md-block-id)
             (eq (get-text-property (1- position) 'invisible) 'md-block-id))
    (cons (previous-single-property-change
           position 'invisible nil (point-min))
          (next-single-property-change
           position 'invisible nil (point-max)))))

(defun md-block-ids--within-shown-p (begin end)
  "Return non-nil when BEGIN to END is only text of one shown identity."
  (and (< begin end)
       (not (md-block-ids--hidden-p))
       (eq (get-text-property begin 'invisible) 'md-block-id)
       (>= (next-single-property-change begin 'invisible nil end) end)))

(defun md-block-ids--literal-substring (function begin end delete)
  "Call FUNCTION on BEGIN, END and DELETE and keep identities in the result."
  (let ((text (funcall function begin end delete)))
    (remove-list-of-text-properties
     0 (length text) '(invisible rear-nonsticky) text)
    text))

(defun md-block-ids--filter-substring (function begin end &optional delete)
  "Call FUNCTION on BEGIN, END and DELETE without copying identities.
Cutting a block from the start of its first line takes its hidden identity
along.  Otherwise the identity stays with what remains of the block.
Cutting shown identities, or copying only text inside one, is literal."
  (md-block-ids--in-source
    (unless (md-block-ids--tracking-current-p)
      (md-block-ids--current)))
  (let ((from (min begin end)) (to (max begin end)))
    (cond
     ((and delete (not (md-block-ids--hidden-p)))
      (prog1 (md-block-ids--literal-substring function from to delete)
        (when (< from to) (setq md-block-ids--cut-p t))))
     ((md-block-ids--within-shown-p from to)
      (md-block-ids--literal-substring function from to nil))
     ((not delete)
      (md-block-ids--strip (funcall function from to) nil))
     (t
      ;; A cut that ends inside a hidden comment is not meant for a part of it.
      (when-let* ((run (md-block-ids--run-at to)))
        (setq to (car run)))
      (let* ((first (text-property-any from to 'invisible 'md-block-id))
             ;; Only the first identity's line can start before the region.
             (rest (and first
                        (> from (save-excursion (goto-char first) (pos-bol)))
                        (next-single-property-change
                         first 'invisible nil to))))
        (if rest
            (let ((tail (md-block-ids--strip (funcall function rest to t) t)))
              (concat (funcall function from first t) tail))
          (md-block-ids--strip (funcall function from to t) t)))))))

(defun md-block-ids-region-end ()
  "Return the region's end, before an identity that ends the region.
Only a region within one line that also has other text is shortened."
  (let ((begin (region-beginning)) (end (region-end)))
    (if (and (> end (point-min))
             (eq (get-text-property (1- end) 'invisible) 'md-block-id)
             (not (md-block-ids--within-shown-p begin end))
             (= (save-excursion (goto-char end) (pos-bol))
                (save-excursion (goto-char begin) (pos-bol))))
        (max begin (previous-single-property-change
                    end 'invisible nil (point-min)))
      end)))

;;;; Setup

(defun md-block-ids--teardown ()
  "Leave no hidden text behind for another major mode."
  (when md-block-ids--timer (cancel-timer md-block-ids--timer))
  (save-restriction
    (widen)
    (md-block-ids--clear))
  (md-block-ids--untrack))

(defun md-block-ids--detach-clone ()
  "Give a cloned buffer its own markers and timer.
Cloning copies the variables that hold those of the original."
  (setq md-block-ids--tracked nil
        md-block-ids--cache nil
        md-block-ids--timer nil)
  (md-block-ids-refresh))

(defun md-block-ids-setup ()
  "Hide and protect block identities in the current `md-mode' buffer."
  (when md-block-hide-ids (add-to-invisibility-spec 'md-block-id))
  (add-hook 'before-change-functions #'md-block-ids--before-change nil t)
  (add-hook 'after-change-functions #'md-block-ids--after-change nil t)
  (add-hook 'pre-command-hook #'md-block-ids--pre-command nil t)
  (add-hook 'post-command-hook #'md-block-ids--post-command nil t)
  ;; Run after `md-mode' has restored the source.
  (add-hook 'change-major-mode-hook #'md-block-ids--teardown t t)
  (add-hook 'clone-buffer-hook #'md-block-ids--detach-clone nil t)
  (add-hook 'clone-indirect-buffer-hook #'md-block-ids--detach-clone nil t)
  (add-function :around (local 'filter-buffer-substring-function)
                #'md-block-ids--filter-substring)
  (md-block-ids-refresh))

(provide 'md-block-ids)

;;; md-block-ids.el ends here
