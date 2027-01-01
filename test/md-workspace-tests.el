;;; md-workspace-tests.el --- Check local Markdown workflows -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; All directories and notes in this suite are disposable.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'md-embed-tests
         (when load-file-name
           (expand-file-name "md-embed-tests" (file-name-directory load-file-name))))
(require 'md-notes)

(ert-deftest md-workspace-switch-search-and-check-stale-offset ()
  (md-backlinks-tests--with "Beginning\n"
    (let ((create-lockfiles t))
      (with-current-buffer (md-block-tests--buffer "links.md")
        (goto-char (point-max))
        (insert "中文 Unpublished.\n")
        (md-mode-render))
      (should (= 2 (length (md-notes--paths))))
      (let ((hits (md-notes--search "unpublished")))
        (should (= 1 (length hits)))
        (should (= 2 (plist-get (car hits) :line)))
        (should (equal "Beginning\n" (md-block-tests--disk "links.md"))))
      (md-notes-search "中文")
      (let ((results (current-buffer)))
        (unwind-protect
            (progn
              (should (button-at (point)))
              (with-current-buffer (md-block-tests--buffer "links.md")
                (should md-mode--rendered-p)
                (md-mode-show-source)
                (insert "changed"))
              (should-error (push-button) :type 'user-error)
              (md-notes-refresh)
              (push-button)
              (should (looking-at-p "中文")))
          (kill-buffer results))))))

(ert-deftest md-workspace-graph-resolves-only-active-unique-edges ()
  (let ((link md-backlinks-tests--link))
    (md-backlinks-tests--with
        (format "%s\n\n%s\n\n[page](target.md)\n\n![img](target.md)\n\n\`%s\`\n\n~~~\n%s\n~~~\n\n[bad](../elsewhere.md)"
                link md-embed-tests--line link link)
      (let ((net (md-notes--network)))
        (should (= 3 (length (plist-get net :edges))))
        (should (= 1 (plist-get net :unresolved)))
        (should (= 3 (length (car (md-notes--related buffer-file-name))))))
      (with-current-buffer (md-block-tests--buffer "links.md")
        (goto-char (point-max))
        (insert "\n\n" md-backlinks-tests--target))
      (let ((net (md-notes--network)))
        (should (= 1 (length (plist-get net :edges))))
        (should (= 3 (plist-get net :unresolved)))))))

(ert-deftest md-workspace-command-menu-does-not-hijack-slash ()
  (md-backlinks-tests--with "Note\n"
    (should (eq (key-binding (kbd "C-c /")) 'md-notes-command-menu))
    (should (eq (key-binding "/") 'self-insert-command))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _)
                 (car (rassq 'md-block-mark choices)))))
      (md-notes-command-menu))
    (should (= 1 (region-beginning)))
    (should (> (region-end) 5))))

(ert-deftest md-workspace-leaves-out-hidden-and-symbolic-notes ()
  (md-block-tests--notes '(("a.md" . "# A\n\n[[b]] [[gone]] [[link]]\n"))
    (let ((outside (make-temp-file (expand-file-name "../elsewhere-") t)))
      (unwind-protect
          (progn
            (dolist (name '("sub/b.md" ".trash/gone.md" "sub/.hidden.md"
                            ".obsidian/plugins/x/README.md"))
              (make-directory (file-name-directory (expand-file-name name)) t)
              (write-region "# Gone\n\n[[a]]\n" nil (expand-file-name name)
                            nil 'silent))
            (write-region "# Out\n" nil (expand-file-name "out.md" outside)
                          nil 'silent)
            (make-symbolic-link (expand-file-name "sub/b.md")
                                (expand-file-name "link.md"))
            (make-symbolic-link outside (expand-file-name "linked"))
            (should (equal (mapcar #'car (md-notes--paths))
                           '("a.md" "sub/b.md")))
            (let ((store (md-store-sync t)))
              ;; Only the visible note counts as linking to a.md.
              (should (equal (md-store-query
                              store (list 'links-to (expand-file-name "a.md")))
                             (list (expand-file-name "sub/b.md"))))
              ;; Only the two names without a visible note stay unresolved.
              (should (= 2 (plist-get (md-store-network store) :unresolved))))
            ;; Opening such a file does not add it or break the index.
            (dolist (name '(".trash/gone.md" "link.md"))
              (push (find-file-noselect (expand-file-name name)) buffers))
            (should (equal (mapcar #'car (md-notes--paths))
                           '("a.md" "sub/b.md")))
            (md-store-sync t)
            (with-current-buffer (car buffers)
              (should-error (md-notes-references) :type 'user-error)))
        (delete-directory outside t)))))

(ert-deftest md-workspace-new-note-is-an-unsaved-draft ()
  (md-backlinks-tests--with "Note\n"
    (dolist (bad '("../escape" "sub/note" ".hidden" "links" "/tmp/test"))
      (should-error (md-notes-new bad) :type 'user-error))
    (md-notes-new "清晨")
    (should (equal (buffer-string) "# 清晨\n\n"))
    (should-not (file-exists-p buffer-file-name))
    (should (assoc "清晨.md" (md-notes--paths)))
    (md-notes-set-property "status" "draft")
    (should (string-search "status: \"draft\"" (buffer-string)))
    (should-not (file-exists-p buffer-file-name))
    (should (= 1 (length (md-notes--search "清晨"))))))

(require 'md-embed-edit)

(defmacro md-workspace-tests--edit (&rest body)
  "Open one supported embed and run BODY inside its draft."
  (declare (indent 0) (debug body))
  `(md-backlinks-tests--with md-embed-tests--line
     (let ((source (current-buffer))
           (host (md-block-tests--buffer "links.md")))
       (switch-to-buffer host)
       (md-mode-render)
       (md-block-backlinks-mode 1)
       (md-backlinks-tests--wait)
       (goto-char 1)
       (md-block-edit-embed)
       (let ((draft (current-buffer)))
         (unwind-protect
             (progn ,@body)
           (when (buffer-live-p draft) (kill-buffer draft)))))))

(ert-deftest md-workspace-edit-preview-apply-and-undo ()
  (md-workspace-tests--edit
    (should-not buffer-file-name)
    (should (equal "First" (buffer-string)))
    (cl-letf (((symbol-function 'md-block--files)
               (lambda (&rest _) (ert-fail "Draft edit scanned notes"))))
      (insert "New\n")
      (should (string-search "New" (overlay-get md-embed-edit--preview 'display))))
    (should (equal (with-current-buffer source (md-mode-source-string))
                   md-backlinks-tests--target))
    (md-embed-edit-apply)
    (should (eq (current-buffer) host))
    (md-backlinks-tests--wait)
    (should (string-search "New\n" (car (md-embed-tests--cards))))
    (should (equal (md-mode-source-string) md-embed-tests--line))
    (should-not (buffer-modified-p))
    (should (equal (md-block-tests--disk "target.md") md-backlinks-tests--target))
    (with-current-buffer source
      (should (buffer-modified-p))
      (should (string-prefix-p "New <!-- md-block:" (buffer-string)))
      (should (string-search "-->\nFirst\n" (buffer-string))))
    (md-block-undo-embed-edit)
    (md-backlinks-tests--wait)
    (should (equal md-backlinks-tests--target
                   (with-current-buffer source (md-mode-source-string))))
    (should-error (md-block-undo-embed-edit) :type 'user-error)))

(ert-deftest md-workspace-edit-conflict-preserves-both-drafts ()
  (md-workspace-tests--edit
    (insert "Mine ")
    (with-current-buffer source (goto-char 1) (insert "Other "))
    (should-error (md-embed-edit-apply) :type 'user-error)
    (should (equal (buffer-string) "Mine First"))
    (md-embed-edit-cancel)
    (should (eq (current-buffer) host))
    (should-not (buffer-live-p draft))
    (should (equal (with-current-buffer source (buffer-string))
                   (concat "Other " md-backlinks-tests--target)))))

(ert-deftest md-workspace-edit-refuses-structure-and-unsafe-undo ()
  (md-workspace-tests--edit
    (insert "# ")
    (should-error (md-embed-edit-apply) :type 'user-error)
    (erase-buffer)
    (insert "Revised")
    (md-embed-edit-apply)
    (with-current-buffer source (goto-char 1) (insert "Recent "))
    (should-error (md-block-undo-embed-edit) :type 'user-error)
    (should (with-current-buffer source (string-prefix-p "Recent Revised" (buffer-string))))))

(require 'md-database)

(ert-deftest md-workspace-property-round-trip-keeps-source ()
  (md-backlinks-tests--with "Ref\n"
    (md-notes-set-property "状态" "草稿: #1")
    (should (equal "草稿: #1" (cdr (assoc "状态" (plist-get (md-database--front) :fields)))))
    (md-notes-set-property "rating" "10")
    (md-notes-set-property "状态" "已发布")
    (md-notes-set-property "rating" nil)
    (should (equal (buffer-string)
                   (concat "---\n状态: \"已发布\"\n---\n\n" md-backlinks-tests--target)))
    (should (equal (md-block-tests--disk "target.md") md-backlinks-tests--target))
    (should (= 2 (length (md-syntax-block-ids))))
    (should-error (md-notes-set-property "key: bad" "x") :type 'user-error)
    (should-error (md-notes-set-property "key" "value\nmore") :type 'user-error)
    (md-mode-render)
    (md-notes-set-property "rating" "3")
    (should md-mode--rendered-p)
    (should (string-search "rating: \"3\"" (md-mode-source-string)))))

(ert-deftest md-workspace-property-rejects-unsafe-yaml ()
  (dolist (text '("---\nname: one\nname: two\n---\n"
                  "---\nfield: [one, [two]]\n---\n"
                  "---\nfield: |\n  content\n---\n"
                  "---\nfield: \"x\" # comment\n---\n"
                  "---\nfield: x # comment\n---\n"
                  "---\nfield: x\n"))
    (md-backlinks-tests--with text
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (should-error (md-notes-set-property "field" "overwritten") :type 'user-error)
      (should (equal text (buffer-string)))
      (should-not (buffer-modified-p)))))

(ert-deftest md-workspace-database-sort-filter-edit-and-stale-row ()
  (md-backlinks-tests--with "---\nscore: 10\nstatus: open\n---\n# New\n"
    (md-notes-set-property "score" "2")
    (md-notes-set-property "status" "closed")
    (md-notes-database)
    (let ((db (current-buffer)))
      (unwind-protect
          (progn
            (should (= 2 (length tabulated-list-entries)))
            (cl-letf (((symbol-function 'md-block--documents)
                       (lambda (&rest _) (ert-fail "Sort or filter rescanned notes"))))
              (md-database-sort "·score")
              (goto-char 1)
              (should (equal "target.md" (file-name-nondirectory (tabulated-list-get-id))))
              (md-database-sort "·score")
              (goto-char 1)
              (should (equal "links.md" (file-name-nondirectory (tabulated-list-get-id))))
              (md-database-filter "·status" "Open")
              (should (= 1 (length tabulated-list-entries))))
            (cl-letf (((symbol-function 'md-database--prompt)
                       (lambda (_remove) '("status" "done"))))
              (md-database-edit nil))
            (should-not tabulated-list-entries)
            (md-database-clear-filter)
            (goto-char 1)
            (with-current-buffer (md-block-tests--buffer "links.md")
              (should (string-search "status: \"done\"" (buffer-string)))
              (goto-char (point-max))
              (insert "Changed"))
            (should-error (md-database-edit nil) :type 'user-error))
        (kill-buffer db)))))

(require 'md-graph)

(ert-deftest md-workspace-graph-focus-back-and-open-without-rescan ()
  (md-backlinks-tests--with
      (concat "Read " md-backlinks-tests--link " twice " md-backlinks-tests--link)
    (let* ((source buffer-file-name)
           (sender (expand-file-name "links.md")))
      (md-notes-graph)
      (let ((graph (current-buffer)))
        (unwind-protect
            (progn
              (let ((rows (plist-get md-graph--model :rows)))
                (should (= 1 (length rows)))
                (should (equal sender (plist-get (car rows) :file)))
                (should (= 2 (plist-get (car rows) :in)))
                (should (zerop (plist-get (car rows) :out))))
              (should-not (buffer-modified-p))
              (cl-letf (((symbol-function 'md-notes--network)
                         (lambda () (ert-fail "Focus rescanned notes"))))
                (forward-button 1)
                (push-button)
                (should (equal md-graph--focus sender))
                (md-graph-back)
                (should (equal md-graph--focus source))
                (forward-button 1)
                (md-graph-open)
                (should (equal buffer-file-name sender))))
          (kill-buffer graph))))))

(ert-deftest md-workspace-file-links-escape-examples-and-scope ()
  (md-block-tests--notes
      '(("中文.md" . "# Target\n")
        ("a.md" . "[ok](%E4%B8%AD%E6%96%87.md#title)\n\n[remote](https://site/中文.md)\n\n\`[skip](中文.md)\`\n\n<!-- [ignore](中文.md) -->\n\n![img](中文.md)\n\n[missing](../中文.md)"))
    (let ((net (md-notes--network)))
      (should (= (length (plist-get net :edges)) 1))
      (should (= (plist-get net :unresolved) 1))
      (should (equal (plist-get (car (plist-get net :edges)) :to)
                     (expand-file-name "中文.md"))))))

(ert-deftest md-workspace-end-to-end-from-property-to-embed-to-navigation ()
  (md-backlinks-tests--with "# Journal\n\n"
    (let ((create-lockfiles t)
          (target (current-buffer))
          (host (md-block-tests--buffer "links.md"))
          (id "mb-11111111111111111111111111111111"))
      (md-notes-set-property "status" "reading")
      (let ((entry (md-block-resolve id)))
        (switch-to-buffer host)
        (goto-char (point-max))
        (cl-letf (((symbol-function 'md-block--read-block) (lambda (&rest _) entry)))
          (md-block-insert-embed)))
      (md-block-backlinks-mode 1)
      (md-backlinks-tests--wait)
      (md-mode-render)
      (goto-char 1)
      (forward-line 2)
      (should (string-search "First" (car (md-embed-tests--cards))))
      (md-block-edit-embed)
      (insert "Edited ")
      (md-embed-edit-apply)
      (md-backlinks-tests--wait)
      (should (string-search "Edited First" (car (md-embed-tests--cards))))
      (should-not (string-search "Edited First" (md-mode-source-string)))
      (should (= 1 (length (md-block-backlinks id))))
      (should (= 1 (length (md-notes--search "Edited First"))))
      (should (= 1 (length (plist-get (md-notes--network) :edges))))
      (md-notes-references)
      (let ((results (current-buffer)))
        (unwind-protect
            (progn
              (push-button)
              (should (eq target (current-buffer)))
              (should (looking-at-p "Edited First")))
          (kill-buffer results)))
      (should (equal (md-block-tests--disk "target.md") md-backlinks-tests--target))
      (should (equal (md-block-tests--disk "links.md") "# Journal\n\n"))
      (switch-to-buffer host)
      (md-block-undo-embed-edit)
      (should (string-search "status: \"reading\""
                             (with-current-buffer target (md-mode-source-string))))
      (with-current-buffer target (set-buffer-modified-p nil))
      (set-buffer-modified-p nil))))

(ert-deftest md-workspace-rendered-source-and-duplicate-conflict ()
  (md-workspace-tests--edit
    (with-current-buffer source (md-mode-render))
    (goto-char (point-max))
    (insert " from draft")
    (let ((coding-system-for-write 'utf-8-unix))
      (write-region md-backlinks-tests--target nil (expand-file-name "other.md") nil 'silent))
    (should-error (md-embed-edit-apply) :type 'user-error)
    (should (equal (buffer-string) "First from draft"))
    (delete-file (expand-file-name "other.md"))
    (md-embed-edit-apply)
    (with-current-buffer source
      (should md-mode--rendered-p)
      (should (string-prefix-p "First from draft" (md-mode-source-string))))
    (should (eq host (current-buffer)))
    (md-block-undo-embed-edit)
    (should (equal md-backlinks-tests--target (with-current-buffer source (md-mode-source-string))))))

(ert-deftest md-workspace-preserve-unrelated-buffer ()
  (let ((unrelated (generate-new-buffer "workspace personal text")))
    (unwind-protect
        (let ((view (md-notes--view-buffer (buffer-name unrelated) 'md-graph-mode)))
          (unwind-protect
              (should-not (eq unrelated view))
            (kill-buffer view)))
      (kill-buffer unrelated))))

(ert-deftest md-workspace-disable-detaches-preview-not-draft ()
  (md-workspace-tests--edit
    (insert "Local ")
    (with-current-buffer host (md-block-backlinks-mode -1))
    (should-not (overlay-buffer md-embed-edit--preview))
    (should (equal "Local First" (buffer-string)))
    (should-not (buffer-modified-p source))
    (md-embed-edit-cancel)
    (should (eq host (current-buffer)))))

(ert-deftest md-workspace-no-automatic-scan-on-ordinary-commands ()
  (md-backlinks-tests--with "Ordinary text"
    (cl-letf (((symbol-function 'md-block--files)
               (lambda (&rest _) (ert-fail "Unexpected directory scan"))))
      (goto-char 3)
      (execute-kbd-macro "ab")
      (md-mode-render)
      (md-mode-show-source)
      (should-not (bound-and-true-p md-block-backlinks-mode)))))

(provide 'md-workspace-tests)
;;; md-workspace-tests.el ends here
