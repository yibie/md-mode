;;; md-render-block.el --- Block-level Markdown rendering -*- lexical-binding: t; -*-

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

;; Passes for Markdown blocks that keep their line structure: thematic
;; breaks, GitHub callouts, block quotes and fenced source panels.  Also
;; the continuation layout that indents wrapped list items and headings.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'md-render-core)

;;;; Dividers

(defun md-render--style-dividers (avoid-ranges)
  "Draw thematic breaks outside AVOID-RANGES as a rule."
  (let ((case-fold-search nil)
        (rule (concat (propertize (make-string 12 ?\s) 'face '(:underline t))
                      "\n")))
    (goto-char (point-min))
    (while (re-search-forward
            "^[ \t]*\\(?:\\*\\{3,\\}\\|-\\{3,\\}\\|_\\{3,\\}\\)[ \t]*$" nil t)
      (let ((start (match-beginning 0))
            (end (match-end 0)))
        (unless (or (= start end)
                    (md-render-in-avoid-range-p start end avoid-ranges))
          (add-text-properties
           start end
           `(display ,rule
                     md-render-frozen t
                     rear-nonsticky (display md-render-frozen))))
        (unless (eobp)
          (forward-char 1))))))

;;;; Callouts

(defconst md-render--callout-accents
  '(("note" . font-lock-constant-face)
    ("info" . font-lock-constant-face)
    ("todo" . font-lock-constant-face)
    ("abstract" . success) ("summary" . success) ("tldr" . success)
    ("tip" . success) ("hint" . success)
    ("success" . success) ("check" . success) ("done" . success)
    ("important" . font-lock-keyword-face)
    ("example" . font-lock-keyword-face)
    ("question" . warning) ("help" . warning) ("faq" . warning)
    ("warning" . warning) ("attention" . warning)
    ("caution" . error)
    ("failure" . error) ("fail" . error) ("missing" . error)
    ("danger" . error) ("error" . error) ("bug" . error)
    ("quote" . shadow) ("cite" . shadow))
  "Callout types of GitHub and Obsidian with their accent faces.
Types are in lower case.  Any other type looks like a note.")

(defconst md-render--callout-regexp
  "\\(\\[!\\([[:alnum:]_-]+\\)\\]\\([+-]?\\)[ \t]*\\)\\([^\n]*\\)"
  "Regexp for the marker of a callout and the title after it.
Group 1 is the marker with the blanks after it, 2 its type, 3 the sign
that says whether the callout starts open or folded, and 4 the title.")

(defun md-render--panel-prefix (face)
  "Return the line prefix of a tinted panel drawn in FACE.
Two plain columns of margin precede two columns of panel background,
so every panel's left edge lines up."
  (concat "  " (propertize "  " 'face face)))

(defun md-render--callout-face (accent)
  "Return the panel face of a callout whose kind is drawn in ACCENT.
The panel background is ACCENT's color faded into the default
background by `md-render-callout-tint'.  When either color is unknown,
as on some terminals, fall back to `md-render-callout'."
  (let ((foreground (face-foreground accent nil t))
        (background (face-background 'default nil t)))
    (if (and (stringp foreground) (color-defined-p foreground)
             (stringp background) (color-defined-p background))
        `((:background
           ,(apply #'color-rgb-to-hex
                   (append (cl-mapcar (lambda (tint base)
                                        (+ (* md-render-callout-tint tint)
                                           (* (- 1 md-render-callout-tint)
                                              base)))
                                      (color-name-to-rgb foreground)
                                      (color-name-to-rgb background))
                           '(2)))
           :extend t)
          md-render-callout)
      'md-render-callout)))

(defun md-render--callout-accent (type)
  "Return the accent face of callouts of TYPE."
  (alist-get (downcase type) md-render--callout-accents
             'font-lock-constant-face nil #'equal))

(defun md-render--fold-callout (fold hide)
  "Hide the body of the callout FOLD if HIDE is non-nil, else show it.
An overlay hides it, so that hidden comments inside stay hidden."
  (when-let* ((start (text-property-any (point-min) (point-max)
                                        'md-render-callout-body fold))
              (end (next-single-property-change
                    start 'md-render-callout-body nil (point-max)))
              (title (text-property-any (point-min) (point-max)
                                        'md-render-callout-fold fold))
              (shown (get-text-property title 'display)))
    (remove-overlays start end 'md-render-callout-body fold)
    (when hide
      (let ((overlay (make-overlay start end)))
        (overlay-put overlay 'md-render-callout-body fold)
        (overlay-put overlay 'invisible t)
        (overlay-put overlay 'evaporate t)))
    (with-silent-modifications
      (put-text-property
       title (next-single-property-change title 'display) 'display
       (concat (propertize (if hide "▸" "▾")
                           'face (get-text-property 0 'face shown))
               (substring shown 1))))))

(defun md-render--toggle-callout ()
  "Fold or unfold the callout whose title is at point."
  (interactive)
  (when-let* ((fold (get-text-property (point) 'md-render-callout-fold)))
    (md-render--fold-callout
     fold
     (not (seq-some (lambda (overlay)
                      (eq (overlay-get overlay 'md-render-callout-body) fold))
                    (overlays-in (point-min) (point-max)))))))

(defun md-render--callout-title (fold face)
  "Show the callout marker just matched as a title in FACE.
Match `md-render--callout-regexp' first.  The type is the title unless
the marker has one.  A non-nil FOLD marks a callout that can be folded:
show a sign for that first, which folds it.  Return the sign, or nil."
  (let* ((start (match-beginning 1))
         (sign (and fold (if (equal (match-string 3) "-") "▸" "▾")))
         (given (< (match-beginning 4) (match-end 4)))
         (shown (concat (and sign (concat sign " "))
                        (unless given
                          (capitalize (match-string-no-properties 2))))))
    (put-text-property start (match-end 1) 'display
                       (propertize shown 'face face))
    (add-face-text-property (match-beginning 4) (match-end 0) face)
    (when fold
      ;; Not on the title itself, which may hold links.
      (add-text-properties
       start (match-end 1)
       `(md-render-callout-fold ,fold
                                keymap ,(md-render--action-map
                                         #'md-render--toggle-callout)
                                mouse-face highlight)))
    sign))

(defun md-render--style-callouts (avoid-ranges)
  "Render the callouts of GitHub and Obsidian outside AVOID-RANGES."
  (let ((case-fold-search nil)
        (regexp (concat "^[ \t]*\\(>[ \t]*\\)" md-render--callout-regexp "\n")))
    (goto-char (point-min))
    (while (re-search-forward regexp nil t)
      (let ((start (match-beginning 0)))
        (unless (md-render-in-avoid-range-p start (point) avoid-ranges)
          (while (looking-at "[ \t]*>[^\n]*\n")
            (goto-char (match-end 0)))
          (goto-char (md-render--decorate-callout start (point))))))))

(defun md-render--decorate-callout (start end)
  "Draw the callout from START to END as a panel and return its end.

Each line's `>' and the blank after it become the panel's left padding.
A further `>' shows as a bar, and the marker of a callout after it as a
title.  Like a source panel, the callout gets a padding line above and
below; they are decoration without Markdown source."
  (goto-char start)
  (looking-at "[ \t]*>[ \t]*")
  (goto-char (match-end 0))
  (looking-at md-render--callout-regexp)
  (let* ((type (match-string-no-properties 2))
         (kind (intern (upcase type)))
         (accent (md-render--callout-accent type))
         (face (md-render--callout-face accent))
         (title-face `(md-render-callout-title ,accent ,@(ensure-list face)))
         (fold (and (< (match-beginning 3) (match-end 3)) (list kind)))
         (first-marker-end (match-beginning 1))
         (body (match-end 0))
         (padding (propertize "  " 'face face))
         (prefix (concat "  " padding))
         (bar (concat (propertize "┃" 'face 'md-render-blockquote-bar) " "))
         (carried (md-render--carry-properties start))
         (end (copy-marker end))
         (folded (equal (md-render--callout-title fold title-face) "▸")))
    (add-face-text-property start end face t)
    (add-text-properties
     start end
     `(md-render-callout ,kind
                         md-render-frozen t
                         line-prefix "  "
                         wrap-prefix ,prefix
                         rear-nonsticky (md-render-callout md-render-frozen)))
    (when (and fold (< body (1- end)))
      (put-text-property body (1- end) 'md-render-callout-body fold)
      (when folded
        (md-render--fold-callout fold t)))
    (save-excursion
      (goto-char start)
      (while (< (point) end)
        (when (looking-at "[ \t]*\\(>[ \t]?\\)")
          (put-text-property (match-beginning 1)
                             (if (= (point) start)
                                 first-marker-end
                               (match-end 1))
                             'display padding)
          (goto-char (match-end 1))
          (while (looking-at ">[ \t]?")
            (put-text-property (point) (match-end 0) 'display bar)
            (goto-char (match-end 0)))
          (when (and (> (pos-bol) start)
                     (looking-at md-render--callout-regexp))
            (md-render--callout-title
             nil `(md-render-callout-title
                   ,(md-render--callout-accent
                     (match-string-no-properties 2))))))
        (forward-line 1)))
    (let ((pad (lambda ()
                 (let ((from (point)))
                   (insert (propertize "\n"
                                       'face face
                                       'line-prefix prefix
                                       'wrap-prefix prefix
                                       'md-render-callout kind
                                       'md-render-source ""
                                       'md-render-non-trimmable t
                                       'rear-nonsticky
                                       '(md-render-non-trimmable)))
                   (when carried
                     (add-text-properties from (point) carried))))))
      (goto-char end)
      (funcall pad)
      (let ((after (point)))
        (goto-char start)
        (funcall pad)
        (+ after 1)))))

;;;; Block quotes

(defun md-render--style-blockquotes (avoid-ranges)
  "Render block quote lines outside AVOID-RANGES.
Each `>' shows as a bar, and the line is indented like a source panel
so quotes and panels share one left edge."
  (let ((case-fold-search nil)
        (bar (propertize "┃" 'face 'md-render-blockquote-bar)))
    (goto-char (point-min))
    (while (re-search-forward "^\\([ \t]*>[ \t>]*\\)[^\n]*\n" nil t)
      (let* ((start (match-beginning 0))
             (prefix-end (match-end 1))
             (end (match-end 0))
             (markers (mapconcat (lambda (char)
                                   (if (eq char ?>) bar (string char)))
                                 (match-string-no-properties 1) "")))
        (unless (or (md-render-in-avoid-range-p start end avoid-ranges)
                    (get-text-property start 'md-render-callout))
          (save-excursion
            (goto-char start)
            (while (search-forward ">" prefix-end t)
              (put-text-property (1- (point)) (point) 'display bar)))
          (add-face-text-property start (1- end) 'md-render-blockquote)
          (add-text-properties
           start end
           `(md-render-frozen t
                              line-prefix "  "
                              wrap-prefix ,(concat "  " markers)
                              rear-nonsticky (md-render-frozen))))))))

;;;; Fenced source blocks

(defun md-render--language-mode (language)
  "Return the major mode for fence LANGUAGE, or nil when there is none."
  (let ((name (downcase (string-trim (or language "")))))
    (unless (string-empty-p name)
      (let ((mode (intern (concat (or (cdr (assoc name
                                                  md-render-language-mapping))
                                      name)
                                  "-mode"))))
        (and (fboundp mode) mode)))))

(defun md-render--highlight-code (code language)
  "Return CODE fontified by the major mode of LANGUAGE.
CODE is returned unchanged when LANGUAGE has no major mode."
  (if-let* ((mode (md-render--language-mode language)))
      (with-temp-buffer
        (insert code)
        (let ((inhibit-message t))
          (delay-mode-hooks (funcall mode)))
        (font-lock-ensure)
        (buffer-string))
    code))

(defun md-render--layer-faces (text offset)
  "Prepend the faces of TEXT onto the buffer starting at OFFSET."
  (let ((pos 0))
    (while (< pos (length text))
      (let ((face (get-text-property pos 'face text))
            (next (next-single-property-change pos 'face text (length text))))
        (when face
          (let ((start (+ offset pos))
                (end (+ offset next)))
            (if (and (consp face) (not (keywordp (car face))))
                (dolist (layer (reverse face))
                  (add-face-text-property start end layer))
              (add-face-text-property start end face))))
        (setq pos next)))))

(defun md-render--copy-source-block ()
  "Copy the body of the source block after point to the kill ring."
  (interactive)
  (let* ((start (next-single-property-change
                 (point) 'md-render-source-block-body))
         (end (and start
                   (get-text-property start 'md-render-source-block-body)
                   (next-single-property-change
                    start 'md-render-source-block-body nil (point-max)))))
    (when end
      (kill-new (buffer-substring-no-properties start end))
      (message "Copied"))))

(defun md-render--announce-copy (_window _old-position direction)
  "Explain how to copy a source block when DIRECTION is `entered'."
  (when (eq direction 'entered)
    (message "Press RET to copy")))

(defconst md-render--source-block-prefix
  (md-render--panel-prefix 'md-render-source-block)
  "Line prefix that indents the panel of a fenced source block.")

(defun md-render--source-block-vpad ()
  "Return a newline that pads a source block panel."
  (propertize "\n"
              'face 'md-render-source-block
              'line-prefix md-render--source-block-prefix
              'wrap-prefix md-render--source-block-prefix
              'md-render-non-trimmable t
              'rear-nonsticky '(md-render-non-trimmable)))

(defun md-render--source-block-label (language)
  "Return the copy label for a source block in LANGUAGE."
  (propertize (concat (if (string-empty-p language) "snippet" language)
                      " " md-render-source-block-copy-symbol)
              'face 'md-render-source-block-language
              'mouse-face 'highlight
              'pointer 'hand
              'keymap (md-render--action-map #'md-render--copy-source-block)
              'cursor-sensor-functions (list #'md-render--announce-copy)
              'md-render-frozen t
              'rear-nonsticky '(md-render-frozen)
              'line-prefix md-render--source-block-prefix
              'wrap-prefix md-render--source-block-prefix))

(defun md-render--find-closing-fence (ticks body-start)
  "Return the match of the fence closing TICKS after BODY-START, or nil.
The match data then covers the closing line."
  (let ((closer (concat "^[ \t]*" (regexp-quote ticks)
                        "[ \t]*\\(?:\n\\|\\'\\)"))
        (found nil))
    (while (and (not found) (re-search-forward closer nil t))
      (when (> (match-beginning 0) body-start)
        (setq found t)))
    found))

(defun md-render--style-source-blocks (highlight)
  "Render complete fenced blocks as panels, fontified when HIGHLIGHT."
  (let ((case-fold-search nil))
    (goto-char (point-min))
    (while (re-search-forward
            "^[ \t]*\\(`\\{3,\\}\\)[ \t]*\\([[:alnum:]+#-]*\\)[ \t]*\n" nil t)
      (let ((open-start (match-beginning 0))
            (body-start (match-end 0))
            (ticks (match-string-no-properties 1))
            (language (match-string-no-properties 2)))
        (if (and (not (get-text-property body-start 'md-render-frozen))
                 (md-render--find-closing-fence ticks body-start))
            (goto-char
             (md-render--render-source-block
              :open-start open-start :body-start body-start
              :close-start (match-beginning 0) :close-end (match-end 0)
              :language language :highlight highlight))
          (goto-char body-start))))))

(cl-defun md-render--render-source-block
    (&key open-start body-start close-start close-end language highlight)
  "Turn one fenced block into a panel and return the end of its body.
OPEN-START and BODY-START bound the opening fence line; CLOSE-START and
CLOSE-END bound the closing one.  LANGUAGE labels the panel, and the
body is fontified in its mode when HIGHLIGHT is non-nil."
  (let* ((source (buffer-substring-no-properties open-start close-end))
         (body-end (1- close-start))
         (body (buffer-substring-no-properties body-start body-end))
         (styled (if highlight (md-render--highlight-code body language) body))
         (carried (md-render--carry-properties body-start))
         (prefix md-render--source-block-prefix))
    (delete-region close-start close-end)
    (delete-region open-start body-start)
    (let* ((start open-start)
           (content-end (+ start (length body)))
           (panel-end (1+ content-end)))
      (put-text-property start panel-end 'face 'md-render-source-block)
      (md-render--layer-faces styled start)
      (add-text-properties
       start panel-end
       `(md-render-frozen t
                          md-render-non-trimmable t
                          rear-nonsticky (md-render-frozen
                                          md-render-non-trimmable)
                          line-prefix ,prefix
                          wrap-prefix ,prefix))
      (goto-char start)
      (insert (md-render--source-block-vpad)
              (md-render--source-block-label language)
              (md-render--source-block-vpad)
              (md-render--source-block-vpad))
      (let* ((header-end (point))
             (content-end (+ header-end (length body)))
             (panel-end (1+ content-end)))
        (when carried
          (add-text-properties start header-end carried))
        (put-text-property header-end content-end
                           'md-render-source-block-body t)
        (goto-char panel-end)
        (insert (md-render--source-block-vpad))
        (when carried
          (add-text-properties panel-end (point) carried))
        (put-text-property start (point) 'md-render-source "")
        (when (member (downcase language) '("typst" "typ"))
          (put-text-property start (point) 'md-render-typst-body body))
        ;; A blank body has no text, so its panel newline holds the source.
        (put-text-property header-end (max content-end (1+ header-end))
                           'md-render-source source)
        content-end))))

(defun md-render-source-block-at-point (&optional pos)
  "Return the body of the source block at POS, or at point, or nil."
  (let ((pos (or pos (point))))
    (when (get-text-property pos 'md-render-source-block-body)
      (buffer-substring-no-properties
       (or (previous-single-property-change
            (1+ pos) 'md-render-source-block-body)
           (point-min))
       (next-single-property-change
        pos 'md-render-source-block-body nil (point-max))))))

;;;; Continuation layout

(defun md-render--remove-owned-wrap-prefixes ()
  "Remove the wrap prefixes the continuation layout added."
  (dolist (run (md-render--property-runs 'md-render-wrap-prefix))
    (remove-text-properties (car run) (cdr run)
                            '(wrap-prefix nil md-render-wrap-prefix nil))))

(defun md-render--clear-layout-state ()
  "Remove owned continuation prefixes and line contexts from the buffer."
  (with-silent-modifications
    (md-render--remove-owned-wrap-prefixes)
    (remove-text-properties (point-min) (point-max)
                            '(md-render-line-context nil))))

(defun md-render--laid-out-line-p (pos)
  "Return non-nil when the line starting at POS already has a layout."
  (or (get-text-property pos 'md-render-frozen)
      (get-text-property pos 'line-prefix)
      (get-text-property pos 'wrap-prefix)))

(defconst md-render--list-item-regexp
  "\\([ \t]*\\)\\(?:\\([-+*]\\)\\|\\([0-9]+[.)]\\)\\)\\([ \t]+\\)"
  "Regexp for the indentation, bullet or number, and gap of a list item.")

(defconst md-render--spaced-break-regexp
  "[ \t]*\\([-*_]\\)\\(?:[ \t]*\\1\\)\\{2,\\}[ \t]*$"
  "Regexp for a thematic break, which may look like a list item.")

(defun md-render--list-items (avoid-ranges)
  "Return the list items outside AVOID-RANGES with their groups.
An item is (START INDENT-END MARKER-END GAP-END BULLET GROUP), where
BULLET is non-nil for an unordered item.  A group holds sibling items
as (INDENT PARENT DEPTH SLOT KIND); SLOT is the widest marker slot
among them, in character widths, and KIND is their bullet or delimiter."
  (let (items stack)
    (goto-char (point-min))
    (while (< (point) (point-max))
      (let ((start (point)))
        (cond
         ((= start (pos-eol)))
         ((and (looking-at md-render--list-item-regexp)
               (not (md-render--laid-out-line-p start))
               (not (md-render-in-avoid-range-p start (1+ start) avoid-ranges))
               (not (save-match-data
                      (looking-at md-render--spaced-break-regexp))))
          (let ((indent (current-indentation))
                (kind (char-before (or (match-end 2) (match-end 3))))
                ;; Digits are wider than the average character of a
                ;; proportional font.
                (slot (if (match-beginning 2)
                          md-render-list-marker-width
                        (max md-render-list-marker-width
                             (* 1.5 (- (match-end 3) (match-beginning 3)))))))
            (while (and stack (> (caar stack) indent))
              (pop stack))
            ;; A different bullet or delimiter starts another list.
            (when (and stack (= (caar stack) indent)
                       (/= (nth 4 (car stack)) kind))
              (pop stack))
            (unless (and stack (= (caar stack) indent))
              (push (list indent (car stack) (length stack) 0 kind) stack))
            (setf (nth 3 (car stack)) (max slot (nth 3 (car stack))))
            (push (list start (match-end 1) (or (match-end 2) (match-end 3))
                        (match-end 4) (and (match-beginning 2) t) (car stack))
                  items)))
         ((zerop (current-indentation)) (setq stack nil))))
      (forward-line 1))
    (nreverse items)))

(defun md-render--list-column (group)
  "Return the column where the markers of GROUP start."
  (if-let* ((parent (nth 1 group)))
      (+ (md-render--list-column parent) (nth 3 parent))
    (car group)))

(defun md-render--list-bullet (depth)
  "Return the bullet for an unordered item at nesting DEPTH, or nil."
  (when-let* ((bullets md-render-list-bullets)
              (bullet (nth (% depth (length bullets)) bullets))
              ((seq-every-p #'char-displayable-p bullet)))
    (propertize bullet 'face 'md-render-list-marker)))

(defun md-render--annotate-list-lines (avoid-ranges)
  "Lay out the markers of list items outside AVOID-RANGES.
Show bullets in place of the written ones, start the text of sibling
items at one column, and record that column for wrapped lines."
  (dolist (item (md-render--list-items avoid-ranges))
    (pcase-let* ((`(,start ,indent-end ,marker-end ,gap-end ,bullet ,group)
                  item)
                 (column (md-render--list-column group))
                 (text (+ column (nth 3 group))))
      (when (< start indent-end)
        (put-text-property start indent-end 'display
                           `(space :align-to (,column . width))))
      (if-let* ((glyph (and bullet
                            (md-render--list-bullet (nth 2 group)))))
          (put-text-property indent-end marker-end 'display glyph)
        (put-text-property indent-end marker-end
                           'face 'md-render-list-marker))
      (put-text-property marker-end gap-end 'display
                         `(space :align-to (,text . width)))
      (put-text-property start (1+ start) 'md-render-line-context
                         (list :kind 'list :column text)))))

(defun md-render--continuation-prefix (context)
  "Return the wrap prefix for a line with CONTEXT, or nil."
  (pcase (plist-get context :kind)
    ('list `(space :align-to (,(plist-get context :column) . width)))
    ('heading (propertize (make-string (plist-get context :level) ?\s)
                          'face (plist-get context :face)))))

(cl-defun md-render-apply-continuation-layout (&key enabled)
  "Indent wrapped continuation lines of list items and headings.
Remove the prefixes this function added before; when ENABLED is
non-nil, add fresh ones.  Only text properties change."
  (save-excursion
    (with-silent-modifications
      (md-render--remove-owned-wrap-prefixes)
      (when enabled
        (goto-char (point-min))
        (while (< (point) (point-max))
          (let ((start (point))
                (end (pos-eol)))
            (when-let* (((< start end))
                        ((not (md-render--laid-out-line-p start)))
                        (prefix (md-render--continuation-prefix
                                 (get-text-property
                                  start 'md-render-line-context))))
              (add-text-properties start end
                                   `(wrap-prefix ,prefix
                                                 md-render-wrap-prefix t))))
          (forward-line 1))))))

(provide 'md-render-block)
;;; md-render-block.el ends here
