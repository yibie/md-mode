;;; md-wiki-tests.el --- Test wiki links and uncreated names -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; test/wiki-links holds what Obsidian itself resolved for the same notes.
;; Every index case runs on both backends.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'md-mode)
(require 'md-store)
(require 'md-store-map)
(require 'md-block-tests
         (expand-file-name "md-block-tests.el"
                           (file-name-directory
                            (or load-file-name buffer-file-name))))

(defconst md-wiki-tests--directory
  (expand-file-name "wiki-links/" (file-name-directory
                              (or load-file-name buffer-file-name))))

(defconst md-wiki-tests--id "mb-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")

(defmacro md-wiki-tests--backends (files &rest body)
  "Write the note FILES without visiting them and run BODY per backend."
  (declare (indent 1) (debug (form body)))
  `(dolist (md-store-backend (if (sqlite-available-p) '(sqlite memory) '(memory)))
     (ert-info ((format "Backend: %s" md-store-backend))
       (md-block-tests--notes nil
         (pcase-dolist (`(,name . ,text) ,files) (md-wiki-tests--write name text))
         ,@body))))

(defun md-wiki-tests--write (name text)
  "Write TEXT to the note NAME of the current fixture."
  (make-directory (or (file-name-directory (expand-file-name name)) ".") t)
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region text nil (expand-file-name name) nil 'silent)))

(defun md-wiki-tests--json (name)
  "Read the recorded Obsidian results in NAME."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name md-wiki-tests--directory))
    (json-parse-buffer :object-type 'alist :array-type 'list :null-object nil)))

