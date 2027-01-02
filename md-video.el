;;; md-video.el --- Play linked videos and note their times -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; Author: yibie <https://github.com/yibie>
;; URL: https://github.com/yibie/md-mode
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Following a link to a video on YouTube, or its card, plays the video
;; in mpv instead of opening the browser.  While it plays,
;; `md-video-insert-time' writes a link to the moment being shown, such
;; as [12:34](https://youtu.be/ID?t=754), and following that link later
;; plays the video from there.
;;
;; mpv needs yt-dlp to play videos on YouTube.  Neither is required:
;; without mpv the links open in the browser as before.

;;; Code:

(require 'cl-lib)
(require 'md-link)
(require 'subr-x)

(defcustom md-video-command "mpv"
  "Program that plays videos, or nil to open them in the browser.
It must understand the options and the JSON commands of mpv."
  :type '(choice (const :tag "Open the browser" nil) string)
  :risky t
  :group 'md-render)

(defvar md-video--process nil
  "The player started from here, if it is still running.")

(defvar md-video--id nil
  "The name on YouTube of the video that the player was last given.")

(defvar md-video--directory nil
  "Private directory of the socket on which the player takes commands.")

(defun md-video--socket ()
  "Return the name of the socket on which the player takes commands."
  (unless (and md-video--directory (file-directory-p md-video--directory))
    (setq md-video--directory (make-temp-file "md-video-" t)))
  (expand-file-name "player.sock" md-video--directory))

(defun md-video--seconds (url)
  "Return the number of seconds at which the address URL starts, or nil.
This reads \"t=754\", \"t=754s\" and \"t=1h2m3s\"."
  (when (string-match
         (concat "[?&#]\\(?:t\\|start\\)=\\(?:\\([0-9]+\\)h\\)?"
                 "\\(?:\\([0-9]+\\)m\\)?\\(?:\\([0-9]+\\)s?\\)?\\(?:[&#]\\|\\'\\)")
         url)
    (let ((parts (mapcar (lambda (group)
                           (string-to-number (or (match-string group url) "0")))
                         '(1 2 3))))
      (and (cl-some #'cl-plusp parts)
           (+ (* 3600 (nth 0 parts)) (* 60 (nth 1 parts)) (nth 2 parts))))))

(defun md-video--clock (seconds)
  "Return SECONDS as \"M:SS\", or \"H:MM:SS\" from one hour on."
  (let ((seconds (floor seconds)))
    (if (< seconds 3600)
        (format "%d:%02d" (/ seconds 60) (% seconds 60))
      (format "%d:%02d:%02d" (/ seconds 3600) (% (/ seconds 60) 60)
              (% seconds 60)))))

(defun md-video--request (&rest command)
  "Send COMMAND to the player and return the data of its answer.
COMMAND is a command of mpv and its arguments.  Signal a user error if
no player is running or it does not answer."
  (unless (process-live-p md-video--process)
    (user-error "No video is playing"))
  (with-temp-buffer
    (let ((connection
           (condition-case nil
               (make-network-process
                :name "md-video-command" :family 'local
                :service (md-video--socket) :buffer (current-buffer)
                :coding 'utf-8 :noquery t)
             (file-error (user-error "The video player is not ready")))))
      (unwind-protect
          (let (answer)
            (process-send-string
             connection
             (concat (json-serialize
                      (list :command (vconcat command) :request_id 1))
                     "\n"))
            ;; The player also reports what happens to the video here.
            (cl-loop repeat 20 until answer
                     do (accept-process-output connection 0.1)
                     (goto-char (point-min))
                     (while (and (not answer)
                                 (re-search-forward "^.*\"request_id\":1.*$"
                                                    nil t))
                       (setq answer (json-parse-string
                                     (match-string 0) :object-type 'plist))))
            (unless (equal (plist-get answer :error) "success")
              (user-error "The video player refused: %s"
                          (or (plist-get answer :error) "no answer")))
            (plist-get answer :data))
        (delete-process connection)))))

(defun md-video--stopped (process _event)
  "Forget the player PROCESS once it has exited, and say if it failed."
  (unless (process-live-p process)
    (when (eq process md-video--process)
      (setq md-video--process nil
            md-video--id nil))
    (when (and md-video--directory (file-directory-p md-video--directory))
      (delete-directory md-video--directory t))
    (setq md-video--directory nil)
    (unless (eql (process-exit-status process) 0)
      (message "The video player failed with status %s; is yt-dlp up to date?"
               (process-exit-status process)))))

(defun md-video--play (id seconds)
  "Play the video named ID on YouTube, from SECONDS if that is non-nil."
  (let ((url (concat "https://www.youtube.com/watch?v=" id))
        (start (if seconds (format "+%d" seconds) "none")))
    (cond
     ((not (process-live-p md-video--process))
      (message "Starting the video player...")
      (setq md-video--process
            (make-process
             :name "md-video" :buffer nil :noquery t
             :connection-type 'pipe
             :sentinel #'md-video--stopped
             :command (list md-video-command "--force-window=immediate"
                            (concat "--input-ipc-server=" (md-video--socket))
                            (concat "--start=" start)
                            "--" url))
            md-video--id id))
     ((not (equal id md-video--id))
      (md-video--request "set_property" "start" start)
      (md-video--request "loadfile" url)
      (md-video--request "set_property" "pause" :false)
      (setq md-video--id id))
     (t
      (when seconds
        ;; A video that is not loaded yet cannot be moved.
        (condition-case nil
            (md-video--request "seek" seconds "absolute")
          (user-error
           (md-video--request "set_property" "start" start)
           (md-video--request "loadfile" url))))
      (md-video--request "set_property" "pause" :false)))))

;;;###autoload
(defun md-video-open (url)
  "Play the video at URL and return non-nil, or return nil.
Return nil if URL is not a video on YouTube or there is no player, so
that the address is opened in the usual way.  This is meant for
`md-link-open-functions'."
  (when (and md-video-command
             (string-match md-link-youtube-regexp url)
             (executable-find md-video-command))
    (md-video--play (match-string 1 url) (md-video--seconds url))
    t))

;;;###autoload
(defun md-video-insert-time ()
  "Insert a link to the moment that the video player shows.
Following the link plays the video from that moment."
  (interactive "*")
  (let ((seconds (floor (or (md-video--request "get_property" "time-pos") 0))))
    (unless md-video--id
      (user-error "The player shows no video from a note"))
    (insert (format "[%s](https://youtu.be/%s?t=%d)"
                    (md-video--clock seconds) md-video--id seconds))))

;;;###autoload
(defun md-video-pause ()
  "Pause the video player, or let it go on."
  (interactive)
  (md-video--request "cycle" "pause"))

(provide 'md-video)
;;; md-video.el ends here
