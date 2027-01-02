;;; md-link.el --- Markdown link parsing and dispatch -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; Author: yibie <https://github.com/yibie>
;; URL: https://github.com/yibie/md-mode
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Source and rendered Markdown use the same inline destination parser and
;; open links with the same rules.  Schemes that md-mode does not open itself
;; are Org's link types: what `org-link-set-parameters' registers works here.

;;; Code:

(require 'browse-url)
(require 'cl-lib)
(require 'md-syntax)
(require 'seq)
(require 'subr-x)
(require 'text-property-search)
(require 'url-util)

(declare-function md-block-open-link "md-block" (target))
(declare-function md-wiki-open "md-wiki" (content))
(declare-function org-link-get-parameter "ol" (type key))
(declare-function org-link-types "ol" ())
(declare-function org-load-modules-maybe "org" (&optional force))

(defconst md-link--scheme-regexp "\\`\\([a-zA-Z][a-zA-Z0-9+.-]*\\):"
  "Regexp matching the scheme prefix of a URI.")

(defconst md-link--own-schemes
  '("file" "ftp" "http" "https" "mailto" "md-block")
  "Schemes that md-mode opens itself, whatever Org registers for them.")

(defconst md-link--code-schemes '("elisp" "shell")
  "Org link types that run code, which Markdown links never do.")

(defconst md-link-youtube-regexp
  (concat "\\`https?://\\(?:\\(?:www\\.\\|m\\.\\)?youtube\\.com/"
          "\\(?:watch\\?\\(?:[^#]*&\\)?v=\\|shorts/\\|live/\\)"
          "\\|youtu\\.be/\\)\\([[:alnum:]_-]\\{6,20\\}\\)\\(?:[?&#].*\\)?\\'")
  "Regexp matching the address of a video on YouTube.  Group 1 names it.")

(defvar md-link-open-functions nil
  "Functions that may open a web address in place of the browser.
Each is called with the address until one returns non-nil.")

(defvar-local md-link-prepare-source-function nil
  "Function to expose source when visiting a source line number.")

(defun md-link-org-types (&optional no-load)
  "Return the names of the Org link types that Markdown links can use.
These are the types that Org can open, except those that md-mode opens
itself and those that run code.  Load Org and its link modules first, so that the answer does not depend
on what was opened earlier.  If NO-LOAD is non-nil, return nil instead
when Org's links are not loaded yet."
  (when (or (not no-load) (featurep 'ol))
    (unless no-load
      (require 'org)
      (org-load-modules-maybe))
    (sort (seq-filter
           (lambda (type)
             (and (not (member type md-link--own-schemes))
                  (not (member type md-link--code-schemes))
                  (functionp (org-link-get-parameter type :follow))))
           (org-link-types))
          #'string-lessp)))

(defun md-link-org-type (scheme &optional no-load)
  "Return the Org link type named SCHEME in any case, or nil.
NO-LOAD is as in `md-link-org-types'."
  (and (stringp scheme)
       (car (member-ignore-case scheme (md-link-org-types no-load)))))

(defun md-link-read-payload (type)
  "Read the text after the colon for a new link of Org TYPE.
Use the completion that Org has for TYPE, if any."
  (let ((complete (org-link-get-parameter type :complete)))
    (if (functionp complete)
        (string-remove-prefix (concat type ":") (funcall complete))
      (read-string (format "%s: " type)))))

(defun md-link--org-follow (scheme target)
  "Open TARGET as Org opens links of SCHEME.
Return nil if Markdown links cannot use SCHEME."
  (when-let* ((type (md-link-org-type scheme))
              (follow (org-link-get-parameter type :follow)))
    (let ((path (substring target (1+ (length scheme)))))
      (if (equal (cdr (func-arity follow)) 1)
          (funcall follow path)
        (funcall follow path nil)))
    t))

(defun md-link-scheme (target)
  "Return TARGET's lower-case URI scheme, or nil."
  (save-match-data
    (when (string-match md-link--scheme-regexp target)
      (downcase (match-string 1 target)))))

(defun md-link--skip-bare-destination (limit)
  "Move over the bare destination at point, stopping before LIMIT.
Stop at whitespace or at the parenthesis that closes the link.  Return
non-nil unless the destination is empty or its parentheses are unbalanced."
  (let ((start (point))
        (depth 0))
    (while (and (< (point) limit)
                (not (memq (char-after) '(?\s ?\t ?\n ?\r)))
                (not (and (zerop depth) (eq (char-after) ?\)))))
      (pcase (char-after)
        (?\( (cl-incf depth))
        (?\) (cl-decf depth))
        (?\\ (when (and (< (1+ (point)) limit)
                        (memq (char-after (1+ (point))) '(?\( ?\) ?\\)))
               (forward-char 1))))
      (forward-char 1))
    (and (zerop depth) (< start (point)))))

(defconst md-link--blank-regexp "[ \t]*\n?[ \t]*"
  "Regexp matching the blanks allowed around a link destination.")

(defconst md-link--title-end-regexp
  (concat "\\(?:\\(?:[ \t]+\\|[ \t]*\n[ \t]*\\)"
          "\\(?:\"[^\"]*\"\\|'[^']*'\\|([^()]*)\\)\\)?"
          md-link--blank-regexp ")")
  "Regexp matching an optional link title and the closing parenthesis.")

(defun md-link--parse-destination (limit loose)
  "Parse a well-formed link destination at point, up to LIMIT.
Return (ANGLE BARE END), where one of ANGLE and BARE is the (START STOP)
of the destination and the other is nil, or return nil.  LOOSE is as in
`md-link-search'.  This moves point."
  (when loose
    (skip-chars-forward " \t")
    (when (eq (char-after) ?\n) (forward-char 1))
    (skip-chars-forward " \t"))
  (let ((start (point))
        angle bare)
    (cond
     ((looking-at "<\\([^<>\n]+\\)>")
      (setq angle (list (match-beginning 1) (match-end 1)))
      (goto-char (match-end 0)))
     ((md-link--skip-bare-destination limit)
      (setq bare (list start (point)))))
    (when (and (or angle bare)
               (looking-at (if loose md-link--title-end-regexp ")"))
               (<= (match-end 0) limit))
      (list angle bare (match-end 0)))))

(defun md-link--parse-plain-destination (limit loose)
  "Parse the text at point up to the first closing parenthesis before LIMIT.
This accepts file names with a lone \"(\" and, if LOOSE is non-nil, with
blanks.  Return a list as `md-link--parse-destination' does."
  (when (and (looking-at (if loose "[ \t]*\\([^) \t\n][^)\n]*?\\)[ \t]*)"
                           "\\([^) \t\n]+\\))"))
             (<= (match-end 0) limit))
    (list nil (list (match-beginning 1) (match-end 1)) (match-end 0))))

(defun md-link-search (limit &optional loose)
  "Search forward up to LIMIT for inline link or image markup.
Leave point after the match.  Group 1 is the image marker, or an empty
match for a link.  Group 2 is the label.  Groups 3 and 4 are the
angle-bracketed and bare destinations, respectively.  LIMIT may be nil.

If LOOSE is non-nil, also accept labels that continue on the next line,
link titles, which no group covers, and destinations with blanks."
  (let ((limit (or limit (point-max)))
        (regexp (concat "\\(!?\\)\\[\\([^]\n]*"
                        ;; Further lines of the label, none of them blank.
                        (and loose "\\(?:\n[ \t]*[^] \t\n][^]\n]*\\)*")
                        "\\)\\]("))
        found)
    (while (and (not found) (re-search-forward regexp limit t))
      (let ((prefix (match-data t))
            (start (point))
            (end (if loose limit (min limit (line-end-position)))))
        (pcase (or (save-excursion (md-link--parse-destination end loose))
                   (md-link--parse-plain-destination end loose))
          (`(,angle ,bare ,end)
           (set-match-data
            (append (list (car prefix) end) (cl-subseq prefix 2 6)
                    (or angle '(nil nil)) (or bare '(nil nil))))
           (setq found end)))
        (goto-char (or found start))))
    found))

(defun md-link-search-loosely (limit)
  "Search up to LIMIT as `md-link-search' does for the rendered view."
  (md-link-search limit t))

(defun md-link-match-target ()
  "Return the destination from the last successful `md-link-search'."
  (or (match-string-no-properties 3)
      (replace-regexp-in-string "\\\\\\([()\\\\]\\)" "\\1"
                                (match-string-no-properties 4))))

(defun md-link--system-open (target)
  "Give TARGET directly to the platform's default application."
  (cond
   ((eq system-type 'darwin) (browse-url-default-macosx-browser target))
   ((eq system-type 'windows-nt) (browse-url-default-windows-browser target))
   ((executable-find "xdg-open") (browse-url-xdg-open target))
   (t (user-error "No system opener is available for this link"))))

(defun md-link-heading-slug (title)
  "Return the anchor base for an ATX heading TITLE."
  (let* ((title (replace-regexp-in-string md-syntax-block-id-regexp "" title))
         (title (string-trim (replace-regexp-in-string
                              "[ \t]+#+[ \t]*\\'" "" title)))
         (title (replace-regexp-in-string "[^[:alnum:]_[:space:]-]" ""
                                          (downcase title))))
    (replace-regexp-in-string "[ \t]" "-" title)))

(defun md-link--heading-entries ()
  "Return (SLUG . POSITION) pairs in the current source or rendered view."
  (if (text-property-not-all (point-min) (point-max) 'md-render-source nil)
      (let (headings)
        (save-excursion
          (goto-char (point-min))
          (while-let ((match (text-property-search-forward 'md-link-heading)))
            (let ((start (prop-match-beginning match)))
              (push (cons (prop-match-value match)
                          (save-excursion (goto-char start) (line-beginning-position)))
                    headings)
              (forward-line 1))))
        (nreverse headings))
    (mapcar (lambda (node)
              (cons (md-link-heading-slug (plist-get node :title))
                    (plist-get node :begin)))
            (md-syntax-nodes 'heading))))

(defun md-link--goto-heading (anchor)
  "Move to the ATX heading matching ANCHOR, or signal a user error."
  (let ((used (make-hash-table :test #'equal)))
    (goto-char
     (or (cl-loop for (base . position) in (md-link--heading-entries)
                  for slug = base
                  do (cl-loop for n from 1 while (gethash slug used)
                              do (setq slug (format "%s-%d" base n)))
                  do (puthash slug t used)
                  when (equal slug anchor) return position)
         (user-error "No Markdown heading anchor: %s" anchor)))))

(defun md-link--goto-footnote (target)
  "Go to the other end of the footnote mark TARGET and push the mark.
From a reference, \"[^name]\", this is the definition, \"[^name]:\", and
from a definition the first reference."
  (let* ((definition (string-suffix-p ":" target))
         (other (if definition (substring target 0 -1) (concat target ":")))
         (position
          (if (text-property-not-all (point-min) (point-max)
                                     'md-render-source nil)
              (save-excursion
                (goto-char (point-min))
                (when-let* ((match (text-property-search-forward
                                    'md-render-url other #'equal)))
                  (prop-match-beginning match)))
            (nth 1 (assoc other (md-syntax-footnotes))))))
    (unless position
      (user-error (if definition "Footnote is not used: %s"
                    "Footnote is not defined: %s")
                  (string-remove-suffix ":" target)))
    (push-mark nil t)
    (goto-char position)))

(defun md-link--unhex (text)
  "Decode percent escapes in TEXT as UTF-8 without changing literal text."
  (decode-coding-string (url-unhex-string text) 'utf-8))

(defun md-link--open-local (target)
  "Visit a local TARGET, honoring its line or heading fragment."
  (let* ((case-fold-search nil)
         (target
          (if (string-prefix-p "file:" target t)
              (let ((path (substring target 5)))
                (cond
                 ((string-prefix-p "///" path) (substring path 2))
                 ((string-prefix-p "//localhost/" path t) (substring path 11))
                 ((string-prefix-p "//" path)
                  (user-error "File URI does not name a local file"))
                 (t path)))
            target))
         (hash (string-search "#" target))
         (path (if hash (substring target 0 hash) target))
         (fragment (and hash (substring target (1+ hash))))
         (line (cond
                ((and fragment (string-match "\\`L\\([0-9]+\\)\\'" fragment))
                 (string-to-number (match-string 1 fragment)))
                ((and (not hash) (string-match "\\(.*\\):\\([0-9]+\\)\\'" path))
                 (prog1 (string-to-number (match-string 2 path))
                   (setq path (match-string 1 path))))))
         (file (unless (string-empty-p path)
                 (expand-file-name (md-link--unhex path)))))
    (when (and line (zerop line)) (user-error "File line numbers start at 1"))
    (when (and file (or hash line) (not (file-exists-p file))
               (not (get-file-buffer file)))
      (user-error "No such file: %s" file))
    (if (and file (file-readable-p file) (not (file-directory-p file))
             (not (file-remote-p file))
             (with-temp-buffer
               (set-buffer-multibyte nil)
               (insert-file-contents-literally file nil 0 4096)
               (goto-char (point-min))
               (search-forward "\0" nil t)))
        (when (y-or-n-p (format "Open %s externally? "
                                (file-name-nondirectory file)))
          (md-link--system-open
           (concat "file://" (url-hexify-string file url-path-allowed-chars))))
      (when file (find-file file))
      (cond
       (line
        (when md-link-prepare-source-function
          (funcall md-link-prepare-source-function))
        (goto-char (point-min))
        (forward-line (1- line)))
       ((and fragment (not (string-empty-p fragment)))
        (md-link--goto-heading (md-link--unhex fragment)))))))

(defun md-link-open (target)
  "Open a Markdown TARGET in Emacs, the browser or as Org opens its type."
  (let ((scheme (md-link-scheme target)))
    (cond
     ((and (string-prefix-p "[[" target) (string-suffix-p "]]" target))
      (require 'md-wiki)
      (md-wiki-open (substring target 2 -2)))
     ((string-match-p (concat "\\`" md-syntax-footnote-regexp ":?\\'") target)
      (md-link--goto-footnote target))
     ((equal scheme "md-block")
      (require 'md-block)
      (md-block-open-link target))
     ((member scheme '("http" "https"))
      (or (run-hook-with-args-until-success 'md-link-open-functions target)
          (browse-url target)))
     ((member scheme '("ftp" "mailto")) (browse-url target))
     ((or (not scheme) (equal scheme "file") (file-name-absolute-p target)
          (and (string-match "\\`\\(.+\\):[0-9]+\\'" target)
               (file-exists-p (md-link--unhex (match-string 1 target)))))
      (md-link--open-local target))
     ((md-link--org-follow scheme target))
     (t (user-error "No handler for Markdown link type: %s" scheme)))))

(provide 'md-link)
;;; md-link.el ends here
