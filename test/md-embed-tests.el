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
           collect (substring-no-properties (overlay-get overlay 'after-string))))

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
        (call-interactively #'md-block-insert-embed)
        (should (string-search "[target](md-block:mb-11111111111111111111111111111111) <!-- md-embed -->"
                               (buffer-string)))
        (should (equal "Draft\n\n" (md-block-tests--disk "links.md")))
        (undo-boundary)
        (undo)
        (should (equal "Draft\n\n" (buffer-string)))))))

(defconst md-embed-tests--parent
  (concat "- Parent **bold** <!-- md-block:mb-33333333333333333333333333333333 -->\n"
          "  - Child one\n"
          "  - Child two\n"
          "    - Deep\n\n"
          "After the list.\n"))

(defconst md-embed-tests--parent-link
  "[parent](md-block:mb-33333333333333333333333333333333)")

(ert-deftest md-embed-shows-a-parent-with-its-children-rendered ()
  (md-block-tests--notes
      (list (cons "target.md" md-embed-tests--parent)
            (cons "links.md" (concat md-embed-tests--parent-link
                                     " <!-- md-embed -->\n")))
    (save-window-excursion
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (md-mode-render)
      (md-block-backlinks-mode 1)
      (md-backlinks-tests--wait)
      (let* ((overlay (cl-find-if (lambda (o) (overlay-get o 'md-embed-id))
                                  (overlays-in (point-min) (point-max))))
             (card (overlay-get overlay 'after-string))
             (text (substring-no-properties card)))
        (should (string-match-p "Parent bold" text))
        (should (string-match-p "Child one" text))
        (should (string-match-p "Deep" text))
        (should-not (string-match-p "After the list\\|mb-333\\|\\*\\*" text))
        ;; The written marker of a child is shown as a bullet, and the
        ;; gap after it is moved right of the rule.
        (let ((child (string-search "- Child one" text)))
          (should child)
          (should (stringp (get-text-property child 'display card)))
          (should (equal (get-text-property (1+ child) 'display card)
                         '(space :align-to (9 . width)))))
        (should (equal (overlay-get overlay 'display) ""))
        (should-not (string-search "Child"
                                   (filter-buffer-substring 1 (point-max))))))))

(ert-deftest md-embed-shows-in-a-list-item-under-its-bullet ()
  (md-block-tests--notes
      (list (cons "target.md" md-embed-tests--parent)
            (cons "links.md"
                  (concat "- Top\n  - " md-embed-tests--parent-link "\n"
                          "    - Below\n- " md-embed-tests--parent-link
                          "\n  more text\n")))
    (save-window-excursion
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (goto-char (point-min))
      (forward-line 3)
      (should-error (md-block-toggle-embed) :type 'user-error)
      (forward-line -2)
      (md-block-toggle-embed)
      (should (equal (buffer-substring (pos-bol) (pos-eol))
                     (concat "  - " md-embed-tests--parent-link
                             " <!-- md-embed -->")))
      (md-mode-render)
      (md-block-backlinks-mode 1)
      (md-backlinks-tests--wait)
      (let* ((overlay (cl-find-if (lambda (o) (overlay-get o 'md-embed-id))
                                  (overlays-in (point-min) (point-max))))
             (card (overlay-get overlay 'after-string))
             (child (string-search "- Child one" card)))
        ;; The bullet of the host item stays; the embed starts after it.
        (should (equal (buffer-substring-no-properties
                        (pos-bol) (overlay-start overlay))
                       "  - "))
        (should (equal (get-text-property 0 'display card)
                       '(space :align-to (6 . width))))
        (should (equal (get-text-property (1+ child) 'display card)
                       '(space :align-to (15 . width))))
        (should (string-search "Below" (buffer-string)))))))

(ert-deftest md-embed-cuts-a-long-block ()
  (let* ((lines (mapconcat (lambda (n) (format "  - Child %d" n))
                           (number-sequence 1 60) "\n"))
         (entry (list :id "x"
                      :node (list :begin 1 :end (+ 10 (length lines))
                                  :text "- Parent")
                      :source (concat "- Parent\n" lines "\n")))
         (block (md-embed--snapshot (list entry))))
    (should (plist-get block :cut))
    (should (= 40 (length (split-string (plist-get block :markdown) "\n"))))
    (should (string-suffix-p " …" (plist-get block :text)))))

(ert-deftest md-embed-toggles-between-link-and-embed ()
  (md-block-tests--notes
      (list (cons "target.md" md-embed-tests--parent)
            (cons "links.md" (concat "# Host\n\n" md-embed-tests--parent-link
                                     "\n\nSee " md-embed-tests--parent-link
                                     " here.\n\nPlain.\n")))
    (save-window-excursion
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (goto-char (point-min))
      (forward-line 2)
      (md-block-toggle-embed)
      (should (equal (buffer-substring (pos-bol) (pos-eol))
                     (concat md-embed-tests--parent-link " <!-- md-embed -->")))
      (md-block-toggle-embed)
      (should (equal (buffer-substring (pos-bol) (pos-eol))
                     md-embed-tests--parent-link))
      (forward-line 2)
      (let ((text (buffer-string)))
        (should-error (md-block-toggle-embed) :type 'user-error)
        (forward-line 2)
        (should-error (md-block-toggle-embed) :type 'user-error)
        (should (equal (buffer-string) text))))))

(ert-deftest md-embed-link-with-its-own-id-is-still-an-embed ()
  (let ((own (concat " <!-- md-block:mb-" (make-string 32 ?9) " -->")))
    (md-block-tests--notes
        (list (cons "target.md" md-embed-tests--parent)
              (cons "links.md" (concat "# Host\n\n" md-embed-tests--parent-link own
                                       "\n\n- " md-embed-tests--parent-link
                                       " <!-- md-embed -->"
                                       (string-replace "9" "8" own) "\n")))
      (save-window-excursion
        (switch-to-buffer (md-block-tests--buffer "links.md"))
        (should (= (length (md-embed--source-sites)) 1))
        (goto-char (point-min))
        (forward-line 2)
        (md-block-toggle-embed)
        (should (equal (buffer-substring (pos-bol) (pos-eol))
                       (concat md-embed-tests--parent-link " <!-- md-embed -->" own)))
        (should (= (length (md-embed--source-sites)) 2))
        (md-block-backlinks-mode 1)
        (md-backlinks-tests--wait)
        (md-mode-render)
        (let ((cards (md-embed-tests--cards)))
          (should (= 2 (length cards)))
          (dolist (card cards)
            (should-not (string-search "md-block" card))))
        ;; Point cannot be in the link that the embed replaces, so the
        ;; embed is found from anywhere on its line.
        (goto-char (overlay-end (cl-find-if (lambda (o) (overlay-get o 'md-embed-id))
                                            (overlays-in (point-min) (point-max)))))
        (should (md-embed-at-point))
        (should (assq 'md-embed (md-action-targets)))
        (md-mode-show-source)
        (md-block-backlinks-mode -1)
        (goto-char (point-min))
        (forward-line 2)
        (md-block-toggle-embed)
        (should (equal (buffer-substring (pos-bol) (pos-eol))
                       (concat md-embed-tests--parent-link own)))
        (let ((lines (count-lines (point-min) (point-max))))
          (md-block-copy-children)
          (should (> (count-lines (point-min) (point-max)) lines))
          (goto-char (point-min))
          (forward-line 2)
          (should (equal (buffer-substring (pos-bol) (pos-eol))
                         (concat md-embed-tests--parent-link own))))))))

(ert-deftest md-embed-copies-children-below-the-link ()
  (md-block-tests--notes
      (list (cons "target.md"
                  (concat "- Parent <!-- md-block:mb-33333333333333333333333333333333 -->\n"
                          "  - Child one <!-- md-block:mb-44444444444444444444444444444444 -->\n"
                          "  - [x] Done\n"
                          "    - Deep\n"
                          "- Sibling <!-- md-block:mb-55555555555555555555555555555555 -->\n"))
            (cons "links.md"
                  (concat "- Top\n  - " md-embed-tests--parent-link
                          " <!-- md-embed -->\n    - Below\n\n"
                          md-embed-tests--parent-link "\n\nSee "
                          md-embed-tests--parent-link " here.\n\n"
                          "[s](md-block:mb-55555555555555555555555555555555)\n")))
    (save-window-excursion
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (goto-char (point-min))
      (forward-line 1)
      (md-block-copy-children)
      (forward-line 6)
      (md-block-copy-children)
      (let ((text (buffer-string)))
        (should (equal text
                       (concat "- Top\n  - " md-embed-tests--parent-link "\n"
                               "    - Child one\n    - [x] Done\n"
                               "      - Deep\n    - Below\n\n"
                               md-embed-tests--parent-link "\n\n"
                               "- Child one\n- [x] Done\n  - Deep\n\nSee "
                               md-embed-tests--parent-link " here.\n\n"
                               "[s](md-block:mb-55555555555555555555555555555555)\n")))
        (forward-line 5)
        (should-error (md-block-copy-children) :type 'user-error)
        (forward-line 2)
        (should-error (md-block-copy-children) :type 'user-error)
        (should (equal (buffer-string) text))))))

(ert-deftest md-embed-actions-are-offered-on-a-block-link ()
  (md-block-tests--notes
      (list (cons "target.md" md-embed-tests--parent)
            (cons "links.md" (concat "Text\n\n" md-embed-tests--parent-link
                                     "\n")))
    (save-window-excursion
      (switch-to-buffer (md-block-tests--buffer "links.md"))
      (cl-flet ((choose (label)
                  (cl-letf (((symbol-function 'completing-read)
                             (lambda (_prompt choices &rest _)
                               (or (cl-loop for (choice . _) in choices
                                            when (string-suffix-p label choice)
                                            return choice)
                                   (ert-fail (list label choices))))))
                    (md-act))))
        (goto-char (point-min))
        (should-not (assq 'md-block-link (md-action-targets)))
        (forward-line 2)
        (choose "Turn into an embed")
        (should (equal (buffer-substring (pos-bol) (pos-eol))
                       (concat md-embed-tests--parent-link
                               " <!-- md-embed -->")))
        (choose "Turn into a link")
        (choose "Copy what is below the block")
        (should (equal (buffer-string)
                       (concat "Text\n\n" md-embed-tests--parent-link
                               "\n\n- Child one\n- Child two\n"
                               "  - Deep\n")))))))

(provide 'md-embed-tests)
;;; md-embed-tests.el ends here