(defun md-wiki-tests--targets (store name)
  "Return the current link targets of note NAME in STORE in source order.
Shorten note paths to relative ones and give nil for uncreated names."
  (let* ((file (expand-file-name name))
         (links
          (if-let* ((db (md-store-db store)))
              (sqlite-select db "SELECT l.pos,l.target FROM v_links l JOIN v_notes n
                                 ON n.id=l.note WHERE n.path=?" (list file))
            (mapcar (lambda (e) (list (plist-get e :position) (plist-get e :target)))
                    (md-store--outgoing store (gethash file (md-store-notes store)))))))
    (cl-loop for (_ target) in (sort links (lambda (a b) (< (car a) (car b))))
             collect (cond ((string-prefix-p "[[" target) nil)
                           ((file-name-absolute-p target) (file-relative-name target))
                           (t target)))))

(ert-deftest md-wiki-resolves-names-like-obsidian ()
  (let* ((data (md-wiki-tests--json "resolve.json"))
         (rows (seq-group-by #'car (alist-get 'rows data)))
         (files (cl-loop for file in (alist-get 'files data)
                         collect (cons file (mapconcat (lambda (row)
                                                         (format "[[%s]]\n" (cadr row)))
                                                       (cdr (assoc file rows)))))))
    (should (> (length (alist-get 'rows data)) 140))
    (md-wiki-tests--backends files
      (let ((store (md-store-sync t)))
        (pcase-dolist (`(,file . ,links) rows)
          (cl-loop for (_ name expected) in links
                   for actual in (md-wiki-tests--targets store file)
                   do (ert-info ((format "%s in %s" name file))
                        (should (equal expected actual)))))))))

(ert-deftest md-wiki-finds-the-same-links-as-obsidian ()
  (let* ((data (md-wiki-tests--json "links.json"))
         (notes (cl-loop for (name . text) in (alist-get 'notes data)
                         for file = (symbol-name name)
                         collect (cons file text))))
    (md-wiki-tests--backends (cons '("一.md" . "") notes)
      (let ((store (md-store-sync t)))
        (should
         (equal
          (md-wiki-tests--targets store "L/src.md")
          '(;; Front matter.  Only here the fourth one, without quotes, is a link.
            "L/a/Dup.md" "L/Alpha.md" "L/Alpha.md" "L/Alpha.md" nil
            "L/Alpha.md" "L/Alpha.md" "L/Alpha.md" "L/Alpha.md" nil nil
            "L/Alpha.md" "L/Alpha.md" "L/Alpha.md"
            "L/a/Dup.md" "L/b/Dup.md" "L/b/Dup.md" "L/Alpha.md" "一.md"
            "L/a/Dup.md" nil nil nil nil "L/Alpha.md" nil nil nil
            ;; Markdown links keep their stricter rules.
            "L/Alpha.md" "L/Al pha.md" "L/Al pha.md" "L/missing.md"
            "L/Alpha.md" nil "L/Alpha.md")))
        (should (equal (md-wiki-tests--targets store "L/b/src2.md")
                       '("L/b/Dup.md" "L/b/near.md")))))))

(ert-deftest md-wiki-links-count-in-the-same-contexts-as-in-obsidian ()
  (should (> (length (alist-get 'notes (md-wiki-tests--json "contexts.json"))) 40))
  (pcase-dolist (`(,name ,text ,expected)
                 (alist-get 'notes (md-wiki-tests--json "contexts.json")))
    (ert-info ((format "%s: %S" name text))
      (let ((found (with-temp-buffer
                     (insert text)
                     (mapcar (lambda (link) (car (md-syntax-wiki-parts (car link))))
                             (md-syntax-wiki-links)))))
        (pcase name
          ;; Obsidian lists embeds last.
          ('embed (should (equal found '("X" "Y"))))
          ;; Deliberately lenient: an unescaped bar inside a table cell and
          ;; a link inside an inline footnote.
          ('table (should (equal found '("X" "Y"))))
          ('foot (should (equal found '("X" "Y"))))
          (_ (should (equal found expected))))))))

(ert-deftest md-wiki-labels-do-not-look-like-tables ()
  (with-temp-buffer
    (insert "See [[a|b]] #tag\n\n- item\n  by:: [[a|b]]\n\na | b\n")
    (should (equal (mapcar (lambda (node) (list (plist-get node :type)
                                                (and (plist-get node :safe) t)))
                           (md-syntax-blocks))
                   '((paragraph t) (item t) (opaque nil))))))

(ert-deftest md-wiki-property-values-are-links ()
  (md-wiki-tests--backends
      '(("人/余华.md" . "# 余华\n")
        ("书.md" . "---\nauthor: \"[[余华]]\"\nnext: \"[[没写|以后]]\"\nplain: \"见 [[余华]]\"\n---\n# 书\n\n段落\nby:: [[余华|作者]]\n"))
    (let* ((store (md-store-sync t))
           (incoming (car (md-store-relations store (expand-file-name "人/余华.md")))))
      (should (equal (md-wiki-tests--targets store "书.md")
                     '("人/余华.md" nil "人/余华.md")))
      (should (equal (mapcar (lambda (row) (plist-get row :context)) incoming)
                     '("author:: 余华" "by:: 作者")))
      (should (equal (md-store-query store (list 'links-to (expand-file-name "人/余华.md")))
                     (list (expand-file-name "书.md"))))
      (should (equal (md-store-unresolved store) '(("没写" 1 1)))))))

(ert-deftest md-wiki-resolution-follows-drafts-and-concepts ()
  (md-wiki-tests--backends
      '(("a.md" . "# A\n\n[[概念]] and [[概念]]\n\n![[概念]]\n")
        ("sub/b.md" . "# B\n\n[[概念]] [[Other]]\n"))
    (let* ((store (md-store-sync t))
           (a (expand-file-name "a.md"))
           (concepts (expand-file-name "concepts.md")))
      (should (equal (md-store-unresolved store) '(("概念" 4 2) ("Other" 1 1))))
      (should (= 4 (length (md-store-mentions-of
                            store (md-store-resolve-name store a "概念")))))
      (should (= 5 (plist-get (md-store-network store) :unresolved)))
      ;; An unsaved entry is enough.
      (with-current-buffer (find-file-noselect concepts)
        (insert "# 概念 <!-- md-block:" md-wiki-tests--id " -->\n"))
      (setq store (md-store-sync))
      (should (equal (md-wiki-tests--targets store "a.md")
                     (make-list 3 md-wiki-tests--id)))
      (should (equal (md-store-unresolved store) '(("Other" 1 1))))
      (should (equal (md-store-resolve-name store a "概念") md-wiki-tests--id))
      (should (= 4 (length (car (md-store-relations store concepts)))))
      (should (= 1 (plist-get (md-store-network store) :unresolved)))
      ;; Both graph readers agree that this is a link between blocks.
      (should (= 4 (length (plist-get (md-store-map-connections store nil 0 50) :rows))))
      (should (equal (mapcar (lambda (row) (list (nth 1 row) (nth 3 row)))
                             (md-store-map-outgoing store a))
                     (make-list 3 (list concepts "block"))))
      (should (equal (md-store-map-neighbors store concepts '(:offset 0 :limit 9))
                     (list 2 (list (list :file a :in 3 :out 0 :title "A")
                                   (list :file (expand-file-name "sub/b.md")
                                         :in 1 :out 0 :title "B")))))
      (should (= 4 (plist-get (caadr (md-store-map-blocks store concepts 0 9)) :in)))
      ;; A file takes precedence over an entry, including an unsaved one.
      (with-current-buffer (find-file-noselect (expand-file-name "sub/概念.md"))
        (insert "# File\n"))
      (setq store (md-store-sync))
      (should (equal (md-wiki-tests--targets store "sub/b.md") '("sub/概念.md" nil)))
      (should (equal (mapcar #'cadr (md-store-map-outgoing store a))
                     (make-list 3 (expand-file-name "sub/概念.md"))))
      ;; Dropping both drafts brings back the uncreated name.
      (dolist (file (list concepts (expand-file-name "sub/概念.md")))
        (with-current-buffer (get-file-buffer file)
          (set-buffer-modified-p nil)
          (kill-buffer)))
      (setq store (md-store-sync))
      (should (equal (md-store-unresolved store) '(("概念" 4 2) ("Other" 1 1)))))))

(ert-deftest md-wiki-resolution-survives-a-warm-start ()
  (md-wiki-tests--backends
      '(("a.md" . "# A\n\n[[b]] [[c]]\n") ("b.md" . "# B\n"))
    (md-store-sync t)
    (md-store-clear)
    (let ((store (md-store-sync t)))
      (should (equal (md-wiki-tests--targets store "a.md") '("b.md" nil)))
      (md-wiki-tests--write "c.md" "# C\n")
      (setq store (md-store-sync t))
      (should (equal (md-wiki-tests--targets store "a.md") '("b.md" "c.md")))
      (delete-file (expand-file-name "b.md"))
      (setq store (md-store-sync t))
      (should (equal (md-wiki-tests--targets store "a.md") '(nil "c.md")))
      (let ((md-store-concept-file "words.md"))
        (md-wiki-tests--write
         "words.md" (format "# b <!-- md-block:%s -->\n" md-wiki-tests--id))
        (setq store (md-store-sync t))
        (should (equal (md-wiki-tests--targets store "a.md")
                       (list md-wiki-tests--id "c.md"))))
      (setq store (md-store-sync))
      (should (equal (md-wiki-tests--targets store "a.md") '(nil "c.md"))))))

;;;; Following and creating

(require 'md-wiki)
(require 'md-actions)
(require 'md-notes)
(require 'md-export)
(require 'md-property-schema)
(require 'md-store-board)

(defmacro md-wiki-tests--in (name &rest body)
  "Visit note NAME of the fixture and run BODY there."
  (declare (indent 1) (debug (form body)))
  `(save-window-excursion
     (switch-to-buffer (find-file-noselect (expand-file-name ,name)))
     (unless (derived-mode-p 'md-mode) (md-mode))
     ,@body))

(defmacro md-wiki-tests--answering (answer &rest body)
  "Run BODY with `y-or-n-p' returning ANSWER, and return all prompts."
  (declare (indent 1) (debug (form body)))
  `(let (prompts)
     (cl-letf (((symbol-function 'y-or-n-p)
                (lambda (prompt) (push prompt prompts) ,answer)))
       ,@body)
     (nreverse prompts)))

(defun md-wiki-tests--shape (text)
  "Replace each identity in TEXT with a short mark."
  (replace-regexp-in-string "mb-[0-9a-f]\\{32\\}" "ID" text))

(ert-deftest md-wiki-opens-notes-headings-blocks-and-attachments ()
  (md-wiki-tests--backends
      '(("a.md" . "# A\n\n[[b]] [[b#二|x]] [[b#^k1]] [[#尾]] [[pic.png]] [[no.pdf]]\n\n# 尾\n")
        ("sub/b.md" . "# 一\n\n## 二 <!-- md-block:mb-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb -->\n\n段落 ^k1\n")
        ("pic.png" . "x"))
    (cl-flet ((open (text)
                (md-wiki-tests--in "a.md"
                  (goto-char (point-min))
                  (search-forward text)
                  (backward-char 3)
                  ;; Image mode fails without a display before Emacs 30.
                  (let ((auto-mode-alist '(("\\.md\\'" . md-mode))))
                    (md-mode-open-at-point))
                  (list (file-relative-name buffer-file-name
                                            (md-block--root))
                        (buffer-substring-no-properties (pos-bol) (min (pos-eol) (+ 4 (pos-bol))))))))
      (should (equal (car (open "[[b]]")) "sub/b.md"))
      (should (equal (open "[[b#二|x]]") '("sub/b.md" "## 二")))
      (should (equal (open "[[b#^k1]]") '("sub/b.md" "段落 ^")))
      (should (equal (open "[[#尾]]") '("a.md" "# 尾")))
      (should (equal (car (open "[[pic.png]]")) "pic.png"))
      (should-error (open "[[no.pdf]]") :type 'user-error))
    (when-let* ((buffer (get-file-buffer (expand-file-name "pic.png"))))
      (kill-buffer buffer))))

(ert-deftest md-wiki-creates-only-when-asked ()
  (md-wiki-tests--backends '(("a.md" . "# A\n\n[[余华]] and [[余华|他]]\n"))
    (let ((concepts (expand-file-name "concepts.md")))
      (md-wiki-tests--in "a.md"
        (search-forward "[[余")
        (should (equal (md-wiki-tests--answering nil (md-mode-open-at-point))
                       '("“余华” is not created yet.  Add it to concepts.md? ")))
        (should-not (get-file-buffer concepts))
        (should (equal (md-store-wiki-status "余华") 'uncreated))
        (should (md-wiki-tests--answering t (md-mode-open-at-point)))
        (should (equal buffer-file-name concepts))
        (should (equal (md-wiki-tests--shape (buffer-string))
                       "# 余华 <!-- md-block:ID -->\n\n")))
      ;; Nothing reached the disk, and the links already lead there.
      (should-not (file-exists-p concepts))
      (should (= 2 (length (car (md-store-relations (md-store-sync) concepts)))))
      (md-wiki-tests--in "a.md"
        (search-forward "[[余")
        (should (eq (md-store-wiki-status "余华") 'concept))
        (should-not (md-wiki-tests--answering nil (md-mode-open-at-point)))
        (should (equal buffer-file-name concepts)))
      (should-error (md-wiki-tests--in "a.md" (md-wiki-create "余华"))
                    :type 'user-error))))

(ert-deftest md-wiki-entries-reuse-headings-and-undo-together ()
  (md-wiki-tests--backends
      '(("a.md" . "[[旧]] [[新 词]] [[Two]]\n")
        ("concepts.md" . "# 概念\n\n## 有 <!-- md-block:mb-cccccccccccccccccccccccccccccccc -->\n\n说明\n\n## 旧 ##\n\n手写的\n"))
    (let ((before (with-temp-buffer (insert-file-contents "concepts.md") (buffer-string))))
      ;; A heading without an identity is not an entry yet.
      (should (= 3 (length (md-store-unresolved (md-store-sync t)))))
      (md-wiki-tests--in "concepts.md"
        (buffer-enable-undo)
        (md-wiki--create '("旧" "新 词" "Two"))
        (should (equal (md-wiki-tests--shape (buffer-string))
                       (concat "# 概念\n\n## 有 <!-- md-block:ID -->\n\n说明\n\n"
                               "## 旧 <!-- md-block:ID --> ##\n\n手写的\n\n"
                               "## 新 词 <!-- md-block:ID -->\n\n"
                               "## Two <!-- md-block:ID -->\n\n")))
        (should-not (md-store-unresolved (md-store-sync)))
        (undo-boundary)
        (undo)
        (should (equal (buffer-string) before))
        (should (= 3 (length (md-store-unresolved (md-store-sync)))))
        (should-error (md-wiki--create '("好" "a#b")) :type 'user-error)
        (should (equal (buffer-string) before))))))

(ert-deftest md-wiki-checks-the-disk-before-calling-a-name-uncreated ()
  (md-wiki-tests--backends '(("a.md" . "[[后来]]\n"))
    (md-store-sync t)
    (md-wiki-tests--write "后来.md" "# 后来\n")
    (md-wiki-tests--in "a.md"
      (forward-char 3)
      (should-not (md-wiki-tests--answering nil (md-mode-open-at-point)))
      (should (equal (file-name-nondirectory buffer-file-name) "后来.md")))))

(ert-deftest md-wiki-lists-marks-and-creates-names ()
  (md-wiki-tests--backends
      '(("a.md" . "[[甲]] [[甲]] [[乙]] [[丙]]\n") ("b.md" . "[[甲]] [[乙]]\n"))
    (save-window-excursion
      (md-wiki-uncreated)
      (should (equal (mapcar (lambda (entry) (append (cadr entry) nil))
                             tabulated-list-entries)
                     '(("甲" "3" "2") ("乙" "2" "2") ("丙" "1" "1"))))
      (goto-char (point-min))
      (md-wiki-list-mark)
      (md-wiki-list-mark)
      (should (md-wiki-tests--answering t (md-wiki-list-create)))
      (should (equal (mapcar #'car tabulated-list-entries) '("丙")))
      (should (equal mode-line-process " 1"))
      (goto-char (point-min))
      (md-wiki-mentions "甲")
      (should (string-search "Mentions   3" (buffer-string)))
      (kill-buffer "*MD Uncreated*")
      (kill-buffer "*MD Mentions*"))
    (with-current-buffer (get-file-buffer (expand-file-name "concepts.md"))
      (should (equal (md-wiki-tests--shape (buffer-string))
                     "# 甲 <!-- md-block:ID -->\n\n# 乙 <!-- md-block:ID -->\n\n")))))

(ert-deftest md-wiki-completes-notes-concepts-and-uncreated-names ()
  (md-wiki-tests--backends
      `(("a.md" . "[[没写]]\n") ("x/Dup.md" . "") ("y/Dup.md" . "") ("书.md" . "")
        ("concepts.md" . ,(format "# 概念 <!-- md-block:%s -->\n" md-wiki-tests--id)))
    (md-store-sync t)
    (md-wiki-tests--in "a.md"
      (goto-char (point-max))
      (insert "\n[[")
      (pcase-let ((`(,start ,end ,names . ,options) (md-wiki-completion-at-point)))
        (should (= start end (point)))
        (should (equal (sort (hash-table-keys names) #'string<)
                       (sort (list "a" "concepts" "x/Dup" "y/Dup" "书" "概念" "没写")
                             #'string<)))
        (should (equal (funcall (plist-get options :annotation-function) "没写")
                       "  Not created"))
        (insert "书")
        (funcall (plist-get options :exit-function) "书" 'finished)
        (should (looking-back "\\[\\[书]]" (pos-bol))))
      (should-not (md-wiki-completion-at-point))
      (insert " [[书|")
      (should-not (md-wiki-completion-at-point)))))

(ert-deftest md-wiki-renders-labels-and-keeps-the-source ()
  (md-wiki-tests--backends
      '(("a.md" . "# A\n\n见 [[b|标签]]、[[没写]] 和 \\[[转义]]。`[[码]]`\n\n| x |\n|---|\n| [[b\\|格]] |\n\n[[b#节]]\n")
        ("b.md" . "# B\n\n# 节\n"))
    (md-store-sync t)
    (md-wiki-tests--in "a.md"
      (let ((source (buffer-string)))
        (font-lock-ensure)
        (cl-flet ((face (text) (goto-char (point-min)) (search-forward text)
                    (get-text-property (1- (point)) 'face)))
          (should (eq (face "[[b|标签") 'md-render-link))
          (should (eq (face "[[没写") 'md-render-link-uncreated)))
        (md-mode-render)
        (let ((text (buffer-substring-no-properties (point-min) (point-max))))
          (should (string-search "见 标签、没写 和 \\[[转义]]。[[码]]" text))
          (should (string-search "b > 节" text))
          (should-not (string-search "[[b" text)))
        (goto-char (point-min))
        (search-forward "没")
        (should (equal (md-mode-wiki-link-at-point) "没写"))
        (should (memq 'md-render-link-uncreated
                      (ensure-list (get-text-property (point) 'face))))
        (should (equal (md-mode-source-string) source))
        (goto-char (point-min))
        (search-forward "b > ")
        (md-render-open-link-at-point)
        (should (equal (file-name-nondirectory buffer-file-name) "b.md"))
        (should (looking-at-p "# 节"))))))

(ert-deftest md-wiki-actions-match-the-link ()
  (md-wiki-tests--backends '(("a.md" . "[[没写]] `[[码]]`\n"))
    (md-store-sync t)
    (md-wiki-tests--in "a.md"
      (cl-flet ((labels () (mapcar #'car (nth 2 (assq 'md-wiki (md-action-targets))))))
        (forward-char 3)
        (should (equal (labels) '("Open link" "Create concept entry" "Show mentions"
                                  "Copy link")))
        (search-forward "[[码")
        (should-not (labels))))))

(ert-deftest md-wiki-fragments-are-not-tags ()
  (md-wiki-tests--backends '(("a.md" . "# A\n\n[[#小节]] [[b #词]] [[b|见 #别]] #真\n"))
    (let ((store (md-store-sync t)))
      (should (equal (md-store-choices store 'tag) '("真"))))))

(ert-deftest md-wiki-links-export-as-labels-and-never-wrap ()
  (with-temp-buffer
    (insert "见 [[b|标 签]]，![[c_d]] 与 `[[x]]`\n")
    (md-export--unlink-names)
    (should (equal (buffer-string) "见 标 签，c\\_d 与 `[[x]]`\n")))
  (with-temp-buffer
    (insert "one two [[three four five|six seven]] eight nine\n")
    (md-export--hard-wrap 12)
    (should (string-search "[[three four five|six seven]]" (buffer-string)))
    (should (string-search "nine\n" (buffer-string)))))

(ert-deftest md-wiki-properties-round-trip-through-the-editor ()
  (md-wiki-tests--backends '(("a.md" . "# A\n") ("余华.md" . "# 余华\n"))
    (md-wiki-tests--in "a.md"
      (md-notes-set-property "author" "[[余华|他]]")
      (should (string-search "author: \"[[余华|他]]\"\n" (buffer-string)))
      (should (equal (md-store-query (md-store-sync t)
                                     (list 'links-to (expand-file-name "余华.md")))
                     (list buffer-file-name))))))

(ert-deftest md-wiki-links-satisfy-typed-relations ()
  (md-wiki-tests--backends
      `(("schema.md" . "# S\n\n```md-schema\ntag: book\nauthor: node #person\nalso: nodes\n```\n")
        ("人/余华.md" . "---\ntype: person\n---\n# 余华\n")
        ("人/城市.md" . "---\ntype: place\n---\n# 城市\n")
        ("concepts.md" . ,(format "# 福贵 <!-- md-block:%s -->\n" md-wiki-tests--id))
        ("好.md" . "---\ntype: book\nauthor: \"[[余华|他]]\"\nalso: \"[[福贵]]; [[城市]]\"\n---\n# 好\n")
        ("坏.md" . "---\ntype: book\nauthor: \"[[城市]]\"\nalso: \"[[没有]]\"\n---\n# 坏\n"))
    (let* ((store (md-store-sync t))
           (conflicts (md-property-conflicts store))
           (author (seq-find (lambda (row) (equal (plist-get row :label) "余华"))
                             (md-store-objects store))))
      (should (equal (delete-dups (mapcar (lambda (row) (plist-get row :file)) conflicts))
                     (list (expand-file-name "坏.md"))))
      (should (= 2 (length conflicts)))
      (should (equal (mapcar (lambda (row) (plist-get row :context))
                             (md-property-relations store author))
                     '("author  ·  好")))
      (should (equal (sort (md-store-board-relation-keys store) #'string<)
                     '("also" "author"))))))

(ert-deftest md-wiki-indented-lists-are-read-once ()
  (with-temp-buffer
    (insert "- top\n")
    (dotimes (i 3000) (insert (format "    - item %d [[n%d]]\n" i i)))
    (insert "\nplain\n\n    [[code]]\n    [[still]]\n\n1. a\n\n   ```\n- b\n   ```\n\n       [[deep code]]\n   [[n3000]]\n")
    (let ((start (float-time)))
      (should (= 3001 (length (md-syntax-wiki-links))))
      ;; Quadratic scanning took seconds here.
      (should (< (- (float-time) start) 1)))))

(ert-deftest md-wiki-completes-the-first-link-of-a-workspace ()
  (md-wiki-tests--backends '(("a.md" . "# A\n") ("b.md" . "# B\n"))
    (let ((store (md-store-sync t)))
      ;; Without links, no sync reads the names of all notes.
      (should-not (plist-get (md-store-wiki store) :names)))
    (md-wiki-tests--in "a.md"
      (goto-char (point-max))
      (should-not (md-property-inline--complete-wiki))
      (insert "[[")
      (should (gethash "b" (nth 2 (md-property-inline--complete-wiki))))
      (insert "b]]")
      (should (equal (md-wiki-tests--targets (md-store-sync) "a.md") '("b.md"))))))

(ert-deftest md-wiki-embeds-show-notes-and-images ()
  (md-block-tests--notes nil
    (md-wiki-tests--write
     "b.md" (concat "---\nk: v\n---\n# B\n\nIntro [[a|home]].\n\n## Two\n\n"
                    "Para ^p1\n\n- x\n- y\n\n^l1\n\n- i\n- j ^i2\n  - k\n- l\n\n### Deep\n\nd\n\n"
                    "## Three\n\nt\n"))
    (dolist (image '("files/pic.png" ".trash/old.png"))
      (make-directory (file-name-directory (expand-file-name image)) t)
      (let ((coding-system-for-write 'binary))
        (write-region
         (base64-decode-string
          (concat "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk"
                  "+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
         nil (expand-file-name image) nil 'silent)))
    (let ((source (concat "![[b#Two]]\n\n![[b#^p1]]\n\n![[b#^l1]]\n\n![[b#^i2]]\n\n![[b]]\n\n"
                          "![[pic.png|30x20]] ![[files/pic.png]]\n\n"
                          "![[gone]] ![[old.png]] ![[#A]] ![[b#^p1]] `![[b]]`\n")))
      (md-wiki-tests--write "sub/a.md" source)
      (with-current-buffer (find-file-noselect (expand-file-name "sub/a.md"))
        (push (current-buffer) buffers)
        (let ((md-wiki-embed-lines 6)
              images)
          (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                    ((symbol-function 'image-supported-file-p)
                     (lambda (&rest _) t))
                    ((symbol-function 'image-flush) #'ignore))
            (md-mode-render))
          (should (equal (md-mode-source-string) source))
          (cl-loop for pos = (point-min) then next
                   while (< pos (point-max))
                   for next = (next-single-property-change pos 'display nil
                                                           (point-max))
                   for display = (get-text-property pos 'display)
                   when (eq (car-safe display) 'image)
                   do (push (list (file-name-nondirectory
                                   (plist-get (cdr display) :file))
                                  (plist-get (cdr display) :width)
                                  (plist-get (cdr display) :height))
                            images)
                   when (stringp display)
                   collect (substring-no-properties display) into cards
                   finally
                   (should (equal cards
                                  (list (concat "│  ## Two\n│  \n│  Para\n│  \n"
                                                "│  - x\n│  - y\n│  …\n"
                                                "│  ↗  b   ·   Two")
                                        "│  Para\n│  ↗  b   ·   ^p1"
                                        "│  - x\n│  - y\n│  ↗  b   ·   ^l1"
                                        "│  - j\n│    - k\n│  ↗  b   ·   ^i2"
                                        (concat "│  # B\n│  \n│  Intro home.\n"
                                                "│  \n│  ## Two\n│  \n│  …\n"
                                                "│  ↗  b")))))
          (should (equal (nreverse images)
                         '(("pic.png" 30 20) ("pic.png" nil nil))))
          ;; What cannot be shown stays a link, and code stays code.
          (should (string-search "gone old.png A b > ^p1 ![[b]]\n"
                                 (buffer-substring-no-properties
                                  (point-min) (point-max))))
          ;; An embed opens like the link it is.
          (goto-char (point-min))
          (should (equal (md-render-link-url-at-point) "[[b#Two]]")))))))

(ert-deftest md-wiki-embeds-read-drafts ()
  (md-block-tests--notes '(("b.md" . "# B\n\nSaved\n"))
    ;; An unsaved note embeds the unsaved text of another, and stays indexed.
    (with-current-buffer (md-block-tests--buffer "b.md")
      (goto-char (point-max))
      (insert "\nDraft\n"))
    (md-notes-new "fresh")
    (push (current-buffer) buffers)
    (insert "![[b]]\n\n[[b]]\n")
    (md-mode-render)
    (should (string-search "Draft" (get-text-property
                                    (text-property-not-all
                                     (point-min) (point-max) 'display nil)
                                    'display)))
    (should (equal (md-store-query (md-store-sync)
                                   (list 'links-to (expand-file-name "b.md")))
                   (list (expand-file-name "fresh.md"))))))

(provide 'md-wiki-tests)
;;; md-wiki-tests.el ends here
