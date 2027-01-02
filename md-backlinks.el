;;; md-backlinks.el --- Display block references beside their targets -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Opt-in, per-note backlink snapshots.  A separate local batch Emacs reads
;; the directory and parses links.  Live sources travel through its stdin,
;; never through command-line arguments or temporary note files.  Editing
;; and switching views use only the existing ID properties and cached hits.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'md-block)
(require 'md-embed)

(declare-function md-mode-show-source "md-mode" ())
(defvar md-block-backlinks-mode)

(defcustom md-backlinks-preview-limit 5
  "Maximum number of references to preview under one block."
  :type 'natnum
  :group 'md-block)

(defface md-backlinks-source
  '((t :inherit font-lock-function-name-face :weight medium :height 0.92))
  "Note name in an expanded backlink."
  :group 'md-block)

(defface md-backlinks-excerpt
  '((t :inherit shadow :height 0.92))
  "Source excerpt and location in an expanded backlink."
  :group 'md-block)

(defvar md-backlinks--buffers nil
  "Buffers subscribed to saves while visual backlinks are enabled.")

(defvar-local md-backlinks--root nil "Canonical root selected at activation.")
(defvar-local md-backlinks--process nil "Pending background query.")
(defvar-local md-backlinks--timer nil "Timer coalescing saves.")
(defvar-local md-backlinks--pending nil "Files saved since the last query.")
(defvar-local md-backlinks--targets nil "Identities requested in the last scan.")
(defvar-local md-backlinks--embed-ids nil "Referenced blocks requested in this scan.")
(defvar-local md-backlinks--blocks nil "Snapshot of requested embedded blocks.")
(defvar-local md-backlinks--cards nil "Read-only embedded block overlays.")
(defvar-local md-backlinks--records nil "Latest query results by source file.")
(defvar-local md-backlinks--links nil "References grouped by target ID.")
(defvar-local md-backlinks--overlays nil "Display-only backlink labels.")
(defvar-local md-backlinks--expanded nil "Identity with an open preview.")
(defvar-local md-backlinks--error nil "Reason the last snapshot was rejected.")

;;;; Batch process

(defun md-backlinks--context (position)
  "Return a short source excerpt around the link at POSITION."
  (goto-char position)
  (let* ((before (md-embed--plain (buffer-substring-no-properties (pos-bol) position)))
         (after (replace-regexp-in-string
                 md-syntax-block-id-regexp "\\2"
                 (buffer-substring-no-properties position (pos-eol)))))
    (truncate-string-to-width
     (concat (substring before (max 0 (- (length before) 40)))
             (md-embed--plain after))
     112 nil nil "…")))

(defun md-backlinks--candidate-p (source targets)
  "Return non-nil when SOURCE mentions one of the requested TARGETS."
  (let ((case-fold-search nil) (start 0) found)
    (while (and (not found) (string-match md-block--id-regexp source start))
      (setq start (match-end 0)
            found (gethash (match-string 0 source) targets)))
    found))

(defun md-backlinks--scan-note (file source targets embeds)
  "Collect definitions, references and EMBEDS in FILE's SOURCE for TARGETS."
  (when (or (md-backlinks--candidate-p source targets)
            (and (> (hash-table-count embeds) 0)
                 (md-backlinks--candidate-p source embeds)))
    (let* (ids links blocks
           (on-link (lambda (id position)
                      (when (gethash id targets)
                        (push (list :id id :position position
                                    :line (line-number-at-pos position)
                                    :context (md-backlinks--context position))
                              links)))))
      (cl-loop for tail on (md-block--entries file source on-link)
               for id = (plist-get (car tail) :id)
               when (gethash id targets) do (push id ids)
               when (gethash id embeds) do (push (md-embed--snapshot tail) blocks))
      (when (or ids links blocks)
        (list :file file :ids (vconcat ids) :links (vconcat (nreverse links))
              :blocks (vconcat blocks)
              :digest (secure-hash 'sha256 source))))))

(defun md-backlinks--scan (request)
  "Scan the notes in REQUEST, returning only relevant file records."
  (let* ((md-notes-directory (plist-get request :root))
         (live (plist-get request :live))
         (targets (make-hash-table :test #'equal))
         (embeds (make-hash-table :test #'equal))
         (files (or (plist-get request :only)
                    (delete-dups (append (md-block--files)
                                         (mapcar #'car live)))))
         records)
    (dolist (id (plist-get request :ids)) (puthash id t targets))
    (dolist (id (plist-get request :embeds)) (puthash id t embeds))
    (dolist (file files)
      ;; Incremental requests bypass the directory walk.  Recheck the
      ;; saved path before reading it in case it was replaced meanwhile.
      (when (plist-get request :only) (md-block--file file t))
      (let* ((source (or (cadr (assoc file live))
                         (plist-get (md-block--read-note file) :source)))
             (record (md-backlinks--scan-note file source targets embeds)))
        (when record (push record records))))
    (list :records (vconcat records))))

(defun md-backlinks--encode (value)
  "Return JSON for VALUE as text for the UTF-8 pipe, not raw bytes."
  (with-temp-buffer
    (json-insert value)
    (buffer-string)))

(defun md-backlinks--batch ()
  "Answer one JSON request on standard input in a disposable Emacs."
  (let ((coding-system-for-read 'utf-8-unix)
        (coding-system-for-write 'utf-8-unix)
        (gc-cons-threshold (* 32 1024 1024)))
    ;; Signal readiness before the parent writes a potentially large draft.
    (princ "\n")
    (princ
     (md-backlinks--encode
      (condition-case err
          (md-backlinks--scan
           (json-parse-string (read-string "") :object-type 'plist
                              :array-type 'list))
        (error (list :error (error-message-string err))))))))

;;;; Presentation

(defvar-keymap md-backlinks--map
  :doc "Mouse actions on virtual backlink text."
  "<mouse-1>" #'md-backlinks--click)

(defun md-backlinks--anchors ()
  "Return active IDs and line ends from the current view's properties."
  (save-match-data
    (save-excursion
      (save-restriction
        (widen)
        (let ((pos (point-min)) (case-fold-search nil) anchors)
          (while (setq pos (text-property-any pos (point-max)
                                              'invisible 'md-block-id))
            (goto-char pos)
            (when (looking-at md-syntax-block-id-regexp)
              (push (cons (match-string-no-properties 1) (pos-eol)) anchors))
            (setq pos (next-single-property-change
                       pos 'invisible nil (point-max))))
          (nreverse anchors))))))

(defun md-backlinks--clear ()
  "Remove only overlays owned by this view."
  (mapc #'delete-overlay md-backlinks--overlays)
  (mapc #'delete-overlay md-backlinks--cards)
  (setq md-backlinks--overlays nil md-backlinks--cards nil))

(defun md-backlinks--label (hit)
  "Format a single HIT for the preview and keyboard completion."
  (format "%s:%d  %s" (plist-get hit :name) (plist-get hit :line)
          (plist-get hit :context)))

(defun md-backlinks--row (hit)
  "Format a clickable HIT, distinguishing the note from its excerpt."
  (let* ((name (plist-get hit :name))
         (base (file-name-sans-extension name))
         (location (format "%s:%d" (substring name (length base))
                           (plist-get hit :line)))
         (row (concat "   " (propertize base 'face 'md-backlinks-source)
                      (propertize (concat location "   " (plist-get hit :context))
                                  'face 'md-backlinks-excerpt))))
    (add-text-properties
     0 (length row)
     (list 'md-backlink-hit hit 'mouse-face 'highlight
           'help-echo "mouse-1: visit reference" 'wrap-prefix "   ")
     row)
    row))

(defun md-backlinks--decorate (overlay)
  "Update OVERLAY from the current snapshot without changing buffer text."
  (let* ((id (overlay-get overlay 'md-backlink-id))
         (hits (gethash id md-backlinks--links))
         (count (length hits))
         (text (propertize (format "  ↩ %d" count)
                           'face (if (equal id md-backlinks--expanded)
                                     'md-backlinks-source 'shadow)
                           'mouse-face 'highlight
                           'help-echo "mouse-1: toggle backlinks")))
    (when (equal id md-backlinks--expanded)
      (dolist (hit (seq-take hits md-backlinks-preview-limit))
        (setq text (concat text "\n" (md-backlinks--row hit))))
      (when (> count md-backlinks-preview-limit)
        (setq text
              (concat text "\n"
                      (propertize
                       (format (substitute-command-keys
                                "   %d more  ·  \\[embark-act]")
                               (- count md-backlinks-preview-limit))
                       'face 'shadow 'mouse-face 'highlight
                       'md-backlink-hit 'more
                       'help-echo "mouse-1: choose from all references")))))
    (add-text-properties 0 (length text)
                         (list 'keymap md-backlinks--map 'md-backlink-id id)
                         text)
    (overlay-put overlay 'after-string text)))

(defun md-backlinks--paint ()
  "Reattach cached counts to surviving identities after a view change."
  (md-backlinks--clear)
  (when md-backlinks--embed-ids
    (setq md-backlinks--cards (md-embed--paint md-backlinks--blocks)))
  (when md-backlinks--links
    (let ((seen (make-hash-table :test #'equal))
          (anchors (md-backlinks--anchors)))
      (dolist (anchor anchors)
        (cl-incf (gethash (car anchor) seen 0)))
      (pcase-dolist (`(,id . ,end) anchors)
        (when (and (= (gethash id seen) 1) (gethash id md-backlinks--links))
          (let ((overlay (make-overlay end end nil t t)))
            (overlay-put overlay 'md-backlink-label t)
            (overlay-put overlay 'md-backlink-id id)
            (push overlay md-backlinks--overlays)
            (md-backlinks--decorate overlay)))))))

(defun md-backlinks--at-point ()
  "Return the visual backlink label on the current line."
  (unless md-block-backlinks-mode
    (user-error (substitute-command-keys
                 "Enable visual backlinks with \\[md-block-backlinks-mode]")))
  (when md-backlinks--error (user-error "%s" md-backlinks--error))
  (let ((end (pos-eol)))
    (or (seq-find (lambda (overlay) (equal end (overlay-start overlay)))
                  md-backlinks--overlays)
        (user-error (if md-backlinks--process "Backlinks are loading"
                      (substitute-command-keys
                       "No backlinks on this line; \\[md-block-refresh-backlinks] refreshes"))))))

(defun md-backlinks--toggle (overlay)
  "Expand or collapse OVERLAY, closing the previous preview."
  (let ((id (overlay-get overlay 'md-backlink-id))
        (previous md-backlinks--expanded))
    (setq md-backlinks--expanded (unless (equal id previous) id))
    (when previous
      (dolist (other md-backlinks--overlays)
        (when (and (not (eq other overlay))
                   (equal previous (overlay-get other 'md-backlink-id)))
          (md-backlinks--decorate other))))
    (md-backlinks--decorate overlay)))

;;;###autoload
(defun md-block-toggle-backlinks ()
  "Toggle the preview on a block's first line in either view."
  (interactive)
  (md-backlinks--toggle (md-backlinks--at-point)))

(defun md-backlinks--visit (hit)
  "Visit HIT only if its note still matches the snapshot."
  (unless (equal md-backlinks--root (md-block--root))
    (user-error "Note directory changed; restart backlink mode"))
  (let* ((file (md-block--file (plist-get hit :file)))
         (buffer (or (get-file-buffer file)
                     (and (file-regular-p file) (find-file-noselect file)))))
    (unless (and buffer
                 (with-current-buffer buffer
                   (and (verify-visited-file-modtime buffer)
                        (equal (secure-hash 'sha256 (md-block--source))
                               (plist-get hit :digest)))))
      (user-error (substitute-command-keys
                   "Reference changed; refresh with \\[md-block-refresh-backlinks]")))
    (when (with-current-buffer buffer (buffer-narrowed-p))
      (user-error "Widen the referring note before jumping"))
    (pop-to-buffer buffer)
    (when (derived-mode-p 'md-mode) (md-mode-show-source))
    (goto-char (plist-get hit :position))))

(defun md-backlinks--choose (overlay)
  "Visit a reference selected from all hits for OVERLAY."
  (let* ((id (overlay-get overlay 'md-backlink-id))
         (hits (gethash id md-backlinks--links))
         (choices (cl-loop for hit in hits
                           collect (cons (format "%s [%d]" (md-backlinks--label hit)
                                                 (plist-get hit :position))
                                         hit))))
    (md-backlinks--visit
     (if (cdr choices)
         (cdr (assoc (completing-read "Reference: " choices nil t) choices))
       (cdar choices)))))

;;;###autoload
(defun md-block-visit-backlink ()
  "Choose a reference on this block's first line and jump to it."
  (interactive)
  (md-backlinks--choose (md-backlinks--at-point)))

(defun md-backlinks--click (event)
  "Toggle a count or visit the reference clicked in EVENT."
  (interactive "e")
  (let* ((pos (event-start event))
         (part (posn-string pos))
         (text (car part))
         (hit (and text (get-text-property (cdr part) 'md-backlink-hit text))))
    (select-window (posn-window pos))
    (when-let* ((overlay (seq-find
                          (lambda (o) (eq text (overlay-get o 'after-string)))
                          md-backlinks--overlays)))
      (pcase hit
        ('more (md-backlinks--choose overlay))
        ('nil (md-backlinks--toggle overlay))
        (_ (md-backlinks--visit hit))))))

;;;; Snapshots and life cycle

(defun md-backlinks--publish (records only)
  "Merge RECORDS for ONLY the saved files, or replace a full snapshot."
  (if only
      (dolist (file only) (remhash file md-backlinks--records))
    (setq md-backlinks--records (make-hash-table :test #'equal)))
  (dolist (record records)
    (puthash (plist-get record :file) record md-backlinks--records))
  (let ((target-file (md-block--file buffer-file-name))
        (owners (make-hash-table :test #'equal))
        (blocks (make-hash-table :test #'equal))
        (links (make-hash-table :test #'equal)))
    (dolist (id md-backlinks--embed-ids) (puthash id nil blocks))
    (dolist (file (sort (hash-table-keys md-backlinks--records) #'string>))
      (let ((record (gethash file md-backlinks--records))
            (name (file-relative-name file md-backlinks--root)))
        (dolist (id (plist-get record :ids))
          (when (gethash id owners)
            (user-error "Duplicate block ID %s; no target selected" id))
          (puthash id file owners))
        (dolist (block (plist-get record :blocks))
          (let ((id (plist-get block :id)))
            (puthash id (if (gethash id blocks) 'duplicate
                          (append (list :file file :name name
                                        :digest (plist-get record :digest))
                                  block))
                     blocks)))
        (dolist (hit (reverse (plist-get record :links)))
          (push (append (list :file file :name name
                              :digest (plist-get record :digest)) hit)
                (gethash (plist-get hit :id) links)))))
    (dolist (id md-backlinks--targets)
      (unless (equal (gethash id owners) target-file)
        (user-error "Missing block ID: %s" id)))
    (setq md-backlinks--links links
          md-backlinks--blocks blocks
          md-backlinks--error nil)
    (md-backlinks--paint)))

(defun md-backlinks--fail (reason)
  "Discard incomplete counts and tell the user REASON."
  (setq md-backlinks--error reason
        md-backlinks--records nil
        md-backlinks--blocks nil
        md-backlinks--links nil)
  (md-backlinks--clear)
  (message "Backlinks: %s" reason))

(defun md-backlinks--finished (process _event)
  "Accept results from PROCESS only for the current request."
  (when (memq (process-status process) '(exit signal))
    (let ((owner (process-get process 'owner))
          (output (process-buffer process)))
      (unwind-protect
          (when (buffer-live-p owner)
            (with-current-buffer owner
              (when (eq process md-backlinks--process)
                (setq md-backlinks--process nil)
                (condition-case err
                    (progn
                      (unless (and (zerop (process-exit-status process))
                                   (buffer-live-p output))
                        (error "Background query failed"))
                      (unless (equal md-backlinks--root (md-block--root))
                        (user-error "Note directory changed; restart backlink mode"))
                      (let ((reply (with-current-buffer output
                                     (goto-char (point-min))
                                     (json-parse-buffer :object-type 'plist
                                                        :array-type 'list))))
                        (if-let* ((reason (plist-get reply :error)))
                            (md-backlinks--fail reason)
                          (md-backlinks--publish (plist-get reply :records)
                                                 (process-get process 'only)))))
                  (error (md-backlinks--fail (error-message-string err))))
                (force-mode-line-update))))
        (when (buffer-live-p output) (kill-buffer output))))))

(defun md-backlinks--cancel ()
  "Cancel this buffer's scheduled and pending work."
  (when md-backlinks--timer (cancel-timer md-backlinks--timer))
  (when-let* ((process md-backlinks--process))
    (let ((output (process-buffer process)))
      (set-process-sentinel process #'ignore)
      (delete-process process)
      (when (buffer-live-p output) (kill-buffer output))))
  (setq md-backlinks--process nil md-backlinks--timer nil
        md-backlinks--pending nil))

(defun md-backlinks--request (only)
  "Build a batch request for ONLY the saved notes, or the full root."
  (let (live)
    (pcase-dolist (`(,file . ,buffer) (md-block--live-notes))
      (when (or (null only) (member file only))
        (with-current-buffer buffer
          (unless (verify-visited-file-modtime buffer)
            (user-error "External change in open note: %s" file))
          (push (vector file (md-block--source)) live))))
    (md-backlinks--encode
     (list :root md-backlinks--root :ids (vconcat md-backlinks--targets)
           :embeds (vconcat md-backlinks--embed-ids)
           :only (vconcat only) :live (vconcat live)))))

(defun md-backlinks--ready (process _greeting)
  "Send the queued request once PROCESS has finished starting up.
Sending it at launch can block redisplay until Emacs reads the pipe."
  (set-process-filter process nil)
  (let ((request (process-get process 'request)))
    (process-put process 'request nil)
    (when (process-live-p process)
      (condition-case nil
          (progn
            (process-send-string process request)
            (process-send-eof process))
        (error (delete-process process))))))

(defun md-backlinks--start (&optional files)
  "Launch one local batch scan for FILES or all notes in the root."
  (let* ((ids (mapcar #'car (md-backlinks--anchors)))
         (embeds (md-embed--ids))
         (only (and md-backlinks--records (not md-backlinks--process)
                    (equal embeds md-backlinks--embed-ids)
                    (equal ids md-backlinks--targets) files)))
    (md-backlinks--cancel)
    (setq md-backlinks--targets ids md-backlinks--embed-ids embeds
          md-backlinks--error nil)
    (unless (equal md-backlinks--root (md-block--root))
      (user-error "Note directory changed; restart backlink mode"))
    (md-block--file buffer-file-name)
    (if (not (or ids embeds))
        (md-backlinks--publish nil nil)
      (let* ((request (md-backlinks--request only))
             (library (file-name-directory (locate-library "md-backlinks")))
             (default-directory invocation-directory)
             (output (generate-new-buffer " *md-backlinks*")))
        (unwind-protect
            (progn
              (setq md-backlinks--process
                    (make-process
                     :name "md-backlinks" :buffer output
                     :command (list (expand-file-name invocation-name
                                                      invocation-directory)
                                    "-Q" "--batch" "-L" library
                                    "-l" "md-backlinks" "-f" "md-backlinks--batch")
                     :connection-type 'pipe :noquery t :coding 'utf-8-unix
                     :filter #'md-backlinks--ready
                     :sentinel #'md-backlinks--finished))
              (process-put md-backlinks--process 'owner (current-buffer))
              (process-put md-backlinks--process 'only only)
              (process-put md-backlinks--process 'request (concat request "\n"))
              (setq output nil))
          (when output
            (md-backlinks--cancel)
            (when (buffer-live-p output) (kill-buffer output)))))))
  (force-mode-line-update))

;;;###autoload
(defun md-block-refresh-backlinks ()
  "Refresh all visual backlinks, including unsaved sources, asynchronously."
  (interactive)
  (unless md-block-backlinks-mode
    (user-error (substitute-command-keys
                 "Enable visual backlinks with \\[md-block-backlinks-mode]")))
  (condition-case err
      (md-backlinks--start)
    (error (md-backlinks--fail (error-message-string err)))))

(defun md-backlinks--flush (buffer)
  "Process saved files for BUFFER in a single batch."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq md-backlinks--timer nil)
      (when md-block-backlinks-mode
        (condition-case err
            (md-backlinks--start md-backlinks--pending)
          (error (md-backlinks--fail (error-message-string err))))))))

(defun md-backlinks--saved ()
  "Coalesce saved Markdown notes for subscribed buffers in the same root."
  (when (and buffer-file-name (string-suffix-p ".md" buffer-file-name)
             (not (file-remote-p buffer-file-name)))
    (let ((file buffer-file-name))
      (dolist (buffer md-backlinks--buffers)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            ;; An unavailable note directory must never abort a save.
            (when-let* ((path (ignore-errors (md-block--file file)))
                        ((string-prefix-p md-backlinks--root path)))
              (cl-pushnew path md-backlinks--pending :test #'equal)
              (unless md-backlinks--timer
                (setq md-backlinks--timer
                      (run-at-time 0.15 nil #'md-backlinks--flush buffer))))))))))

(defun md-backlinks--disable ()
  "Detach this note and release all display and query resources."
  (remove-hook 'md-block-ids-updated-hook #'md-backlinks--paint t)
  (remove-hook 'clone-buffer-hook #'md-backlinks--detach-clone t)
  (remove-hook 'clone-indirect-buffer-hook #'md-backlinks--detach-clone t)
  (remove-hook 'kill-buffer-hook #'md-backlinks--disable t)
  (remove-hook 'change-major-mode-hook #'md-backlinks--disable t)
  (setq md-backlinks--buffers (delq (current-buffer) md-backlinks--buffers))
  (unless md-backlinks--buffers
    (remove-hook 'after-save-hook #'md-backlinks--saved))
  (md-backlinks--cancel)
  (md-backlinks--clear)
  (setq md-backlinks--root nil md-backlinks--targets nil
        md-backlinks--blocks nil md-backlinks--embed-ids nil
        md-backlinks--records nil md-backlinks--links nil
        md-backlinks--expanded nil md-backlinks--error nil))

(defun md-backlinks--detach-clone ()
  "Drop copied display state without canceling the original buffer's query."
  (setq md-block-backlinks-mode nil
        md-backlinks--timer nil md-backlinks--process nil
        md-backlinks--cards nil
        md-backlinks--overlays nil)
  (save-restriction
    (widen)
    (remove-overlays (point-min) (point-max) 'md-backlink-label t))
  (md-backlinks--disable))

;;;###autoload
(define-minor-mode md-block-backlinks-mode
  "Show clickable counts of incoming block links in this note.
Only scan the explicitly configured local `md-notes-directory'.
Use `md-block-toggle-backlinks' on a block's first line to preview
references and `md-block-visit-backlink' to visit one.  Saves trigger
updates.  Use `md-block-refresh-backlinks' for external or draft changes."
  :group 'md-block
  :lighter (:eval (cond (md-backlinks--process " ↩…")
                        (md-backlinks--error " ↩!")
                        (t " ↩")))
  (if (not md-block-backlinks-mode)
      (md-backlinks--disable)
    (condition-case err
        (progn
          (unless (and (derived-mode-p 'md-mode) buffer-file-name
                       (not (buffer-base-buffer)))
            (user-error "Visual backlinks need a Markdown note file"))
          (setq md-backlinks--root (md-block--root))
          (md-block--file buffer-file-name)
          (cl-pushnew (current-buffer) md-backlinks--buffers)
          (add-hook 'md-block-ids-updated-hook #'md-backlinks--paint nil t)
          ;; Run before the identity tracker refreshes the clone.
          (add-hook 'clone-buffer-hook #'md-backlinks--detach-clone -90 t)
          (add-hook 'clone-indirect-buffer-hook #'md-backlinks--detach-clone -90 t)
          (add-hook 'kill-buffer-hook #'md-backlinks--disable nil t)
          (add-hook 'change-major-mode-hook #'md-backlinks--disable nil t)
          (add-hook 'after-save-hook #'md-backlinks--saved)
          (md-backlinks--start))
      (error
       (setq md-block-backlinks-mode nil)
       (md-backlinks--disable)
       (signal (car err) (cdr err))))))

(provide 'md-backlinks)
;;; md-backlinks.el ends here
