;;; md-render-inline.el --- Inline Markdown rendering -*- lexical-binding: t; -*-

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

;; Passes that rewrite inline Markdown: emphasis, headings, code spans and
;; links.  Each pass deletes the markup, keeps the inner text with its own
;; properties, adds a face, and records the original Markdown on
;; `md-render-source' so the text can be reconstructed.

;;; Code:

(require 'cl-lib)
(require 'md-render-core)
(require 'md-link)
(require 'md-syntax)
(require 'rx)

;;;; Replacing markup

(defun md-render--replace-markup (start end text)
  "Replace START to END with TEXT and return the end of the new text.
The original Markdown is stored on the new text unless the character at
START already carried a stored source.  Markers at START stay before
the new text and markers at END stay after it."
  (let* ((outer (get-text-property start 'md-render-source))
         (source (unless outer (md-render-reconstruct start end))))
    (goto-char start)
    ;; Deleting first would move a marker at END before the new text, so
    ;; an adjacent code span would swallow it.
    (insert text)
    (delete-region (point) (+ (point) (- end start)))
    (cond
     (source (put-text-property start (point) 'md-render-source source))
     ;; New text inside a heading still belongs to the heading's source.
     ((not (get-text-property 0 'md-render-source text))
      (put-text-property start (point) 'md-render-source outer)))
    (point)))

(defun md-render--rewrite-matches (matcher group avoid-ranges function)
  "Rewrite every unprotected match of MATCHER in the buffer.
MATCHER is a regexp or a search function that takes a limit.
GROUP is the match group that spans the markup.  Matches wholly inside
AVOID-RANGES are skipped.  FUNCTION is called with point after the match
and the match data set.  It returns the next position after a rewrite,
a (resume . POSITION) cons to resume without rewriting, or nil to skip
past the markup.  Return non-nil when FUNCTION rewrote anything."
  (let ((case-fold-search nil)
        (changed nil))
    (goto-char (point-min))
    (while (if (stringp matcher)
               (re-search-forward matcher nil t)
             (funcall matcher nil))
      (let* ((start (match-beginning group))
             (end (match-end group))
             (range (md-render-in-avoid-range-p start end avoid-ranges)))
        (if range
            (goto-char (max end (cdr range)))
          (pcase (funcall function)
            (`(resume . ,position) (goto-char position))
            ('nil (goto-char end))
            (next
             (setq changed t)
             (goto-char next))))))
    changed))

;;;; Emphasis

(defconst md-render-highlight-regexp
  (concat "\\(?:^\\|[^=\\\\_a-zA-Z0-9]\\)"
          "\\(==\\([^= \t\n]\\(?:[^\n]*?[^= \t\n]\\)??\\)==\\)\\(?:[^=]\\|$\\)")
  "Regexp for highlighted text.
Group 1 spans the markup and group 2 the text.  An \"==\" after an ASCII
word is taken for an operator.")

(defconst md-render--emphasis-rules
  '((italic
     ("\\(?:^\\|[\n \t]\\)\\(\\*\\([^\n*]+\\)\\*\\)" . md-render-italic)
     ("\\(?:^\\|[\n \t]\\)\\(_\\([^\n_]+\\)_\\)\\(?:\\s.\\|\\s-\\|$\\)"
      . md-render-italic))
    (bold
     ("\\(?:^\\|\\s-\\)\\(\\*\\*\\([^\n*]+\\(?:\n[^\n*]+\\)*\\)\\*\\*\\)\\(?:\\s.\\|\\s-\\|$\\)"
      . md-render-bold)
     ("\\(?:^\\|\\s-\\)\\(__\\([^\n_]+\\(?:\n[^\n_]+\\)*\\)__\\)\\(?:\\s.\\|\\s-\\|$\\)"
      . md-render-bold))
    (strike
     ("\\(~~\\([^\n~]+\\)~~\\)" . md-render-strikethrough)))
  "Emphasis passes in the order one round runs them.
Each pass lists (REGEXP . FACE) rules.  Group 1 spans the markup and
group 2 the emphasized text.")

