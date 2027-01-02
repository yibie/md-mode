;;; md-mode.el --- Edit and render Markdown buffers -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie

;; Author: yibie <https://github.com/yibie>
;; Assisted-by: Codex:gpt-5.5
;; URL: https://github.com/yibie/md-mode
;; Version: 0.5.0
;; Package-Requires: ((emacs "29.1") (textui "0.7.0") (embark "1.1"))
;; Keywords: wp, convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation; either version 3, or (at your option)
;; any later version.

;; This file is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this file.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `md-mode' keeps Markdown source editable while font-lock displays its
;; structure.  A complete read-only rendering remains available on demand.
;; `md-mode-show-source' reconstructs the exact source before editing, saving,
;; reverting, or changing major modes.

;;; Code:

;; Settings made under the old name apply before `md-block' is loaded.
(define-obsolete-variable-alias 'md-block-directory 'md-notes-directory
  "0.6.0")

(require 'md-block-ids)
(require 'md-property-inline)
(require 'md-link)
(require 'md-render)
(require 'cl-lib)
(require 'face-remap)
(require 'fringe)
(require 'imenu)
(require 'outline)
(require 'seq)
(require 'subr-x)
(require 'text-property-search)
(require 'textui)

(declare-function md-block-open-link "md-block" (target))
(declare-function md-store-note-saved "md-store" ())

(defgroup md nil
  "Edit and render Markdown buffers."
  :group 'text)

(defvar-local md-mode--rendered-p nil
  "Non-nil when the current buffer displays rendered Markdown.")

(defvar-local md-mode--rendered-source nil
  "Markdown source of the rendered view as (BUFFER CHAR-TICK . SOURCE).
SOURCE is valid only in BUFFER while its character tick is CHAR-TICK.")

(defvar-local md-mode--render-after-save-p nil
  "Non-nil when a successful save should restore the rendered view.")

(defvar-local md-mode--table-widgets nil
  "Table widgets attached to the current rendered Markdown view.")

(defvar-local md-mode--table-widget-width nil
  "Width used for table widgets in the current rendered view.")

(defvar-local md-mode--table-relayout-timer nil
  "Idle timer pending a table widget relayout, or nil.")

(defvar-local md-mode--table-bounds-cache nil
  "Cached table bounds as (CHAR-TICK MIN MAX . BOUNDS).
CHAR-TICK and the accessible MIN and MAX positions determine validity.")

(defcustom md-mode-auto-align-tables nil
  "When non-nil, align Markdown tables when entering `md-mode'."
  :type 'boolean
  :group 'md)

