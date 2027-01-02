;;; md-block-move.el --- Conservative two-note block moves -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; This is not a two-file atomic filesystem operation.  A private journal
;; records complete post-draft baselines before target-first writes.  Recovery
;; only overwrites recognized versions; conflicts retain the journal.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'md-block)

(defcustom md-block-recovery-directory
  (expand-file-name "md-block-recovery" user-emacs-directory)
  "Private local directory for short-lived two-note recovery records.
Records contain full note contents.  Successful operations remove them.
No directory or record is created until a move has been confirmed."
  :type 'directory
  :group 'md-block)

(defvar md-block--last-transaction nil
  "Most recent completed two-note operation, available for dedicated undo.")

(defvar md-block--busy nil
  "Non-nil while a move, undo, or recovery command is active.")

(defvar-local md-block--pending nil
  "Recovery file owning a staged edit in this buffer, or nil.")

(defun md-block--disk (file)
  "Read FILE literally, returning base64 bytes and a version stamp.
The stamp excludes access time, which reading the file can change."
  (setq file (md-block--file file t))
  (let* ((attributes (file-attributes file 'integer))
         (stamp (prin1-to-string
                 (list (file-attribute-modification-time attributes)
                       (file-attribute-status-change-time attributes)
                       (file-attribute-size attributes)
                       (file-attribute-inode-number attributes)
                       (file-attribute-device-number attributes)
                       (file-modes file))))
         (bytes (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert-file-contents-literally file)
                  (base64-encode-string (buffer-string) t))))
    (unless (equal attributes (file-attributes file 'integer))
      ;; Reading may change only access time; compare the guarded fields.
      (let ((after (file-attributes file 'integer)))
        (unless (equal (cl-subseq attributes 5 12) (cl-subseq after 5 12))
          (user-error "File changed during read: %s" file))))
    (list :file file :bytes bytes :stamp stamp)))

(defun md-block--snapshot (buffer)
  "Capture the current disk version and source text of BUFFER."
  (with-current-buffer buffer
    (md-block--editable)
    (unless (verify-visited-file-modtime buffer)
      (user-error "External file change: %s" buffer-file-name))
    (append (md-block--disk buffer-file-name)
            (list :text (md-block--source)))))

(defun md-block--assert-disk (snapshot)
  "Reject a disk version different from SNAPSHOT."
  (let ((current (md-block--disk (plist-get snapshot :file))))
    (unless (and (equal (plist-get current :bytes) (plist-get snapshot :bytes))
                 (equal (plist-get current :stamp) (plist-get snapshot :stamp)))
      (user-error "External file change: %s" (plist-get snapshot :file)))))

(defun md-block--encoded (buffer text)
  "Return base64 bytes for TEXT using BUFFER's file coding system."
  (with-current-buffer buffer
    (base64-encode-string (encode-coding-string text buffer-file-coding-system) t)))

(defun md-block--saved-p (buffer text)
  "Check that BUFFER and its disk contain exactly TEXT, without new edits."
  (with-current-buffer buffer
    (and (not (buffer-modified-p))
         (equal text (md-block--source))
         (equal (md-block--encoded buffer text)
                (plist-get (md-block--disk buffer-file-name) :bytes)))))

(defun md-block--portable (begin end)
  "Reject unsafe cross-file links in the current source range BEGIN to END.
Use the whole document's structural context, including list parents.
Conservatively reject relative targets, local anchors, reference links,
HTML, and unrecognized bracket syntax outside protected inline spans."
  (let* ((spans (cl-loop for (start . stop) in (md-syntax-active-spans)
                         for left = (max begin start)
                         for right = (min end stop)
                         when (< left right) collect (cons left right)))
         (active (mapconcat
                  (lambda (span) (buffer-substring-no-properties
                                  (car span) (cdr span))) spans " ")))
    (unless spans
      (user-error "Cross-file block has no reliably analyzable source spans"))
    (setq active (replace-regexp-in-string
                  (concat "^[ ]*[-+*] +" md-syntax-task-box-regexp) "" active))
    (setq active (replace-regexp-in-string
                  (concat "!?\\[[^]\n]*\\](\\(?:https?://[^) \n]+"
                          "\\|mailto:[^) \n]+\\|md-block:"
                          md-block--id-regexp "\\))") "" active))
    (when (string-match-p "[][<>]" active)
      (user-error "Cross-file move has relative, anchor, reference, or unsupported link syntax"))))

(defun md-block--check-identities (begin end)
  "Verify existing identities in source range BEGIN to END in one grep pass."
  (let* ((entries (md-block--entries buffer-file-name (md-block--source)))
         (ids (cl-loop for entry in entries
                       for position = (plist-get (plist-get entry :node) :begin)
                       when (and (<= begin position) (< position end)
                                 (plist-get entry :id))
                       collect (plist-get entry :id))))
    (when ids
      (let ((counts (make-hash-table :test #'equal)))
        (dolist (document (md-block--documents ids))
          (dolist (entry (md-block--entries (car document) (cdr document)))
            (when-let* ((id (plist-get entry :id)))
              (puthash id (1+ (gethash id counts 0)) counts))))
        (dolist (id ids)
          (unless (= 1 (gethash id counts 0))
            (user-error "Missing or duplicate identity in moved block: %s" id)))))))

(defun md-block--incoming-anchors (file)
  "Reject in-scope conventional heading-anchor links to FILE.
Unlike md-block links, these targets cannot survive a heading's file move.
Reject all anchors to this note rather than guessing a heading slug."
  (dolist (document (md-block--documents '("#")))
    (with-temp-buffer
      (insert (cdr document))
      (let ((spans (md-syntax-active-spans)))
        (goto-char (point-min))
        (while (re-search-forward "](\\([^() \n]*\\)#[^() \n]*)" nil t)
          (let* ((begin (match-beginning 0))
                 (path (url-unhex-string (match-string 1)))
                 (node (md-syntax-block-at begin)))
            (when (and (md-block--active-p begin spans)
                       node (memq (plist-get node :type) '(heading paragraph item task))
                       (equal (if (string-empty-p path) (car document)
                                (expand-file-name path
                                                  (file-name-directory (car document))))
                              file))
              (user-error "Conventional heading anchor in %s would break; use md-block links"
                          (car document)))))))))

(defun md-block--landing (node position)
  "Validate landing POSITION for source NODE in the current buffer."
  (md-block--editable)
  (let* ((nodes (md-syntax-blocks))
         (type (plist-get node :type))
         (items '(item task))
         (adjacent (seq-filter
                    (lambda (item)
                      (or (= position (plist-get item :begin))
                          (= position (plist-get item :end)))) nodes))
         (containing (seq-filter
                      (lambda (item)
                        (and (memq (plist-get item :type) items)
                             (< (plist-get item :begin) position
                                (plist-get item :end)))) nodes)))
    (unless (and (<= (point-min) position (point-max))
                 (or (= position (point-max))
                     (seq-some (lambda (item) (plist-get item :safe)) adjacent))
                 (not (seq-some (lambda (item)
                                  (not (plist-get item :safe))) adjacent)))
      (user-error "Landing is not a supported block boundary"))
    (when (or containing (and (memq type items)
                              (> (plist-get node :indent) 0)))
      (unless (and (memq type items)
                   (seq-some
                    (lambda (item)
                      (and (memq (plist-get item :type) items)
                           (= (plist-get item :indent) (plist-get node :indent))))
                    adjacent))
        (user-error "Landing would change list indentation or split a container")))
    (when (and (eq type 'heading) (< position (point-max)))
      (unless (seq-some
               (lambda (item)
                 (and (eq (plist-get item :type) 'heading)
                      (= position (plist-get item :begin))
                      (<= (plist-get item :level) (plist-get node :level))))
               adjacent)
        (user-error "Heading landing would absorb an existing block; choose a peer heading or EOF")))))

(defun md-block--insert-text (source position text &optional list-boundary)
  "Insert TEXT into SOURCE at one-based POSITION with safe separators.
At LIST-BOUNDARY, preserve tight sibling list spacing."
  (let* ((before (substring source 0 (1- position)))
         (after (substring source (1- position)))
         (left (if (or (string-empty-p before) (string-suffix-p "\n\n" before)
                       (and list-boundary (string-suffix-p "\n" before)))
                   "" (if (string-suffix-p "\n" before) "\n" "\n\n")))
         (right (if (or list-boundary (string-empty-p after) (string-prefix-p "\n" after)
                        (string-suffix-p "\n\n" text))
                    "" "\n")))
    (concat before left text
            (unless (or (string-empty-p after) (string-suffix-p "\n" text)) "\n")
            right after)))

(defun md-block--plan (node target position)
  "Build a validated move plan from NODE to TARGET at POSITION."
  (md-block--editable)
  (setq position (if (markerp position) (marker-position position) position))
  (let* ((source (current-buffer))
         (current (save-excursion
                    (goto-char (plist-get node :begin))
                    (md-block--selected)))
         (begin (plist-get current :begin)) (end (plist-get current :end))
         (source-text (md-block--source))
         (target-text (with-current-buffer target (md-block--source)))
         (text (substring source-text (1- begin) (1- end)))
         (list-boundary
          (and (memq (plist-get node :type) '(item task))
               (with-current-buffer target
                 (seq-some
                  (lambda (item)
                    (and (memq (plist-get item :type) '(item task))
                         (= (plist-get node :indent) (plist-get item :indent))
                         (or (= position (plist-get item :begin))
                             (= position (plist-get item :end)))))
                  (md-syntax-blocks)))))
         (remaining (concat (substring source-text 0 (1- begin))
                            (substring source-text (1- end)))))
    (unless (equal current node) (user-error "Source block changed; select again"))
    (when (and (not (eq source target))
               (file-equal-p buffer-file-name (buffer-file-name target)))
      (user-error "Two buffers visit the same note; no move performed"))
    (with-current-buffer target (md-block--landing node position))
    (when (and (eq source target) (<= begin position end))
      (user-error "Landing is inside or immediately beside the selected block"))
    (md-block--check-identities begin end)
    (unless (eq source target)
      (md-block--portable begin end)
      (when (eq (plist-get node :type) 'heading)
        (md-block--incoming-anchors (md-block--file buffer-file-name))))
    (list :source source :target target :node current :position position
          :source-before source-text :target-before target-text :block text
          :source-after (if (eq source target)
                            (md-block--insert-text
                             remaining (if (> position end)
                                           (- position (- end begin)) position)
                             text list-boundary)
                          remaining)
          :target-after (unless (eq source target)
                          (md-block--insert-text target-text position text list-boundary)))))

(defun md-block--preview (plan saved)
  "Display PLAN, including full dirty drafts and already SAVED paths."
  (let ((buffer (get-buffer-create "*md-block move preview*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "TWO-NOTE MOVE (not a filesystem-atomic operation)\n\n")
        (dolist (side '(:source :target))
          (let ((note (plist-get plan side)))
            (insert (format "%s: %s\n" side (buffer-file-name note))
                    (if (buffer-modified-p note)
                        "WILL PRE-SAVE THE ENTIRE DRAFT, including unrelated edits.\n"
                      "No draft pre-save needed.\n"))))
        (insert (format "\nLanding: target source position %d\n"
                        (plist-get plan :position))
                "\nBlock (unchanged identity and body):\n"
                (plist-get plan :block) "\n")
        (when saved (insert "Already pre-saved: " (string-join saved ", ") "\n"))
        (dolist (side '(:source :target))
          (let ((note (plist-get plan side)))
            (when (buffer-modified-p note)
              (insert "\nENTIRE DRAFT: " (buffer-file-name note) "\n"
                      (with-current-buffer note (md-block--source)) "\n"))))
        (insert "\nResulting target source (landing context):\n"
                (plist-get plan :target-after))
        (goto-char (point-min))
        (special-mode)))
    (display-buffer buffer)
    (unless (yes-or-no-p "Confirm these two notes, whole-draft pre-saves and block landing? ")
      (user-error "Move cancelled; %s"
                  (if saved (concat "drafts already saved: " (string-join saved ", "))
                    "nothing written")))))

(defun md-block--save-buffer (guard)
  "Save the current note only after its hooks and GUARD succeed.
Emacs normally catches before-save hook errors and continues writing.  Run
these hooks once ourselves so a failure stops the operation instead."
  (let ((buffer (current-buffer)) (file buffer-file-name))
    ;; IDs added now would not be in the preview that was confirmed.
    (let ((md-block-auto-id nil))
      (run-hooks 'before-save-hook))
    (unless (and (eq buffer (current-buffer)) (equal file buffer-file-name))
      (user-error "Save hook changed the participating buffer or file"))
    (md-block--editable)
    (funcall guard)
    (let ((before-save-hook nil))
      (save-buffer))))

(defun md-block--presave (plan)
  "Confirm PLAN and pre-save only its two dirty buffers, source first.
Rebuild and reconfirm after any hook changes either draft.  Return the
fresh plan, with both full post-draft baselines available on disk."
  (let* ((source (plist-get plan :source)) (target (plist-get plan :target))
         (source-marker (with-current-buffer source
                          (copy-marker (plist-get (plist-get plan :node) :begin))))
         (target-marker (with-current-buffer target
                          (copy-marker (plist-get plan :position) t)))
         (source-disk (md-block--snapshot source))
         (target-disk (md-block--snapshot target))
         saved attempted (rounds 0) done)
    (unwind-protect
        (condition-case failure
            (progn
              (md-block--preview plan saved)
              (while (not done)
                (when (> (cl-incf rounds) 8)
                  (user-error "Save hooks keep changing drafts; move stopped"))
                (md-block--assert-disk source-disk)
                (md-block--assert-disk target-disk)
                (unless (and (equal (with-current-buffer source (md-block--source))
                                    (plist-get plan :source-before))
                             (equal (with-current-buffer target (md-block--source))
                                    (plist-get plan :target-before)))
                  (user-error "Draft changed outside the confirmed preview"))
                (let ((dirty (seq-find #'buffer-modified-p (list source target))))
                  (if (null dirty)
                      (setq done t)
                    (cl-pushnew dirty attempted)
                    (with-current-buffer dirty
                      (md-block--save-buffer
                       (lambda ()
                         (md-block--assert-disk source-disk)
                         (md-block--assert-disk target-disk))))
                    (when (buffer-modified-p dirty)
                      (user-error "Pre-save left an unsaved draft: %s"
                                  (buffer-file-name dirty)))
                    (cl-pushnew (buffer-file-name dirty) saved :test #'equal)
                    (if (eq dirty source)
                        (setq source-disk (md-block--snapshot source))
                      (setq target-disk (md-block--snapshot target)))
                    (unless (and (equal (with-current-buffer source (md-block--source))
                                        (plist-get plan :source-before))
                                 (equal (with-current-buffer target (md-block--source))
                                        (plist-get plan :target-before)))
                      (setq plan (with-current-buffer source
                                   (md-block--plan (md-syntax-block-at source-marker)
                                                   target target-marker)))
                      (md-block--preview plan saved)))))
              (dolist (buffer (list source target))
                (unless (md-block--saved-p buffer
                                           (with-current-buffer buffer (md-block--source)))
                  (user-error "Pre-save verification failed: %s"
                              (buffer-file-name buffer))))
              plan)
          ((error quit)
           (dolist (buffer attempted)
             (when (condition-case nil
                       (md-block--saved-p buffer
                                          (with-current-buffer buffer (md-block--source)))
                     (error nil))
               (cl-pushnew (buffer-file-name buffer) saved :test #'equal)))
           (user-error "Pre-save stopped: %s; saved: %s; unsaved: %s"
                       (error-message-string failure)
                       (if saved (string-join (reverse saved) ", ") "none")
                       (string-join
                        (mapcar #'buffer-file-name
                                (seq-filter #'buffer-modified-p (list source target)))
                        ", "))))
      (set-marker source-marker nil)
      (set-marker target-marker nil))))

(defun md-block--private-directory ()
  "Validate and, when needed, create the private recovery directory."
  (let ((directory (expand-file-name md-block-recovery-directory)))
    (when (or (file-remote-p directory) (file-symlink-p directory))
      (user-error "Recovery directory is remote or symbolic"))
    (unless (file-exists-p directory)
      (make-directory directory t)
      (set-file-modes directory #o700))
    (unless (and (file-directory-p directory)
                 (= (user-uid) (file-attribute-user-id (file-attributes directory 'integer)))
                 (= 0 (logand #o077 (file-modes directory))))
      (user-error "Recovery directory is not private and owned by this user"))
    (file-name-as-directory directory)))

(defun md-block--journal-write (record file)
  "Write RECORD privately to FILE through a same-directory temporary file."
  (let* ((directory (md-block--private-directory))
         (temporary (make-temp-file (expand-file-name ".record-" directory))))
    (unwind-protect
        (progn
          (set-file-modes temporary #o600)
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region (json-serialize record) nil temporary nil 'silent))
          (rename-file temporary file t))
      (when (file-exists-p temporary) (delete-file temporary)))))

(defun md-block--journals ()
  "List pending recovery records without creating their directory."
  (when (file-exists-p md-block-recovery-directory)
    (directory-files (md-block--private-directory) t "\\.json\\'")))

(defun md-block--undo-barrier (&rest _ignored)
  "Reject single-buffer undo across a two-note transaction."
  (user-error "Two-note move: use md-block-undo-move, not single-buffer undo"))

(defun md-block--replace (buffer text)
  "Replace BUFFER with TEXT without recording a one-sided undo operation."
  (with-current-buffer buffer
    (let ((buffer-undo-list t))
      (save-restriction
        (widen)
        (erase-buffer)
        (insert text)))))

(defun md-block--after-snapshot (buffer text)
  "Construct the expected saved snapshot of BUFFER with TEXT."
  (list :file (buffer-file-name buffer) :text text
        :bytes (md-block--encoded buffer text) :stamp ""))

(defun md-block--write-bytes (snapshot current &optional protected)
  "Restore SNAPSHOT only while disk still matches verified CURRENT.
Recheck optional PROTECTED, the other note's version, after staging and
before the rename so its remaining copy is not discarded after a conflict.
Return the verified written disk snapshot.  Use a temporary sibling and
one-file rename; no two-file atomicity exists."
  (let* ((file (plist-get snapshot :file))
         (temporary (make-temp-file (expand-file-name ".md-block-restore-"
                                                      (file-name-directory file)))))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'no-conversion))
            (write-region (base64-decode-string (plist-get snapshot :bytes))
                          nil temporary nil 'silent))
          (set-file-modes temporary (file-modes file))
          (md-block--assert-disk current)
          (when protected (md-block--assert-disk protected))
          (rename-file temporary file t)
          (let ((written (md-block--disk file)))
            (unless (equal (plist-get written :bytes) (plist-get snapshot :bytes))
              (user-error "Recovery write verification failed: %s" file))
            (md-block--assert-disk written)
            written))
      (when (file-exists-p temporary) (delete-file temporary)))))

(defun md-block--recoverable (before after journal)
  "Check BEFORE and AFTER against disk and buffers owned by JOURNAL.
Return the observed disk snapshot, or refuse unknown versions."
  (let* ((file (plist-get before :file))
         (disk (md-block--disk file))
         (known (cond
                 ((equal (plist-get disk :bytes) (plist-get before :bytes)) before)
                 ((equal (plist-get disk :bytes) (plist-get after :bytes)) after))))
    (unless (and known
                 (or (equal (plist-get known :stamp) "")
                     (equal (plist-get known :stamp) (plist-get disk :stamp))))
      (user-error "Recovery conflict on disk: %s" file))
    (when-let* ((buffer (find-buffer-visiting file)))
      (with-current-buffer buffer
        (md-block--editable)
        (unless (and (or (not (buffer-modified-p)) (equal md-block--pending journal))
                     (member (md-block--source)
                             (list (plist-get before :text) (plist-get after :text))))
          (user-error "Recovery conflict in live draft: %s" file))))
    disk))

(defun md-block--restore-record (record journal)
  "Restore RECORD's two baselines from JOURNAL, refusing conflicting edits."
  (let* ((before-source (plist-get record :before-source))
         (before-target (plist-get record :before-target))
         (source-disk (md-block--recoverable before-source
                                             (plist-get record :after-source) journal))
         (target-disk (md-block--recoverable before-target
                                             (plist-get record :after-target) journal)))
    ;; Restore the source first, so a further interruption cannot lose a block.
    (dolist (before (list before-source before-target))
      ;; Do not remove the remaining copy unless both observed versions still
      ;; match.  Also catch live edits made since the initial recovery check.
      (md-block--assert-disk source-disk)
      (md-block--assert-disk target-disk)
      (md-block--recoverable before-source (plist-get record :after-source) journal)
      (md-block--recoverable before-target (plist-get record :after-target) journal)
      (let ((disk (if (eq before before-source) source-disk target-disk)))
        (unless (equal (plist-get before :bytes) (plist-get disk :bytes))
          (setf (plist-get before :stamp) "")
          (md-block--journal-write record journal)
          (md-block--assert-disk source-disk)
          (md-block--assert-disk target-disk)
          (setq disk (md-block--write-bytes
                      before disk
                      (if (eq before before-source) target-disk source-disk)))
          ;; Verify again after the write boundary; never adopt an unchecked
          ;; stamp, even if a wrapper or external writer intervened there.
          (unless (equal (plist-get disk :bytes) (plist-get before :bytes))
            (user-error "Recovery returned an unverified written version"))
          (md-block--assert-disk disk)
          (setf (plist-get before :stamp) (plist-get disk :stamp))
          (md-block--journal-write record journal))
        (if (eq before before-source)
            (setq source-disk disk)
          (setq target-disk disk)))
      (md-block--assert-disk source-disk)
      (md-block--assert-disk target-disk)
      (when-let* ((buffer (find-buffer-visiting (plist-get before :file))))
        (with-current-buffer buffer (set-visited-file-modtime))
        (md-block--replace buffer (plist-get before :text))
        (with-current-buffer buffer
          (set-visited-file-modtime)
          (set-buffer-modified-p nil)
          (setq md-block--pending nil buffer-undo-list nil))))
    ;; Keep the complete baselines in the journal if either restored note
    ;; changed.  This is not a filesystem CAS: a last-check/write race remains.
    (md-block--assert-disk source-disk)
    (md-block--assert-disk target-disk)
    (md-block--recoverable before-source before-source journal)
    (md-block--recoverable before-target before-target journal)
    (delete-file journal)))

(defun md-block--execute (record source target)
  "Execute target-first RECORD using SOURCE and TARGET buffers."
  (let* ((journal (make-temp-file (expand-file-name "move-" (md-block--private-directory))
                                  nil ".json"))
         (source-undo (buffer-local-value 'buffer-undo-list source))
         (target-undo (buffer-local-value 'buffer-undo-list target)))
    (condition-case failure
        (md-block--journal-write record journal)
      (error
       (delete-file journal)
       (signal (car failure) (cdr failure))))
    (condition-case failure
        (progn
          (dolist (side '((:target :before-target :after-target)
                          (:source :before-source :after-source)))
            (pcase-let* ((`(,role ,before-key ,after-key) side)
                         (buffer (if (eq role :target) target source))
                         (before (plist-get record before-key))
                         (after (plist-get record after-key)))
              (md-block--assert-disk before)
              (unless (equal (with-current-buffer buffer (md-block--source))
                             (plist-get before :text))
                (user-error "Draft changed before transaction write"))
              (with-current-buffer buffer
                (setq md-block--pending journal
                      buffer-undo-list (list nil '(apply md-block--undo-barrier))))
              (md-block--replace buffer (plist-get after :text))
              (with-current-buffer buffer
                (md-block--save-buffer
                 (lambda ()
                   (md-block--assert-disk before)
                   (md-block--assert-disk
                    (plist-get record (if (eq role :target)
                                          :before-source :after-target)))
                   (unless (equal (md-block--source) (plist-get after :text))
                     (user-error "Save hook changed the planned move")))))
              (unless (md-block--saved-p buffer (plist-get after :text))
                (user-error "Save hook or write changed the planned %s" role))
              (setf (plist-get record after-key) (md-block--snapshot buffer))
              (md-block--journal-write record journal)))
          ;; Recheck both; the source's save hook may have changed the target.
          (md-block--assert-disk (plist-get record :after-source))
          (md-block--assert-disk (plist-get record :after-target))
          (dolist (buffer (list source target))
            (unless (md-block--saved-p buffer
                                       (plist-get (plist-get record
                                                             (if (eq buffer source)
                                                                 :after-source :after-target))
                                                  :text))
              (user-error "Post-save draft changed")))
          (delete-file journal)
          (dolist (buffer (list source target))
            (with-current-buffer buffer (setq md-block--pending nil)))
          (list :record record :source source :target target
                :source-tick (with-current-buffer source (buffer-chars-modified-tick))
                :target-tick (with-current-buffer target (buffer-chars-modified-tick))
                :source-undo source-undo :target-undo target-undo))
      ((error quit)
       (let ((restored
              (condition-case recovery-failure
                  (progn (md-block--restore-record record journal) t)
                ((error quit)
                 (message "Recovery retained at %s: %s" journal
                          (error-message-string recovery-failure)) nil))))
         (when restored
           (with-current-buffer source (setq buffer-undo-list source-undo))
           (with-current-buffer target (setq buffer-undo-list target-undo)))
         (user-error "Move failed: %s; %s"
                     (error-message-string failure)
                     (if restored "both post-draft baselines restored"
                       (concat "conflict; recovery retained at " journal))))))))

;;;###autoload
(defun md-block-move (node target position)
  "Move current source NODE into TARGET buffer at boundary POSITION.
Same-note edits use normal undo and do not save.  Cross-note moves preview
and pre-save dirty drafts, then journal and save target before source."
  (when md-block--busy (user-error "A block transaction is already active"))
  (let* ((md-block--busy t)
         (plan (md-block--plan node target position)))
    (if (eq (current-buffer) target)
        (atomic-change-group
          (erase-buffer)
          (insert (plist-get plan :source-after)))
      (when (md-block--journals)
        (user-error "Pending recovery exists; run md-block-recover first"))
      (setq plan (md-block--presave plan))
      (let* ((source (plist-get plan :source))
             (record (list :version 1 :root (md-block--root)
                           :before-source (md-block--snapshot source)
                           :before-target (md-block--snapshot target)
                           :after-source (md-block--after-snapshot
                                          source (plist-get plan :source-after))
                           :after-target (md-block--after-snapshot
                                          target (plist-get plan :target-after)))))
        (setq md-block--last-transaction (md-block--execute record source target))
        (message "Moved block; both notes saved; dedicated two-note undo available")))))

;;;###autoload
(defun md-block-move-to ()
  "Move the block at point before or after a chosen source block."
  (interactive)
  (let* ((source (current-buffer))
         (node (md-block--selected))
         (entry (md-block--read-block "Landing block: " t))
         (target (md-block--visit entry))
         (placement (completing-read "Place selected block: " '("before" "after") nil t))
         (landing (plist-get entry :node))
         (position (plist-get landing
                              (if (equal placement "before") :begin :end))))
    (when (and (memq (plist-get node :type) '(item task))
               (> (plist-get node :indent) 0)
               (not (and (memq (plist-get landing :type) '(item task))
                         (= (plist-get node :indent) (plist-get landing :indent)))))
      (user-error "Nested items need a sibling landing with unchanged indentation"))
    (with-current-buffer source (md-block-move node target position))))

;;;###autoload
(defun md-block-undo-move ()
  "Restore both notes to the last move's post-draft baselines.
Reject new edits, external changes, closed buffers and pending recovery."
  (interactive)
  (when md-block--busy (user-error "A block transaction is already active"))
  (unless md-block--last-transaction (user-error "No two-note move to undo"))
  (when (md-block--journals) (user-error "Pending recovery blocks undo"))
  (let* ((md-block--busy t) (last md-block--last-transaction)
         (record (plist-get last :record))
         (source (plist-get last :source)) (target (plist-get last :target)))
    (dolist (side '((:source :source-tick :after-source)
                    (:target :target-tick :after-target)))
      (pcase-let* ((`(,role ,tick ,after) side) (buffer (plist-get last role)))
        (unless (and (buffer-live-p buffer)
                     (= (with-current-buffer buffer (buffer-chars-modified-tick))
                        (plist-get last tick))
                     (md-block--saved-p buffer (plist-get (plist-get record after) :text)))
          (user-error "New edits or a closed buffer block two-note undo"))
        (md-block--assert-disk (plist-get record after))))
    (unless (yes-or-no-p (format "Restore post-draft versions of %s and %s? "
                                 (buffer-file-name source) (buffer-file-name target)))
      (user-error "Undo cancelled; nothing written"))
    (let ((undo-record
           (list :version 1 :root (md-block--root)
                 :before-source (plist-get record :after-source)
                 :before-target (plist-get record :after-target)
                 :after-source (plist-put (copy-sequence (plist-get record :before-source))
                                          :stamp "")
                 :after-target (plist-put (copy-sequence (plist-get record :before-target))
                                          :stamp ""))))
      (md-block--execute undo-record source target)
      (with-current-buffer source
        (setq buffer-undo-list (plist-get last :source-undo)))
      (with-current-buffer target
        (setq buffer-undo-list (plist-get last :target-undo)))
      (setq md-block--last-transaction nil))))

;;;###autoload
(defun md-block-recover ()
  "Inspect and recover an interrupted move from its private local journal.
Only recognized disk and buffer versions can be restored.  A conflict
retains the record and never overwrites external or unsaved changes."
  (interactive)
  (when md-block--busy (user-error "A block transaction is already active"))
  (let* ((md-block--busy t) (files (md-block--journals)))
    (unless files (user-error "No pending block recovery"))
    (let* ((file (completing-read "Recovery record: " files nil t))
           (record (with-temp-buffer
                     (insert-file-contents file)
                     (json-parse-buffer :object-type 'plist)))
           (source (plist-get record :before-source))
           (target (plist-get record :before-target)))
      (unless (and (= (or (plist-get record :version) 0) 1)
                   (equal (plist-get record :root) (md-block--root))
                   (not (equal (plist-get source :file) (plist-get target :file))))
        (user-error "Unsupported recovery record or different configured root"))
      (md-block--recoverable source (plist-get record :after-source) file)
      (md-block--recoverable target (plist-get record :after-target) file)
      (unless (yes-or-no-p (format "Restore post-draft baselines for %s and %s? "
                                   (plist-get source :file) (plist-get target :file)))
        (user-error "Recovery cancelled; record retained"))
      (md-block--restore-record record file)
      (setq md-block--last-transaction nil)
      (message "Both post-draft versions restored; recovery record removed"))))

(provide 'md-block-move)
;;; md-block-move.el ends here
