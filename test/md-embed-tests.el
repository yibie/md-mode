;;; md-embed-tests.el --- Exercise embedded Markdown references -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Real temporary notes, structural matches and asynchronous snapshots.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'md-backlinks-tests
         (when load-file-name
           (expand-file-name "md-backlinks-tests" (file-name-directory load-file-name))))

(defconst md-embed-tests--line
  (concat md-backlinks-tests--link " <!-- md-embed -->"))

(defun md-embed-tests--cards ()
  "Return the displayed strings of embedded blocks in the current buffer."
  (cl-loop for overlay in (overlays-in (point-min) (point-max))
           when (overlay-get overlay 'md-embed-id)
           collect (substring-no-properties (overlay-get overlay 'display))))

(ert-deftest md-embed-source-round-trip-and-navigation ()
  (let ((text (concat "# Journal\n\n" md-embed-tests--line "\n")))
    (md-backlinks-tests--with text
      (should (= 1 (length (md-block-backlinks "mb-11111111111111111111111111111111"))))
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (let ((undo buffer-undo-list) (kill-ring '("unchanged")))
        (md-block-backlinks-mode 1)
        (md-backlinks-tests--wait)
        (should-not (md-embed-tests--cards))
        (should (equal (buffer-string) text))
        (md-mode-render)
        (let ((cards (md-embed-tests--cards)))
          (should (= 1 (length cards)))
          (should (string-search "First" (car cards)))
          (should-not (string-search "mb-111" (car cards))))
        (should (equal (md-mode-source-string) text))
        (should-not (buffer-modified-p))
        (should (equal kill-ring '("unchanged")))
        (md-mode-show-source)
        (should (equal text (buffer-string)))
        (should (eq undo buffer-undo-list))
        (should (equal (md-block-tests--disk "links.md") text))
        (md-mode-render)
        (goto-char (point-min))
        (forward-line 2)
        (should (eq (key-binding (kbd "RET")) 'md-block-visit-embed))
        (execute-kbd-macro (kbd "RET"))
        (should (eq (current-buffer) (md-block-tests--buffer "target.md")))
        (should (looking-at-p "First"))))))

(ert-deftest md-embed-switch-and-save-never-copy-a-body ()
  (md-backlinks-tests--with md-embed-tests--line
    (switch-to-buffer (md-block-tests--buffer "links.md"))
    (let ((text (concat "# Journal\n\n" md-embed-tests--line)))
      (goto-char 1)
      (insert "# Journal\n\n")
      (md-mode-render)
      (md-block-backlinks-mode 1)
      (md-backlinks-tests--wait)
      (let ((buffer-auto-save-file-name (expand-file-name "embedded-auto")))
        (do-auto-save t t)
        (should (equal text (md-block-tests--disk "embedded-auto"))))
      (save-buffer)
      (md-backlinks-tests--wait)
      (should (string-search "First" (car (md-embed-tests--cards))))
      (should (equal text (md-block-tests--disk "links.md")))
      (should-not (string-search "First" (filter-buffer-substring 1 (point-max)))))))

(ert-deftest md-embed-literal-examples-and-ordinary-links-stay-literal ()
  (let ((line md-embed-tests--line))
    (md-backlinks-tests--with
        (format "%s\n\n```md\n%s\n```\n\n    %s\n\n`%s`\n\nText %s\n\n%s\n\n%s"
                md-backlinks-tests--link line line line line line line)
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (md-mode-render)
      (md-block-backlinks-mode 1)
      (md-backlinks-tests--wait)
      (should (= 2 (length (md-embed-tests--cards))))
      (md-block-backlinks-mode -1)
      (should-not (md-embed-tests--cards)))))

(ert-deftest md-embed-refresh-and-ambiguity ()
  (md-backlinks-tests--with md-embed-tests--line
    (switch-to-buffer (md-block-tests--buffer "links.md"))
    (md-mode-render)
    (md-block-backlinks-mode 1)
    (md-backlinks-tests--wait)
    (goto-char (point-min))
    (with-current-buffer (md-block-tests--buffer "target.md")
      (goto-char 1)
      (insert "Revised "))
    (should-error (md-block-visit-embed) :type 'user-error)
    (with-current-buffer (md-block-tests--buffer "target.md") (save-buffer))
    (md-backlinks-tests--wait)
    (should (string-search "Revised First" (car (md-embed-tests--cards))))
    (with-current-buffer (md-block-tests--buffer "target.md")
      (goto-char (point-max))
      (insert "\n" md-backlinks-tests--target))
    (md-block-refresh-backlinks)
    (md-backlinks-tests--wait)
    (should (string-search "Duplicate" (car (md-embed-tests--cards))))
    (should-error (md-block-visit-embed) :type 'user-error)
    (with-current-buffer (md-block-tests--buffer "target.md")
      (erase-buffer)
      (insert "Gone."))
    (md-block-refresh-backlinks)
    (md-backlinks-tests--wait)
    (should (string-search "Missing" (car (md-embed-tests--cards))))
    (should-error (md-block-visit-embed) :type 'user-error)))

(ert-deftest md-embed-insert-and-undo ()
  (md-backlinks-tests--with "Draft\n\n"
    (switch-to-buffer (md-block-tests--buffer "links.md"))
    (goto-char 1)
    (should-error (md-block-insert-embed) :type 'user-error)
    (goto-char (point-max))
    (let ((entry (md-block-resolve "mb-11111111111111111111111111111111")))
      (cl-letf (((symbol-function 'md-block--read-block) (lambda (&rest _) entry)))
        (undo-boundary)
        (call-interactively (key-binding (kbd "C-c b E")))
        (should (string-search "[target](md-block:mb-11111111111111111111111111111111) <!-- md-embed -->"
                               (buffer-string)))
        (should (equal "Draft\n\n" (md-block-tests--disk "links.md")))
        (undo-boundary)
        (undo)
        (should (equal "Draft\n\n" (buffer-string)))))))

(provide 'md-embed-tests)
;;; md-embed-tests.el ends here
