;;; md-video-tests.el --- Test playing linked videos -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Follow links to videos with a player that is only recorded: no test
;; starts a program or opens a socket.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-card)
(require 'md-mode)
(require 'md-video)

(defmacro md-video-tests--recording (&rest body)
  "Run BODY with a recorded player; `calls' lists what it was told."
  (declare (debug t) (indent 0))
  `(let ((md-video--process nil)
         (md-video--id nil)
         (md-video--directory temporary-file-directory)
         (md-video-command "mpv")
         (md-card-fetch nil)
         calls)
     (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) "/bin/mpv"))
               ((symbol-function 'process-live-p) (lambda (process) process))
               ((symbol-function 'make-process)
                (lambda (&rest arguments)
                  (push (cons 'start (plist-get arguments :command)) calls)
                  'player))
               ((symbol-function 'md-video--request)
                (lambda (&rest command)
                  (push command calls)
                  (and (equal command '("get_property" "time-pos")) 3725.8)))
               ((symbol-function 'browse-url)
                (lambda (url &rest _) (push (list 'browse url) calls))))
       ,@body)))

(defun md-video-tests--follow (target rendered)
  "Follow a link to TARGET in a source buffer, or in the RENDERED view."
  (with-temp-buffer
    (insert "[Link](" target ")\n")
    (md-mode)
    (when rendered (md-mode-render))
    (goto-char (point-min))
    (search-forward "Lin")
    (md-mode-open-at-point)))

(ert-deftest md-video-plays-links-and-seeks ()
  (md-video-tests--recording
    (md-video-tests--follow "https://youtu.be/abcDEF12345?t=1m5s" nil)
    (should (equal (car calls)
                   (list 'start "mpv" "--force-window=immediate"
                         (concat "--input-ipc-server=" (md-video--socket))
                         "--start=+65" "--"
                         "https://www.youtube.com/watch?v=abcDEF12345")))
    ;; The same video again only moves; another one is loaded.
    (setq calls nil)
    (md-video-tests--follow "https://www.youtube.com/watch?v=abcDEF12345&t=9" t)
    (should (equal (reverse calls)
                   '(("seek" 9 "absolute") ("set_property" "pause" :false))))
    (setq calls nil)
    (md-video-tests--follow "https://youtu.be/zzzzzz00000" nil)
    (should (equal (reverse calls)
                   '(("set_property" "start" "none")
                     ("loadfile" "https://www.youtube.com/watch?v=zzzzzz00000")
                     ("set_property" "pause" :false))))
    (with-temp-buffer
      (insert "Note ")
      (md-video-insert-time)
      (should (equal (buffer-string)
                     "Note [1:02:05](https://youtu.be/zzzzzz00000?t=3725)")))))

(ert-deftest md-video-plays-from-a-card ()
  (md-video-tests--recording
    (with-temp-buffer
      (insert "![](https://youtu.be/abcDEF12345)\n")
      (md-mode)
      (puthash "youtube-abcDEF12345"
               (list :author "Chan" :title "Title" :text "" :caption "YouTube")
               md-card--unsaved)
      (unwind-protect
          (progn
            (md-mode-render)
            (goto-char (point-min))
            (search-forward "Title")
            (md-mode-open-at-point))
        (remhash "youtube-abcDEF12345" md-card--unsaved)))
    (should (equal (caar calls) 'start))
    (should (member "--start=none" (car calls)))))

(ert-deftest md-video-leaves-other-links-to-the-browser ()
  (md-video-tests--recording
    (md-video-tests--follow "https://example.invalid/watch?v=abcDEF12345" nil)
    (let ((md-video-command nil))
      (md-video-tests--follow "https://youtu.be/abcDEF12345" nil))
    (cl-letf (((symbol-function 'executable-find) #'ignore))
      (md-video-tests--follow "https://youtu.be/abcDEF12345" t))
    (should (equal (reverse calls)
                   '((browse "https://example.invalid/watch?v=abcDEF12345")
                     (browse "https://youtu.be/abcDEF12345")
                     (browse "https://youtu.be/abcDEF12345"))))))

(ert-deftest md-video-reads-times ()
  (should (equal (mapcar #'md-video--seconds
                         '("https://youtu.be/a?t=754" "https://y/watch?v=a&t=754s"
                           "https://youtu.be/a?t=1h2m3s" "https://youtu.be/a#t=2m"
                           "https://youtu.be/a" "https://youtu.be/a?list=t"
                           "https://youtu.be/a?t=0"))
                 '(754 754 3723 120 nil nil nil)))
  (should (equal (mapcar #'md-video--clock '(5 65.9 3600 3725))
                 '("0:05" "1:05" "1:00:00" "1:02:05")))
  (let ((md-video--process nil))
    (should-error (md-video-insert-time) :type 'user-error)))

(ert-deftest md-video-reports-a-player-that-failed ()
  (let ((md-video--process 'player)
        (md-video--id "abcDEF12345")
        (md-video--directory nil)
        said)
    (cl-letf (((symbol-function 'process-live-p) #'ignore)
              ((symbol-function 'process-exit-status) (lambda (_) 2))
              ((symbol-function 'message)
               (lambda (format &rest arguments)
                 (setq said (apply #'format format arguments)))))
      (let ((socket (md-video--socket)))
        (md-video--stopped 'player "exited")
        (should-not (file-exists-p (file-name-directory socket)))))
    (should (string-search "status 2" said))
    (should-not md-video--process)
    (should-not md-video--id)))

(provide 'md-video-tests)
;;; md-video-tests.el ends here