(defconst md-render--bold-block-start-regexp
  (rx line-start (* blank)
      (or line-end
          (seq (or (repeat 1 6 "#") (any "-+*") (seq (+ digit) (any ".)")))
               (or blank line-end))
          (any ">|<")
          (>= 3 "`")
          (>= 3 "~")
          (seq (or (+ "=") (+ "-") (>= 3 "*") (>= 3 "_"))
               (* blank) line-end)))
  "Match lines that can start a new block inside a wrapped bold span.")

(defun md-render--wrapped-bold-p (start end avoid-ranges)
  "Return whether START to END stays inside one unprotected prose block.
AVOID-RANGES contains spans handled separately, such as inline code."
  ;; shortcut: quotes and protected spans need parsed block boundaries before
  ;; allowing an inline rewrite across their source ranges.
  (save-match-data
    (save-excursion
      (goto-char start)
      (and (not (memq (char-after (+ start 2)) '(?\s ?\t ?\n)))
           (not (memq (char-before (- end 2)) '(?\s ?\t ?\n)))
           (progn (beginning-of-line)
                  (not (looking-at-p "[ \t]*\\(?:#+[ \t]\\|[>|<]\\)")))
           (progn (forward-line 1)
                  (not (re-search-forward md-render--bold-block-start-regexp end t)))
           ;; A Setext rewrite must not split the stored source of this span.
           (progn (goto-char end)
                  (forward-line 1)
                  (not (looking-at-p (rx (* blank) (or (+ "=") (+ "-"))
                                         (* blank) line-end))))
           (not (cl-some (lambda (range)
                           (and (< (car range) end) (< start (cdr range))))
                         avoid-ranges))))))

(defun md-render--emphasize (regexp face avoid-ranges)
  "Replace each REGEXP match with its inner text in FACE.
Matches inside AVOID-RANGES are skipped, and so are those with only one
delimiter in such a range.  Return non-nil on change."
  (md-render--rewrite-matches
   regexp 1 avoid-ranges
   (lambda ()
     (let* ((start (match-beginning 1))
            (end (match-end 1))
            (inner (match-string 2)))
       (if (or (and (string-search "\n" inner)
                    (not (md-render--wrapped-bold-p start end avoid-ranges)))
               (md-render-in-avoid-range-p start (1+ start) avoid-ranges)
               (md-render-in-avoid-range-p (1- end) end avoid-ranges))
           (cons 'resume (+ start 2))
         (setq end (md-render--replace-markup start end inner))
         (add-face-text-property start end face)
         end)))))

(defun md-render--style-emphasis (avoid-ranges)
  "Render emphasis until a full round changes nothing.
Matches inside AVOID-RANGES are skipped.  Each round runs the italic,
bold, strikethrough and highlight passes in turn, so nested delimiters
peel off one layer per round."
  (let ((changed t))
    (while changed
      (setq changed nil)
      (pcase-dolist (`(,_pass . ,rules) md-render--emphasis-rules)
        (pcase-dolist (`(,regexp . ,face) rules)
          (when (md-render--emphasize regexp face avoid-ranges)
            (setq changed t))))
      (when (and md-render-wiki-links
                 (md-render--emphasize md-render-highlight-regexp
                                       'md-render-highlight avoid-ranges))
        (setq changed t)))))

;;;; Headings

(defun md-render--header-face (level)
  "Return the heading face for LEVEL."
  (intern (format "md-render-header-%d" level)))

(defun md-render--mark-heading (start end level)
  "Give the heading title from START to END its LEVEL face and context."
  (let ((face (md-render--header-face level))
        (pos start))
    ;; Two copies of the face around another one would scale the text twice.
    (while (< pos end)
      (let ((faces (get-text-property pos 'face))
            (next (next-single-property-change pos 'face nil end)))
        (when (and (consp faces) (memq face faces))
          (put-text-property pos next 'face (remq face faces)))
        (setq pos next)))
    (add-face-text-property start end face)
    (put-text-property start end 'md-render-line-context
                       (list :kind 'heading :level level :face face))))

(defun md-render--style-setext-headings (avoid-ranges)
  "Render underlined headings outside AVOID-RANGES."
  (md-render--rewrite-matches
   "^\\([ \t]*[^ \t\n][^\n]*\\)\n[ \t]*\\(=+\\|-+\\)[ \t]*\\(\n\\)" 0
   avoid-ranges
   (lambda ()
     (let* ((start (match-beginning 0))
            (title-end (match-end 1))
            (newline (match-beginning 3))
            (level (if (eq (char-after (match-beginning 2)) ?=) 1 2)))
       (unless (save-excursion
                 (goto-char start)
                 (looking-at-p "[ \t]*#+\\(?:[ \t]\\|$\\)"))
         (let ((title (buffer-substring start title-end))
               (source (md-render-reconstruct start newline))
               (newline-properties (md-render--carry-properties newline)))
           (goto-char start)
           (delete-region start (1+ newline))
           (insert title)
           (let ((end (point)))
             (insert (apply #'propertize "\n" newline-properties))
             (md-render--mark-heading start end level)
             (put-text-property start end 'md-render-source source)
             (point))))))))

(defun md-render--style-atx-headings (avoid-ranges)
  "Render `#' headings outside AVOID-RANGES."
  (md-render--rewrite-matches
   "^[ \t]*\\(#+\\)[ \t]+\\([^\n]+\\)\\(?:\n\\|\\'\\)" 0 avoid-ranges
   (lambda ()
     (let* ((line-start (match-beginning 0))
            (hashes (match-beginning 1))
            (title-start (match-beginning 2))
            (title-end (match-end 2))
            (level (min 6 (- (match-end 1) hashes)))
            (source (unless (get-text-property hashes 'md-render-source)
                      (md-render-reconstruct line-start title-end)))
            (slug (when (<= (- (match-end 1) hashes) 6)
                    (md-link-heading-slug
                     (md-render-reconstruct title-start title-end))))
            (end (- title-end (- title-start line-start))))
       (delete-region line-start title-start)
       (md-render--mark-heading line-start end level)
       (when slug (put-text-property line-start end 'md-link-heading slug))
       (when source
         (put-text-property line-start end 'md-render-source source))
       (min (1+ end) (point-max))))))

(defun md-render--style-headings (avoid-ranges)
  "Render Setext and then ATX headings outside AVOID-RANGES."
  (md-render--style-setext-headings avoid-ranges)
  (md-render--style-atx-headings avoid-ranges))

;;;; Inline code

(defun md-render--style-inline-code (spans avoid-ranges)
  "Render the complete code SPANS that lie outside AVOID-RANGES."
  (dolist (span (reverse spans))
    (let* ((markup (alist-get :markup span))
           (body (alist-get :body span))
           (start (marker-position (alist-get :start markup)))
           (end (marker-position (alist-get :end markup)))
           (body-start (alist-get :start body))
           (body-end (alist-get :end body)))
      (when (and (alist-get :complete span)
                 (< body-start body-end)
                 (not (md-render-in-avoid-range-p start end avoid-ranges)))
        (let ((new-end (md-render--replace-markup
                        start end (buffer-substring body-start body-end))))
          (add-face-text-property start new-end 'md-render-inline-code)
          (add-text-properties start new-end
                               '(md-render-frozen
                                 t rear-nonsticky (md-render-frozen))))))))

;;;; Links

(defun md-render--style-links (avoid-ranges)
  "Render links outside AVOID-RANGES."
  (md-render--rewrite-matches
   #'md-link-search-loosely 0 avoid-ranges
   (lambda ()
     (let ((start (match-beginning 0)))
       ;; Replacing an inline code span can collapse its old range
       ;; markers.  Its literal contents must not become link targets.
       (unless (or (< (match-beginning 1) (match-end 1))
                   (= (match-beginning 2) (match-end 2))
                   (get-text-property start 'md-render-frozen))
         (let* ((url (md-link-match-target))
                (end (md-render--replace-markup
                      start (match-end 0) (match-string 2))))
           (add-face-text-property start end 'md-render-link)
           (add-text-properties
            start end
            `(keymap ,(md-render--link-map url)
                     mouse-face highlight
                     md-render-url ,url))
           end))))))

(defun md-render-wiki-face (content)
  "Return the face for the wiki link CONTENT.
Only the last index snapshot can tell whether its name exists."
  (let ((file (or buffer-file-name
                  (and (stringp md-render-wiki-links) md-render-wiki-links))))
    (if (and file (fboundp 'md-store-wiki-status)
             (eq 'uncreated (save-match-data (md-store-wiki-status content file))))
        'md-render-link-uncreated
      'md-render-link)))

(defun md-render--style-wiki-links (avoid-ranges)
  "Render wiki links outside AVOID-RANGES as their labels.
Their URL is the original markup.  An uncreated name looks different."
  (when md-render-wiki-links
    (md-render--rewrite-matches
     (concat "!?" md-syntax-wiki-regexp) 0 avoid-ranges
     (lambda ()
       (let* ((start (match-beginning 0))
              (content (match-string-no-properties 1))
              (label (md-syntax-wiki-label content)))
         (unless (or (string-empty-p label)
                     (get-text-property start 'md-render-frozen)
                     (save-match-data
                       (save-excursion
                         (goto-char start)
                         (cl-oddp (- (skip-chars-backward "\\\\" (pos-bol)))))))
           (let ((end (md-render--replace-markup start (match-end 0) label))
                 (url (concat "[[" content "]]")))
             (add-face-text-property
              start end (md-render-wiki-face content))
             (add-text-properties
              start end
              `(keymap ,(md-render--link-map url)
                       mouse-face highlight
                       md-render-url ,url))
             end)))))))

;;;; Footnotes

(defun md-render--footnote-definitions (avoid-ranges)
  "Return the names of the footnotes defined outside AVOID-RANGES."
  (let (names)
    (goto-char (point-min))
    (while (re-search-forward (concat "^ \\{0,3\\}" md-syntax-footnote-regexp ":")
                              nil t)
      (unless (md-render-in-avoid-range-p
               (match-beginning 0) (match-end 0) avoid-ranges)
        (push (match-string-no-properties 1) names)))
    names))

(defun md-render--style-footnotes (avoid-ranges)
  "Render footnote marks and inline footnotes outside AVOID-RANGES.
A reference leads to its definition and a definition to its first
reference.  A reference without a definition stays literal."
  (when md-render-wiki-links
    (let ((names (md-render--footnote-definitions avoid-ranges)))
      (md-render--rewrite-matches
       ;; An inline footnote follows text; "^[a-z]" alone is no footnote.
       (concat md-syntax-footnote-regexp
               "\\|[^][ \t\n\\\\]\\(\\^\\(\\[[^]\n]+\\]\\)\\)")
       0 avoid-ranges
       (lambda ()
         (let ((name (match-string-no-properties 1))
               (start (or (match-beginning 2) (match-beginning 0)))
               (end (match-end 0)))
           (cond
            ((or (get-text-property start 'md-render-frozen)
                 (eq (char-before start) ?\\))
             nil)
            ((null name)
             (setq end (md-render--replace-markup start end (match-string 3)))
             (add-face-text-property start end 'md-render-footnote)
             end)
            ((member name names)
             (let ((target (concat "[^" name "]"
                                   (and (md-syntax-footnote-definition-p start end)
                                        ":"))))
               (setq end (md-render--replace-markup
                          start end
                          ;; Drop the caret but keep the text properties.
                          (concat (buffer-substring start (1+ start))
                                  (buffer-substring (+ start 2) end))))
               (add-face-text-property start end 'md-render-footnote)
               (add-text-properties
                start end
                `(keymap ,(md-render--link-map target)
                         mouse-face highlight
                         md-render-url ,target))
               end)))))))))

(defun md-render--link-map (url)
  "Return a keymap that opens URL."
  (md-render--action-map
   (lambda ()
     (interactive)
     (md-render--open-link url))))

(defun md-render-link-url-at-point (&optional pos)
  "Return the URL of the rendered link at POS, or at point."
  (get-text-property (or pos (point)) 'md-render-url))

(defun md-render-open-link-at-point ()
  "Open the rendered link at point using the same rules as a click."
  (interactive)
  (md-render--open-link (or (md-render-link-url-at-point)
                            (user-error "No rendered link at point"))))

(defalias 'md-render--open-link #'md-link-open)

(provide 'md-render-inline)
;;; md-render-inline.el ends here
