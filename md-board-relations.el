;;; md-board-relations.el --- Confirmed whiteboard relationship edits -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Part of md-board.  No change listeners on the drawing: only these
;; explicit commands may edit Markdown.  The scene stores an opaque
;; fingerprint, not a second copy of a field or an instruction to run.
;; Confirm exact edits and revalidate before changing any draft.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'md-board)
(require 'md-property)
(require 'md-property-schema)
(require 'md-property-source)
(require 'md-store-board)
(require 'md-store-map)

(declare-function excali-board-update-connection "excali-board-object"
                  (connection label token &optional reverse))
(declare-function excali-board-undo-connection "excali-board-object" (revision))
(declare-function excali-board-connection-current-p "excali-board-object" (revision))

(defun md-board--endpoint (store ref)
  "Resolve REF in STORE, checking its live source and property owner."
  (let* ((row (md-board--record store ref))
         (buffer (md-notes-source-buffer row))
         (source (with-current-buffer buffer (md-mode-source-string)))
         (object (with-temp-buffer
                   (insert source)
                   (md-property-object-at (plist-get row :position)))))
    (when (eq (plist-get object :kind) 'note)
      (setf (plist-get object :label) (plist-get row :title)))
    (unless (and (not (plist-get object :unsupported))
                 (equal (plist-get object :id) (plist-get row :id)))
      (user-error "Ambiguous or unsupported property owner"))
    (append (list :buffer buffer :object object) row)))

(defun md-board--link (from to)
  "Build a single relative file or persistent block link from FROM to TO."
  (let* ((file (plist-get from :file))
         (target (plist-get to :file))
         (id (plist-get to :id))
         (name (if id (plist-get to :label) (plist-get to :title)))
         (label (string-trim
                 (replace-regexp-in-string
                  "[][;|\\\\`<>\"[:cntrl:]]" " " (md-embed-plain-text name))))
         (relative (file-relative-name target (file-name-directory file)))
         (url (if id (concat "md-block:" id)
                (mapconcat #'url-hexify-string (split-string relative "/") "/")))
         (link (format "[%s](%s)" (if (string-empty-p label) "Note" label) url)))
    (unless (equal (md-property-link-key link file) (or id target))
      (user-error "Cannot represent the destination as a Markdown link"))
    link))

(defun md-board--check-field (schemas from key to)
  "Validate KEY and the link from FROM to TO against SCHEMAS."
  (unless (md-property-relation-key-p key)
    (user-error "Use a simple, non-reserved relationship name"))
  (when-let* ((spec (cdr (assoc key (md-property-definitions
                                     (plist-get from :object) schemas)))))
    (unless (and (memq (plist-get spec :kind) '(node nodes))
                 (md-property-target-matches-p (plist-get to :object) spec schemas))
      (user-error "Field %s does not accept this target" key))))

(defun md-board--relation-key (store owner label)
  "Read a field name for OWNER in STORE, offering a valid LABEL."
  (let* ((default (and (md-property-relation-key-p label) label))
         (specs (md-property-definitions owner (md-property-schemas store)))
         (names (append (when default (list default))
                        (cl-loop for (key . spec) in specs
                                 when (memq (plist-get spec :kind) '(node nodes))
                                 collect key)
                        (md-store-board-relation-keys store))))
    (completing-read "Relation field: " (delete-dups names)
                     #'md-property-relation-key-p nil nil nil default)))

(defun md-board--fingerprint (edge key link reverse)
  "Bind a named LINK to EDGE and KEY, swapping endpoints for REVERSE."
  (secure-hash
   'sha256
   (mapconcat #'identity
              (list md-board--space (plist-get edge :id)
                    (alist-get 'key (plist-get edge (if reverse :to :from)))
                    (alist-get 'key (plist-get edge (if reverse :from :to)))
                    key link)
              "\0")))

(defun md-board--old-link (edge from to schemas)
  "Check EDGE against the exact field in FROM pointing to TO and SCHEMAS."
  (let* ((name (plist-get edge :label))
         (fields (plist-get (plist-get from :object) :fields))
         (link (cdr (assoc name fields))))
    (unless (and link (md-property-relation-key-p name)
                 (equal (plist-get edge :token)
                        (md-board--fingerprint edge name link nil))
                 (equal (md-property-link-key link (plist-get from :file))
                        (or (plist-get to :id) (plist-get to :file))))
      (user-error "Arrow or field changed; inspect Markdown or detach the arrow"))
    (md-board--check-field schemas from name to)
    link))

(defun md-board--patch (row key value &optional rename)
  "Prepare one exact draft change in ROW for KEY, VALUE and optional RENAME."
  (pcase-let* ((object (plist-get row :object))
               (`(,start ,end ,text) (md-property-field-change object key value rename))
               (buffer (plist-get row :buffer))
               (source (with-current-buffer buffer (md-mode-source-string))))
    (list :buffer buffer :file (plist-get row :file) :digest (plist-get row :digest)
          :modtime (with-current-buffer buffer (visited-file-modtime))
          :modified (buffer-modified-p buffer) :start start
          :line (or (plist-get object :line) 1)
          :before (substring source (1- start) (1- end)) :after text)))

(defun md-board--plan (edge action name store)
  "Prepare ACTION for EDGE and NAME from the checked STORE snapshot."
  (let* ((from (md-board--endpoint store (plist-get edge :from)))
         (to (md-board--endpoint store (plist-get edge :to)))
         (schemas (md-property-schemas store))
         (label (plist-get edge :label))
         (old (unless (eq action 'create) (md-board--old-link edge from to schemas)))
         (reverse (eq action 'reverse))
         (source (if reverse to from))
         (target (if reverse from to))
         (key (unless (eq action 'remove) (if reverse label name)))
         (value (when key (if (eq action 'rename) old (md-board--link source target)))))
    (when key
      (md-board--check-field schemas source key target)
      (when (assoc key (plist-get (plist-get source :object) :fields))
        (user-error "Field %s already exists; no field was replaced" key)))
    (list :from from :to to :key key :value value :reverse reverse
          :token (when key (md-board--fingerprint edge key value reverse))
          :edits (pcase action
                   ('create (list (md-board--patch from key value)))
                   ('rename (list (md-board--patch from label value key)))
                   ('remove (list (md-board--patch from label nil)))
                   ('reverse (sort (list (md-board--patch from label nil)
                                         (md-board--patch to key value))
                                   (lambda (a b) (> (plist-get a :start)
                                                    (plist-get b :start)))))))))

(defun md-board--describe (row)
  "Identify ROW by its file, owner line and current display name."
  (format "%s:%d  %s" (file-relative-name (plist-get row :file) md-board--root)
          (or (plist-get (plist-get row :object) :line) 1)
          (truncate-string-to-width (if (plist-get row :id)
                                        (plist-get row :label) (plist-get row :title))
                                    55 nil nil "…")))

(defun md-board--preview (edits)
  "Format the exact field changes in EDITS for confirmation."
  (mapconcat
   (lambda (edit)
     (let ((before (plist-get edit :before)) (after (plist-get edit :after)))
       (concat (format "%s:%d" (file-relative-name (plist-get edit :file) md-board--root)
                       (plist-get edit :line))
               (unless (string-empty-p before)
                 (concat "\n- " (string-replace "\n" "\n- " (string-trim before "\n" "\n+"))))
               (unless (string-empty-p after)
                 (concat "\n+ " (string-replace "\n" "\n+ " (string-trim after "\n" "\n+")))))))
   edits "\n"))

;;;; One confirmed operation, possibly spanning two drafts

(defun md-board--check-patch (edit)
  "Verify that EDIT still addresses the complete original draft."
  (let ((buffer (plist-get edit :buffer)))
    (unless (and (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (and (derived-mode-p 'md-mode)
                        (not (buffer-narrowed-p))
                        (equal (visited-file-modtime) (plist-get edit :modtime))
                        (eq (buffer-modified-p) (plist-get edit :modified))
                        (eq buffer (md-notes-source-buffer edit)))))
      (user-error "Draft changed, was saved or is unavailable"))))

(defun md-board--apply-patch (edit)
  "Apply EDIT in the current draft and return its inverse."
  (let* ((start (plist-get edit :start))
         (before (plist-get edit :before))
         (after (plist-get edit :after))
         (end (+ start (length before))))
    (unless (equal before (buffer-substring-no-properties start end))
      (user-error "Field changed since preview"))
    (save-excursion
      (goto-char start)
      (unless (= start end) (delete-region start end))
      (unless (string-empty-p after) (insert after)))
    (let ((inverse (copy-sequence edit)))
      (setf (plist-get inverse :before) after
            (plist-get inverse :after) before
            (plist-get inverse :restore-modified) (plist-get edit :modified)
            (plist-get inverse :restore-digest) (plist-get edit :digest))
      inverse)))

(defun md-board--transact (edits finish)
  "Apply EDITS, reconcile the index and call FINISH with the inverse edits.
Rollback every draft if any edit, index check or board change fails.
Each affected draft also gets one ordinary Emacs undo group."
  (let ((buffers (delete-dups (mapcar (lambda (e) (plist-get e :buffer)) edits)))
        (root md-board--root)
        (undo-outer-limit nil) (undo-limit most-positive-fixnum)
        (undo-strong-limit most-positive-fixnum)
        rendered group inverse success)
    (unwind-protect
        (progn
          (mapc #'md-board--check-patch edits)
          (dolist (buffer buffers)
            (with-current-buffer buffer
              (when (bound-and-true-p md-render-view-mode)
                (md-mode-show-source)
                (push buffer rendered))
              (let ((md-block-directory root)) (md-property-check-editable))))
          (mapc #'md-board--check-patch edits)
          (dolist (buffer buffers)
            (with-current-buffer buffer
              (undo-boundary)
              (setq group (nconc (prepare-change-group) group))))
          (unwind-protect
              (progn
                (activate-change-group group)
                ;; Reverse order is essential when both owners share a file.
                (dolist (edit edits)
                  (with-current-buffer (plist-get edit :buffer)
                    (push (md-board--apply-patch edit) inverse)))
                (dolist (buffer buffers)
                  (with-current-buffer buffer (md-block-ids-refresh)))
                (dolist (edit inverse)
                  (with-current-buffer (plist-get edit :buffer)
                    (setf (plist-get edit :digest) (secure-hash 'sha256 (md-mode-source-string))
                          (plist-get edit :modified) (buffer-modified-p))))
                (let ((store (md-board--store))
                      (inhibit-quit t))
                  (funcall finish store inverse)
                  (setq success t)))
            (if success (accept-change-group group)
              (cancel-change-group group)
              (dolist (buffer buffers)
                (with-current-buffer buffer (md-block-ids-refresh)))
              ;; Do not leave a failed transaction in the live SQL overlay.
              (condition-case nil (md-board--store) (error (md-store-clear)))))
          (dolist (buffer buffers) (with-current-buffer buffer (undo-boundary))))
      (dolist (buffer rendered)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer (md-mode-render)))))))

(defun md-board--revision (ref row)
  "Remember only REF, its resolved file and the revision of ROW."
  (list ref (plist-get row :file) (plist-get row :digest)))

(defun md-board--indexed-p (store owner key target)
  "Check that STORE resolves the link inside OWNER's KEY to TARGET.
Another link elsewhere in the same file does not count."
  (when-let* ((range (assoc key (plist-get (plist-get owner :object) :ranges))))
    (cl-loop for (pos file offset) in (md-store-map-outgoing
                                      store (plist-get owner :file)
                                      (list (plist-get target :file)))
             thereis (and (<= (cadr range) pos) (< pos (nth 2 range))
                          (equal file (plist-get target :file))
                          (equal offset (when (plist-get target :id)
                                          (plist-get target :position)))))))

(defun md-board--verify-plan (edge plan store)
  "Require the actual indexed endpoints of EDGE to match PLAN in STORE."
  (let* ((from (md-board--endpoint store (plist-get edge :from)))
         (to (md-board--endpoint store (plist-get edge :to)))
         (label (plist-get edge :label))
         (key (plist-get plan :key))
         (owner (if (plist-get plan :reverse) to from))
         (target (if (plist-get plan :reverse) from to)))
    (unless (and (or (not (plist-get edge :token))
                     (not (assoc label (plist-get (plist-get from :object) :fields))))
                 (or (not key)
                     (and (equal (plist-get plan :value)
                                 (cdr (assoc key (plist-get (plist-get owner :object) :fields))))
                          (md-board--indexed-p store owner key target))))
      (user-error "Relationship did not round-trip; cancelled"))
    (list (md-board--revision (plist-get edge :from) from)
          (md-board--revision (plist-get edge :to) to))))

(defun md-board--edit-relation (action &optional name)
  "Confirm ACTION with optional NAME on a single selected arrow."
  (let* ((edge (or (md-board--connection)
                   (user-error "Select a directed arrow between two Markdown cards")))
         (md-block-directory md-board--root))
    (unless (if (eq action 'create) (not (plist-get edge :token)) (plist-get edge :token))
      (user-error "Select a %s arrow" (if (eq action 'create) "plain" "knowledge")))
    (let* ((store (md-board--store t))
           (key (or name
                    (when (memq action '(create rename))
                      (md-board--relation-key
                       store (plist-get (md-board--endpoint store (plist-get edge :from))
                                        :object)
                       (plist-get edge :label)))))
           (plan (md-board--plan edge action key store))
           (edits (plist-get plan :edits))
           (reverse (plist-get plan :reverse))
           (from (plist-get plan (if reverse :to :from)))
           (to (plist-get plan (if reverse :from :to))))
      (unless (yes-or-no-p
               (format "%s relation: %s → %s\n%s\nChange drawing and drafts without saving? "
                       (capitalize (symbol-name action))
                       (md-board--describe from) (md-board--describe to)
                       (md-board--preview edits)))
        (user-error "Relation edit cancelled"))
      (unless (and (equal edge (md-board--connection))
                   (equal plan (md-board--plan edge action key (md-board--store t))))
        (user-error "Selection or sources changed; retry"))
      (md-board--transact
       edits
       (lambda (fresh inverse)
         (let* ((owners (md-board--verify-plan edge plan fresh))
                (revision (excali-board-update-connection
                           edge (plist-get plan :key) (plist-get plan :token) reverse)))
           (setq md-board--last-relation
                 (list :revision revision :owners owners :edits inverse)))))
      (message "Relation updated.  Save the board and Markdown separately: %s"
               (mapconcat #'identity
                          (delete-dups (mapcar (lambda (edit) (buffer-name (plist-get edit :buffer)))
                                               edits))
                          ", ")))))

;;;###autoload
(defun md-board-write-relation (&optional name)
  "Promote a selected arrow to a new field NAME in its source draft."
  (interactive)
  (md-board--edit-relation 'create name))

;;;###autoload
(defun md-board-rename-relation (&optional name)
  "Rename the selected relationship to NAME in Markdown and on the board."
  (interactive)
  (md-board--edit-relation 'rename name))

;;;###autoload
(defun md-board-reverse-relation ()
  "Move the selected relationship to the other draft and swap arrowheads."
  (interactive)
  (md-board--edit-relation 'reverse))

;;;###autoload
(defun md-board-remove-relation ()
  "Remove the checked Markdown field, keeping a plain labeled arrow."
  (interactive)
  (md-board--edit-relation 'remove))

;;;###autoload
(defun md-board-detach-relation ()
  "Forget the selected arrow's association without touching Markdown."
  (interactive)
  (let ((edge (md-board--connection)))
    (unless (plist-get edge :token) (user-error "Select a knowledge arrow"))
    (unless (yes-or-no-p "Detach this arrow only and leave Markdown untouched? ")
      (user-error "Detach cancelled"))
    (excali-board-update-connection edge nil nil)
    (setq md-board--last-relation nil)
    (message "Plain arrow; Markdown unchanged")))

;;;###autoload
(defun md-board-undo-relation ()
  "Undo this board's last confirmed field edit and drawing change together.
Refuse to undo over an intervening edit, save or unavailable draft."
  (interactive)
  (let* ((record (or md-board--last-relation (user-error "No relation edit to undo")))
         (edits (plist-get record :edits))
         (md-block-directory md-board--root))
    (mapc #'md-board--check-patch edits)
    (unless (yes-or-no-p (format "%s\nUndo this relation in the board and drafts? "
                                 (md-board--preview edits)))
      (user-error "Undo cancelled"))
    (unless (and (eq record md-board--last-relation)
                 (excali-board-connection-current-p (plist-get record :revision)))
      (user-error "Board changed since the relation edit"))
    (let ((fresh (md-board--store t)))
      (dolist (owner (plist-get record :owners))
        (let ((ref (car owner)))
          (unless (equal owner (md-board--revision ref (md-board--record fresh ref)))
            (user-error "An endpoint changed since the relation edit")))))
    (md-board--transact
     edits
     (lambda (_store _inverse)
       (dolist (edit edits)
         (with-current-buffer (plist-get edit :buffer)
           (unless (equal (secure-hash 'sha256 (md-mode-source-string))
                          (plist-get edit :restore-digest))
             (user-error "Undo would change unrelated text"))))
       (excali-board-undo-connection (plist-get record :revision))
       (setq md-board--last-relation nil)))
    (dolist (edit edits)
      (with-current-buffer (plist-get edit :buffer)
        (set-buffer-modified-p (plist-get edit :restore-modified))))
    (message "Relationship edit undone; no files saved")))

(provide 'md-board-relations)
;;; md-board-relations.el ends here
