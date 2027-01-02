;;; md-card.el --- Cards for posts on other sites -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; Author: yibie <https://github.com/yibie>
;; URL: https://github.com/yibie/md-mode
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; An image link to a post on X, a video on YouTube or lines of a file on
;; GitHub, alone on its line, shows as a card in Rendered view:
;;
;;     ![](https://x.com/name/status/123)
;;     ![](https://www.youtube.com/watch?v=abc)
;;     ![](https://github.com/owner/repo/blob/main/file.el#L10-L20)
;;
;; What the card shows is fetched once in the background and kept as
;; files: its text in a .json file and its pictures beside it, all named
;; after the site and the item.  For a note in the workspace they go to
;; `md-card-directory'; for any other note, to the cache of rendered
;; previews.  The note itself is never changed.

;;; Code:

(require 'cl-lib)
(require 'md-render-media)
(require 'subr-x)
(require 'url)

(defvar md-block-directory)
(defvar url-request-extra-headers)
(declare-function md-block--root "md-block" ())

(defcustom md-card-directory "assets"
  "Directory for the posts that cards show, relative to the workspace.
It holds the text and the pictures of each post.  Its name must not
start with a dot.  Notes outside the workspace keep their posts below
`md-render-cache-directory' instead."
  :type 'string
  :group 'md-render)

(defcustom md-card-fetch t
  "Whether Rendered view fetches what cards show and is not saved yet.
Fetching sends the address of a post on X to api.fxtwitter.com and, if
that fails, to publish.x.com; that of a video to www.youtube.com; and
that of a file to raw.githubusercontent.com.  With nil, only saved
cards show."
  :type 'boolean
  :group 'md-render)

(defconst md-card--post-regexp
  (concat "\\`https?://\\(?:www\\.\\|mobile\\.\\)?\\(?:x\\|twitter\\)\\.com"
          "/[^/?#]+/status/\\([0-9]+\\)\\(?:[/?#].*\\)?\\'")
  "Regexp matching the address of a post on X.  Group 1 is its number.")

(defconst md-card--video-regexp
  (concat "\\`https?://\\(?:\\(?:www\\.\\|m\\.\\)?youtube\\.com/"
          "\\(?:watch\\?\\(?:[^#]*&\\)?v=\\|shorts/\\|live/\\)"
          "\\|youtu\\.be/\\)\\([[:alnum:]_-]\\{6,20\\}\\)\\(?:[?&#].*\\)?\\'")
  "Regexp matching the address of a video on YouTube.  Group 1 names it.")

(defconst md-card--code-regexp
  (concat "\\`https://github\\.com/\\([[:alnum:]_.-]+\\)/\\([[:alnum:]_.-]+\\)"
          "/blob/\\([^/?#]+\\)/\\([^?#]+\\)\\(?:\\?[^#]*\\)?"
          "\\(?:#L\\([0-9]+\\)\\(?:-L\\([0-9]+\\)\\)?\\)?\\'")
  "Regexp matching the address of a file on GitHub.
The groups are the owner, the repository, the branch or commit, the
path, and the first and the last line.")

(defconst md-card--max-lines 40
  "How many lines of a file a card shows at most.")

(defconst md-card--image-extensions '("png" "jpg" "jpeg" "webp" "gif")
  "File name extensions of the pictures that are saved.")

(defconst md-card--max-pictures 4
  "How many pictures of one post are saved at most.")

(defconst md-card--max-bytes (* 20 1024 1024)
  "Size in bytes above which a picture is not saved.")

(defvar md-card--jobs (make-hash-table :test #'equal)
  "Cards being fetched, keyed by the file that will hold their text.
Each value lists the (MARKER . URL) pairs waiting for that card.")

(defconst md-card--timeout 30
  "Seconds after which a post that has not arrived counts as failed.")

(defconst md-card--retry 60
  "Seconds before a post that could not be fetched is asked for again.")

(defvar md-card--unsaved (make-hash-table :test #'equal)
  "Cards of this session that are not saved, by the name of their files.")

(defvar md-card--timers (make-hash-table :test #'equal)
  "Timers that give up the posts being fetched, keyed like `md-card--jobs'.")

(defvar md-card--failed (make-hash-table :test #'equal)
  "When the cards that could not be fetched failed, by the name of their files.")

;;;; Saved posts

(defun md-card--directory (file)
  "Return the directory that holds the posts for the note FILE.
FILE is nil for a buffer without a file."
  (let ((root (and file (bound-and-true-p md-block-directory)
                   (require 'md-block)
                   (ignore-errors (md-block--root)))))
    (if (and root (file-in-directory-p file root))
        (progn
          (when (or (string-empty-p md-card-directory)
                    (file-name-absolute-p md-card-directory)
                    (string-match-p "\\(?:\\`\\|/\\)\\." md-card-directory))
            (user-error "Invalid md-card-directory: %s" md-card-directory))
          (file-name-as-directory (expand-file-name md-card-directory root)))
      (expand-file-name "cards/" md-render-cache-directory))))

(defun md-card--card (post directory)
  "Return the card for POST, whose pictures are in DIRECTORY.
POST is a plist with the keys of a saved post."
  (let ((author (plist-get post :author))
        (text (plist-get post :text))
        (handle (plist-get post :handle))
        (created (plist-get post :created))
        (title (plist-get post :title))
        (site (plist-get post :site))
        (note (plist-get post :note))
        (language (plist-get post :language)))
    (when (and (stringp author) (stringp text))
      (list :author author
            :handle (and (stringp handle) handle)
            :title (and (stringp title) title)
            :text text
            :language (and (stringp language) language)
            :caption (concat (if (stringp site) site "X")
                             (and (numberp created)
                                  (format-time-string "   ·   %Y-%m-%d"
                                                      created))
                             (and (stringp note) (concat "   ·   " note)))
            :images
            (cl-loop for name in (plist-get post :media)
                     for file = (and (stringp name)
                                     (expand-file-name
                                      (file-name-nondirectory name) directory))
                     when (and file (file-regular-p file))
                     collect file)))))

(defun md-card--parse (string)
  "Return the JSON object in STRING as a plist, or nil if it is not one."
  (let ((data (condition-case nil
                  (json-parse-string string :object-type 'plist
                                     :array-type 'list
                                     :null-object nil :false-object nil)
                (json-error nil))))
    (and (consp data) (keywordp (car data)) data)))

(defun md-card--read (file)
  "Return the card of the post saved in FILE, or nil if it cannot be read."
  (when-let* ((post (with-temp-buffer
                      (insert-file-contents file)
                      (md-card--parse (buffer-string)))))
    (md-card--card post (file-name-directory file))))

(defun md-card--write (file bytes)
  "Write the unibyte string BYTES to the new FILE.
Return non-nil unless FILE exists already or cannot be written."
  (unless (file-exists-p file)
    (let ((temporary (make-temp-file "md-card-"))
          (coding-system-for-write 'no-conversion))
      (unwind-protect
          (condition-case nil
              (progn
                (write-region bytes nil temporary nil 'silent)
                (make-directory (file-name-directory file) t)
                (rename-file temporary file)
                ;; A temporary file is private; this one is a note's.
                (set-file-modes file (logand #o666 (default-file-modes)))
                t)
            (file-error nil))
        (when (file-exists-p temporary)
          (delete-file temporary))))))

;;;; Fetching

(defun md-card--give-up (file)
  "Stop waiting for the card that was to be saved in FILE."
  (when (gethash file md-card--jobs)
    (puthash (file-name-base file) (float-time) md-card--failed)
    (md-card--deliver file nil)))

(defun md-card--fetch (file url function)
  "Fetch URL in the background, then call FUNCTION.
Call it with the content type, in a buffer narrowed to the body of the
response, or with nil if the request failed.  FILE is to hold the card,
which is given up if FUNCTION signals an error."
  (let ((url-request-extra-headers '(("User-Agent" . "md-mode"))))
    (url-retrieve url #'md-card--fetched (list file function) t t)))

(defun md-card--fetched (status file function)
  "Hand the response in the current buffer to FUNCTION.
STATUS is what `url-retrieve' reports.  See `md-card--fetch' for FILE."
  (let ((buffer (current-buffer))
        (case-fold-search t))
    (unwind-protect
        ;; A reply of an unexpected shape must not leave the card waited
        ;; for until Emacs exits.
        (condition-case nil
            (progn
              (goto-char (point-min))
              (if (and (not (plist-get status :error))
                       (looking-at "HTTP/[^ \n]+ +200\\b")
                       (re-search-forward "\r?\n\r?\n" nil t))
                  (let ((body (point))
                        (type ""))
                    (goto-char (point-min))
                    (when (re-search-forward
                           "^Content-Type:[ \t]*\\([^;\r\n]+\\)" body t)
                      (setq type (downcase (string-trim (match-string 1)))))
                    (narrow-to-region body (point-max))
                    (funcall function type))
                (funcall function nil)))
          (error (md-card--give-up file)))
      (kill-buffer buffer))))

(defun md-card--body ()
  "Return the body of the response in the current buffer as text."
  (decode-coding-string
   (buffer-substring-no-properties (point-min) (point-max)) 'utf-8))

(defun md-card--post ()
  "Return the post in the current response from api.fxtwitter.com, or nil.
Its :sources are the addresses of its pictures."
  (let* ((tweet (plist-get (md-card--parse (md-card--body)) :tweet))
         (author (plist-get tweet :author))
         (media (plist-get tweet :media))
         (handle (plist-get author :screen_name))
         (created (plist-get tweet :created_timestamp)))
    (when (and (stringp (plist-get tweet :text))
               (stringp (plist-get author :name)))
      (list :author (plist-get author :name)
            :handle (and (stringp handle)
                         (string-match-p "\\`[[:alnum:]_]+\\'" handle)
                         handle)
            :created (and (numberp created) created)
            :text (plist-get tweet :text)
            :sources
            (seq-take
             (cl-loop for (key . field) in '((:photos . :url)
                                             (:videos . :thumbnail_url))
                      append (cl-loop for item in (plist-get media key)
                                      for source = (plist-get item field)
                                      when (and (stringp source)
                                                (string-prefix-p "https://"
                                                                 source))
                                      collect source))
             md-card--max-pictures)))))

(defun md-card--plain-text (html)
  "Return the text of the first paragraph of HTML."
  (let ((text (if (string-match "<p[^>]*>\\(\\(?:.\\|\n\\)*?\\)</p>" html)
                  (match-string 1 html)
                "")))
    (dolist (pair '(("<br[^>]*>" . "\n") ("<[^>]+>" . "")
                    ("&lt;" . "<") ("&gt;" . ">") ("&quot;" . "\"")
                    ("&#39;" . "'") ("&mdash;" . "—") ("&amp;" . "&"))
                  (string-trim text))
      (setq text (replace-regexp-in-string (car pair) (cdr pair) text t t)))))

(defun md-card--start-post (file id)
  "Fetch the post numbered ID on X, to be saved in FILE."
  (md-card--fetch
   file
   (concat "https://api.fxtwitter.com/i/status/" id)
   (lambda (type)
     (if-let* ((post (and type (md-card--post))))
         (md-card--save
          file
          (append (list :site "X" :url (concat "https://x.com/i/status/" id))
                  post))
       (md-card--start-plain-post file id)))))

(defun md-card--start-plain-post (file id)
  "Fetch the text of the post numbered ID from X, for the card of FILE.
The post is shown but not saved, since its pictures are unknown."
  (md-card--fetch
   file
   (concat "https://publish.x.com/oembed?omit_script=1&url="
           (url-hexify-string (concat "https://x.com/i/status/" id)))
   (lambda (type)
     (let* ((reply (and type (md-card--parse (md-card--body))))
            (text (and (stringp (plist-get reply :html))
                       (md-card--plain-text (plist-get reply :html))))
            (card (and text (not (string-empty-p text))
                       (md-card--card
                        (list :author (plist-get reply :author_name)
                              :text text)
                        nil))))
       (if card
           (progn
             (puthash (file-name-base file) card md-card--unsaved)
             (md-card--deliver file card))
         (md-card--give-up file))))))

(defun md-card--start-video (file id)
  "Fetch the title and the picture of the YouTube video ID, for FILE."
  (let ((url (concat "https://www.youtube.com/watch?v=" id)))
    (md-card--fetch
     file
     (concat "https://www.youtube.com/oembed?format=json&url="
             (url-hexify-string url))
     (lambda (type)
       (let ((reply (and type (md-card--parse (md-card--body)))))
         (if (and (stringp (plist-get reply :title))
                  (stringp (plist-get reply :author_name)))
             (md-card--save
              file
              (list :site "YouTube" :url url
                    :author (plist-get reply :author_name)
                    :title (plist-get reply :title)
                    :text ""
                    ;; The picture of this name is small and has the
                    ;; shape of the video, without black bars.
                    :sources (list (format "https://i.ytimg.com/vi/%s/mqdefault.jpg"
                                           id))))
           (md-card--give-up file)))))))

(defun md-card--lines (text first last)
  "Return lines FIRST to LAST of TEXT and the numbers of those returned.
FIRST and LAST are numbers or nil, for the start and for FIRST.  At most
`md-card--max-lines' lines are returned, as (LINES FROM TO)."
  (let* ((lines (split-string (string-remove-suffix "\n" text) "\n"))
         (from (max 1 (or first 1)))
         (to (min (length lines)
                  (cond (last (max last from)) (first from) (t (length lines)))
                  (+ from md-card--max-lines -1))))
    (and (<= from to)
         (list (string-join (seq-subseq lines (1- from) to) "\n") from to))))

(defun md-card--language (name)
  "Return the language of the file NAME, for highlighting its text.
This is the name of its major mode without \"-mode\", or its extension."
  (let ((mode (assoc-default name auto-mode-alist #'string-match-p)))
    (if (and mode (symbolp mode)
             (string-suffix-p "-mode" (symbol-name mode)))
        (string-remove-suffix "-mode" (symbol-name mode))
      (file-name-extension name))))

(cl-defun md-card--start-code (file &key url owner repository ref path
                                    first last)
  "Fetch lines FIRST to LAST of PATH at REF on GitHub, for the card of FILE.
OWNER and REPOSITORY name the repository and URL is the address given."
  (md-card--fetch
   file
   (format "https://raw.githubusercontent.com/%s/%s/%s/%s"
           owner repository ref path)
   (lambda (type)
     (pcase (and type
                 (string-prefix-p "text/" type)
                 (<= (buffer-size) md-card--max-bytes)
                 (md-card--lines (md-card--body) first last))
       (`(,code ,from ,to)
        (let ((name (decode-coding-string (url-unhex-string path) 'utf-8)))
          (md-card--save
           file
           (list :site "GitHub" :url url
                 :author (concat owner "/" repository)
                 :text code
                 :language (md-card--language name)
                 :note (format "%s   ·   L%d-L%d   ·   %s" name from to
                               (decode-coding-string (url-unhex-string ref)
                                                     'utf-8))))))
       (_ (md-card--give-up file))))))

(defun md-card--save (file post)
  "Save POST in FILE with the pictures at its :sources, then show it."
  (md-card--save-pictures file post (plist-get post :sources) 1 nil))

(defun md-card--save-pictures (file post sources number names)
  "Save the pictures at SOURCES, then the text of POST in FILE.
NUMBER is that of the next picture.  NAMES lists the pictures saved so
far, last first."
  (if (null sources)
      (let* ((names (nreverse names))
             (card (md-card--card (append (list :media names) post)
                                  (file-name-directory file))))
        ;; A card that cannot be saved is still shown.
        (unless (or (md-card--write
                     file
                     (json-serialize
                      (append
                       (list :version 1 :media (vconcat names))
                       (cl-loop for key in '(:site :url :author :handle :title
                                             :created :text :language :note)
                                when (plist-get post key)
                                append (list key (plist-get post key))))))
                    (file-exists-p file))
          (puthash (file-name-base file) card md-card--unsaved))
        (md-card--deliver file card))
    (let* ((source (car sources))
           (extension (downcase
                       (or (file-name-extension
                            (replace-regexp-in-string "[?#].*\\'" "" source))
                           "")))
           (name (format "%s-%d.%s" (file-name-base file) number extension))
           (picture (expand-file-name name (file-name-directory file)))
           (next (lambda (saved)
                   (md-card--save-pictures file post (cdr sources)
                                           (1+ number)
                                           (if saved (cons name names)
                                             names)))))
      (cond
       ((not (member extension md-card--image-extensions))
        (funcall next nil))
       ((file-exists-p picture) (funcall next t))
       (t
        (md-card--fetch
         file
         source
         (lambda (type)
           (funcall next
                    (and type
                         (string-prefix-p "image/" type)
                         (<= (buffer-size) md-card--max-bytes)
                         (md-card--write
                          picture
                          (buffer-substring-no-properties
                           (point-min) (point-max))))))))))))

(defun md-card--deliver (file card)
  "Show CARD wherever the post to be saved in FILE is waited for.
With a nil CARD, leave the links as they are."
  (let ((watchers (gethash file md-card--jobs))
        (timer (gethash file md-card--timers)))
    (remhash file md-card--jobs)
    (remhash file md-card--timers)
    (when timer (cancel-timer timer))
    (pcase-dolist (`(,marker . ,url) watchers)
      (if card
          (md-render-show-card marker url card)
        (set-marker marker nil)))))

(defun md-card--watch (file start marker url)
  "Show the card at MARKER once START has fetched it and saved it in FILE.
START is called with FILE.  URL is the address in the link at MARKER.  A
card is fetched once, however many links wait for it."
  (let ((waiting (gethash file md-card--jobs)))
    (puthash file (cons (cons marker url) waiting) md-card--jobs)
    (unless waiting
      (puthash file
               (run-at-time md-card--timeout nil #'md-card--give-up file)
               md-card--timers)
      ;; This runs while a note is rendered, which must go on.
      (condition-case nil
          (funcall start file)
        (error (md-card--give-up file))))))

(defun md-card--site (url)
  "Return (NAME . START) for the address URL, or nil if it shows no card.
NAME names the files of the card, and START is a function that fetches
the card and saves it in the file it is called with."
  (cond
   ((string-match md-card--post-regexp url)
    (let ((id (match-string 1 url)))
      (cons (concat "x-" id)
            (lambda (file) (md-card--start-post file id)))))
   ((string-match md-card--video-regexp url)
    (let ((id (match-string 1 url)))
      (cons (concat "youtube-" id)
            (lambda (file) (md-card--start-video file id)))))
   ((string-match md-card--code-regexp url)
    (let ((owner (match-string 1 url))
          (repository (match-string 2 url))
          (ref (match-string 3 url))
          (path (match-string 4 url))
          (first (match-string 5 url))
          (last (match-string 6 url)))
      ;; Two addresses that differ only in their lines are two cards.
      (cons (format "github-%s-%s" (downcase repository)
                    (substring (sha1 url) 0 8))
            (lambda (file)
              (md-card--start-code
               file :url url :owner owner :repository repository
               :ref ref :path path
               :first (and first (string-to-number first))
               :last (and last (string-to-number last)))))))))

;;;###autoload
(defun md-card-function (file)
  "Return a function that says what card an address shows in the note FILE.
It is a value for `md-render-card-function'.  FILE is nil for a buffer
without a file.  Call this while the buffer still visits FILE."
  (let ((directory (md-card--directory file)))
    (lambda (url)
      (pcase (md-card--site url)
        (`(,name . ,start)
         (let ((saved (expand-file-name (concat name ".json") directory))
               (failed (gethash name md-card--failed)))
           (cond
            ((and (file-exists-p saved) (md-card--read saved)))
            ((gethash name md-card--unsaved))
            ((or (not md-card-fetch)
                 (and failed (< (- (float-time) failed) md-card--retry)))
             nil)
            (t (lambda (marker)
                 (md-card--watch saved start marker url))))))))))

(provide 'md-card)
;;; md-card.el ends here
