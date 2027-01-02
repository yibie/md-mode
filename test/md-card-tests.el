;;; md-card-tests.el --- Test cards for posts -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Render image links to posts with canned replies.  No test reaches the
;; network: `url-retrieve' is replaced, and its replies arrive only when
;; a test asks for them.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-mode)
(require 'md-card)
(require 'md-block-tests
         (expand-file-name "md-block-tests.el"
                           (file-name-directory
                            (or load-file-name buffer-file-name))))

(defvar md-card-tests--requests nil
  "Addresses requested so far, last first.")

(defvar md-card-tests--pending nil
  "Functions that deliver the replies not delivered yet.")

(defconst md-card-tests--post
  (concat "{\"code\":200,\"tweet\":{\"text\":\"第一行\\n*second* ![i](https://i.invalid/z.png)\","
          "\"created_timestamp\":1798780381,"
          "\"author\":{\"name\":\"Ann 安\",\"screen_name\":\"ann_1\"},"
          "\"media\":{\"photos\":["
          "{\"url\":\"https://img.invalid/a.png?name=orig\"},"
          "{\"url\":\"https://img.invalid/b.exe\"},"
          "{\"url\":\"https://img.invalid/c.jpg\"}],"
          "\"videos\":[{\"thumbnail_url\":\"https://img.invalid/v.jpg\"}]}}}")
  "A reply of api.fxtwitter.com.")

(defconst md-card-tests--replies
  `(("api\\.fxtwitter\\.com/i/status/7\\'" "application/json"
     . ,md-card-tests--post)
    ("img\\.invalid/a\\.png" "image/png" . "PNG-A")
    ("img\\.invalid/c\\.jpg" "text/html" . "<html>")
    ("img\\.invalid/v\\.jpg" "image/jpeg" . "JPG-V")
    ("api\\.fxtwitter\\.com/i/status/6\\'" "application/json"
     . "{\"tweet\":{\"text\":\"t\",\"author\":{\"name\":\"n\"},\"media\":{\"photos\":7}}}")
    ("youtube\\.com/oembed.*v%3DabcDEF12345\\'" "application/json"
     . ,(concat "{\"title\":\"标题 *one*\",\"author_name\":\"Chan\","
                "\"thumbnail_url\":\"https://img.invalid/big.jpg\"}"))
    ("i\\.ytimg\\.com/vi/abcDEF12345/mqdefault\\.jpg\\'" "image/jpeg" . "JPG")
    ("raw\\.githubusercontent\\.com/o/R.el/main/dir/f%20x\\.el\\'" "text/plain"
     . "l1\n  (l2)\nl3\nl4\n")
    ("publish\\.x\\.com/oembed.*status%2F8\\'" "application/json"
     . ,(concat "{\"author_name\":\"Bo\",\"html\":\"<blockquote><p>a &amp; b"
                "<br>c <a href=\\\"u\\\">link</a></p>&mdash; Bo</blockquote>\"}")))
  "Canned replies as (REGEXP TYPE . BODY).  Other addresses fail.")

