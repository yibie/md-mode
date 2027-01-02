;;; md-property-inline.el --- Complete and display block fields -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Completion reads the last explicitly prepared vocabulary.  No queries,
;; directory checks or structural reparsing on the completion path.
;; Delimiters are cosmetic overlays.  Saving and copying use literal text.

;;; Code:

(require 'cl-lib)
(require 'md-property-source)
(require 'md-tag-inline)
(require 'md-task-inline)

(declare-function md-wiki-completion-at-point "md-wiki" ())
(declare-function md-store-cached-palette "md-store" ())
(defvar md-notes-directory)
(defvar md-mode--rendered-p)

(defvar-local md-property-inline--marks nil "Field delimiter overlays.")
(defvar-local md-property-inline--open nil "The field being edited.")
(defvar-local md-property-inline--hidden nil "Last known markup visibility.")
(defvar-local md-property-inline--timer nil "Pending local display update.")
(defvar-local md-property-inline--blocked nil "Ranges excluded from completion.")

(defun md-property-inline--enabled-p ()
  "Return whether this visiting buffer belongs to the configured workspace."
  (and (bound-and-true-p md-notes-directory) buffer-file-name
       (string-prefix-p (file-name-as-directory (expand-file-name md-notes-directory))
                        (expand-file-name buffer-file-name))))

(defun md-property-inline--finish (name status)
  "Turn a completed ::NAME into a field when STATUS indicates success."
  (when (memq status '(finished exact))
    (let ((start (- (point) (length name) 2)))
      (when (and (>= start (pos-bol))
                 (equal (buffer-substring-no-properties start (point)) (concat "::" name)))
        (atomic-change-group
          (delete-region start (+ start 2))
          (insert ":: "))))))

(defun md-property-completion-at-point ()
  "Complete a field after leading :: or its value after NAME:: ."
  (when (and (not md-mode--rendered-p) (not (buffer-narrowed-p))
             (md-property-inline--enabled-p)
             (fboundp 'md-store-cached-palette))
    (let ((end (point)))
      (save-excursion
        (save-match-data
          (beginning-of-line)
          (skip-chars-forward " " end)
          (when (and (search-forward "::" end t)
                     (not (cl-some (lambda (range) (<= (car range) end (cdr range)))
                                   md-property-inline--blocked)))
            (back-to-indentation)
            (when-let* ((map (md-store-cached-palette)))
              (cond
               ((and (looking-at "::[[:alnum:]_-]*") (= (match-end 0) end))
                (list (+ 2 (point)) end (hash-table-keys map)
                      :exclusive 'no :exit-function #'md-property-inline--finish))
               ((looking-at (concat "\\(" md-store-key-regexp "\\):: +"))
                (let ((start (match-end 0)) (key (match-string-no-properties 1)))
                  (when (and (<= start end) (gethash key map))
                    (list start end (gethash key map) :exclusive 'no))))))))))))

(defun md-property-inline--paint (mark)
  "Style MARK only while it still covers the actual delimiter."
  (when (overlay-buffer mark)
    (overlay-put mark 'display
                 (when (and md-property-inline--hidden
                            (not (eq mark md-property-inline--open))
                            (equal (buffer-substring-no-properties
                                    (overlay-start mark) (overlay-end mark)) "::"))
                   (propertize "  ·" 'face 'shadow)))))

(defun md-property-inline--reveal ()
  "Reveal the current source field without visiting other lines."
  (md-task-inline-reveal)
  (md-tag-inline-reveal)
  (when (and md-property-inline--marks (not md-mode--rendered-p)
             (not (buffer-narrowed-p)))
    (let ((mark (get-char-property (if (and (eolp) (not (bolp))) (1- (point)) (point))
                                   'md-property-delimiter))
          (previous md-property-inline--open))
      (unless (eq previous mark)
        (setq md-property-inline--open mark)
        (when previous (md-property-inline--paint previous))
        (when mark (md-property-inline--paint mark))))))

(defun md-property-inline--visibility ()
  "Follow the buffer's show-markup switch."
  (let ((hidden (and (listp buffer-invisibility-spec)
                     (memq 'md-block-id buffer-invisibility-spec) t)))
    (md-task-inline-reveal (not (eq hidden md-property-inline--hidden)))
    (md-tag-inline-visibility hidden)
    (unless (eq hidden md-property-inline--hidden)
      (setq md-property-inline--hidden hidden)
      (save-restriction
        (widen)
        (mapc #'md-property-inline--paint md-property-inline--marks)))))

(defun md-property-inline--clear ()
  "Discard only this buffer's temporary field decorations."
  (when md-property-inline--timer (cancel-timer md-property-inline--timer))
  (md-task-inline-clear)
  (md-tag-inline-clear)
  (dolist (mark md-property-inline--marks)
    (delete-overlay (overlay-get mark 'md-property-line))
    (delete-overlay mark))
  (setq md-property-inline--marks nil md-property-inline--open nil
        md-property-inline--blocked nil md-property-inline--timer nil))

(defun md-property-inline--detach-clone ()
  "Drop copied decorations without touching the original buffer's timers."
  (md-task-inline-clear t)
  (md-tag-inline-clear)
  (setq md-property-inline--marks nil md-property-inline--open nil
        md-property-inline--blocked nil md-property-inline--timer nil)
  (save-restriction
    (widen)
    (dolist (overlay (overlays-in (point-min) (point-max)))
      (when (or (overlay-get overlay 'md-task-owner)
                (overlay-get overlay 'md-property-line)
                (overlay-get overlay 'md-property-delimiter))
        (delete-overlay overlay))))
  (md-property-inline-refresh))

(defun md-property-inline--delimiter (key beg end start)
  "Style the separator for KEY starting at START on line BEG to END."
  (let* ((sep (+ start (length key)))
         (mark (make-overlay sep (+ sep 2) nil t))
         (line (make-overlay beg end nil nil t)))
    (overlay-put mark 'md-property-line line)
    (overlay-put line 'md-property-delimiter mark)
    (push mark md-property-inline--marks)
    (md-property-inline--paint mark)))

(defun md-property-inline--source-kind ()
  "Check whether this note needs field records or just tag contexts."
  (save-excursion
    (goto-char (point-min))
    (cond ((search-forward "::" nil t) 'fields)
          ;; Track code and front matter even before the first tag is
          ;; typed, so completion does not need a parser on the input path.
          ((re-search-forward "#[[:alnum:]_-]\\|^ *\\(?:~~~\\|```\\|---\\|<!--\\)" nil t)
           'prose))))

(defun md-property-inline-refresh ()
  "Refresh the display from unambiguous fields and tags in this source."
  (unless md-mode--rendered-p
    (save-excursion
      (save-match-data
        (save-restriction
          (widen)
          (md-property-inline--clear)
          (when-let* (((not (buffer-narrowed-p)))
                      ((md-property-inline--enabled-p))
                      (kind (md-property-inline--source-kind)))
            ;; Keep allocation for a full local pass out of the input loop.
            (let* ((gc-cons-threshold (max gc-cons-threshold (* 16 1024 1024)))
                   (today (format-time-string "%F"))
                   (nodes (md-syntax-blocks))
                   (spans (and nodes (md-syntax-active-spans nodes)))
                   (records (and (eq kind 'fields) (md-property-source-blocks nodes spans))))
              (setq md-property-inline--blocked
                    (cl-loop for node in nodes
                             ;; A lone hash can still become a tag or heading.
                             when (and (memq (plist-get node :type) '(fence opaque))
                                       (not (equal (plist-get node :text) "#")))
                             collect (cons (copy-marker (plist-get node :begin) t)
                                           (copy-marker (1- (plist-get node :end)) t))))
              (md-property-inline--visibility)
              (md-tag-inline-decorate spans md-property-inline--blocked records)
              (dolist (row records)
                (unless (plist-get row :unsupported)
                  (let ((compact (md-task-inline-add row today)))
                    (dolist (range (plist-get row :ranges))
                      (unless (assoc (car range) compact)
                        (apply #'md-property-inline--delimiter range))))))
              (md-property-inline--reveal))))))))

(defun md-property-inline-flush ()
  "Apply pending source decorations before rendering or after a field edit."
  (when md-property-inline--timer
    (cancel-timer md-property-inline--timer)
    (setq md-property-inline--timer nil)
    ;; A verified inline path edit leaves field contents and ownership
    ;; intact.  Their overlays already track the new title length.
    (unless (and (md-property-inline--enabled-p) (md-tag-inline-refresh-edit))
      (md-property-inline-refresh))))

(defun md-property-inline--idle (buffer)
  "Update the local display for BUFFER after a pause."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (derived-mode-p 'md-mode) (md-property-inline-flush)))))

(defun md-property-inline--before-change (beg end)
  "Track the old tag context between BEG and END."
  (md-tag-inline-before-change beg end md-property-inline--timer))

(defun md-property-inline--changed (beg end old)
  "Schedule local refresh after replacing OLD characters from BEG to END."
  (when (and (not md-mode--rendered-p) (md-property-inline--enabled-p)
             (not md-property-inline--timer)
             (save-excursion
               (goto-char beg)
               (save-match-data
                 (or (md-tag-inline-change-p beg end old)
                     (if (or md-property-inline--marks (md-task-inline-active-p))
                         (or (> old 0)
                             (and (> end (point-min))
                                  (or (get-char-property (1- end) 'md-property-delimiter)
                                      (get-char-property (1- end) 'md-task-owner)))
                             (and (> beg (point-min))
                                  (get-char-property (1- beg) 'md-task-owner))
                             (re-search-forward "[][:\n`<>|#-]" end t))
                       (search-forward ":" end t))))))
    (setq md-property-inline--timer
          (run-with-idle-timer 0.35 nil #'md-property-inline--idle (current-buffer)))))

(defun md-property-inline--task-slash-p ()
  "Return whether a trailing slash can offer a task field prompt.
This cheap hint does not authorize an edit.  Recheck the full source
only if the user accepts it."
  (and (eq (char-before) ?/) (not md-mode--rendered-p)
       (not (buffer-narrowed-p)) (md-property-inline--enabled-p)
       (not (md-tag-prefix-start))
       (or (eolp) (looking-at-p md-syntax-block-id-regexp))
       (save-excursion
         (beginning-of-line)
         (looking-at-p (concat " *[-+*] +" md-syntax-task-box-regexp)))
       (not (cl-some (lambda (range) (<= (car range) (point) (cdr range)))
                     md-property-inline--blocked))))

(defun md-property-inline--accept-task ()
  "Replace a trailing task slash with the selected field after success."
  (interactive)
  (unless (md-property-inline--task-slash-p) (user-error "No trailing task slash"))
  (let ((end (point))
        (change (prepare-change-group)))
    (md-task-set-field nil)
    ;; The checked write was below the title.  Leave literal input in
    ;; place on cancellation, and never consume the checkbox separator.
    (goto-char end)
    (delete-region (if (and (eq (char-before (1- end)) ?\s)
                            (not (memq (char-before (- end 2)) '(?\s ?\]))))
                       (- end 2) (1- end))
                   end)
    (undo-amalgamate-change-group change)))

(defvar-keymap md-property-inline--slash-map
  "TAB" #'md-property-inline--accept-task
  "<tab>" #'md-property-inline--accept-task)

(defun md-property-inline--offer ()
  "Offer one optional key after a slash without stealing path input."
  (if (and (eq last-command-event ?/) (md-property-inline--task-slash-p))
      (progn
        (set-transient-map md-property-inline--slash-map)
        (message "TAB  Set task priority, dates, time or effort"))
    (md-tag-inline-offer)))

(defun md-property-inline--complete-wiki ()
  "Complete a wiki link, loading its support only when point is in one."
  (when (and (bound-and-true-p md-notes-directory) buffer-file-name
             (not md-mode--rendered-p)
             (save-excursion (search-backward "[[" (pos-bol) t)))
    (md-wiki-completion-at-point)))

(defun md-property-inline-setup ()
  "Install buffer-local field completion and display hooks."
  (add-hook 'pre-command-hook #'md-task-inline-before-command nil t)
  (add-hook 'post-self-insert-hook #'md-property-inline--offer nil t)
  (add-hook 'completion-at-point-functions #'md-property-completion-at-point nil t)
  (add-hook 'completion-at-point-functions #'md-tag-completion-at-point nil t)
  (add-hook 'completion-at-point-functions #'md-property-inline--complete-wiki nil t)
  (add-hook 'before-change-functions #'md-property-inline--before-change nil t)
  (add-hook 'after-change-functions #'md-property-inline--changed nil t)
  (add-hook 'post-command-hook #'md-property-inline--reveal nil t)
  (add-hook 'md-block-ids-updated-hook #'md-property-inline--visibility nil t)
  (add-hook 'md-block-ids-visibility-hook #'md-property-inline--visibility nil t)
  (add-hook 'clone-buffer-hook #'md-property-inline--detach-clone -80 t)
  (add-hook 'clone-indirect-buffer-hook #'md-property-inline--detach-clone -80 t)
  (add-hook 'change-major-mode-hook #'md-property-inline--clear nil t)
  (add-hook 'kill-buffer-hook #'md-property-inline--clear nil t)
  (md-property-inline-refresh))

(provide 'md-property-inline)
;;; md-property-inline.el ends here
