;;; md-link.el --- Markdown link parsing and dispatch -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; Author: yibie <https://github.com/yibie>
;; URL: https://github.com/yibie/md-mode
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Source and rendered Markdown use the same inline destination parser and
;; open links with the same rules.  Custom URI schemes are registered here;
;; nothing is installed in Emacs's or the desktop's global URL handlers.

;;; Code:

(require 'browse-url)
(require 'cl-lib)
(require 'md-syntax)
(require 'subr-x)
(require 'text-property-search)
(require 'url-util)

(declare-function md-block-open-link "md-block" (target))
(declare-function md-wiki-open "md-wiki" (content))

(defconst md-link--scheme-regexp "\\`\\([a-zA-Z][a-zA-Z0-9+.-]*\\):"
  "Regexp matching the scheme prefix of a URI.")

(defconst md-link--reserved-schemes
  '("file" "md-block" "web" "email" "image")
  "Local schemes and insertion type names that cannot be overridden.")

(defvar md-link--types nil
  "Alist of registered custom schemes and their options.")

(defvar-local md-link-prepare-source-function nil
  "Function to expose source when visiting a source line number.")

;;;###autoload
(cl-defun md-link-set-type (scheme &key follow prompt read)
  "Register a Markdown link SCHEME, replacing an earlier registration.
FOLLOW is a function of the payload after the colon, or the symbol
`system' to give the whole URI to the desktop's default application.
PROMPT is the optional prompt for `read-string'.  If READ is non-nil,
call that zero-argument function instead to return the payload for new
links.  Editing an existing link always allows editing its payload as text."
  (unless (and (stringp scheme)
               (string-match-p "\\`[a-zA-Z][a-zA-Z0-9+.-]*\\'" scheme))
    (user-error "Invalid link scheme: %s" scheme))
  (setq scheme (downcase scheme))
  (when (member scheme md-link--reserved-schemes)
    (user-error "Built-in link type: %s" scheme))
  (unless (and (or (eq follow 'system) (functionp follow))
               (or (null read) (functionp read))
               (or (null prompt) (stringp prompt)))
    (user-error "Invalid options for link type: %s" scheme))
  (setf (alist-get scheme md-link--types nil nil #'equal)
        (list :follow follow :prompt prompt :read read))
  scheme)

(defun md-link-type-schemes ()
  "Return the registered scheme names for completion."
  (sort (mapcar #'car md-link--types) #'string-lessp))

(defun md-link-type-options (scheme)
  "Return read-only registration options for custom SCHEME, or nil."
  (and (stringp scheme) (cdr (assoc-string scheme md-link--types t))))

(defun md-link-scheme (target)
  "Return TARGET's lower-case URI scheme, or nil."
  (save-match-data
    (when (string-match md-link--scheme-regexp target)
      (downcase (match-string 1 target)))))

(defun md-link--bare-destination-end (limit)
  "Advance over balanced destination text before LIMIT and return its end.
Stop before the closing delimiter.  Return nil for an unbalanced or
whitespace-containing destination."
  (let ((depth 0))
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
    (when (and (zerop depth) (< (point) limit) (eq (char-after) ?\)))
      (point))))

(defun md-link-search (limit)
  "Search forward up to LIMIT for inline link or image markup.
Leave point after the match.  Group 1 is the image marker, or an empty
match for a link.  Group 2 is the label.  Groups 3 and 4 are the
angle-bracketed and bare destinations, respectively.  LIMIT may be nil."
  (let ((limit (or limit (point-max)))
        found)
    (while (and (not found)
                (re-search-forward "\\(!?\\)\\[\\([^]\n]*\\)\\](" limit t))
      (let ((prefix (match-data t))
            (start (point))
            (end (min limit (line-end-position)))
            angle bare)
        (cond
         ((eq (char-after) ?<)
          (when (looking-at "<\\([^<>\n]+\\)>)")
            (when (<= (match-end 0) end)
              (setq angle (list (match-beginning 1) (match-end 1))
                    found (match-end 0)))))
         ((setq bare (md-link--bare-destination-end end))
          (when (< start bare)
            (setq found (1+ bare)))))
        (if found
            (progn
              (set-match-data
               (append (list (car prefix) found)
                       (cl-subseq prefix 2 6) (or angle '(nil nil))
                       (if bare (list start bare) '(nil nil))))
              (goto-char found))
          (goto-char start))))
    found))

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
  "Open a Markdown TARGET in Emacs, the browser or a registered application."
  (let* ((scheme (md-link-scheme target))
         (options (md-link-type-options scheme)))
    (cond
     ((and (string-prefix-p "[[" target) (string-suffix-p "]]" target))
      (require 'md-wiki)
      (md-wiki-open (substring target 2 -2)))
     ((equal scheme "md-block")
      (require 'md-block)
      (md-block-open-link target))
     (options
      (let ((follow (plist-get options :follow)))
        (if (eq follow 'system)
            (md-link--system-open target)
          (funcall follow (substring target (1+ (length scheme)))))))
     ((member scheme '("http" "https" "ftp" "mailto")) (browse-url target))
     ((or (not scheme) (equal scheme "file") (file-name-absolute-p target)
          (and (string-match "\\`\\(.+\\):[0-9]+\\'" target)
               (file-exists-p (md-link--unhex (match-string 1 target)))))
      (md-link--open-local target))
     (t (user-error "No handler for Markdown link type: %s" scheme)))))

(provide 'md-link)
;;; md-link.el ends here