(defmacro md-card-tests--offline (&rest body)
  "Run BODY with canned replies and with nothing remembered or cached."
  (declare (debug t) (indent 0))
  `(let ((md-card-tests--requests nil)
         (md-card-tests--pending nil)
         (md-card--jobs (make-hash-table :test #'equal))
         (md-card--unsaved (make-hash-table :test #'equal))
         (md-card--failed (make-hash-table :test #'equal))
         (md-card--timers (make-hash-table :test #'equal))
         (md-card-fetch t)
         (md-render-cache-directory
          (file-name-as-directory (make-temp-file "md-card-cache-" t))))
     (unwind-protect
         (cl-letf (((symbol-function 'url-retrieve)
                    #'md-card-tests--retrieve))
           ,@body)
       (maphash (lambda (_file timer) (cancel-timer timer)) md-card--timers)
       (delete-directory md-render-cache-directory t))))

(defun md-card-tests--retrieve (url callback &optional arguments &rest _)
  "Note the request for URL and queue its reply for CALLBACK with ARGUMENTS."
  (push url md-card-tests--requests)
  (let ((reply (cdr (assoc url md-card-tests--replies #'string-match-p))))
    (push (lambda ()
            (with-current-buffer (generate-new-buffer " *md-card-reply*" t)
              (set-buffer-multibyte nil)
              (insert (if reply
                          (format "HTTP/1.1 200 OK\r\nContent-Type: %s; x\r\n\r\n"
                                  (car reply))
                        "HTTP/1.1 404 Not Found\r\n\r\n")
                      (encode-coding-string (or (cdr reply) "") 'utf-8))
              (apply callback nil arguments)))
          md-card-tests--pending)))

(defun md-card-tests--deliver ()
  "Deliver every reply, including those that the replies ask for."
  (while md-card-tests--pending
    (funcall (pop md-card-tests--pending))))

(defun md-card-tests--text ()
  "Return the text of the current buffer without properties."
  (buffer-substring-no-properties (point-min) (point-max)))

(defun md-card-tests--files (directory)
  "Return the names of the files in DIRECTORY."
  (and (file-directory-p directory)
       (directory-files directory nil "\\`[^.]")))

(ert-deftest md-card-saves-a-post-and-shows-it ()
  (md-card-tests--offline
    (let ((source (concat "Intro\n\n![](https://x.com/Ann_1/status/7?s=20)\n\n"
                          "![](https://twitter.com/i/status/7)\n")))
      (md-block-tests--notes `(("a.md" . ,source))
        (with-current-buffer (md-block-tests--buffer "a.md")
          (md-mode)
          (md-mode-render)
          ;; Until the post arrives, the links are links.
          (should (equal (md-card-tests--text)
                         (concat "Intro\n\nhttps://x.com/Ann_1/status/7?s=20\n\n"
                                 "https://twitter.com/i/status/7\n")))
          (should (equal md-card-tests--requests
                         '("https://api.fxtwitter.com/i/status/7")))
          (md-card-tests--deliver)
          (let ((card (concat "│  Ann 安  @ann_1\n│  第一行\n"
                              "│  *second* ![i](https://i.invalid/z.png)\n"
                              "│  ↗  X   ·   "
                              (format-time-string "%Y-%m-%d" 1798780381))))
            (should (equal (md-card-tests--text)
                           (concat "Intro\n\n" card "\n\n" card "\n"))))
          (should-not (buffer-modified-p))
          (should (equal (md-mode-source-string) source))
          (should (equal (md-card-tests--files (expand-file-name "assets"))
                         '("x-7-1.png" "x-7-4.jpg" "x-7.json")))
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally (expand-file-name "assets/x-7-1.png"))
            (should (equal (buffer-string) "PNG-A")))
          (should-not (md-card-tests--files md-render-cache-directory))
          (should-not (directory-files default-directory nil "\\`md-card-"))
          ;; The saved post is used from now on, without any request.
          (md-mode-show-source)
          (should (equal (md-card-tests--text) source))
          (setq md-card-tests--requests nil)
          (let ((arrived (progn (md-mode-render) (md-mode-show-source)
                                (md-mode-render) (md-card-tests--text))))
            (should (string-search "│  *second* ![i](https://i.invalid/z.png)"
                                   arrived)))
          (should-not md-card-tests--requests))))))