(defcustom md-mode-fold-front-matter-on-open nil
  "When non-nil, fold front matter when entering `md-mode'."
  :type 'boolean
  :group 'md)

(defcustom md-mode-table-relayout-delay 0.15
  "Seconds of idle time before rendered tables follow a window resize.

Relaying out a large table measures thousands of strings, so
doing it synchronously on every step of a window drag makes the
drag feel sluggish.  Resizes are debounced by this delay: the
tables keep their previous layout while the window is moving and
relayout once it settles.  Set to 0 to relayout immediately."
  :type 'number
  :group 'md-mode)

(defcustom md-mode-clip-wide-tables nil
  "When non-nil, clip table rows wider than the window.

By default wide rows overflow the window edge with
`truncate-lines' enabled, so the rest of the row can be reached
with horizontal scrolling (`scroll-right', bound to
\\[scroll-right]).

When non-nil, overflowing rows end at the window edge with dots
in the right fringe instead.

Markdown table rows must stay on one line in the source, so this
option only chooses between leaving the overflow scrollable and
clipping it.  `truncate-lines' applies to the whole buffer, not
just tables."
  :type 'boolean
  :group 'md
  :set (lambda (symbol value)
         (set-default symbol value)
         (dolist (buffer (buffer-list))
           (with-current-buffer buffer
             (when (derived-mode-p 'md-mode)
               (md-mode--apply-table-clipping))))))

(defcustom md-render-wrap-lines nil
  "When non-nil, wrap long lines in rendered Markdown views.

Rendered lines use word wrapping and continuation prefixes that keep
list items aligned with their content and preserve heading context.
When nil, rendered views retain their horizontal-scrolling behavior."
  :type 'boolean
  :group 'md-render
  :set (lambda (symbol value)
         (set-default symbol value)
         (dolist (buffer (buffer-list))
           (with-current-buffer buffer
             (when (and (derived-mode-p 'md-mode)
                        md-mode--rendered-p)
               (md-mode--apply-rendered-wrapping))))))

(defcustom md-mode-use-markdown-mode-faces t
  "When non-nil, reuse available `markdown-mode' faces.

Only faces that are already defined are reused.  This option does
not load or require `markdown-mode'."
  :type 'boolean
  :group 'md)

(defcustom md-mode-toc-side 'left
  "Side on which to display the Markdown table of contents."
  :type '(choice (const :tag "Left" left)
                 (const :tag "Right" right))
  :group 'md)

(defcustom md-mode-toc-width 30
  "Width in columns of the Markdown table of contents."
  :type 'natnum
  :group 'md)

(defface md-mode-callout
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face for GitHub-style Markdown callout markers."
  :group 'md)

(defface md-mode-markup
  '((t :inherit shadow))
  "Face for editable Markdown delimiters."
  :group 'md)

(defvar-local md-mode--render-word-wrap nil
  "Value of `word-wrap' saved before entering rendered Markdown view.")

(defvar-local md-mode--render-word-wrap-saved-p nil
  "Non-nil when `md-mode--render-word-wrap' contains a saved value.")

(defvar-local md-mode--render-truncate-partial-width-windows nil
  "Value of `truncate-partial-width-windows' saved before rendering.")

(defvar-local md-mode--render-truncate-partial-width-windows-saved-p nil
  "Non-nil when the partial-width truncation value was saved.")

(defvar-local md-mode--render-visual-line nil
  "Value of `visual-line-mode' saved before rendering.")

(defvar-local md-mode--render-visual-line-saved-p nil
  "Non-nil when `md-mode--render-visual-line' contains a saved value.")

(defvar-local md-mode--toc-buffer nil
  "Table of contents buffer associated with this Markdown buffer.")

(defvar-local md-mode--toc-source-buffer nil
  "Markdown source buffer associated with this TOC buffer.")

(defvar-local md-mode--toc-markers nil
  "Heading markers currently displayed in this TOC buffer.")

(defvar-local md-mode--toc-dirty-p nil
  "Non-nil when the associated TOC needs to be refreshed.")

(defvar-local md-mode--toc-refreshing-p nil
  "Non-nil while the current TOC buffer is being rebuilt.")

(define-fringe-bitmap
  'md-mode--table-overflow-dots
  [0 0 0 0 0 0 0 0 0 0 0 219 219] nil nil 'center)

(defvar-keymap md-mode-style-map
  :doc "Keymap for inserting Markdown links and styled blocks."
  "l" #'md-mode-insert-link
  "i" #'md-mode-insert-image
  "q" #'md-mode-insert-blockquote
  "c" #'md-mode-insert-code
  "a" #'md-mode-insert-callout)

(defvar-keymap md-mode--toc-mode-map
  :parent special-mode-map
  "RET" #'md-mode--toc-visit
  "<mouse-1>" #'md-mode--toc-mouse-visit
  "g" #'md-mode--toc-refresh
  "q" #'md-mode--toc-quit)

(define-derived-mode md-mode--toc-mode special-mode "MD TOC"
  "Major mode for a Markdown table of contents."
  (setq-local truncate-lines t)
  (add-hook 'kill-buffer-hook #'md-mode--toc-detach nil t))

(autoload 'md-block-mark "md-block" nil t)
(autoload 'md-block-copy "md-block" nil t)
(autoload 'md-block-add-id "md-block" nil t)
(autoload 'md-block-copy-link "md-block" nil t)
(autoload 'md-block-add-missing-ids "md-block" nil t)
(autoload 'md-block-auto-ids "md-block")
(autoload 'md-block-insert-link "md-block" nil t)
(autoload 'md-block-insert-embed "md-embed" nil t)
(autoload 'md-block-toggle-embed "md-embed" nil t)
(autoload 'md-block-copy-children "md-embed" nil t)
(autoload 'md-block-visit-embed "md-embed" nil t)
(autoload 'md-embed-prepare-render "md-embed")
(autoload 'md-view-prepare-render "md-view")
(autoload 'md-view-start "md-view")
(autoload 'md-view-stop "md-view")
(autoload 'md-view-insert "md-view" nil t)
(autoload 'md-block-jump "md-block" nil t)
(autoload 'md-block-show-backlinks "md-block" nil t)
(autoload 'md-block-backlinks-mode "md-backlinks" nil t)
(autoload 'md-block-refresh-backlinks "md-backlinks" nil t)
(autoload 'md-block-toggle-backlinks "md-backlinks" nil t)
(autoload 'md-block-visit-backlink "md-backlinks" nil t)
(autoload 'md-block-move-to "md-block-move" nil t)
(autoload 'md-block-undo-move "md-block-move" nil t)
(autoload 'md-notes-command-menu "md-notes" nil t)
(autoload 'md-notes-switch "md-notes" nil t)
(autoload 'md-notes-new "md-notes" nil t)
(autoload 'md-daily-today "md-daily" nil t)
(autoload 'md-daily-goto "md-daily" nil t)
(autoload 'md-daily-previous "md-daily" nil t)
(autoload 'md-daily-next "md-daily" nil t)
(autoload 'md-daily-view "md-daily" nil t)
(autoload 'md-daily-insert-link "md-daily" nil t)
(autoload 'md-daily-open-name "md-daily")
(add-hook 'md-wiki-create-functions #'md-daily-open-name)
(autoload 'md-notes-search "md-notes" nil t)
(autoload 'md-notes-references "md-notes" nil t)
(autoload 'md-block-edit-embed "md-embed-edit" nil t)
(autoload 'md-block-undo-embed-edit "md-embed-edit" nil t)
(autoload 'md-notes-set-property "md-property" nil t)
(autoload 'md-property-panel "md-property-panel" nil t)
(autoload 'md-property-database "md-database" nil t)
(autoload 'md-code-run "md-code" nil t)
(autoload 'md-task-agenda "md-task" nil t)
(autoload 'md-task-today "md-task" nil t)
(autoload 'md-task-week "md-task" nil t)
(autoload 'md-tag-find "md-database" nil t)
(autoload 'md-task-calendar "md-task" nil t)
(autoload 'md-task-list "md-task" nil t)
(autoload 'md-property-check-types "md-property-schema" nil t)
(autoload 'md-notes-database "md-database" nil t)
(autoload 'md-wiki-open "md-wiki")
(autoload 'md-wiki-embedder "md-wiki")
(autoload 'md-card-function "md-card")
(autoload 'md-video-open "md-video")
(autoload 'md-video-insert-time "md-video" nil t)
(autoload 'md-video-pause "md-video" nil t)
(add-hook 'md-link-open-functions #'md-video-open)
(autoload 'md-wiki-create "md-wiki" nil t)
(autoload 'md-wiki-uncreated "md-wiki" nil t)
(autoload 'md-wiki-mentions "md-wiki" nil t)
(autoload 'md-wiki-completion-at-point "md-wiki")
(autoload 'md-notes-kanban "md-database" nil t)
(autoload 'md-board-mode "md-board" nil t)
(autoload 'md-board-open "md-board" nil t)
(autoload 'md-board-add-note "md-board" nil t)
(autoload 'md-board-add-block "md-board" nil t)
(autoload 'md-board-insert-note "md-board" nil t)
(autoload 'md-board-refresh "md-board" nil t)
(autoload 'md-board-write-relation "md-board-relations" nil t)
(autoload 'md-board-rename-relation "md-board-relations" nil t)
(autoload 'md-board-reverse-relation "md-board-relations" nil t)
(autoload 'md-board-remove-relation "md-board-relations" nil t)
(autoload 'md-board-detach-relation "md-board-relations" nil t)
(autoload 'md-board-undo-relation "md-board-relations" nil t)
(autoload 'md-graph-send-to-board "md-graph" nil t)
(autoload 'md-notes-graph "md-graph" nil t)
(autoload 'md-notes-global-graph "md-graph-atlas" nil t)
(autoload 'md-notes-block-graph "md-graph-atlas" nil t)
(autoload 'md-graph-focus-block "md-graph-atlas" nil t)
(autoload 'md-store-refresh "md-store" nil t)
(autoload 'md-property-refresh-completions "md-store" nil t)
(autoload 'md-store-clear "md-store" nil t)
(autoload 'md-block-recover "md-block-move" nil t)
(autoload 'md-export-hard-wrap "md-export" nil t)
(autoload 'md-export-typst "md-export" nil t)
(autoload 'md-export-typst-pdf "md-export" nil t)
(autoload 'md-act "md-actions" nil t)
(autoload 'md-embark-mode "md-actions" nil t)

(defvar-keymap md-mode-block-map
  :doc "Keys for what is done many times a day and needs no object at point.
It has no key until `md-mode-command-prefix' names one.  Everything
else is an action of `embark-act'."
  "." #'md-daily-today
  "n" #'md-notes-new
  "f" #'md-notes-switch
  "/" #'md-notes-search
  "l" #'md-block-insert-link)

(defvar-keymap md-mode-map
  :parent text-mode-map
  "M-RET" #'md-mode-insert-list-item
  "M-S-RET" #'md-mode-insert-todo-item
  "M-S-<return>" #'md-mode-insert-todo-item
  "C-c C-c" #'md-mode-context-action
  "C-RET" #'md-mode-insert-heading
  "M-<up>" #'md-mode-move-up
  "M-<down>" #'md-mode-move-down
  "M-S-<left>" #'md-mode-delete-table-column
  "M-S-<right>" #'md-mode-insert-table-column
  "M-S-<up>" #'md-mode-delete-table-row
  "M-S-<down>" #'md-mode-insert-table-row
  "M-<left>" #'md-mode-promote-heading
  "M-<right>" #'md-mode-demote-heading
  "TAB" #'md-mode-tab
  "S-TAB" #'md-mode-backtab
  "<backtab>" #'md-mode-backtab
  "C-c C-n" #'md-mode-next-heading
  "C-c C-p" #'md-mode-previous-heading
  "C-c C-u" #'md-mode-up-heading
  "C-c C-f" #'md-mode-forward-same-level
  "C-c C-b" #'md-mode-backward-same-level
  "C-c C-j" #'md-mode-goto-heading
  "C-c C-o" #'md-mode-open-at-point
  "C-c C-t" #'md-mode-toggle-toc
  "C-c |" #'md-mode-table
  "C-c -" #'md-mode-cycle-list-marker
  "M-h" #'md-mode-mark-element
  "C-c @" #'md-mode-mark-subtree
  "C-c C-l" #'md-mode-insert-link
  "C-c C-i" #'md-mode-insert-image
  "C-c C-s" md-mode-style-map
  "C-c C-v" #'md-mode-toggle-markup)

(defun md-mode--set-command-prefix (symbol key)
  "Set SYMBOL to KEY and move `md-mode-block-map' to that prefix key."
  (when-let* (((boundp symbol))
              (old (symbol-value symbol))
              ((eq (keymap-lookup md-mode-map old) md-mode-block-map)))
    (keymap-unset md-mode-map old t))
  (set-default symbol key)
  (when key
    (keymap-set md-mode-map key md-mode-block-map)))

(defcustom md-mode-command-prefix nil
  "Prefix key of the few commands used many times a day, or nil for none.
The commands are those of `md-mode-block-map'.  Set this with
`setopt' or Customize so that the key moves.  Everything else, and
these commands too, are actions of `embark-act' in `md-embark-mode'."
  :type '(choice (const :tag "No prefix key" nil) key)
  :set #'md-mode--set-command-prefix
  :group 'md-mode)

(defvar-keymap md-render-view-map
  :doc "Keymap active while an `md-mode' buffer shows rendered Markdown."
  "SPC" #'scroll-up-command
  "DEL" #'scroll-down-command
  "S-SPC" #'scroll-down-command
  "n" #'md-mode-next-heading
  "p" #'md-mode-previous-heading
  "TAB" #'md-render-view-next-heading
  "<tab>" #'md-render-view-next-heading
  "g" #'md-mode-refresh-render)

(define-minor-mode md-render-view-mode
  "Enable the keymap for a read-only rendered Markdown view.

This minor mode is managed by `md-mode--set-rendered-p' and is not an
independent editing mode."
  :init-value nil
  :lighter nil
  :keymap md-render-view-map
  :interactive nil
  :group 'md)

(defvar-keymap md-mode--link-map
  :doc "Keymap for opening Markdown links."
  "RET" #'md-mode-open-at-point
  "<mouse-1>" #'md-mode--mouse-open-at-point)

(defconst md-mode--table-row-regexp
  "^[^\n]*|[^\n]*$"
  "Regexp matching a possible Markdown table row.")

(defconst md-mode--fence-regexp
  "^[ \t]*\\(```\\).*$"
  "Regexp matching a fenced code block delimiter.")

(defconst md-mode--heading-regexp
  "^[ \t]*\\(#\\{1,6\\}\\)[ \t]+"
  "Regexp matching an ATX Markdown heading.")

(defconst md-mode--list-item-regexp
  "^\\([ \t]*\\)\\(?:\\([-+*]\\)\\|\\([0-9]+\\)\\([.)]\\)\\)[ \t]+\\(.*\\)$"
  "Regexp matching an ordered or unordered Markdown list item.")

(defconst md-mode--todo-item-regexp
  (concat "^[ \t]*\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]+\\[\\(?:\\(?1:[ xX]\\)\\]"
          "\\|\\(?1:" md-syntax-task-state-regexp "\\)\\]\\(?:[ \t]\\|$\\)\\)")
  "Regexp matching a Markdown task item.")

(defconst md-mode--callout-types
  '("NOTE" "TIP" "IMPORTANT" "WARNING" "CAUTION")
  "Supported GitHub-style Markdown callout types.")

(defconst md-mode--markdown-face-alist
  '((md-mode-markup . markdown-markup-face)
    (md-render-bold . markdown-bold-face)
    (md-render-italic . markdown-italic-face)
    (md-render-strikethrough . markdown-strike-through-face)
    (md-render-inline-code . markdown-inline-code-face)
    (md-render-link . markdown-link-face)
    (md-render-blockquote . markdown-blockquote-face)
    (md-render-table-header . markdown-table-face)
    (md-render-table-border . markdown-table-face)
    (md-render-table-zebra . markdown-table-face)
    (md-render-source-block . markdown-code-face)
    (md-render-source-block-language . markdown-language-info-face))
  "Map md-mode faces to compatible `markdown-mode' faces.")

(defconst md-mode--heading-faces
  '(md-render-header-1
    md-render-header-2
    md-render-header-3
    md-render-header-4
    md-render-header-5
    md-render-header-6)
  "Faces used for rendered Markdown headings.")

(defun md-mode--set-heading-scaling-values (symbol values)
  "Set SYMBOL to heading scaling VALUES and update heading faces."
  (unless
      (and (proper-list-p values)
           (= (length values) (length md-mode--heading-faces))
           (seq-every-p
            (lambda (value)
              (and (floatp value) (> value 0)))
            values))
    (error "Heading scaling values must be six positive floats"))
  (set-default symbol values)
  (cl-mapc
   (lambda (face height)
     (unless (get face 'saved-face)
       (set-face-attribute face nil :height height)))
   md-mode--heading-faces values))

(defcustom md-mode-heading-scaling-values
  '(1.5 1.3 1.2 1.1 1.0 1.0)
  "Relative face heights for heading levels one through six."
  :type '(list (float :tag "Level 1")
               (float :tag "Level 2")
               (float :tag "Level 3")
               (float :tag "Level 4")
               (float :tag "Level 5")
               (float :tag "Level 6"))
  :set #'md-mode--set-heading-scaling-values
  :group 'md)

(defun md-mode--scale-heading-fallback-font ()
  "Let fallback fonts follow Markdown heading face heights."
  (when-let* ((window (get-buffer-window (current-buffer) t))
              (frame (window-frame window))
              ((display-graphic-p
                (frame-parameter frame 'display)))
              (han-position
               (save-excursion
                 (goto-char (point-min))
                 (catch 'han
                   (while (not (eobp))
                     (when (eq (aref char-script-table (char-after)) 'han)
                       (throw 'han (point)))
                     (forward-char 1)))))
              (han-font (font-at han-position window))
              (han-family (font-get han-font :family)))
    (let* ((fontsets
            (delete-dups
             (delq nil
                   (mapcar
                    (lambda (face)
                      (let ((fontset
                             (face-attribute
                              face :fontset frame 'default)))
                        (and (stringp fontset) fontset)))
                    md-mode--heading-faces))))
           (configuration (cons han-family fontsets))
           (cached
            (frame-parameter frame 'md-mode--heading-fonts-cache)))
      (when (and fontsets (not (equal configuration cached)))
        (dolist (fontset fontsets)
          (set-fontset-font
           fontset 'han (font-spec :family han-family)
           frame 'prepend))
        (set-frame-parameter
         frame 'md-mode--heading-fonts-cache configuration)
        (redraw-frame frame)))))

(defconst md-mode--front-matter-delimiter-regexp
  "^\\(?:---\\|\\.\\.\\.\\)[ \t]*$"
  "Regexp matching a Markdown front matter delimiter.")

(defun md-mode--face-colors (face)
  "Return the colors of FACE as face attributes, without its font."
  (cl-loop for attribute in '(:foreground :background)
           for color = (face-attribute face attribute nil t)
           unless (eq color 'unspecified)
           append (list attribute color)))

(defun md-mode--remap-markdown-mode-faces ()
  "Reuse compatible `markdown-mode' faces in the current buffer.
Take only the colors of the table face.  Its fixed-pitch font would
otherwise apply to headers and every other row of a rendered table."
  (when md-mode-use-markdown-mode-faces
    (pcase-dolist (`(,md-face . ,markdown-face) md-mode--markdown-face-alist)
      (when (facep markdown-face)
        (if (eq markdown-face 'markdown-table-face)
            (when-let* ((colors (md-mode--face-colors markdown-face)))
              (face-remap-add-relative md-face colors))
          (face-remap-add-relative md-face markdown-face))))))

(defun md-mode--inside-fenced-block-p (&optional position)
  "Return non-nil when POSITION or point is inside a fenced code block."
  (let ((end (or position (point)))
        inside)
    (save-match-data
      (save-excursion
        (goto-char (point-min))
        (while (re-search-forward md-mode--fence-regexp end t)
          (setq inside (not inside)))))
    inside))

(defun md-mode--front-matter-fold-bounds ()
  "Return fold bounds when point is on the front matter opener."
  (save-excursion
    (beginning-of-line)
    (when (and (bobp)
               (looking-at "^---[ \t]*$"))
      (forward-line 1)
      (let ((begin (point)))
        (when (re-search-forward
               md-mode--front-matter-delimiter-regexp nil t)
          (forward-line 1)
          (cons begin (point)))))))

(defun md-mode--fenced-block-fold-bounds ()
  "Return fold bounds when point is on a fenced code block opener."
  (save-excursion
    (beginning-of-line)
    (when (and (looking-at md-mode--fence-regexp)
               (not (md-mode--inside-fenced-block-p (point))))
      (forward-line 1)
      (let ((begin (point)))
        (when (re-search-forward md-mode--fence-regexp nil t)
          (forward-line 1)
          (cons begin (point)))))))

(defun md-mode--block-fold-bounds ()
  "Return front matter or fenced code fold bounds at point."
  (or (md-mode--front-matter-fold-bounds)
      (md-mode--fenced-block-fold-bounds)))

(defun md-mode--fold-initial-front-matter ()
  "Fold front matter according to the current user option."
  (when md-mode-fold-front-matter-on-open
    (save-excursion
      (goto-char (point-min))
      (when-let* ((bounds (md-mode--front-matter-fold-bounds)))
        (pcase-let ((`(,begin . ,end) bounds))
          (outline-flag-region begin end t))))))

(defun md-mode--find-heading (direction)
  "Find a Markdown heading in DIRECTION and return its position."
  (let ((search (if (> direction 0)
                    #'re-search-forward
                  #'re-search-backward))
        found)
    (while (and (not found)
                (funcall search md-mode--heading-regexp nil t))
      (unless (or (md-mode--inside-fenced-block-p (match-beginning 0))
                  (outline-invisible-p (match-beginning 0)))
        (setq found (match-beginning 0))))
    found))

(defun md-mode--outline-search (&optional bound move backward looking-at)
  "Search for a Markdown heading for Outline mode.

BOUND, MOVE, BACKWARD, and LOOKING-AT follow the contract of
`outline-search-function'.  Headings inside fenced blocks are
ignored."
  (let ((origin (point))
        (limit (or bound (if backward (point-min) (point-max))))
        found)
    (if looking-at
        (setq found
              (and (looking-at md-mode--heading-regexp)
                   (not (md-mode--inside-fenced-block-p))))
      (while (and (not found)
                  (if backward
                      (re-search-backward
                       md-mode--heading-regexp limit t)
                    (re-search-forward
                     md-mode--heading-regexp limit t)))
        (unless (md-mode--inside-fenced-block-p (match-beginning 0))
          (setq found t)))
      (unless found
        (goto-char (if move limit origin))))
    found))

(defun md-mode--outline-level ()
  "Return the Markdown heading level at point."
  (length (match-string 1)))

(defun md-mode--rendered-heading-positions ()
  "Return buffer positions of headings in a rendered view."
  (let (positions)
    (save-excursion
      (goto-char (point-min))
      (while-let ((match (text-property-search-forward
                          'md-render-source)))
        (let ((source (prop-match-value match)))
          (when (and (stringp source)
                     (string-match md-mode--heading-regexp source)
                     (= (match-beginning 0) 0))
            (push (prop-match-beginning match) positions)))))
    (nreverse positions)))

(defun md-mode--move-rendered-heading (direction count)
  "Move across COUNT rendered headings in DIRECTION."
  (let* ((line-start (line-beginning-position))
         (positions (md-mode--rendered-heading-positions))
         (candidates
          (if (> direction 0)
              (seq-filter (lambda (position)
                            (> position (point)))
                          positions)
            (nreverse
             (seq-filter (lambda (position)
                           (< position line-start))
                         positions))))
         (target (nth (1- count) candidates)))
    (if target
        (goto-char target)
      (user-error "No %s heading"
                  (if (> direction 0) "next" "previous")))))

(defun md-mode--move-heading (direction count)
  "Move across COUNT Markdown headings in DIRECTION."
  (when (< count 0)
    (setq direction (- direction)
          count (- count)))
  (if md-mode--rendered-p
      (unless (zerop count)
        (md-mode--move-rendered-heading direction count))
    (let ((origin (point))
          found)
      (dotimes (_ count)
        (if (> direction 0)
            (when (save-excursion
                    (beginning-of-line)
                    (looking-at md-mode--heading-regexp))
              (end-of-line))
          (beginning-of-line))
        (setq found (md-mode--find-heading direction))
        (unless found
          (goto-char origin)
          (user-error "No %s heading"
                      (if (> direction 0) "next" "previous")))
        (goto-char found)))))

;;;###autoload
(defun md-mode-next-heading (&optional count)
  "Move to the next Markdown heading COUNT times."
  (interactive "p")
  (md-mode--ensure-mode)
  (md-mode--move-heading 1 (or count 1)))

;;;###autoload
(defun md-mode-previous-heading (&optional count)
  "Move to the previous Markdown heading COUNT times."
  (interactive "p")
  (md-mode--ensure-mode)
  (md-mode--move-heading -1 (or count 1)))

;;;###autoload
(defun md-render-view-next-heading ()
  "Move to the next heading, wrapping to the first in rendered view."
  (interactive)
  (md-mode--ensure-mode)
  (unless md-mode--rendered-p
    (user-error "Not in rendered view"))
  (condition-case nil
      (md-mode-next-heading)
    (user-error
     (if-let* ((first (car (md-mode--rendered-heading-positions))))
         (goto-char first)
       (user-error "No heading")))))

(defun md-mode--heading-level-at-point ()
  "Return the heading level at point, or nil."
  (save-excursion
    (beginning-of-line)
    (when (and (looking-at md-mode--heading-regexp)
               (not (md-mode--inside-fenced-block-p)))
      (length (match-string 1)))))

;;;###autoload
(defun md-mode-insert-list-item ()
  "Insert the next Markdown list item after the current one."
  (interactive)
  (md-mode--ensure-mode)
  (when (md-mode--inside-fenced-block-p)
    (user-error "List operation is unavailable inside a fenced block"))
  (beginning-of-line)
  (unless (looking-at md-mode--list-item-regexp)
    (user-error "Not on a Markdown list item"))
  (let ((indent (match-string 1))
        (bullet (match-string 2))
        (number (match-string 3))
        (delimiter (match-string 4))
        (content (match-string 5)))
    (if (string-empty-p (string-trim content))
        (delete-region (line-beginning-position) (line-end-position))
      (goto-char (or (md-task-inline-end) (pos-eol)))
      (insert "\n" indent
              (or bullet
                  (format "%d%s"
                          (1+ (string-to-number number))
                          delimiter))
              " "))))

;;;###autoload
(defun md-mode-insert-todo-item ()
  "Insert an unchecked Markdown task item after the current line."
  (interactive)
  (md-mode--ensure-mode)
  (when (md-mode--inside-fenced-block-p)
    (user-error "Task operation is unavailable inside a fenced block"))
  (beginning-of-line)
  (let ((indent "")
        (bullet "-"))
    (when (looking-at md-mode--list-item-regexp)
      (setq indent (match-string 1)
            bullet (or (match-string 2) "-")))
    (if (looking-at-p "[ \t]*$")
        (delete-region (line-beginning-position) (line-end-position))
      (goto-char (or (md-task-inline-end) (pos-eol)))
      (insert "\n"))
    (insert indent bullet " [ ] ")))

;;;###autoload
(defun md-mode-toggle-todo ()
  "Toggle the Markdown task item on the current line.
Finish an open task, whatever its state, and open a finished or canceled
one."
  (interactive)
  (md-mode--ensure-mode)
  (when (md-mode--inside-fenced-block-p)
    (user-error "Task operation is unavailable inside a fenced block"))
  (save-excursion
    (beginning-of-line)
    (unless (looking-at md-mode--todo-item-regexp)
      (user-error "Not on a Markdown task item"))
    (replace-match
     (if (md-syntax-task-done-p (match-string 1)) " " "x")
     t t nil 1)))

;;;###autoload
(defun md-mode-context-action ()
  "Perform the primary action for the Markdown structure at point.
Run a code block, toggle a task or align a table."
  (interactive)
  (md-mode--ensure-mode)
  (cond
   ((if md-mode--rendered-p
        (get-text-property (point) 'md-render-source-block-body)
      (eq (plist-get (md-syntax-node-at) :type) 'fence))
    (md-code-run))
   ((save-excursion
      (beginning-of-line)
      (looking-at md-mode--todo-item-regexp))
    (md-mode-toggle-todo))
   ((md-mode--table-bounds)
    (let* ((bounds (md-mode--table-bounds))
           (begin (car bounds))
           (row (count-lines begin (line-beginning-position)))
           (column (md-mode--table-cell-index)))
      (md-mode--align-table-at-point bounds)
      (md-mode--goto-table-cell begin row column)
      (font-lock-flush begin (line-end-position))))
   (t
    (user-error "No Markdown action at point"))))

(defun md-mode--list-item-info ()
  "Return structural information for the list item at point."
  (save-excursion
    (beginning-of-line)
    (when (and (looking-at md-mode--list-item-regexp)
               (not (md-mode--inside-fenced-block-p)))
      (let ((begin (point))
            (indent (current-indentation))
            scanning)
        (forward-line 1)
        (setq scanning t)
        (while (and scanning (not (eobp)))
          (cond
           ((looking-at-p "[ \t]*$")
            (if (save-excursion
                  (forward-line 1)
                  (and (not (eobp))
                       (> (current-indentation) indent)))
                (forward-line 1)
              (setq scanning nil)))
           ((> (current-indentation) indent)
            (forward-line 1))
           (t
            (setq scanning nil))))
        (list :begin begin :end (point) :indent indent)))))

(defun md-mode--list-sibling (direction info)
  "Return the list sibling of INFO in DIRECTION."
  (let ((indent (plist-get info :indent))
        sibling
        searching)
    (save-excursion
      (goto-char (if (> direction 0)
                     (plist-get info :end)
                   (plist-get info :begin)))
      (setq searching t)
      (while (and searching
                  (if (> direction 0)
                      (not (eobp))
                    (= (forward-line -1) 0)))
        (cond
         ((looking-at-p "[ \t]*$")
          (when (> direction 0)
            (forward-line 1)))
         ((looking-at md-mode--list-item-regexp)
          (let ((candidate-indent (current-indentation)))
            (cond
             ((= candidate-indent indent)
              (setq sibling (md-mode--list-item-info)
                    searching nil))
             ((< candidate-indent indent)
              (setq searching nil))
             ((> direction 0)
              (forward-line 1)))))
         ((> direction 0)
          (setq searching nil))))
      sibling)))

(defun md-mode--move-list-item (direction)
  "Move the current Markdown list item in DIRECTION."
  (let* ((info (md-mode--list-item-info))
         (sibling (and info (md-mode--list-sibling direction info))))
    (unless info
      (user-error "Not on a Markdown list item"))
    (unless sibling
      (user-error "No list sibling in that direction"))
    (let* ((begin (plist-get info :begin))
           (end (plist-get info :end))
           (sibling-begin (plist-get sibling :begin))
           (sibling-end (plist-get sibling :end))
           (item-length (- end begin))
           (target (if (> direction 0)
                       (- sibling-end item-length)
                     sibling-begin)))
      (if (> direction 0)
          (transpose-regions begin end sibling-begin sibling-end)
        (transpose-regions sibling-begin sibling-end begin end))
      (goto-char target)
      (font-lock-flush
       (min begin sibling-begin) (max end sibling-end)))))

;;;###autoload
(defun md-mode-indent-list-item ()
  "Indent the current Markdown list item and its nested content."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((info (md-mode--list-item-info)))
      (indent-rigidly (plist-get info :begin)
                      (plist-get info :end) 2)
    (user-error "Not on a Markdown list item")))

;;;###autoload
(defun md-mode-outdent-list-item ()
  "Outdent the current Markdown list item and its nested content."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((info (md-mode--list-item-info)))
      (let ((amount (min 2 (plist-get info :indent))))
        (when (zerop amount)
          (user-error "List item is already at the outermost level"))
        (indent-rigidly (plist-get info :begin)
                        (plist-get info :end) (- amount)))
    (user-error "Not on a Markdown list item")))

;;;###autoload
(defun md-mode-cycle-list-marker ()
  "Cycle the current Markdown list marker."
  (interactive)
  (md-mode--ensure-mode)
  (beginning-of-line)
  (unless (and (looking-at md-mode--list-item-regexp)
               (not (md-mode--inside-fenced-block-p)))
    (user-error "Not on a Markdown list item"))
  (let* ((bullet (match-string 2))
         (replacement
          (cond
           ((equal bullet "-") "*")
           (bullet "1.")
           (t "-")))
         (begin (or (match-beginning 2) (match-beginning 3)))
         (end (or (match-end 2) (match-end 4))))
    (goto-char begin)
    (delete-region begin end)
    (insert replacement)))

;;;###autoload
(defun md-mode-insert-heading ()
  "Insert a Markdown heading at the nearest heading's level."
  (interactive)
  (md-mode--ensure-mode)
  (when (md-mode--inside-fenced-block-p)
    (user-error "Heading operation is unavailable inside a fenced block"))
  (let ((level (or (md-mode--heading-level-at-point)
                   (save-excursion
                     (beginning-of-line)
                     (when (md-mode--find-heading -1)
                       (md-mode--heading-level-at-point)))
                   1)))
    (if (save-excursion
          (beginning-of-line)
          (looking-at-p "[ \t]*$"))
        (delete-region (line-beginning-position) (line-end-position))
      (end-of-line)
      (insert "\n"))
    (insert (make-string level ?#) " ")))

(defun md-mode--heading-subtree-entries ()
  "Return markers and levels for headings in the current subtree."
  (let ((end (save-excursion
               (outline-end-of-subtree)
               (copy-marker (point) t)))
        entries)
    (save-excursion
      (beginning-of-line)
      (while (md-mode--outline-search end)
        (push (cons (copy-marker (match-beginning 1))
                    (length (match-string 1)))
              entries)))
    (set-marker end nil)
    (nreverse entries)))

(defun md-mode--adjust-heading-level (change)
  "Adjust the current Markdown heading subtree by CHANGE levels."
  (unless (md-mode--heading-level-at-point)
    (user-error "Not on a Markdown heading"))
  (let ((entries (md-mode--heading-subtree-entries)))
    (unwind-protect
        (progn
          (dolist (entry entries)
            (unless (<= 1 (+ (cdr entry) change) 6)
              (user-error
               "Markdown heading level must be between 1 and 6")))
          (save-excursion
            (dolist (entry entries)
              (goto-char (car entry))
              (if (> change 0)
                  (insert "#")
                (delete-char 1)))))
      (dolist (entry entries)
        (set-marker (car entry) nil)))))

;;;###autoload
(defun md-mode-promote-heading ()
  "Promote or move the Markdown structure at point left."
  (interactive)
  (md-mode--ensure-mode)
  (cond
   ((md-mode--table-bounds)
    (md-mode--move-table-column -1))
   ((md-mode--heading-level-at-point)
    (md-mode--adjust-heading-level -1))
   ((md-mode--list-item-info)
    (md-mode-outdent-list-item))
   (t
    (user-error "Not on an adjustable Markdown structure"))))

;;;###autoload
(defun md-mode-demote-heading ()
  "Demote or move the Markdown structure at point right."
  (interactive)
  (md-mode--ensure-mode)
  (cond
   ((md-mode--table-bounds)
    (md-mode--move-table-column 1))
   ((md-mode--heading-level-at-point)
    (md-mode--adjust-heading-level 1))
   ((md-mode--list-item-info)
    (md-mode-indent-list-item))
   (t
    (user-error "Not on an adjustable Markdown structure"))))

;;;###autoload
(defun md-mode-move-up (&optional count)
  "Move the current Markdown structure up COUNT siblings."
  (interactive "p")
  (md-mode--ensure-mode)
  (setq count (or count 1))
  (when (< count 0)
    (md-mode-move-down (- count))
    (setq count 0))
  (unless (zerop count)
    (cond
     ((md-mode--table-bounds)
      (dotimes (_ count)
        (md-mode--move-table-row -1)))
     ((md-mode--heading-level-at-point)
      (outline-move-subtree-up count))
     ((md-mode--list-item-info)
      (dotimes (_ count)
        (md-mode--move-list-item -1)))
     (t
      (user-error "Not on a movable Markdown structure")))))

;;;###autoload
(defun md-mode-move-down (&optional count)
  "Move the current Markdown structure down COUNT siblings."
  (interactive "p")
  (md-mode--ensure-mode)
  (setq count (or count 1))
  (when (< count 0)
    (md-mode-move-up (- count))
    (setq count 0))
  (unless (zerop count)
    (cond
     ((md-mode--table-bounds)
      (dotimes (_ count)
        (md-mode--move-table-row 1)))
     ((md-mode--heading-level-at-point)
      (outline-move-subtree-down count))
     ((md-mode--list-item-info)
      (dotimes (_ count)
        (md-mode--move-list-item 1)))
     (t
      (user-error "Not on a movable Markdown structure")))))

(defun md-mode--back-to-heading ()
  "Move to the current Markdown heading or signal a user error."
  (condition-case nil
      (outline-back-to-heading t)
    (outline-before-first-heading
     (user-error "Before first Markdown heading"))))

;;;###autoload
(defun md-mode-up-heading (&optional count)
  "Move up COUNT levels in the Markdown heading tree."
  (interactive "p")
  (md-mode--ensure-mode)
  (md-mode--back-to-heading)
  (outline-up-heading (or count 1) t))

;;;###autoload
(defun md-mode-forward-same-level (&optional count)
  "Move forward COUNT Markdown headings at the same level."
  (interactive "p")
  (md-mode--ensure-mode)
  (md-mode--back-to-heading)
  (outline-forward-same-level (or count 1)))

;;;###autoload
(defun md-mode-backward-same-level (&optional count)
  "Move backward COUNT Markdown headings at the same level."
  (interactive "p")
  (md-mode--ensure-mode)
  (md-mode--back-to-heading)
  (outline-backward-same-level (or count 1)))

(defun md-mode--heading-entries ()
  "Return Markdown headings as title, level, and target marker plists."
  (let (entries)
    (save-excursion
      (goto-char (point-min))
      (if md-mode--rendered-p
          (dolist (position (md-mode--rendered-heading-positions))
            (let ((source (get-text-property position 'md-render-source)))
              (when (and (stringp source)
                         (string-match md-mode--heading-regexp source)
                         (= (match-beginning 0) 0))
                (push (list
                       :title (string-trim
                               (substring source (match-end 0)))
                       :level (length (match-string 1 source))
                       :marker (copy-marker
                                position))
                      entries))))
        (while (md-mode--outline-search)
          (let* ((level (length (match-string 1)))
                 (title (string-trim
                         (buffer-substring-no-properties
                          (point) (line-end-position)))))
            (push (list :title title
                        :level level
                        :marker (copy-marker (match-beginning 0)))
                  entries)))))
    (nreverse entries)))

(defun md-mode--heading-candidates ()
  "Return completion candidates for Markdown headings."
  (mapcar
   (lambda (entry)
     (let ((level (plist-get entry :level))
           (title (plist-get entry :title))
           (marker (plist-get entry :marker)))
       (cons (format "%s %s — line %d"
                     (make-string level ?#)
                     title (line-number-at-pos marker))
             marker)))
   (md-mode--heading-entries)))

(defun md-mode--imenu-node (node)
  "Convert heading tree NODE to an Imenu entry."
  (pcase-let ((`(,entry . ,child-nodes) node))
    (let* ((title (or (plist-get entry :imenu-label)
                      (plist-get entry :title)))
           (marker (plist-get entry :marker))
           (children (mapcar #'md-mode--imenu-node
                             (reverse child-nodes))))
      (if children
          (cons title (cons (cons title marker) children))
        (cons title marker)))))

(defun md-mode--imenu-index ()
  "Return a nested Imenu index for the current Markdown buffer."
  (let ((entries (md-mode--heading-entries))
        (counts (make-hash-table :test #'equal))
        roots stack)
    (dolist (entry entries)
      (let ((title (plist-get entry :title)))
        (puthash title (1+ (gethash title counts 0)) counts)))
    (dolist (entry entries)
      (let ((title (plist-get entry :title)))
        (when (> (gethash title counts) 1)
          (setq entry
                (plist-put
                 entry :imenu-label
                 (format "%s — line %d"
                         title
                         (line-number-at-pos
                          (plist-get entry :marker)))))))
      (let ((level (plist-get entry :level)))
        (while (and stack
                    (pcase-let* ((`(,parent-node . ,_) stack)
                                 (`(,parent-entry . ,_) parent-node))
                      (>= (plist-get parent-entry :level) level)))
          (pop stack))
        (let ((node (list entry)))
          (if stack
              (pcase-let* ((`(,parent-node . ,_) stack)
                           (`(,_ . ,children) parent-node))
                (setcdr parent-node (cons node children)))
            (push node roots))
          (push node stack))))
    (mapcar #'md-mode--imenu-node (nreverse roots))))

(defun md-mode--get-toc-buffer ()
  "Return the TOC buffer for the current Markdown source buffer."
  (unless (buffer-live-p md-mode--toc-buffer)
    (let ((source (current-buffer)))
      (setq md-mode--toc-buffer
            (generate-new-buffer
             (format "*MD TOC: %s*" (buffer-name source))))
      (with-current-buffer md-mode--toc-buffer
        (md-mode--toc-mode)
        (setq md-mode--toc-source-buffer source))))
  md-mode--toc-buffer)

(defun md-mode--toc-release-markers ()
  "Release all heading markers owned by the current TOC buffer."
  (dolist (marker md-mode--toc-markers)
    (set-marker marker nil))
  (setq md-mode--toc-markers nil))

(defun md-mode--plain-titles (titles)
  "Return the heading TITLES as the rendered view would show them.
Leave out faces, comments, footnotes and block identities."
  (with-temp-buffer
    (let ((md-render-wiki-links t)
          (md-render-render-functions nil))
      (mapcar
       (lambda (title)
         (erase-buffer)
         (insert (replace-regexp-in-string md-syntax-block-id-regexp "" title))
         (md-render-replace-markup :force t :render-images nil)
         (let ((plain (string-trim
                       (replace-regexp-in-string
                        md-syntax-footnote-regexp ""
                        (cl-loop
                         for pos = (point-min) then next
                         while (< pos (point-max))
                         for next = (next-single-property-change
                                     pos 'invisible nil (point-max))
                         unless (eq (get-text-property pos 'invisible) t)
                         concat (buffer-substring-no-properties pos next))))))
           ;; An entry needs text to be visited.
           (if (string-empty-p plain) title plain)))
       titles))))

(defun md-mode--toc-refresh ()
  "Refresh the current Markdown TOC buffer."
  (interactive)
  (unless (derived-mode-p 'md-mode--toc-mode)
    (user-error "Not in an md-mode TOC"))
  (unless md-mode--toc-refreshing-p
    (let ((md-mode--toc-refreshing-p t))
      (md-mode--toc-release-markers)
      (let ((source md-mode--toc-source-buffer)
            (inhibit-read-only t))
        (erase-buffer)
        (if (not (buffer-live-p source))
            (insert "Source buffer is no longer available.\n")
          (setq-local header-line-format
                      (format " %s" (buffer-name source)))
          (let ((entries
                 (with-current-buffer source
                   (md-mode--heading-entries))))
            (if (not entries)
                (insert "No headings.\n")
              (cl-loop
               for entry in entries
               for title in (md-mode--plain-titles
                             (mapcar (lambda (entry) (plist-get entry :title))
                                     entries))
               do
               (let* ((level (plist-get entry :level))
                      (marker (plist-get entry :marker))
                      (begin (point)))
                 ;; Only the indentation shows the level.  Heading faces
                 ;; would bring their large fonts into a narrow window.
                 (insert (make-string (* 2 (1- level)) ?\s)
                         title "\n")
                 (add-text-properties
                  begin (1- (point))
                  `(md-mode-toc-target ,marker
                                       mouse-face highlight
                                       help-echo "RET or mouse-1: visit heading"))
                 (push marker md-mode--toc-markers))))))
        (when (buffer-live-p source)
          (with-current-buffer source
            (setq md-mode--toc-dirty-p nil))))
      (goto-char (point-min)))))

(defun md-mode--toc-mark-dirty (_begin _end _length)
  "Mark the current source buffer's TOC dirty after a change."
  (when (and (buffer-live-p md-mode--toc-buffer)
             (get-buffer-window md-mode--toc-buffer t))
    (setq md-mode--toc-dirty-p t)))

(defun md-mode--toc-refresh-if-dirty ()
  "Refresh the current source buffer's TOC when it is dirty."
  (when md-mode--toc-dirty-p
    (md-mode--refresh-toc)))

(defun md-mode--refresh-toc ()
  "Refresh the current source buffer's TOC when it is live."
  (when (buffer-live-p md-mode--toc-buffer)
    (with-current-buffer md-mode--toc-buffer
      (md-mode--toc-refresh))))

(defun md-mode--toc-detach ()
  "Detach the current TOC buffer from its Markdown source."
  (md-mode--toc-release-markers)
  (let ((source md-mode--toc-source-buffer)
        (toc (current-buffer)))
    (setq md-mode--toc-source-buffer nil)
    (when (buffer-live-p source)
      (with-current-buffer source
        (when (eq md-mode--toc-buffer toc)
          (setq md-mode--toc-buffer nil
                md-mode--toc-dirty-p nil))))))

(defun md-mode--toc-cleanup ()
  "Remove the TOC associated with the current Markdown source buffer."
  (let ((toc md-mode--toc-buffer))
    (setq md-mode--toc-buffer nil
          md-mode--toc-dirty-p nil)
    (when (buffer-live-p toc)
      (with-current-buffer toc
        (setq md-mode--toc-source-buffer nil)
        (md-mode--toc-release-markers))
      (delete-windows-on toc)
      (kill-buffer toc))))

(defun md-mode--toc-target-at-point ()
  "Return the heading marker on the current TOC line."
  (or (get-text-property (point) 'md-mode-toc-target)
      (let ((end (line-end-position)))
        (and (> end (line-beginning-position))
             (get-text-property (1- end)
                                'md-mode-toc-target)))))

(defun md-mode--toc-visit ()
  "Visit the Markdown heading on the current TOC line."
  (interactive)
  (let ((target (md-mode--toc-target-at-point)))
    (unless (and (markerp target)
                 (marker-buffer target)
                 (marker-position target))
      (user-error "No live Markdown heading on this line"))
    (let ((source (marker-buffer target)))
      (if-let* ((window (get-buffer-window source)))
          (select-window window)
        (pop-to-buffer source))
      (goto-char target)
      (unless md-mode--rendered-p
        (outline-show-entry))
      (beginning-of-line))))

(defun md-mode--toc-mouse-visit (event)
  "Visit the Markdown heading clicked by mouse EVENT."
  (interactive "e")
  (mouse-set-point event)
  (md-mode--toc-visit))

(defun md-mode--toc-quit ()
  "Close the selected Markdown TOC window."
  (interactive)
  (quit-window nil (selected-window)))

;;;###autoload
(defun md-mode-toggle-toc ()
  "Toggle the table of contents for the current Markdown buffer."
  (interactive)
  (md-mode--ensure-mode)
  (let* ((toc (md-mode--get-toc-buffer))
         (window (get-buffer-window toc)))
    (if window
        (delete-window window)
      (with-current-buffer toc
        (md-mode--toc-refresh))
      (display-buffer-in-side-window
       toc
       `((side . ,md-mode-toc-side)
         (slot . 0)
         (window-width . ,(max 1 md-mode-toc-width))
         (preserve-size . (t . nil)))))))

;;;###autoload
(defun md-mode-goto-heading (position)
  "Go to the Markdown heading at POSITION."
  (interactive
   (let* ((candidates (md-mode--heading-candidates))
          (_ (unless candidates
               (user-error "No Markdown headings")))
          (choice (completing-read
                   "Heading: " candidates nil t)))
     (list (cdr (assoc choice candidates)))))
  (md-mode--ensure-mode)
  (goto-char position)
  (beginning-of-line))

;;;###autoload
(defun md-mode-mark-subtree ()
  "Mark the current Markdown heading subtree."
  (interactive)
  (md-mode--ensure-mode)
  (md-mode--back-to-heading)
  (outline-mark-subtree))

(defun md-mode--fenced-block-bounds ()
  "Return bounds of the fenced block at point."
  (let ((origin (line-beginning-position))
        opening)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward md-mode--fence-regexp origin t)
        (setq opening (and (not opening) (match-beginning 0))))
      (goto-char origin)
      (cond
       ((looking-at md-mode--fence-regexp)
        (if opening
            (cons opening
                  (min (point-max) (1+ (line-end-position))))
          (let ((begin origin))
            (forward-line 1)
            (if (re-search-forward md-mode--fence-regexp nil t)
                (cons begin
                      (min (point-max) (1+ (line-end-position))))
              (cons begin (point-max))))))
       (opening
        (if (re-search-forward md-mode--fence-regexp nil t)
            (cons opening
                  (min (point-max) (1+ (line-end-position))))
          (cons opening (point-max))))))))

(defun md-mode--blockquote-bounds ()
  "Return bounds of the Markdown blockquote at point."
  (save-excursion
    (beginning-of-line)
    (when (looking-at-p "[ \t]*>")
      (while (and (= (forward-line -1) 0)
                  (looking-at-p "[ \t]*>")))
      (unless (looking-at-p "[ \t]*>")
        (forward-line 1))
      (let ((begin (point)))
        (while (and (not (eobp))
                    (looking-at-p "[ \t]*>"))
          (forward-line 1))
        (cons begin (point))))))

(defun md-mode--element-bounds ()
  "Return bounds of the Markdown element at point."
  (or (let ((bounds (md-mode--table-bounds)))
        (and bounds (cons (nth 0 bounds) (nth 1 bounds))))
      (md-mode--fenced-block-bounds)
      (md-mode--blockquote-bounds)
      (when-let* ((info (md-mode--list-item-info)))
        (cons (plist-get info :begin) (plist-get info :end)))
      (when (md-mode--heading-level-at-point)
        (cons (line-beginning-position)
              (save-excursion
                (outline-end-of-subtree)
                (min (point-max) (1+ (point))))))
      (save-excursion
        (let ((end (progn (forward-paragraph) (point))))
          (backward-paragraph)
          (cons (point) end)))))

;;;###autoload
(defun md-mode-mark-element ()
  "Mark the Markdown element at point."
  (interactive)
  (md-mode--ensure-mode)
  (pcase-let ((`(,begin . ,end) (md-mode--element-bounds)))
    (goto-char begin)
    (push-mark end nil t)))

(defun md-mode--take-region (&optional whole)
  "Delete and return the active region, or nil when none is active.
Leave a hidden block identity at the end of a region within one line in
place, unless WHOLE is non-nil."
  (when (use-region-p)
    (let ((begin (region-beginning))
          (end (if whole (region-end) (md-block-ids-region-end))))
      (prog1 (buffer-substring-no-properties begin end)
        (delete-region begin end)))))

(defun md-mode--link-destination (target)
  "Return a Markdown link destination for TARGET."
  (if (string-match-p "[ \t()]" target)
      (format "<%s>" target)
    target))

(defun md-mode-link-at-point ()
  "Return the Markdown link surrounding point."
  (let ((position (point))
        found)
    (save-excursion
      (beginning-of-line)
      (while (and (not found)
                  (md-link-search (line-end-position)))
        (when (<= (match-beginning 0) position (match-end 0))
          (let* ((image (< (match-beginning 1) (match-end 1)))
                 (target (md-link-match-target))
                 (scheme (md-link-scheme target))
                 (type
                  (cond
                   (image 'image)
                   ((equal scheme "mailto") 'email)
                   ((member scheme '("http" "https" "ftp")) 'web)
                   ((md-link-org-type scheme t))
                   (t 'file))))
            (setq found
                  (list :begin (match-beginning 0)
                        :end (match-end 0)
                        :type type
                        :label (match-string-no-properties 2)
                        :target target))))))
    found))

;;;###autoload
(defun md-mode-insert-link (type target &optional label)
  "Insert a Markdown TYPE link to TARGET with optional LABEL.

TYPE is `web', `file', `email', `image' or the name of an Org link type.
For an Org link type, TARGET is the text after the colon.
An active region is used as the label of a new link.  Replace the
existing link when point is on one."
  (interactive
   (let* ((existing (md-mode-link-at-point))
          (type (or (plist-get existing :type)
                    (completing-read
                     "Link type: "
                     (append '("web" "file" "email" "image")
                             (md-link-org-types))
                     nil t nil nil "web")))
          (type (if (member type '("web" "file" "email" "image"))
                    (intern type)
                  type))
          (old (plist-get existing :target))
          (target
           (cond
            ((and existing (stringp type))
             (read-string (format "%s: " type)
                          (substring old (1+ (length type)))))
            (existing (read-string "Target: " old))
            ((stringp type) (md-link-read-payload type))
            ((eq type 'file)
             (file-relative-name (read-file-name "File: " nil nil t)
                                 default-directory))
            ((eq type 'email) (read-string "Email: "))
            ((eq type 'image) (read-string "Image URL or file: "))
            (t (read-string "URL: "))))
          (default
           (or (plist-get existing :label)
               (pcase type
                 ((or 'file 'image) (file-name-nondirectory target))
                 ('email (string-remove-prefix "mailto:" target))
                 (_ target))))
          (label
           (unless (and (not existing) (use-region-p))
             (read-string "Label: " nil nil default))))
     (list type target label)))
  (md-mode--ensure-mode)
  (let* ((existing (md-mode-link-at-point))
         (scheme (md-link-org-type type))
         (destination
          (cond
           (scheme (concat scheme ":" target))
           ((eq type 'email)
            (concat "mailto:" (string-remove-prefix "mailto:" target)))
           ((memq type '(web file image)) target)
           (t (user-error "Unknown link type: %s" type))))
         (region (unless existing (md-mode--take-region)))
         (text (or region label
                   (if (memq type '(file image))
                       (file-name-nondirectory target)
                     (string-remove-prefix "mailto:" target))))
         (prefix (if (eq type 'image) "!" "")))
    (when existing
      (delete-region (plist-get existing :begin)
                     (plist-get existing :end))
      (goto-char (plist-get existing :begin)))
    (insert prefix "[" text "]("
            (md-mode--link-destination destination) ")")))

;;;###autoload
(defun md-mode-insert-image (target &optional alt)
  "Insert a Markdown image for TARGET with optional ALT text.

An active region is used as the alt text."
  (interactive
   (let ((target (read-string "Image URL or file: ")))
     (list target
           (unless (use-region-p)
             (read-string "Alt text: " nil nil
                          (file-name-base target))))))
  (md-mode-insert-link 'image target alt))

(defun md-mode-wiki-link-at-point ()
  "Return the text between the brackets of the wiki link at point, or nil.
Work in source and in the rendered view."
  (if md-mode--rendered-p
      (when-let* ((url (md-render-link-url-at-point))
                  ((string-prefix-p "[[" url)))
        (substring url 2 -2))
    (let ((position (point)))
      (save-excursion
        (save-match-data
          (goto-char (pos-bol))
          (cl-loop while (re-search-forward md-syntax-wiki-regexp (pos-eol) t)
                   when (<= (match-beginning 0) position (match-end 0))
                   return (match-string-no-properties 1)))))))

(defun md-mode--mouse-open-at-point (event)
  "Open the Markdown link clicked by mouse EVENT."
  (interactive "e")
  (mouse-set-point event)
  (md-mode-open-at-point))

(defun md-mode--footnote-at-point ()
  "Return the target of the footnote mark around point, or nil."
  (car (seq-find (pcase-lambda (`(,_ ,begin ,end)) (<= begin (point) end))
                 (md-syntax-footnotes))))

;;;###autoload
(defun md-mode-open-at-point ()
  "Open the Markdown or wiki link at point.
On a footnote, go to its definition, and from there to the first
reference."
  (interactive)
  (md-mode--ensure-mode)
  (if md-mode--rendered-p
      (md-render-open-link-at-point)
    (if-let* ((target (plist-get (md-mode-link-at-point) :target)))
        (md-link-open target)
      (if-let* ((target (or (md-mode--footnote-at-point)
                            (and-let* ((wiki (md-mode-wiki-link-at-point)))
                              (concat "[[" wiki "]]")))))
          (md-link-open target)
        (user-error "No Markdown link at point")))))

;;;###autoload
(defun md-mode-insert-blockquote ()
  "Quote the active region or current Markdown line."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((text (md-mode--take-region)))
      (insert (replace-regexp-in-string "^" "> " text))
    (beginning-of-line)
    (insert "> ")))

;;;###autoload
(defun md-mode-insert-code (&optional block language)
  "Insert Markdown code markup.

Wrap a single-line region as inline code.  Wrap a multiline
region, or use prefix argument BLOCK, as a fenced block labeled
with optional LANGUAGE."
  (interactive
   (let* ((multiline
           (and (use-region-p)
                (string-match-p
                 "\n"
                 (buffer-substring-no-properties
                  (region-beginning) (region-end)))))
          (block (or current-prefix-arg multiline)))
     (list block
           (and block (read-string "Language (optional): ")))))
  (md-mode--ensure-mode)
  (let ((text (md-mode--take-region block)))
    (setq block (or block (and text (string-match-p "\n" text))))
    (if (not block)
        (if text
            (insert "`" text "`")
          (insert "``")
          (backward-char))
      (insert "```" (or language "") "\n")
      (let ((body-start (point)))
        (when text
          (insert text))
        (unless (bolp)
          (insert "\n"))
        (insert "```")
        (unless text
          (goto-char body-start))))))

;;;###autoload
(defun md-mode-insert-callout (type)
  "Insert a GitHub-style Markdown callout of TYPE.

When the region is active, use its lines as the callout body."
  (interactive
   (list (completing-read
          "Callout type: " md-mode--callout-types
          nil t nil nil "NOTE")))
  (md-mode--ensure-mode)
  (setq type (upcase type))
  (unless (member type md-mode--callout-types)
    (user-error "Unknown callout type: %s" type))
  (let ((text (md-mode--take-region)))
    (insert "> [!" type "]\n> ")
    (when text
      (insert (replace-regexp-in-string "\n" "\n> " text)))))

(defun md-mode--split-table-row (line)
  "Return Markdown cells parsed from LINE, or nil when it has no pipe."
  (let ((backslashes 0)
        (begin 0)
        cells)
    (dotimes (index (length line))
      (let ((character (aref line index)))
        (cond
         ((eq character ?\\)
          (setq backslashes (1+ backslashes)))
         ((eq character ?|)
          (when (zerop (% backslashes 2))
            (push (substring line begin index) cells)
            (setq begin (1+ index)))
          (setq backslashes 0))
         (t
          (setq backslashes 0)))))
    (when cells
      (push (substring line begin) cells)
      (setq cells (nreverse cells))
      (when (string-empty-p (string-trim (car cells)))
        (setq cells (cdr cells)))
      (when (and cells
                 (string-empty-p (string-trim (car (last cells)))))
        (setq cells (butlast cells)))
      (mapcar #'string-trim cells))))

(defun md-mode--table-row-cells ()
  "Return Markdown cells on the current line, or nil."
  (md-mode--split-table-row
   (buffer-substring-no-properties
    (line-beginning-position) (line-end-position))))

(defun md-mode--separator-cells-p (cells)
  "Return non-nil when CELLS form a Markdown table separator."
  (and cells
       (let ((valid t))
         (dolist (cell cells valid)
           (unless (string-match-p "\\`:?-\\{3,\\}:?\\'" cell)
             (setq valid nil))))))

(defun md-mode--table-separator-line-p ()
  "Return non-nil when point is on a Markdown table separator."
  (md-mode--separator-cells-p (md-mode--table-row-cells)))

(defun md-mode--table-bounds ()
  "Return (BEGIN END COLUMNS) for the Markdown table at point."
  (pcase-let* ((tick (buffer-chars-modified-tick))
               (`(,cached-tick ,beg ,end . ,bounds) md-mode--table-bounds-cache))
    (if (and bounds
             (eql tick cached-tick)
             (eql beg (point-min))
             (eql end (point-max))
             (<= (car bounds) (point))
             (< (point) (cadr bounds)))
        (copy-sequence bounds)
      (let ((bounds (md-mode--scan-table-bounds)))
        (setq md-mode--table-bounds-cache
              (cl-list* tick (point-min) (point-max) (copy-sequence bounds)))
        bounds))))

(defun md-mode--scan-table-bounds ()
  "Scan for (BEGIN END COLUMNS) of the Markdown table at point."
  (save-excursion
    (beginning-of-line)
    (let ((origin (point))
          separator)
      (cond
       ((md-mode--table-separator-line-p)
        (setq separator (point)))
       ((save-excursion
          (forward-line 1)
          (when (md-mode--table-separator-line-p)
            (setq separator (line-beginning-position)))))
       (t
        (let ((searching t))
          (while (and searching (md-mode--table-row-cells))
            (if (md-mode--table-separator-line-p)
                (setq separator (point)
                      searching nil)
              (unless (= (forward-line -1) 0)
                (setq searching nil)))))))
      (when separator
        (goto-char separator)
        (let ((separator-cells (md-mode--table-row-cells)))
          (when (= (forward-line -1) 0)
            (let ((begin (point))
                  (header-cells (md-mode--table-row-cells)))
              (when (and (= (length header-cells)
                            (length separator-cells))
                         (not (md-mode--inside-fenced-block-p separator)))
                (goto-char separator)
                (forward-line 1)
                (while (and (not (eobp))
                            (md-mode--table-row-cells))
                  (forward-line 1))
                (when (and (>= origin begin) (< origin (point)))
                  (list begin (point) (length separator-cells)))))))))))

(defun md-mode-table-line-p ()
  "Return non-nil when point is in a Markdown table."
  (and (md-mode--table-bounds) t))

(defun md-mode--match-table-header (limit)
  "Find a Markdown table header before LIMIT."
  (let (matched)
    (while (and (not matched)
                (re-search-forward md-mode--table-row-regexp limit t))
      (let ((begin (match-beginning 0))
            (end (match-end 0)))
        (when (and (not (md-mode--inside-fenced-block-p begin))
                   (save-excursion
                     (goto-char begin)
                     (let ((bounds (md-mode--table-bounds)))
                       (and bounds (= begin (car bounds))))))
          (set-match-data (list begin end))
          (setq matched t))))
    matched))

(defun md-mode--match-table-row (limit)
  "Find a Markdown table row before LIMIT."
  (let (matched)
    (while (and (not matched)
                (re-search-forward md-mode--table-row-regexp limit t))
      (let ((begin (match-beginning 0))
            (end (match-end 0)))
        (when (md-mode-table-line-p)
          (set-match-data (list begin end))
          (setq matched t))))
    matched))

;; Adapted from lte.el's window-local overlay model:
;; https://github.com/fredericgiquel/lte.el
(defun md-mode--visual-line-end-position ()
  "Return the visible end of the current line."
  (let ((truncate-lines t))
    (save-excursion
      (end-of-visual-line)
      (point))))

(defun md-mode--table-regions (start end)
  "Return Markdown table regions intersecting START and END."
  (save-excursion
    (goto-char start)
    (beginning-of-line)
    (let (regions)
      (while (< (point) end)
        (let ((bounds (md-mode--table-bounds)))
          (if bounds
              (progn
                (push (cons (nth 0 bounds) (nth 1 bounds)) regions)
                (goto-char (nth 1 bounds)))
            (forward-line 1))))
      (nreverse regions))))

(defun md-mode--remove-table-overflow (start end window)
  "Remove table overflow overlays between START and END for WINDOW."
  (dolist (overlay (overlays-in start end))
    (when (and (eq (overlay-get overlay 'category)
                   'md-mode-table-overflow)
               (eq (overlay-get overlay 'window) window))
      (delete-overlay overlay))))

(defun md-mode--add-table-overflow (start end window)
  "Add table overflow overlays between START and END for WINDOW.

Does nothing when `md-mode-clip-wide-tables' is nil or line
wrapping is enabled — wrapped rows remain fully visible."
  (when (and md-mode-clip-wide-tables
             (not (md-mode--view-wrap-lines-p)))
    (with-selected-window window
    (save-excursion
      (goto-char start)
      (while (< (point) end)
        (let ((visible-end (md-mode--visual-line-end-position))
              (line-end (line-end-position)))
          (when (< visible-end line-end)
            (let ((overlay
                   (make-overlay
                    (max (line-beginning-position) (1- visible-end))
                    line-end)))
              (overlay-put overlay 'category 'md-mode-table-overflow)
              (overlay-put overlay 'display
                           (if (display-graphic-p)
                               '(right-fringe md-mode--table-overflow-dots)
                             '(right-margin "…")))
              (overlay-put overlay 'invisible t)
              (overlay-put overlay 'window window)
              (overlay-put overlay 'evaporate t))))
        (forward-line 1))))))

(defun md-mode--view-wrap-lines-p ()
  "Return non-nil when the current view should wrap logical lines."
  (or (bound-and-true-p visual-line-mode)
      (and md-mode--rendered-p md-render-wrap-lines)))

(defun md-mode--desired-truncate-lines ()
  "Return the `truncate-lines' value for the current view policy."
  (if (md-mode--view-wrap-lines-p)
      nil
    (not md-mode-clip-wide-tables)))

(defun md-mode--truncate-tables-in-region (start end)
  "Refresh wide table overlays between START and END.

Also keeps `truncate-lines' in step with `md-mode-clip-wide-tables'
— this runs from jit-lock, so buffers enabled by older versions of
the mode self-heal on the next fontification.  Rendered buffers
also keep wrapping enabled by `md-render-wrap-lines' or
`visual-line-mode'."
  (let ((wanted (md-mode--desired-truncate-lines)))
    (unless (eq truncate-lines wanted)
      (setq-local truncate-lines wanted)))
  (let ((regions (md-mode--table-regions start end)))
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (dolist (region regions)
        (md-mode--remove-table-overflow
         (car region) (cdr region) window)
        (md-mode--add-table-overflow
         (car region) (cdr region) window)))))

(defun md-mode--truncate-tables-in-buffer ()
  "Refresh wide table overlays in the current buffer."
  (remove-overlays
   (point-min) (point-max) 'category 'md-mode-table-overflow)
  (md-mode--truncate-tables-in-region (point-min) (point-max)))

(defun md-mode--apply-table-clipping ()
  "Apply `md-mode-clip-wide-tables' to the current buffer.

Wide rows must overflow the window edge to be reachable by
horizontal scrolling, so `truncate-lines' is enabled whenever
clipping is off, except when either view's line wrapping is enabled.
Applies to both the edit and the rendered view."
  (md-mode--truncate-tables-in-buffer))

(defun md-mode--apply-rendered-wrapping ()
  "Apply `md-render-wrap-lines' to the current rendered buffer."
  (when md-mode--rendered-p
    (let* ((wrap-lines-p (md-mode--view-wrap-lines-p))
           (restore-source-display-p
            (or (not md-mode--render-visual-line-saved-p)
                (eq (bound-and-true-p visual-line-mode)
                    md-mode--render-visual-line))))
      (setq-local truncate-lines (md-mode--desired-truncate-lines))
      (setq-local word-wrap
                  (if wrap-lines-p
                      t
                    (if (and restore-source-display-p
                             md-mode--render-word-wrap-saved-p)
                        md-mode--render-word-wrap
                      word-wrap)))
      (setq-local truncate-partial-width-windows
                  (if wrap-lines-p
                      nil
                    (if (and restore-source-display-p
                             md-mode--render-truncate-partial-width-windows-saved-p)
                        md-mode--render-truncate-partial-width-windows
                      truncate-partial-width-windows)))
      (md-render-apply-continuation-layout :enabled wrap-lines-p))))

(defun md-mode--stop-table-overflow ()
  "Stop refreshing and remove table overflow overlays."
  (jit-lock-unregister #'md-mode--truncate-tables-in-region)
  (remove-overlays
   (point-min) (point-max) 'category 'md-mode-table-overflow))

(defun md-mode--syntax-propertize-extend-region (start end)
  "Extend syntax propertization from START and END to whole lines."
  (cons (save-excursion
          (goto-char start)
          (line-beginning-position))
        (save-excursion
          (goto-char end)
          (min (point-max) (1+ (line-end-position))))))

(defun md-mode--syntax-propertize (start end)
  "Mark fenced code block delimiters between START and END."
  (goto-char start)
  (let ((opening (not (md-mode--inside-fenced-block-p start))))
    (while (re-search-forward md-mode--fence-regexp end t)
      (let ((position (match-beginning 1)))
        (put-text-property
         position (1+ position) 'syntax-table
         (string-to-syntax (if opening "< b" "> b")))
        (setq opening (not opening)))))
  (md-block-ids-syntax-propertize start end))

(defun md-mode--syntactic-face (state)
  "Return the face for syntactic parse STATE."
  (when (nth 4 state)
    'md-render-source-block))

(defun md-mode--match-setext-heading (limit)
  "Find a Setext heading before LIMIT outside metadata and fenced code."
  (let ((front-matter-end (md-render-front-matter-end))
        found)
    (while (and (not found)
                (re-search-forward
                 (rx bol (group (one-or-more not-newline)) "\n"
                     (zero-or-more blank)
                     (group (or (one-or-more "=") (one-or-more "-")))
                     (zero-or-more blank) eol)
                 limit t))
      (let ((start (match-beginning 1))
            (title (match-string-no-properties 1)))
        (unless (or (and front-matter-end (< start front-matter-end))
                    (md-mode--inside-fenced-block-p start)
                    (save-match-data
                      (string-match-p
                       (rx string-start (zero-or-more blank)
                           (or string-end
                               (seq (one-or-more "#")
                                    (or blank string-end))))
                       title)))
          (setq found t))))
    found))

(defun md-mode--extend-heading-change (begin end _old-length)
  "Extend a change from BEGIN to END to adjacent heading lines.
Ignore _OLD-LENGTH, the length of the replaced text."
  (save-match-data
    (save-excursion
      (cons (progn (goto-char begin) (line-beginning-position 0))
            (progn (goto-char end) (line-beginning-position 3))))))

(defun md-mode--match-footnote (limit)
  "Move to the next mark before LIMIT of a footnote with a definition."
  (let (found)
    (while (and (not found)
                (re-search-forward md-syntax-footnote-regexp limit t))
      (let ((name (regexp-quote (match-string-no-properties 1))))
        (setq found
              (and (not (md-mode--escaped-p (match-beginning 0)))
                   (save-match-data
                     (save-excursion
                       (goto-char (point-min))
                       (re-search-forward
                        (concat "^ \\{0,3\\}\\[\\^" name "\\]:") nil t)))))))
    found))

(defconst md-mode--font-lock-keywords
  `((md-mode--match-setext-heading
     (1 (if (eq (char-after (match-beginning 2)) ?=)
            'md-render-header-1
          'md-render-header-2))
     (2 'md-mode-markup))
    ("^[ \t]*```.*$" (0 'md-render-source-block-language t))
    ("^[ \t]*\\(?:>[ \t]*\\)+\\(\\[![[:alnum:]_-]+\\][+-]?\\)"
     (1 'md-mode-callout prepend))
    ("^\\(######\\)[ \t]+\\(.+\\)$"
     (1 'md-mode-markup) (2 'md-render-header-6))
    ("^\\(#####\\)[ \t]+\\(.+\\)$"
     (1 'md-mode-markup) (2 'md-render-header-5))
    ("^\\(####\\)[ \t]+\\(.+\\)$"
     (1 'md-mode-markup) (2 'md-render-header-4))
    ("^\\(###\\)[ \t]+\\(.+\\)$"
     (1 'md-mode-markup) (2 'md-render-header-3))
    ("^\\(##\\)[ \t]+\\(.+\\)$"
     (1 'md-mode-markup) (2 'md-render-header-2))
    ("^\\(#\\)[ \t]+\\(.+\\)$"
     (1 'md-mode-markup) (2 'md-render-header-1))
    ("\\(`\\)\\([^`\n]+\\)\\(`\\)"
     (1 'md-mode-markup) (2 'md-render-inline-code)
     (3 'md-mode-markup))
    ("\\(\\*\\*\\)\\([^*\n]+\\)\\(\\*\\*\\)"
     (1 'md-mode-markup) (2 'md-render-bold) (3 'md-mode-markup))
    ("\\(__\\)\\([^_\n]+\\)\\(__\\)"
     (1 'md-mode-markup) (2 'md-render-bold) (3 'md-mode-markup))
    ("\\(~~\\)\\([^~\n]+\\)\\(~~\\)"
     (1 'md-mode-markup) (2 'md-render-strikethrough)
     (3 'md-mode-markup))
    (,md-render-highlight-regexp
     (1 'md-render-highlight))
    ("\\(?:^\\|[^%0-9\\\\]\\)\\(%%[^%\n]+%%\\)"
     (1 'font-lock-comment-face t))
    ("\\(?:^\\|[^*]\\)\\(\\*\\)\\([^*\n]+\\)\\(\\*\\)"
     (1 'md-mode-markup) (2 'md-render-italic)
     (3 'md-mode-markup))
    ("\\(?:^\\|[^[:alnum:]_]\\)\\(_\\)\\([^_\n]+\\)\\(_\\)"
     (1 'md-mode-markup) (2 'md-render-italic)
     (3 'md-mode-markup))
    (md-link-search
     (2 (list 'face 'md-render-link
              'keymap md-mode--link-map
              'mouse-face 'highlight))
     (3 'md-mode-markup nil t)
     (4 'md-mode-markup nil t))
    (md-mode--match-footnote
     (0 (list 'face 'md-render-footnote
              'keymap md-mode--link-map
              'mouse-face 'highlight)))
    (,(concat "\\(\\[\\[\\)" (substring md-syntax-wiki-regexp 4 -4) "\\(\\]\\]\\)")
     (1 'md-mode-markup)
     (2 (list 'face (md-render-wiki-face (match-string-no-properties 2))
              'keymap md-mode--link-map
              'mouse-face 'highlight))
     (3 'md-mode-markup))
    ("^[ \t]*>+[ \t]+\\(.+\\)$"
     (1 'md-render-blockquote))
    (md-mode--match-table-header
     (0 'md-render-table-header prepend))
    (md-mode--match-table-row
     (0 'fixed-pitch prepend)))
  "Font-lock rules for editable Markdown source.")

(defun md-mode--fontify-region (begin end &optional loudly)
  "Fontify editable source between BEGIN and END.
Pass LOUDLY to the standard fontifier for progress messages.
Leave rendered text alone: its styling and display properties belong to
the renderer, and source fontification cannot reconstruct them."
  (unless md-mode--rendered-p
    (font-lock-default-fontify-region begin end loudly)))

(defun md-mode--unfontify-region (begin end)
  "Clear source fontification between BEGIN and END.
Preserve rendered properties when Font Lock is disabled or restarted."
  (unless md-mode--rendered-p
    (font-lock-default-unfontify-region begin end)))

(defun md-mode--ensure-mode ()
  "Signal a user error unless the current buffer uses `md-mode'."
  (unless (derived-mode-p 'md-mode)
    (user-error "Not in md-mode")))

(defun md-mode--set-rendered-p (rendered)
  "Set the current buffer's rendered state to RENDERED."
  (let ((was-rendered md-mode--rendered-p))
    (setq md-mode--rendered-p rendered
          buffer-read-only rendered
          mode-name (if rendered "MD View" "MD")
          font-lock-extra-managed-props
          (if rendered
              (delq 'display font-lock-extra-managed-props)
            (cons 'display
                  (delq 'display font-lock-extra-managed-props))))
    (md-render-view-mode (if rendered 1 -1))
    (cond
     ((and rendered (not was-rendered))
      (setq-local md-mode--render-word-wrap word-wrap
                  md-mode--render-word-wrap-saved-p t
                  md-mode--render-truncate-partial-width-windows
                  truncate-partial-width-windows
                  md-mode--render-truncate-partial-width-windows-saved-p t
                  md-mode--render-visual-line
                  (bound-and-true-p visual-line-mode)
                  md-mode--render-visual-line-saved-p t)
      (md-mode--apply-rendered-wrapping))
     ((and (not rendered) was-rendered)
      (let ((restore-source-display-p
             (or (not md-mode--render-visual-line-saved-p)
                 (eq (bound-and-true-p visual-line-mode)
                     md-mode--render-visual-line))))
        (when (and restore-source-display-p
                   md-mode--render-word-wrap-saved-p)
          (setq-local word-wrap md-mode--render-word-wrap))
        (when (and restore-source-display-p
                   md-mode--render-truncate-partial-width-windows-saved-p)
          (setq-local
           truncate-partial-width-windows
           md-mode--render-truncate-partial-width-windows))
        (setq-local md-mode--render-word-wrap-saved-p nil
                    md-mode--render-truncate-partial-width-windows-saved-p nil
                    md-mode--render-visual-line-saved-p nil))
      (setq-local truncate-lines (md-mode--desired-truncate-lines))))
    (force-mode-line-update)))

(defun md-mode--escaped-p (position)
  "Return non-nil when the character at POSITION is escaped."
  (let ((backslashes 0))
    (while (and (> position (line-beginning-position))
                (eq (char-before position) ?\\))
      (setq backslashes (1+ backslashes)
            position (1- position)))
    (= (% backslashes 2) 1)))

(defun md-mode--table-alignment (separator)
  "Return the Markdown alignment declared by SEPARATOR."
  (cond
   ((and (string-prefix-p ":" separator)
         (string-suffix-p ":" separator))
    'center)
   ((string-suffix-p ":" separator)
    'right)
   (t 'left)))

(defun md-mode--format-table-cell (cell width alignment)
  "Pad CELL to display WIDTH using Markdown ALIGNMENT."
  (let* ((padding (- width (string-width cell)))
         (left (pcase alignment
                 ('right (1- padding))
                 ('center (/ padding 2))
                 (_ 1)))
         (right (- padding left)))
    (concat (make-string left ?\s)
            cell
            (make-string right ?\s))))

(defun md-mode--format-table-separator (separator width)
  "Format Markdown SEPARATOR to display WIDTH."
  (let* ((left (string-prefix-p ":" separator))
         (right (string-suffix-p ":" separator))
         (dashes (- width (if left 1 0) (if right 1 0))))
    (concat (and left ":")
            (make-string dashes ?-)
            (and right ":"))))

(defun md-mode--table-rows (begin end)
  "Return parsed table rows between BEGIN and END."
  (save-excursion
    (goto-char begin)
    (let (rows)
      (while (< (point) end)
        (let* ((line (buffer-substring-no-properties
                      (line-beginning-position) (line-end-position)))
               (indent (progn
                         (string-match "\\`[ \t]*" line)
                         (match-string 0 line))))
          (push (cons indent (md-mode--split-table-row line)) rows))
        (forward-line 1))
      (nreverse rows))))

(defun md-mode--format-table (rows columns)
  "Return aligned Markdown for ROWS with COLUMNS columns."
  (let ((alignments (make-vector columns 'left))
        (widths (make-vector columns 3))
        (separator-cells (cdr (nth 1 rows))))
    (dotimes (column columns)
      (let* ((separator (nth column separator-cells))
             (alignment (md-mode--table-alignment separator))
             (minimum (+ 3
                         (if (string-prefix-p ":" separator) 1 0)
                         (if (string-suffix-p ":" separator) 1 0))))
        (aset alignments column alignment)
        (aset widths column (max (aref widths column) minimum))))
    (let ((row-number 0))
      (dolist (row rows)
        (unless (= row-number 1)
          (dotimes (column columns)
            (aset widths column
                  (max (aref widths column)
                       (+ 2 (string-width
                             (or (nth column (cdr row)) "")))))))
        (setq row-number (1+ row-number))))
    (let ((row-number 0)
          formatted)
      (dolist (row rows)
        (let (cells)
          (dotimes (column columns)
            (push
             (if (= row-number 1)
                 (md-mode--format-table-separator
                  (nth column separator-cells)
                  (aref widths column))
               (md-mode--format-table-cell
                (or (nth column (cdr row)) "")
                (aref widths column)
                (aref alignments column)))
             cells))
          (dolist (extra (nthcdr columns (cdr row)))
            (push (concat " " extra " ") cells))
          (push (concat (car row) "|"
                        (mapconcat #'identity (nreverse cells) "|")
                        "|")
                formatted))
        (setq row-number (1+ row-number)))
      (mapconcat #'identity (nreverse formatted) "\n"))))

(defun md-mode--table-context ()
  "Return the Markdown table context at point."
  (when-let* ((bounds (md-mode--table-bounds)))
    (let ((columns (nth 2 bounds)))
      (list :bounds bounds
            :row (count-lines
                  (nth 0 bounds) (line-beginning-position))
            :column (min (1- columns)
                         (md-mode--table-cell-index))
            :rows (md-mode--table-rows
                   (nth 0 bounds) (nth 1 bounds))
            :columns columns))))

(defun md-mode--replace-table-rows
    (bounds rows row column)
  "Replace table BOUNDS with ROWS and move to ROW and COLUMN."
  (let* ((begin (nth 0 bounds))
         (source (buffer-substring-no-properties
                  begin (nth 1 bounds)))
         (newline (string-suffix-p "\n" source))
         (formatted
          (concat (md-mode--format-table
                   rows (length (cdr (car rows))))
                  (and newline "\n"))))
    (goto-char begin)
    (delete-region begin (nth 1 bounds))
    (insert formatted)
    (font-lock-flush begin (+ begin (length formatted)))
    (md-mode--goto-table-cell begin row column)))

;;;###autoload
(defun md-mode-insert-table (columns rows)
  "Insert a Markdown table with COLUMNS and ROWS body rows."
  (interactive
   (let ((size (read-string
                "Table size (columns x body rows): " nil nil "3 x 2")))
     (unless
         (string-match
          "\\`[ \t]*\\([1-9][0-9]*\\)[ \t]*[xX×][ \t]*\\([1-9][0-9]*\\)[ \t]*\\'"
          size)
       (user-error "Invalid table size: %s" size))
     (list (string-to-number (match-string 1 size))
           (string-to-number (match-string 2 size)))))
  (md-mode--ensure-mode)
  (when md-mode--rendered-p
    (user-error "Table editing is unavailable in rendered view"))
  (unless (and (integerp columns) (> columns 0)
               (integerp rows) (> rows 0))
    (user-error "Table dimensions are not positive integers"))
  (when (md-mode--inside-fenced-block-p (point))
    (user-error "Inside a fenced code block"))
  (let* ((line (buffer-substring-no-properties
                (line-beginning-position) (line-end-position)))
         (blank (string-match-p "\\`[ \t]*\\'" line))
         (indent (if blank line ""))
         (empty-row (cons indent (make-list columns "")))
         (table (md-mode--format-table
                 (append
                  (list empty-row
                        (cons indent (make-list columns "---")))
                  (make-list rows empty-row))
                 columns)))
    (if blank
        (delete-region (line-beginning-position) (line-end-position))
      (end-of-line)
      (insert "\n"))
    (let ((begin (point)))
      (insert table)
      (font-lock-flush begin (point))
      (goto-char begin)
      (search-forward "|" (line-end-position))
      (when (eq (char-after) ?\s)
        (forward-char)))))

;;;###autoload
(defun md-mode-delete-table ()
  "Delete the complete Markdown table at point."
  (interactive)
  (md-mode--ensure-mode)
  (when md-mode--rendered-p
    (user-error "Table editing is unavailable in rendered view"))
  (if-let* ((bounds (md-mode--table-bounds)))
      (progn
        (delete-region (nth 0 bounds) (nth 1 bounds))
        (font-lock-flush))
    (user-error "Not in a Markdown table")))

(defun md-mode--swap-table-cells (row from to)
  "Return ROW with cells FROM and TO exchanged."
  (let* ((cells (vconcat (cdr row)))
         (value (aref cells from)))
    (aset cells from (aref cells to))
    (aset cells to value)
    (cons (car row) (append cells nil))))

(defun md-mode--move-table-column (direction)
  "Move the current Markdown table column in DIRECTION."
  (if-let* ((context (md-mode--table-context)))
      (let* ((column (plist-get context :column))
             (target (+ column direction))
             (columns (plist-get context :columns)))
        (unless (< -1 target columns)
          (user-error "No table column in that direction"))
        (md-mode--replace-table-rows
         (plist-get context :bounds)
         (mapcar
          (lambda (row)
            (md-mode--swap-table-cells row column target))
          (plist-get context :rows))
         (plist-get context :row) target))
    (user-error "Not in a Markdown table")))

(defun md-mode--move-table-row (direction)
  "Move the current Markdown table row in DIRECTION."
  (if-let* ((context (md-mode--table-context)))
      (let* ((row (plist-get context :row))
             (target (+ row direction))
             (rows (vconcat (plist-get context :rows))))
        (when (< row 2)
          (user-error "Header rows cannot be moved"))
        (unless (< 1 target (length rows))
          (user-error "No table row in that direction"))
        (let ((value (aref rows row)))
          (aset rows row (aref rows target))
          (aset rows target value))
        (md-mode--replace-table-rows
         (plist-get context :bounds)
         (append rows nil) target
         (plist-get context :column)))
    (user-error "Not in a Markdown table")))

;;;###autoload
(defun md-mode-insert-table-column ()
  "Insert a Markdown table column after the current column."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((context (md-mode--table-context)))
      (let ((column (1+ (plist-get context :column)))
            (row-number 0)
            rows)
        (dolist (row (plist-get context :rows))
          (let ((value (if (= row-number 1) "---" "")))
            (push
             (cons (car row)
                   (append
                    (seq-take (cdr row) column)
                    (list value)
                    (seq-drop (cdr row) column)))
             rows))
          (setq row-number (1+ row-number)))
        (md-mode--replace-table-rows
         (plist-get context :bounds)
         (nreverse rows) (plist-get context :row) column))
    (user-error "Not in a Markdown table")))

;;;###autoload
(defun md-mode-delete-table-column ()
  "Delete the current Markdown table column."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((context (md-mode--table-context)))
      (let* ((column (plist-get context :column))
             (columns (plist-get context :columns)))
        (when (= columns 1)
          (user-error "Cannot delete the only table column"))
        (md-mode--replace-table-rows
         (plist-get context :bounds)
         (mapcar
          (lambda (row)
            (cons (car row)
                  (append
                   (seq-take (cdr row) column)
                   (seq-drop (cdr row) (1+ column)))))
          (plist-get context :rows))
         (plist-get context :row)
         (min column (- columns 2))))
    (user-error "Not in a Markdown table")))

;;;###autoload
(defun md-mode-insert-table-row ()
  "Insert a Markdown table row after the current row."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((context (md-mode--table-context)))
      (pcase-let* ((rows (plist-get context :rows))
                   (`((,indent . ,_) . ,_) rows)
                   (row (max 2 (1+ (plist-get context :row))))
                   (new-row
                    (cons indent
                          (make-list (plist-get context :columns) ""))))
        (md-mode--replace-table-rows
         (plist-get context :bounds)
         (append (seq-take rows row)
                 (list new-row)
                 (seq-drop rows row))
         row (plist-get context :column)))
    (user-error "Not in a Markdown table")))

;;;###autoload
(defun md-mode-delete-table-row ()
  "Delete the current Markdown table row."
  (interactive)
  (md-mode--ensure-mode)
  (if-let* ((context (md-mode--table-context)))
      (let* ((row (plist-get context :row))
             (rows (plist-get context :rows)))
        (when (< row 2)
          (user-error "Header rows cannot be deleted"))
        (setq rows (append (seq-take rows row)
                           (seq-drop rows (1+ row))))
        (md-mode--replace-table-rows
         (plist-get context :bounds) rows
         (if (> (length rows) 2)
             (min row (1- (length rows)))
           0)
         (plist-get context :column)))
    (user-error "Not in a Markdown table")))

(defun md-mode--align-table-at-point (&optional bounds)
  "Align the Markdown table at point using optional BOUNDS."
  (let* ((bounds (or bounds (md-mode--table-bounds)))
         (begin (nth 0 bounds))
         (end (nth 1 bounds))
         (source (buffer-substring-no-properties begin end))
         (newline (string-suffix-p "\n" source))
         (formatted (concat
                     (md-mode--format-table
                      (md-mode--table-rows begin end)
                      (nth 2 bounds))
                     (and newline "\n"))))
    (unless (equal source formatted)
      (goto-char begin)
      (delete-region begin end)
      (insert formatted))
    (+ begin (length formatted))))

;;;###autoload
(defun md-mode-table ()
  "Align the table at point, or create one outside a table."
  (interactive)
  (md-mode--ensure-mode)
  (when md-mode--rendered-p
    (user-error "Table editing is unavailable in rendered view"))
  (if-let* ((bounds (md-mode--table-bounds)))
      (let ((begin (nth 0 bounds))
            end)
        (save-excursion
          (setq end (md-mode--align-table-at-point bounds)))
        (font-lock-flush begin end))
    (call-interactively #'md-mode-insert-table)))

(defun md-mode--table-cell-index ()
  "Return the zero-based Markdown table cell index at point."
  (let ((end (point))
        (position (line-beginning-position))
        (pipes 0)
        (leading nil))
    (save-excursion
      (goto-char position)
      (skip-chars-forward " \t")
      (setq leading (eq (char-after) ?|))
      (while (search-forward "|" end t)
        (unless (md-mode--escaped-p (1- (point)))
          (setq pipes (1+ pipes)))))
    (max 0 (- pipes (if leading 1 0)))))

(defun md-mode--goto-table-cell (begin row column)
  "Move to COLUMN in table ROW starting at BEGIN."
  (goto-char begin)
  (forward-line row)
  (let ((remaining (1+ column)))
    (while (> remaining 0)
      (search-forward "|" (line-end-position) t)
      (unless (md-mode--escaped-p (1- (point)))
        (setq remaining (1- remaining)))))
  (skip-chars-forward " "))

;;;###autoload
(defun md-mode-align-tables ()
  "Align every Markdown table in the current buffer."
  (interactive)
  (md-mode--ensure-mode)
  (save-restriction
    (widen)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((bounds (md-mode--table-bounds)))
          (if (and bounds (= (point) (car bounds)))
              (goto-char (md-mode--align-table-at-point bounds))
            (forward-line 1))))))
  (font-lock-flush))

(defun md-mode--auto-align-tables ()
  "Align tables without changing the buffer's modification state."
  (when md-mode-auto-align-tables
    (let ((modified (buffer-modified-p))
          (buffer-undo-list t)
          (inhibit-read-only t))
      (md-mode-align-tables)
      (set-buffer-modified-p modified))))

;;;###autoload
(defun md-mode-tab ()
  "Cycle a heading, advance in a table, or indent normally."
  (interactive)
  (let ((table-bounds (md-mode--table-bounds))
        (block-bounds (md-mode--block-fold-bounds)))
    (cond
     (table-bounds
      (let* ((begin (car table-bounds))
             (row (count-lines begin (line-beginning-position)))
             (column (md-mode--table-cell-index))
             (columns (nth 2 table-bounds))
             (rows (count-lines begin (nth 1 table-bounds)))
             (next-column (1+ column))
             (next-row row))
        (when (or (= row 1) (>= next-column columns))
          (setq next-column 0
                next-row (if (= row 1) 2 (1+ row)))
          (when (= next-row 1)
            (setq next-row 2))
          (when (>= next-row rows)
            (setq next-row 0)))
        (md-mode--align-table-at-point table-bounds)
        (md-mode--goto-table-cell begin next-row next-column)
        (font-lock-flush begin (line-end-position))))
     (block-bounds
      (md-mode-cycle-block))
     ((md-mode--heading-level-at-point)
      (outline-cycle))
     ((md-mode--list-item-info)
      (md-mode-indent-list-item))
     (t
      (indent-for-tab-command)))))

;;;###autoload
(defun md-mode-cycle-block ()
  "Fold or reveal front matter or a fenced code block at point."
  (interactive)
  (md-mode--ensure-mode)
  (when md-mode--rendered-p
    (user-error "Block folding is unavailable in rendered view"))
  (if-let* ((bounds (md-mode--block-fold-bounds)))
      (pcase-let ((`(,begin . ,end) bounds))
        (outline-flag-region
         begin end (not (outline-invisible-p begin))))
    (user-error "Not on a front matter or code block opener")))

;;;###autoload
(defun md-mode-backtab ()
  "Outdent a list item or cycle all Markdown headings."
  (interactive)
  (md-mode--ensure-mode)
  (if (md-mode--list-item-info)
      (md-mode-outdent-list-item)
    (outline-cycle-buffer)))

(defun md-mode--keep-source (source)
  "Remember SOURCE as the source of the current rendered text.
Forget the remembered source when SOURCE is nil."
  (setq md-mode--rendered-source
        (and source
             (cons (current-buffer)
                   (cons (buffer-chars-modified-tick) source)))))

(defun md-mode--kept-source ()
  "Return the remembered source, or nil once the rendered text changed.
A cloned buffer copies the variable but not the buffer it names, so it
never uses the source of the original."
  (pcase md-mode--rendered-source
    (`(,buffer ,tick . ,source)
     (and (eq buffer (current-buffer))
          (= tick (buffer-chars-modified-tick))
          source))))

(defun md-mode--current-source ()
  "Return the Markdown source of the whole rendered buffer.
Reconstruct it from the rendered text when that text was edited."
  (or (md-mode--kept-source)
      (save-restriction
        (widen)
        (md-render-reconstruct (point-min) (point-max)))))

(defun md-mode-source-string ()
  "Return the effective source of the whole buffer without changing views.
Preserve unsaved edits and the exact saved source of an unedited rendering.
Reject a labeled restriction that prevents reading the whole source."
  (save-restriction
    (widen)
    (when (buffer-narrowed-p)
      (user-error "A labeled restriction prevents reading the whole source"))
    (if md-mode--rendered-p
        (md-mode--current-source)
      (buffer-substring-no-properties (point-min) (point-max)))))

(defun md-mode--discard-write-buffer ()
  "Kill the current buffer made by `md-mode--annotate-write'.
Drop its auto-save name first so killing it leaves that file alone."
  (setq buffer-auto-save-file-name nil)
  (kill-buffer))

(defun md-mode--annotate-write (start _end)
  "Write Markdown source when START is nil in a rendered view.
START is nil when the whole buffer is written, as auto-saving does.
This is a `write-region-annotate-functions' member, so making another
buffer current replaces the text to write."
  (when (and md-mode--rendered-p (null start))
    (let ((source (md-mode--current-source))
          (coding buffer-file-coding-system)
          (auto-save-name buffer-auto-save-file-name))
      (set-buffer (generate-new-buffer " *md-mode-source*" t))
      (insert source)
      ;; Emacs picks the encoding from these: the visited file's for a
      ;; plain write, its internal one for an auto-save.
      (setq buffer-file-coding-system coding
            buffer-auto-save-file-name auto-save-name)
      (setq-local write-region-post-annotation-function
                  #'md-mode--discard-write-buffer)))
  nil)

(defun md-mode--source-position-at-point ()
  "Return the source position corresponding to point in rendered Markdown."
  (let* ((position (point))
         (source (and (< position (point-max))
                      (get-text-property position 'md-render-source)))
         (run-start
          (and source
               (previous-single-property-change
                (min (1+ position) (point-max))
                'md-render-source nil (point-min))))
         (run-end
          (and source
               (next-single-property-change
                position 'md-render-source nil (point-max))))
         (visible
          (and run-start run-end
               (buffer-substring-no-properties run-start run-end)))
         (source-offset
          (and visible
               (string-search visible (substring-no-properties source))))
         (prefix-end (if source-offset run-start position)))
    (+ (point-min)
       (length (md-render-reconstruct (point-min) prefix-end))
       (if source-offset
           (+ source-offset (- position run-start))
         0))))

(defun md-mode-source-position ()
  "Return the source offset at point in either view."
  (if md-mode--rendered-p (md-mode--source-position-at-point) (point)))

(defun md-mode--render-width ()
  "Return the width available to rendered block widgets."
  (let ((window (get-buffer-window (current-buffer))))
    (if (window-live-p window)
        (md-render--window-columns window)
      80)))

(defun md-mode--clear-table-widgets ()
  "Detach all table widgets from the current buffer."
  (dolist (widget md-mode--table-widgets)
    (widget-delete widget))
  (md-mode--cancel-table-relayout)
  (setq md-mode--table-widgets nil
        md-mode--table-widget-width nil))

(defun md-mode--cancel-table-relayout ()
  "Cancel a pending debounced table widget relayout."
  (when md-mode--table-relayout-timer
    (cancel-timer md-mode--table-relayout-timer)
    (setq md-mode--table-relayout-timer nil)))

(defun md-mode--table-relayout-needed-p ()
  "Return non-nil when the visible window width no longer matches the tables."
  (when (and md-mode--rendered-p md-mode--table-widgets)
    (let ((widths (delete-dups
                   (mapcar #'md-render--window-columns
                           (get-buffer-window-list (current-buffer) nil t)))))
      (and (= (length widths) 1)
           (not (equal (car widths) md-mode--table-widget-width))))))

(defun md-mode--run-table-relayout (buffer)
  "Run the debounced table widget relayout in BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq md-mode--table-relayout-timer nil)
      (md-mode--refresh-table-widget-layout))))

(defun md-mode--schedule-table-widget-relayout ()
  "Relayout table widgets after the window stops resizing.
Runs from `window-configuration-change-hook'.  Each call restarts
the `md-mode-table-relayout-delay' idle timer, so a drag produces
one relayout when it ends instead of one per step."
  (when (md-mode--table-relayout-needed-p)
    (md-mode--cancel-table-relayout)
    (if (<= md-mode-table-relayout-delay 0)
        (md-mode--refresh-table-widget-layout)
      (setq md-mode--table-relayout-timer
            (run-with-idle-timer md-mode-table-relayout-delay nil
                                 #'md-mode--run-table-relayout
                                 (current-buffer))))))

(defun md-mode--attach-table-widgets ()
  "Replace rendered table strings with width-aware table widgets."
  (md-mode--clear-table-widgets)
  (let ((position (point-min))
        (width (md-mode--render-width)))
    (while (< position (point-max))
      (let ((source (get-text-property position 'md-render-table-source)))
        (if (not source)
            (setq position
                  (next-single-property-change
                   position 'md-render-table-source nil (point-max)))
          (let* ((end (next-single-property-change
                       position 'md-render-table-source nil (point-max)))
                 (original (get-text-property position 'md-render-source))
                 (widget (widget-convert
                          'md-render-table-widget :value source))
                 (rendered (textui-layout-widget widget width))
                 (carried (md-render--carry-properties position)))
            (delete-region position end)
            (goto-char position)
            (insert rendered)
            (setq end (point))
            (when carried
              (add-text-properties position end carried))
            (add-text-properties
             position end
             `(md-render-frozen t
                                md-render-table-source ,source
                                md-render-source ,original
                                rear-nonsticky
                                (md-render-frozen
                                 md-render-table-source
                                 md-render-source)))
            (textui-attach-widget widget position end)
            (push widget md-mode--table-widgets)
            (setq position end)))))
    (setq md-mode--table-widget-width width)))

(defun md-mode--refresh-table-widget-layout (&optional force)
  "Relayout table widgets when all visible windows have one width.
When FORCE is non-nil, relayout even when the character width is unchanged."
  (when (and md-mode--rendered-p md-mode--table-widgets)
    (let* ((windows (get-buffer-window-list (current-buffer) nil t))
           (widths (delete-dups (mapcar #'md-render--window-columns windows))))
      (when (and (= (length widths) 1)
                 (or force
                     (not (equal (car widths)
                                 md-mode--table-widget-width))))
        (let ((modified (buffer-modified-p))
              (source (md-mode--kept-source))
              (buffer-undo-list t)
              (inhibit-read-only t)
              (width (car widths)))
          (save-excursion
            (with-silent-modifications
              (dolist (widget md-mode--table-widgets)
                (let* ((from (marker-position (widget-get widget :from)))
                       (to (marker-position (widget-get widget :to)))
                       (source (widget-get widget :value))
                       (original (get-text-property from 'md-render-source))
                       (carried (md-render--carry-properties from))
                       (rendered (textui-layout-widget widget width)))
                  (widget-delete widget)
                  (delete-region from to)
                  (goto-char from)
                  (insert rendered)
                  (setq to (point))
                  (when carried
                    (add-text-properties from to carried))
                  (add-text-properties
                   from to
                   `(md-render-frozen t
                                      md-render-table-source ,source
                                      md-render-source ,original
                                      rear-nonsticky
                                      (md-render-frozen
                                       md-render-table-source
                                       md-render-source)))
                  (textui-attach-widget widget from to)))
              (setq md-mode--table-widget-width width)))
          (md-mode--keep-source source)
          (set-buffer-modified-p modified))))))

(defun md-mode--refresh-table-widget-layout-after-scale ()
  "Relayout rendered table widgets after a change of font or text scale."
  (md-mode--refresh-table-widget-layout t))

;;;###autoload
(defun md-mode-render ()
  "Render Markdown in the current buffer and make it read-only."
  (interactive)
  (md-mode--ensure-mode)
  (unless md-mode--rendered-p
    (outline-show-all)
    (md-property-inline-flush)
    (let ((modified (buffer-modified-p))
          (source (save-restriction
                    (widen)
                    (buffer-substring-no-properties (point-min) (point-max))))
          (origin buffer-file-name)
          ;; Made while the buffer still visits its file.
          (embed (and buffer-file-name
                      (save-excursion
                        (save-restriction
                          (widen)
                          (goto-char (point-min))
                          (search-forward "![[" nil t)))
                      (md-wiki-embedder buffer-file-name)))
          (card (and (save-excursion
                       (save-restriction
                         (widen)
                         (goto-char (point-min))
                         (re-search-forward
                          "^[ \t]*!\\[[^]\n]*\\](<?https?://[^)\n]*\\(?:x\\.com\\|twitter\\.com\\|youtu\\|github\\.com\\)"
                          nil t)))
                     (md-card-function buffer-file-name)))
          views
          (buffer-undo-list t)
          (inhibit-read-only t)
          ;; Rendering is a view change, not an edit: a nil
          ;; `buffer-file-name' skips the supersession prompt ("changed
          ;; on disk; really edit the buffer?") that would otherwise
          ;; abort the first render after an external tool rewrites the
          ;; visited file (e.g. a doc regenerated while previewing).
          (buffer-file-name nil)
          (buffer-file-truename nil))
      (save-restriction
        (widen)
        (when font-lock-mode
          (font-lock-ensure))
        ;; The renderer keeps the property that hides identities.
        ;; Notify display consumers only after the final positions are known.
        (let ((md-block-ids-updated-hook nil))
          (md-block-ids-refresh t))
        ;; Track point through markup removal instead of leaving it at
        ;; the renderer's last insertion.  Replaced blocks keep point
        ;; at their start, near the original reading position.
        (save-excursion
          (with-silent-modifications
            (goto-char (point-min))
            (when (search-forward "<!-- md-embed -->" nil t)
              (md-embed-prepare-render))
            (when (and origin (bound-and-true-p md-notes-directory)
                       (string-search "md-view" source))
              (setq views (md-view-prepare-render origin)))
            (let ((md-render-wiki-links (or origin t))
                  (md-render-embed-function embed)
                  (md-render-card-function card))
              (md-render-replace-markup :force t :defer-tables t))
            (md-mode--attach-table-widgets))))
      (md-mode--keep-source source)
      (md-mode--set-rendered-p t)
      (when views (md-view-start))
      (run-hooks 'md-block-ids-updated-hook)
      (md-mode--scale-heading-fallback-font)
      (set-buffer-modified-p modified)
      (md-mode--refresh-toc))))

;;;###autoload
(defun md-mode-show-source ()
  "Restore editable Markdown source in the current buffer."
  (interactive)
  (when md-mode--rendered-p
    (let ((modified (buffer-modified-p))
          (source-point nil)
          (buffer-undo-list t)
          (inhibit-read-only t)
          ;; Restoring source is a view change, not an edit — see
          ;; `md-mode-render'.  This also runs from `before-revert-hook',
          ;; where the visited file is stale by definition and the
          ;; supersession prompt would block the revert.
          (buffer-file-name nil)
          (buffer-file-truename nil))
      (save-restriction
        (widen)
        (setq source-point (md-mode--source-position-at-point))
        (with-silent-modifications
          (let ((source (md-mode--current-source)))
            (when (featurep 'md-view) (md-view-stop))
            (md-mode--clear-table-widgets)
            (erase-buffer)
            (insert source))
          (md-mode--keep-source nil)))
      (md-mode--set-rendered-p nil)
      (goto-char (min source-point (point-max)))
      (md-block-ids-refresh)
      (font-lock-flush)
      (set-buffer-modified-p modified)
      (md-mode--refresh-toc))
    (md-property-inline-refresh)))

(defun md-mode--before-save ()
  "Restore source for saving and remember the current view.
Reset the pending state on every save, including retries after a failure."
  (setq md-mode--render-after-save-p md-mode--rendered-p)
  (md-mode-show-source)
  (when (bound-and-true-p md-block-auto-id)
    (md-block-auto-ids)))

(defun md-mode--after-save ()
  "Restore the rendered view after a successful save."
  (when (featurep 'md-store) (md-store-note-saved))
  (when md-mode--render-after-save-p
    (setq md-mode--render-after-save-p nil)
    (md-mode-render)))

;;;###autoload
(defun md-mode-refresh-render ()
  "Refresh the rendered view from the current Markdown source."
  (interactive)
  (md-mode--ensure-mode)
  (unless md-mode--rendered-p
    (user-error "Not in rendered view"))
  (md-mode-show-source)
  (md-mode-render))

;;;###autoload
(defun md-mode-toggle-markup ()
  "Toggle between editable Markdown source and rendered view."
  (interactive)
  (md-mode--ensure-mode)
  (let* ((window (selected-window))
         (displayed-p (eq (window-buffer window) (current-buffer)))
         (screen-row
          (and displayed-p
               (or (nth 1 (window-line-height nil window))
                   (max 0
                        (1- (count-screen-lines
                             (window-start window) (point) nil
                             window)))))))
    (if md-mode--rendered-p
        (md-mode-show-source)
      (md-mode-render))
    (when screen-row
      (recenter screen-row))))

;;;###autoload
(define-derived-mode md-mode text-mode "MD"
  "Major mode for editing and rendering Markdown source."
  (setq-local md-mode--rendered-p nil)
  (setq-local md-link-prepare-source-function #'md-mode-show-source)
  (setq-local font-lock-defaults
              '(md-mode--font-lock-keywords nil nil nil
                (font-lock-fontify-region-function . md-mode--fontify-region)
                (font-lock-unfontify-region-function . md-mode--unfontify-region)))
  (setq-local font-lock-extend-after-change-region-function
              #'md-mode--extend-heading-change)
  (setq-local font-lock-extra-managed-props
              (append '(keymap mouse-face display)
                      font-lock-extra-managed-props))
  (setq-local font-lock-syntactic-face-function #'md-mode--syntactic-face)
  (setq-local syntax-propertize-function #'md-mode--syntax-propertize)
  (setq-local outline-search-function #'md-mode--outline-search)
  (setq-local outline-level #'md-mode--outline-level)
  (setq-local imenu-create-index-function #'md-mode--imenu-index)
  (md-mode--remap-markdown-mode-faces)
  (add-to-invisibility-spec '(outline . t))
  (when (fboundp 'hel-keymap-local-set)
    (hel-keymap-local-set
      :state 'normal
      "M-RET" #'md-mode-insert-list-item
      "M-S-RET" #'md-mode-insert-todo-item
      "M-S-<return>" #'md-mode-insert-todo-item
      "C-c C-c" #'md-mode-context-action
      "C-RET" #'md-mode-insert-heading
      "M-<up>" #'md-mode-move-up
      "M-<down>" #'md-mode-move-down
      "M-S-<left>" #'md-mode-delete-table-column
      "M-S-<right>" #'md-mode-insert-table-column
      "M-S-<up>" #'md-mode-delete-table-row
      "M-S-<down>" #'md-mode-insert-table-row
      "M-<left>" #'md-mode-promote-heading
      "M-<right>" #'md-mode-demote-heading
      "TAB" #'md-mode-tab
      "S-TAB" #'md-mode-backtab
      "<backtab>" #'md-mode-backtab
      "C-c C-n" #'md-mode-next-heading
      "C-c C-p" #'md-mode-previous-heading
      "C-c C-u" #'md-mode-up-heading
      "C-c C-f" #'md-mode-forward-same-level
      "C-c C-b" #'md-mode-backward-same-level
      "C-c C-j" #'md-mode-goto-heading
      "C-c C-o" #'md-mode-open-at-point
      "C-c C-t" #'md-mode-toggle-toc
      "C-c |" #'md-mode-table
      "C-c -" #'md-mode-cycle-list-marker
      "M-h" #'md-mode-mark-element
      "C-c @" #'md-mode-mark-subtree))
  (add-hook 'syntax-propertize-extend-region-functions
            #'md-mode--syntax-propertize-extend-region nil t)
  (add-hook 'after-change-functions #'md-mode--toc-mark-dirty nil t)
  (add-hook 'post-command-hook #'md-mode--toc-refresh-if-dirty nil t)
  (add-hook 'before-save-hook #'md-mode--before-save nil t)
  (add-hook 'after-save-hook #'md-mode--after-save t t)
  (add-hook 'write-region-annotate-functions #'md-mode--annotate-write nil t)
  (add-hook 'before-revert-hook #'md-mode-show-source nil t)
  (add-hook 'change-major-mode-hook #'md-mode-show-source nil t)
  (add-hook 'change-major-mode-hook #'md-mode--stop-table-overflow nil t)
  (add-hook 'change-major-mode-hook #'md-mode--toc-cleanup nil t)
  (add-hook 'kill-buffer-hook #'md-mode--toc-cleanup nil t)
  (add-hook 'window-configuration-change-hook
            #'md-mode--truncate-tables-in-buffer nil t)
  (add-hook 'window-configuration-change-hook
            #'md-mode--schedule-table-widget-relayout nil t)
  (add-hook 'text-scale-mode-hook
            #'md-mode--truncate-tables-in-buffer nil t)
  (add-hook 'text-scale-mode-hook
            #'md-mode--refresh-table-widget-layout-after-scale nil t)
  (add-hook 'buffer-face-mode-hook
            #'md-mode--refresh-table-widget-layout-after-scale nil t)
  (add-hook 'visual-line-mode-hook
            #'md-mode--apply-rendered-wrapping nil t)
  (jit-lock-register #'md-mode--truncate-tables-in-region)
  (md-mode--auto-align-tables)
  (md-mode--fold-initial-front-matter)
  (md-mode--apply-table-clipping)
  (md-block-ids-setup)
  (md-property-inline-setup))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.md\\'" . md-mode))

(provide 'md-mode)

;;; md-mode.el ends here