(ert-deftest md-card-reply-after-the-view-is-gone ()
  (md-card-tests--offline
    (let ((source "![](https://x.com/a/status/7)\n"))
      (md-block-tests--notes `(("a.md" . ,source) ("b.md" . ,source))
        (with-current-buffer (md-block-tests--buffer "a.md")
          (md-mode)
          (md-mode-render)
          (md-mode-show-source))
        (with-current-buffer (md-block-tests--buffer "b.md")
          (md-mode)
          (md-mode-render)
          (set-buffer-modified-p nil)
          (kill-buffer))
        (should (equal (length md-card-tests--requests) 1))
        (md-card-tests--deliver)
        (with-current-buffer (md-block-tests--buffer "a.md")
          (should (equal (md-card-tests--text) source))
          (should-not (buffer-modified-p)))
        (should (member "x-7.json"
                        (md-card-tests--files (expand-file-name "assets"))))))))

(ert-deftest md-card-outside-the-workspace-uses-the-cache ()
  (md-card-tests--offline
    ;; The fixture below makes its own root the temporary directory.
    (let* ((other (file-name-as-directory
                   (file-truename (make-temp-file "md-card-out-" t))))
           (file (expand-file-name "n.md" other)))
      (unwind-protect
          (md-block-tests--notes nil
            (progn
              (write-region "![](https://x.com/a/status/7)\n" nil file nil
                            'silent)
              (with-current-buffer (find-file-noselect file)
                (unwind-protect
                    (progn
                      (md-mode)
                      (md-mode-render)
                      (md-card-tests--deliver)
                      (should (string-search "│  第一行"
                                             (md-card-tests--text))))
                  (set-buffer-modified-p nil)
                  (kill-buffer)))
              (should (equal (md-card-tests--files other) '("n.md")))
              (should-not (file-exists-p (expand-file-name "assets")))
              (should (member "x-7.json"
                              (md-card-tests--files
                               (expand-file-name
                                "cards" md-render-cache-directory))))))
        (delete-directory other t)))))

(ert-deftest md-card-falls-back-and-remembers-failure ()
  (md-card-tests--offline
    (with-temp-buffer
      (insert "![](https://x.com/a/status/8)\n\n![](https://x.com/a/status/9)\n")
      (md-mode)
      (md-mode-render)
      (md-card-tests--deliver)
      (should (equal (md-card-tests--text)
                     (concat "│  Bo\n│  a & b\n│  c link\n│  ↗  X\n\n"
                             "https://x.com/a/status/9\n")))
      (should-not (md-card-tests--files
                   (expand-file-name "cards" md-render-cache-directory)))
      (should (equal (length md-card-tests--requests) 4))
      ;; Neither the unsaved post nor the failure is asked for again,
      (md-mode-show-source)
      (setq md-card-tests--requests nil)
      (md-mode-render)
      (should (string-search "│  a & b" (md-card-tests--text)))
      (should-not md-card-tests--requests)
      ;; until a minute has passed.
      (puthash "x-9" (- (float-time) 61) md-card--failed)
      (md-mode-show-source)
      (md-mode-render)
      (should (equal md-card-tests--requests
                     '("https://api.fxtwitter.com/i/status/9"))))))

(ert-deftest md-card-survives-broken-fetches ()
  (md-card-tests--offline
    (let ((source (concat "![](https://x.com/a/status/6)\n\n"
                          "![](https://x.com/a/status/5)\n\n"
                          "![](https://x.com/a/status/7)\n")))
      ;; Pictures that are not a list, a request that cannot start, and
      ;; one that cannot start after the text has arrived.
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (url &rest arguments)
                   (if (string-match-p "/5\\'\\|a\\.png" url)
                       (signal 'file-error '("No network"))
                     (apply #'md-card-tests--retrieve url arguments)))))
        (with-temp-buffer
          (insert source)
          (md-mode)
          (md-mode-render)
          (md-card-tests--deliver)
          (should (equal (md-card-tests--text)
                         (concat "│  n\n│  t\n│  ↗  X\n\n"
                                 "https://x.com/a/status/5\n\n"
                                 "https://x.com/a/status/7\n")))
          (should (equal (md-mode-source-string) source))
          (should (zerop (hash-table-count md-card--jobs)))
          (should-not (gethash "x-6" md-card--failed))
          (should (gethash "x-5" md-card--failed))
          (should (gethash "x-7" md-card--failed)))))
    ;; A post that arrives but cannot be saved is shown all the same.
    (clrhash md-card--failed)
    (cl-letf (((symbol-function 'md-card--write) #'ignore))
      (with-temp-buffer
        (insert "![](https://x.com/a/status/7)\n")
        (md-mode)
        (md-mode-render)
        (md-card-tests--deliver)
        (should (string-search "│  第一行" (md-card-tests--text)))
        (should (gethash "x-7" md-card--unsaved))))
    (should (zerop (hash-table-count md-card--timers)))))

(ert-deftest md-card-shows-videos-and-code ()
  (md-card-tests--offline
    (let* ((code "https://github.com/o/R.el/blob/main/dir/f%20x.el")
           (source (concat "![](https://youtu.be/abcDEF12345?t=3)\n\n"
                           "![](https://www.youtube.com/watch?a=1&v=abcDEF12345)\n\n"
                           "![](" code "#L2-L3)\n\n"
                           "![](" code "#L4)\n\n"
                           "![](" code ")\n\n"
                           "![](" code "#L9)\n")))
      (md-block-tests--notes `(("a.md" . ,source))
        (with-current-buffer (md-block-tests--buffer "a.md")
          (md-mode)
          (md-mode-render)
          (md-card-tests--deliver)
          (let ((video "│  标题 *one*\n│  Chan\n│  ↗  YouTube")
                (lines (lambda (text note)
                         (concat "│  o/R.el\n" text "│  ↗  GitHub   ·   "
                                 "dir/f x.el   ·   " note "   ·   main"))))
            (should (equal (md-card-tests--text)
                           (concat video "\n\n" video "\n\n"
                                   (funcall lines "│    (l2)\n│  l3\n" "L2-L3")
                                   "\n\n"
                                   (funcall lines "│  l4\n" "L4-L4") "\n\n"
                                   (funcall lines "│  l1\n│    (l2)\n│  l3\n│  l4\n"
                                            "L1-L4")
                                   "\n\n" code "#L9\n"))))
          (should (equal (md-mode-source-string) source))
          (let ((files (md-card-tests--files (expand-file-name "assets"))))
            (should (equal (length files) 5))
            (should (member "youtube-abcDEF12345.json" files))
            (should (member "youtube-abcDEF12345-1.jpg" files))
            (should (equal (seq-count (lambda (file)
                                        (string-match-p
                                         "\\`github-r\\.el-[0-9a-f]\\{8\\}\\.json\\'"
                                         file))
                                      files)
                           3)))
          ;; One request for the video, and one for each range of lines.
          (should (equal (length md-card-tests--requests) 6))
          (md-mode-show-source)
          (setq md-card-tests--requests nil)
          (let ((md-card--max-lines 2))
            (md-mode-render))
          (should (string-search "│  l1\n│    (l2)\n│  l3\n│  l4\n"
                                 (md-card-tests--text)))
          (should-not md-card-tests--requests))))))

(define-derived-mode md-card-tests-broken-mode prog-mode "Broken"
  "A major mode that cannot be turned on."
  (error "Broken mode"))

(ert-deftest md-card-highlights-code-when-it-can ()
  (let ((card (lambda (language)
                (md-render--card-string
                 (list :author "o/r" :text "(defun f ())" :caption "GitHub"
                       :language language)
                 "https://e.invalid/"))))
    (should (equal (md-card--language "lisp/subr.el") "emacs-lisp"))
    (should (equal (md-card--language "a.unknown-ext") "unknown-ext"))
    (let ((shown (funcall card "emacs-lisp")))
      (should (eq (get-text-property (string-search "defun" shown) 'face shown)
                  'font-lock-keyword-face)))
    (dolist (language '("md-card-tests-broken" "unknown-ext" "md" "org"))
      (should (equal (substring-no-properties (funcall card language))
                     "│  o/r\n│  (defun f ())\n│  ↗  GitHub"))))
  ;; A saved card that cannot be drawn, or read, leaves the link.
  (md-card-tests--offline
    (let ((source "![](https://x.com/a/status/7)\n\nAfter *this*.\n")
          (md-card-fetch nil))
      (md-block-tests--notes `(("a.md" . ,source))
        (make-directory "assets")
        (write-region "{\"author\":\"a\",\"text\":\"t\",\"language\":7,\"media\":3}"
                      nil (expand-file-name "assets/x-7.json") nil 'silent)
        (with-current-buffer (md-block-tests--buffer "a.md")
          (md-mode)
          (cl-letf (((symbol-function 'md-render--card-string)
                     (lambda (&rest _) (error "Cannot draw"))))
            (md-mode-render))
          (should (equal (md-card-tests--text)
                         "https://x.com/a/status/7\n\nAfter this.\n"))
          (should (equal (md-mode-source-string) source)))))))

(ert-deftest md-card-leaves-other-links-alone ()
  (md-card-tests--offline
    (let ((source (concat "See ![](https://x.com/a/status/7) here.\n\n"
                          "[post](https://x.com/a/status/7)\n\n"
                          "`![](https://x.com/a/status/7)`\n\n"
                          "![](https://x.com/a/lists/7)\n")))
      (with-temp-buffer
        (insert source)
        (md-mode)
        (md-mode-render)
        (should-not md-card-tests--requests)
        (should (equal (md-mode-source-string) source)))
      (let ((md-card-fetch nil))
        (with-temp-buffer
          (insert "![](https://x.com/a/status/7)\n")
          (md-mode)
          (md-mode-render)
          (should-not md-card-tests--requests))))))

(ert-deftest md-card-keeps-existing-files ()
  (md-card-tests--offline
    (md-block-tests--notes '(("a.md" . "![](https://x.com/a/status/7)\n"))
      (make-directory "assets")
      (write-region "MINE" nil (expand-file-name "assets/x-7-1.png") nil 'silent)
      (with-current-buffer (md-block-tests--buffer "a.md")
        (md-mode)
        (md-mode-render)
        (md-card-tests--deliver)
        (should (string-search "│  第一行" (md-card-tests--text))))
      (with-temp-buffer
        (insert-file-contents-literally (expand-file-name "assets/x-7-1.png"))
        (should (equal (buffer-string) "MINE")))
      (should-not (member "https://img.invalid/a.png?name=orig"
                          md-card-tests--requests))
      (let ((md-card-directory ".hidden"))
        (should-error (md-card-function (expand-file-name "a.md"))
                      :type 'user-error)))))

(provide 'md-card-tests)
;;; md-card-tests.el ends here
