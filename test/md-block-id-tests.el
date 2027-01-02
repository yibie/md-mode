;;; md-block-id-tests.el --- Test hidden block identities -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Editing cases run real key sequences through the command loop, because
;; hidden identities are protected by command hooks.  All notes live under
;; the disposable directories of `md-block-tests--notes'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'md-mode)
(require 'md-block-move)
(require 'md-block-tests
         (expand-file-name "md-block-tests.el"
                           (file-name-directory
                            (or load-file-name buffer-file-name))))

(declare-function md-block-toggle-ids "md-block-ids" ())
(defvar md-block-hide-ids)

(defconst md-block-id-tests--one " <!-- md-block:mb-11111111111111111111111111111111 -->")
(defconst md-block-id-tests--two " <!-- md-block:mb-22222222222222222222222222222222 -->")

(defun md-block-id-tests--expand (text)
  "Replace the short marks {1} and {2} in TEXT with identity comments."
  (string-replace "{2}" md-block-id-tests--two
                  (string-replace "{1}" md-block-id-tests--one text)))

(defun md-block-id-tests--shrink (text)
  "Replace identity comments in TEXT with the short marks {1} and {2}."
  (string-replace md-block-id-tests--two "{2}"
                  (string-replace md-block-id-tests--one "{1}" text)))

(defun md-block-id-tests--visible ()
  "Return the current buffer's text that is not invisible."
  (cl-loop for position from (point-min) below (point-max)
           unless (invisible-p position)
           concat (string (char-after position))))

(defun md-block-id-tests--source ()
  "Return the current source with identities shortened."
  (md-block-id-tests--shrink
   (buffer-substring-no-properties (point-min) (point-max))))

(defun md-block-id-tests--ids (text)
  "Return the active identity digits of the shortened note TEXT."
  (delq nil (mapcar (lambda (entry)
                      (when-let* ((id (plist-get entry :id)))
                        (substring id 3 4)))
                    (md-block--entries "note" (md-block-id-tests--expand text)))))

(defmacro md-block-id-tests--with (text &rest body)
  "Visit a disposable note holding shortened TEXT and evaluate BODY.
Select the note, so that key sequences run in it.  A | in TEXT gives point."
  (declare (indent 1) (debug (form body)))
  `(let* ((marked ,text) (at (string-search "|" marked))
          (kill-ring nil) (interprogram-paste-function nil)
          ;; Key sequences must not leave an undo sequence to other tests.
          (last-command nil) (this-command nil)
          (transient-mark-mode transient-mark-mode)
          (interprogram-cut-function nil))
     (md-block-tests--notes
         (list (cons "a.md" (md-block-id-tests--expand
                             (string-replace "|" "" marked)))
               (cons "b.md" "Other\n"))
       (save-window-excursion
         (switch-to-buffer (md-block-tests--buffer "a.md"))
         (buffer-enable-undo)
         (goto-char (if at (1+ (length (md-block-id-tests--expand
                                        (substring marked 0 at))))
                      (point-min)))
         ,@body))))

(defun md-block-id-tests--keys (keys)
  "Run KEYS through the command loop."
  (execute-kbd-macro (kbd keys)))

(defun md-block-id-tests--check (cases &optional states)
  "Check CASES of (TEXT KEYS RESULT), and that RESULT keeps its identity.
Run them in each of STATES, `hidden' or `shown', by default in both."
  (dolist (state (or states '(hidden shown)))
    (pcase-dolist (`(,text ,keys ,result) cases)
      (md-block-id-tests--with text
        (when (eq state 'shown) (md-block-toggle-ids))
        (md-block-id-tests--keys keys)
        (let ((source (md-block-id-tests--source)))
          (should (equal (list state text keys source)
                         (list state text keys result)))
          (should (equal (list state text keys (md-block-id-tests--ids source))
                         (list state text keys '("1"))))
          (should (equal (md-block-id-tests--visible)
                         (if (eq state 'shown)
                             (buffer-string)
                           (string-replace md-block-id-tests--one ""
                                           (buffer-string))))))))))

;;;; Display

(ert-deftest md-block-id-hidden-by-default-in-both-views ()
  (md-block-id-tests--with
      "# Head{1} ##\n\nPara **b**{2}\nmore\n"
    (let ((source (buffer-string)))
      (should (equal (md-block-id-tests--visible)
                     "# Head ##\n\nPara **b**\nmore\n"))
      (should-not (buffer-modified-p))
      (dotimes (_ 2)
        (md-mode-render)
        (should-not (string-search "md-block:" (md-block-id-tests--visible)))
        (should (string-search "md-block:mb-2" (buffer-string)))
        (should-not (buffer-modified-p))
        (md-mode-show-source)
        (should-not (string-search "md-block:" (md-block-id-tests--visible)))
        (should (equal (buffer-string) source))
        (should-not (buffer-modified-p))))))

(ert-deftest md-block-id-toggle-changes-display-only ()
  (md-block-id-tests--with "Para{1}\n\n- item{2}\n"
    (let ((source (buffer-string)) (tick (buffer-chars-modified-tick))
          (undo buffer-undo-list))
      (should (commandp #'md-block-toggle-ids))
      (md-block-id-tests--keys "M-x md-block-toggle-ids RET")
      (should (equal (md-block-id-tests--visible) source))
      (md-block-id-tests--keys "M-x md-block-toggle-ids RET")
      (should (equal (md-block-id-tests--visible) "Para\n\n- item\n"))
      (should (equal (buffer-string) source))
      (should (= tick (buffer-chars-modified-tick)))
      (should (equal undo buffer-undo-list))
      (should-not (buffer-modified-p))
      ;; The choice survives view changes, in both directions.
      (md-mode-render)
      (md-block-toggle-ids)
      (should (string-search "md-block:mb-1" (md-block-id-tests--visible)))
      (should-not (buffer-modified-p))
      (md-mode-show-source)
      (should (equal (md-block-id-tests--visible) source))
      (md-block-toggle-ids)
      (should (equal (md-block-id-tests--visible) "Para\n\n- item\n")))))

(ert-deftest md-block-id-option-shows-by-default ()
  (let ((md-block-hide-ids nil))
    (md-block-id-tests--with "Para{1}\n"
      (should (equal (md-block-id-tests--visible) (buffer-string)))
      (md-block-toggle-ids)
      (should (equal (md-block-id-tests--visible) "Para\n")))))

(defconst md-block-id-tests--link
  "[第一缕晨光](md-block:mb-193e02415b4c48cf88136fee85a16b37)")

(ert-deftest md-block-id-link-reveals-only-at-point ()
  (let* ((link md-block-id-tests--link)
         (text (concat "拍" link "，看" link "。\n"))
         (plain "拍第一缕晨光，看第一缕晨光。\n"))
    (md-block-id-tests--with text
      (let ((tick (buffer-chars-modified-tick)) (undo buffer-undo-list))
        (should (equal (md-block-id-tests--visible) plain))
        (md-block-id-tests--keys "C-f C-f")
        (should (equal (md-block-id-tests--visible)
                       (concat "拍" link "，看第一缕晨光。\n")))
        (md-block-id-tests--keys "C-e C-b C-b")
        (should (equal (md-block-id-tests--visible)
                       (concat "拍第一缕晨光，看" link "。\n")))
        (md-block-id-tests--keys "C-e")
        (should (equal (md-block-id-tests--visible) plain))
        (md-block-id-tests--keys "M-x md-block-toggle-ids RET C-a C-e")
        (should (equal (md-block-id-tests--visible) text))
        (md-block-id-tests--keys "M-x md-block-toggle-ids RET")
        (should (equal (md-block-id-tests--visible) plain))
        (should (equal (buffer-string) text))
        (should (= tick (buffer-chars-modified-tick)))
        (should (equal undo buffer-undo-list))
        (should-not (buffer-modified-p))))))

(ert-deftest md-block-id-link-literals-and-unrelated-links-stay-visible ()
  (let* ((link md-block-id-tests--link)
         (examples
          (mapconcat
           (lambda (format-string) (format format-string link))
           '("---\ntitle: %s\n---" "~~~\n%s\n~~~" "    %s" "Inline `%s`."
             "Example <!-- %s -->" "<!--\n%s\n-->" "\\%s" "!%s"
             "[site](https://example.org) [note](a.md) [bad](md-block:mb-1)")
           "\n\n")))
    (md-block-id-tests--with (concat examples "\n\n拍" link "\n")
      (should (equal (md-block-id-tests--visible)
                     (concat examples "\n\n拍第一缕晨光\n"))))))

(ert-deftest md-block-id-link-views-copy-and-save ()
  (let* ((link md-block-id-tests--link)
         (text (concat "拍" link "。{1}\n"))
         (raw (md-block-id-tests--expand text)))
    (md-block-id-tests--with text
      (md-block-id-tests--keys "C-x h M-w")
      (should (equal (car kill-ring) (concat "拍" link "。\n")))
      (md-block-id-tests--keys "M-<")
      (dotimes (_ 2)
        (should (equal (md-block-id-tests--visible) "拍第一缕晨光。\n"))
        (md-mode-render)
        (should (equal (md-block-id-tests--visible) "拍第一缕晨光。\n"))
        (should (equal (md-render-link-url-at-point 2)
                       "md-block:mb-193e02415b4c48cf88136fee85a16b37"))
        (should (equal (md-mode-source-string) raw))
        (md-mode-show-source)
        (should (equal (buffer-string) raw)))
      (md-block-id-tests--keys "C-e x")
      (should (equal (md-block-id-tests--visible) "拍第一缕晨光。x\n"))
      (let ((expected (md-block-id-tests--expand (concat "拍" link "。x{1}\n")))
            (coding-system-for-write 'utf-8-unix)
            (buffer-auto-save-file-name (expand-file-name "auto")))
        (do-auto-save t t)
        (should (equal (md-block-tests--disk "auto") expected))
        (save-buffer)
        (should (equal (md-block-tests--disk "a.md") expected)))
      (text-mode)
      (should (equal (md-block-id-tests--visible) (buffer-string))))
    (let ((md-block-hide-ids nil))
      (md-block-id-tests--with text
        (should (equal (md-block-id-tests--visible) raw))
        (md-block-toggle-ids)
        (should (equal (md-block-id-tests--visible) "拍第一缕晨光。\n"))))))

(ert-deftest md-block-id-link-edits-and-navigation ()
  (let ((link "[dawn](md-block:mb-11111111111111111111111111111111)"))
    (md-block-id-tests--with (concat "See " link ".\n\nTarget{1}\n")
      (should (equal (md-block-id-tests--visible) "See dawn.\n\nTarget\n"))
      (let ((parse (symbol-function 'md-syntax-blocks)) (calls 0))
        (cl-letf (((symbol-function 'md-syntax-blocks)
                   (lambda () (cl-incf calls) (funcall parse))))
          (md-block-id-tests--keys "C-e x ! DEL DEL C-a")
          (search-forward "dawn")
          (md-block-id-tests--keys "y C-e")
          (should (equal (md-block-id-tests--visible)
                         "See dawny.\n\nTarget\n"))
          (should (= calls 0))))
      (search-backward "mb-1")
      (md-block-id-tests--keys "C-f x C-e")
      (should (equal (md-block-id-tests--visible)
                     (concat "See [dawny](md-block:mxb-"
                             (make-string 32 ?1) ").\n\nTarget\n")))
      (search-backward "xb-")
      (md-block-id-tests--keys "C-d C-a")
      (should (equal (md-block-id-tests--visible) "See dawny.\n\nTarget\n"))
      (search-forward "daw")
      (md-block-id-tests--keys "C-c C-o")
      (should (looking-at-p "Target")))))

(ert-deftest md-block-id-link-rechecks-delimiters-and-undo ()
  (let ((link "[x](md-block:mb-11111111111111111111111111111111)"))
    (md-block-id-tests--with (concat "See |" link "\n")
      (should (equal (md-block-id-tests--visible) "See x\n"))
      (md-block-id-tests--keys "!")
      (should (equal (md-block-id-tests--visible) (concat "See !" link "\n")))
      (md-block-id-tests--keys "DEL")
      (should (equal (md-block-id-tests--visible) "See x\n"))
      (md-block-id-tests--keys "C-f C-d C-a")
      (should (equal (md-block-id-tests--visible)
                     (concat "See []" (substring link 3) "\n")))
      (md-block-id-tests--keys "C-/ C-a")
      (should (equal (md-block-id-tests--visible) "See x\n"))
      (should (equal (buffer-string) (concat "See " link "\n"))))))

(ert-deftest md-block-id-literal-examples-stay-visible ()
  (dolist (text '("---\ntitle: x{1}\n---\n\nText\n"
                  "```\ncode{1}\n```\n" "~~~\n# code{1}\n~~~\n"
                  "Text\n\n    code{1}\n" "Inline `code{1}`\n"
                  "Two `code\nspan{1} x` lines\n"
                  "Plain <!-- note -->\n" "Escaped \\<!-- md-block:mb-1 -->\n"
                  "Middle{1} of text\n" "Para\nsecond{1}\n"
                  "> quote{1}\n" "<!--\nText{1}\n-->\n" "<div>\nText{1}\n"
                  "1. ordered{1}\n" "[t](md-block:mb-1111)\n"))
    (md-block-id-tests--with text
      (should (string-match-p "md-block\\|<!--" (buffer-string)))
      (should (equal (md-block-id-tests--visible) (buffer-string)))
      (md-mode-render)
      (should-not (text-property-any (point-min) (point-max)
                                     'invisible 'md-block-id)))))

(ert-deftest md-block-id-display-agrees-with-lookup ()
  (md-block-id-tests--with
      (concat "# Head{1} #\n\nA ` tick{2}\n\n- a{1}\n  text\n  - b{2}\n- [ ] c{1}\n\n"
              "Set{2}\n===\n\n```\nz{2}\n```\n\nEnd{2}")
    (let (shown)
      (save-excursion
        (goto-char (point-min))
        (while (re-search-forward "mb-[12]\\{32\\}" nil t)
          (when (invisible-p (match-beginning 0))
            (push (match-string-no-properties 0) shown))))
      (should shown)
      (should (equal (nreverse shown)
                     (delq nil (mapcar (lambda (entry) (plist-get entry :id))
                                       (md-block--entries
                                        "note" (md-block--source)))))))))

(ert-deftest md-block-id-follows-structure-changes ()
  (md-block-id-tests--with "|\nPara{1}\n"
    (md-block-id-tests--keys "` ` `")
    (should (string-search "md-block:" (md-block-id-tests--visible)))
    (md-block-id-tests--keys "DEL DEL DEL")
    (should-not (string-search "md-block:" (md-block-id-tests--visible)))))

(ert-deftest md-block-id-saved-bytes-unchanged ()
  (dolist (render '(nil t))
    (dolist (shown '(nil t))
      (md-block-id-tests--with "# Head{1} ##\n\nPara{2}|\n"
        (when shown (md-block-toggle-ids))
        (goto-char (point-min))
        (forward-line 2)
        (insert "New ")
        (when render (md-mode-render))
        (let ((buffer-auto-save-file-name (expand-file-name "auto")))
          (do-auto-save t t)
          (should (equal (md-block-id-tests--shrink (md-block-tests--disk "auto"))
                         "# Head{1} ##\n\nNew Para{2}\n")))
        (save-buffer)
        (should (equal (md-block-id-tests--shrink (md-block-tests--disk "a.md"))
                       "# Head{1} ##\n\nNew Para{2}\n"))))))

(ert-deftest md-block-id-leaving-the-mode-reveals-comments ()
  (md-block-id-tests--with "Para{1}\n"
    (let ((source (buffer-string)))
      (text-mode)
      (should (equal (md-block-id-tests--visible) source))
      (md-mode)
      (md-mode-render)
      (text-mode)
      (should (equal (md-block-id-tests--visible) source)))))

(ert-deftest md-block-id-large-buffer-refreshes-when-idle ()
  (md-block-id-tests--with
      (concat "Para{1}|\n\n" (mapconcat #'identity (make-list 6000 "Some filler text.\n") "\n"))
    (md-block-id-tests--keys "C-e x RET y")
    (should (string-prefix-p "Parax{1}\ny\n" (md-block-id-tests--source)))
    (should (string-prefix-p "Parax\ny\n" (md-block-id-tests--visible)))))

;;;; Incremental editing

(ert-deftest md-block-id-plain-edits-reuse-identities ()
  ;; Count parses rather than asserting machine-dependent timings.
  (dolist (shown '(nil t))
    (md-block-id-tests--with "中|文\n\nFirst{1}\n\n# Heading{2} ##\n"
      (when shown (md-block-toggle-ids))
      (let ((parse (symbol-function 'md-syntax-block-ids)) (calls 0))
        (cl-letf (((symbol-function 'md-syntax-block-ids)
                   (lambda () (cl-incf calls) (funcall parse))))
          (md-block-id-tests--keys "x SPC y DEL C-d")
          (search-forward "First")
          (md-block-id-tests--keys "a b DEL")
          (search-forward "Heading")
          (md-block-id-tests--keys "x")
          (md-block-id-tests--keys "C-x h M-w")
          (should (equal (substring-no-properties (car kill-ring))
                         "中x \n\nFirsta\n\n# Headingx ##\n"))
          (should (= calls 0))))
      ;; The next explicit refresh must not use pre-edit integer positions.
      (md-block-ids-refresh)
      (should (equal (md-block-id-tests--source)
                     "中x \n\nFirsta{1}\n\n# Headingx{2} ##\n"))
      (goto-char (point-min))
      (search-forward "Firsta")
      (md-block-id-tests--keys "RET x")
      (should (equal (md-block-id-tests--source)
                     "中x \n\nFirsta{1}\nx\n\n# Headingx{2} ##\n")))))

(ert-deftest md-block-id-ordinary-line-end-keeps-protection-without-parsing ()
  (md-block-id-tests--with "|Para{1}\n\n- item{2}\n"
    (let ((parse (symbol-function 'md-syntax-block-ids)) (calls 0))
      (cl-letf (((symbol-function 'md-syntax-block-ids)
                 (lambda () (cl-incf calls) (funcall parse))))
        (md-block-id-tests--keys "C-e x SPC y DEL")
        (search-forward "item")
        (md-block-id-tests--keys "x")
        (should (= calls 0))))
    (should (equal (md-block-id-tests--visible) "Parax \n\n- itemx\n"))
    (should (equal (md-block-id-tests--source) "Parax {1}\n\n- itemx{2}\n"))
    (md-mode-render)
    (should-not (string-search "md-block:" (md-block-id-tests--visible)))
    (md-mode-show-source)
    (should (equal (md-block-id-tests--source) "Parax {1}\n\n- itemx{2}\n"))))

(ert-deftest md-block-id-structural-edits-invalidate-plain-edit-cache ()
  ;; Either inserting or deleting a single character can open a comment
  ;; that consumes an identity on another line.
  (pcase-dolist (`(,text ,keys)
                 '(("Before|!--\n\nAfter{1}\n" "x <")
                   ("Before<|x!--\n\nAfter{1}\n" "C-d")))
    (md-block-id-tests--with text
      (should-not (string-search "md-block:" (md-block-id-tests--visible)))
      (md-block-id-tests--keys keys)
      (should-not (md-syntax-block-ids))
      (should (string-search "md-block:" (md-block-id-tests--visible)))))
  (md-block-id-tests--with "Text|\n\nAfter{1}\n"
    (md-block-id-tests--keys "x")
    (save-excursion (goto-char (point-min)) (insert "```\n"))
    (md-block-id-tests--keys "y")
    (should (string-search "md-block:" (md-block-id-tests--visible)))))

;;;; Editing at the visible end of a line

(ert-deftest md-block-id-typing-at-line-end ()
  (md-block-id-tests--check
   '(("|Para{1}\n" "C-e x SPC y" "Parax y{1}\n")
     ("|Para{1}" "C-e x" "Parax{1}")
     ("|Para{1}\nsecond\n" "C-e x" "Parax{1}\nsecond\n")
     ("Para{1}\n|second\n" "C-e x" "Para{1}\nsecondx\n")
     ("|- item{1}\n- next\n" "C-e x" "- itemx{1}\n- next\n")
     ("|- item{1}\n  more\n" "C-e x" "- itemx{1}\n  more\n")
     ("- top\n|  - item{1}\n" "C-e x" "- top\n  - itemx{1}\n")
     ("|- [ ] task{1}\n" "C-e x" "- [ ] taskx{1}\n")
     ("|# Head{1}\n" "C-e x" "# Headx{1}\n")
     ("|# Head{1} ##\n" "C-e x" "# Head ##x{1}\n")
     ("# Head|{1} ##\n" "x SPC y" "# Headx y{1} ##\n")
     ("# Head{1}| ##\n" "x" "# Headx{1} ##\n"))))

(ert-deftest md-block-id-newline-keeps-identity-on-first-line ()
  (md-block-id-tests--check
   '(("|Para{1}\n" "C-e RET x" "Para{1}\nx\n")
     ("|Para{1}\n" "C-e RET RET x" "Para{1}\n\nx\n")
     ("Pa|ra{1}\nmore\n" "RET" "Pa{1}\nra\nmore\n")
     ("Pa|ra{1}\n" "RET RET x" "Pa{1}\n\nxra\n")
     ("|Para{1}\n" "RET" "\nPara{1}\n")
     ("|Para{1}\n" "C-e C-j x" "Para{1}\nx\n")
     ("|Para{1}\n" "C-e C-o x" "Parax{1}\n\n")
     ("|- item{1}\n" "C-e RET - SPC x" "- item{1}\n- x\n")
     ("|- item{1}\n" "C-e M-RET x" "- item{1}\n- x\n")
     ("|# Head{1} ##\n" "C-e RET x" "# Head{1} ##\nx\n")
     ("# He|ad{1} ##\n" "RET" "# He{1}\nad ##\n"))))

(ert-deftest md-block-id-deleting-at-line-end ()
  (md-block-id-tests--check
   '(("|Para{1}\nsecond\n" "C-e C-d" "Parasecond{1}\n")
     ("|Para{1}\nsecond\n" "C-e <deletechar>" "Parasecond{1}\n")
     ("Para{1}\n|second\n" "DEL" "Parasecond{1}\n")
     ("Para{1}\n|second\n" "M-^" "Para second{1}\n")
     ("|Para{1}\n" "C-e x y DEL" "Parax{1}\n")
     ("Para|{1}\n" "DEL" "Par{1}\n")
     ("Para one|{1}\n" "M-DEL" "Para {1}\n")
     ("|# Head{1} ##\n" "C-e DEL" "# Head{1} #\n")
     ("# Head|{1} ##\n" "DEL" "# Hea{1} ##\n")))
  ;; With the comment out of sight, both of its sides are the line's end.
  (md-block-id-tests--check
   '(("|Para{1}\nsecond\n" "C-e C-k" "Parasecond{1}\n")
     ("|Para{1}\nsecond line\n" "C-e M-d" "Para line{1}\n")
     ("Pa|ra{1}\nsecond\n" "C-k" "Pa{1}\nsecond\n")
     ("Pa|ra{1}\nsecond\n" "C-SPC C-e C-w" "Pa{1}\nsecond\n")
     ("Pa|ra{1}\nsecond\n" "C-SPC C-n C-w" "Pacond{1}\n")
     ("# He|ad{1} ##\n" "C-k" "# He{1}\n")
     ("|Para{1}\n" "C-e DEL DEL" "Pa{1}\n")
     ("|Para one{1}\n" "C-e M-DEL" "Para {1}\n")
     ("One two{1}\n|second line\n" "M-DEL" "One second line{1}\n")
     ("|Para{1}\n" "C-e C-t" "Paar{1}\n")
     ("|Para{1}\nsecond\n" "C-e C-t x" "Paarx{1}\nsecond\n")
     ("|- item{1}\n- next\n" "C-e DEL" "- ite{1}\n- next\n"))
   '(hidden)))

(ert-deftest md-block-id-shown-comment-can-be-edited ()
  ;; Changes inside a shown comment, and only those, edit the marker itself.
  (pcase-dolist (`(,keys ,result)
                 '(("C-e DEL" "Para <!-- md-block:mb-1111 --")
                   ("C-e DEL >" "Para <!-- md-block:mb-1111 -->")
                   ("C-e DEL DEL DEL x" "Para <!-- md-block:mb-1111 x")
                   ("C-a C-f C-f C-f C-f C-k" "Para")
                   ("C-a C-f C-f C-f C-f C-d" "Para<!-- md-block:mb-1111 -->")
                   ("C-s m b - RET z" "Para <!-- md-block:mb-z1111 -->")
                   ("C-s m b - RET SPC" "Para <!-- md-block:mb- 1111 -->")
                   ("C-s < ! - - RET RET" "Para <!--\n md-block:mb-1111 -->")
                   ("C-a C-f C-f C-f C-f C-SPC C-e C-w" "Para")))
    (md-block-id-tests--with "|Para{1}\nsecond\n"
      (md-block-toggle-ids)
      (setq-local electric-indent-mode nil)
      (md-block-id-tests--keys keys)
      (should (equal (list keys (string-replace (make-string 32 ?1) "1111"
                                                (buffer-substring-no-properties
                                                 (point-min) (point-max))))
                     (list keys (concat result "\nsecond\n"))))
      ;; Whatever is left keeps being plain text.
      (md-block-id-tests--keys "M-> x")
      (should (string-prefix-p (concat (substring result 0 4))
                               (buffer-string)))))
  (md-block-id-tests--with "|Para{1}\n\nEnd{2}\n"
    (md-block-toggle-ids)
    (replace-regexp-in-region " <!-- md-block:.*? -->" "" (point-min))
    (md-block-id-tests--keys "C-a")
    (should (equal (buffer-string) "Para\n\nEnd\n"))))

(ert-deftest md-block-id-damaging-commands-are-repaired ()
  (put 'upcase-region 'disabled nil)
  (md-block-id-tests--check
   '(("|Para{1}\n" "M-u" "PARA{1}\n")
     ("|Para{1}\nsecond\n" "C-e M-u" "Para{1}\nSECOND\n")
     ("|Para{1}\nsecond\n" "C-x h C-x C-u" "PARA{1}\nSECOND\n")))
  (dolist (shown '(nil t))
    ;; Automatic filling may break the line inside the comment.
    (md-block-id-tests--with
        "|Some words that nearly reach the fill column of this line{1}\n"
      (when shown (md-block-toggle-ids))
      (auto-fill-mode 1)
      (md-block-id-tests--keys "C-e SPC x SPC y")
      (should (equal (md-block-id-tests--ids (md-block-id-tests--source))
                     '("1"))))
    (md-block-id-tests--with "Pa|ra{1}\nsecond\n"
      (when shown (md-block-toggle-ids))
      (transient-mark-mode 1)
      (md-block-id-tests--keys "C-SPC C-e DEL")
      (should (equal (md-block-id-tests--source) "Pa{1}\nsecond\n")))))

(ert-deftest md-block-id-motion-needs-one-key ()
  (md-block-id-tests--with "|Para{1}\nsecond\n"
    (md-block-id-tests--keys "C-e C-b")
    (should (= (point) 4))
    (md-block-id-tests--keys "C-e C-f")
    (should (looking-at-p "second"))
    (md-block-id-tests--keys "C-b C-b")
    (should (= (point) 4))
    (md-block-id-tests--keys "C-a C-e C-SPC")
    (should (= (current-column) 4))
    ;; Repeating C-e must not slip to the next line.
    (md-block-id-tests--keys "C-a M-f C-e C-e")
    (should (= (line-number-at-pos) 1))
    (md-block-id-tests--keys "C-n C-a M-b")
    (should (= (point) 1))
    (md-block-id-tests--keys "M-f M-f")
    (should (looking-at-p "\n\\'"))))

(ert-deftest md-block-id-paste-at-line-end ()
  (pcase-dolist (`(,text ,paste ,result)
                 '(("|Para{1}\nsecond\n" " x" "Para x{1}\nsecond\n")
                   ("|Para{1}\n" " x\ny" "Para x{1}\ny\n")
                   ("|Para{1}\n" "\n\ny\n" "Para{1}\n\ny\n\n")
                   ("|- item{1}\n" " x\n- y" "- item x{1}\n- y\n")
                   ("|# Head{1} ##\n" "\ntext" "# Head{1} ##\ntext\n")))
    (dolist (shown '(nil t))
      (md-block-id-tests--with text
        (when shown (md-block-toggle-ids))
        (kill-new paste)
        (md-block-id-tests--keys "C-e C-y")
        (should (equal (md-block-id-tests--source) result))
        (should (equal (md-block-id-tests--ids (md-block-id-tests--source))
                       '("1")))))))

(ert-deftest md-block-id-merging-keeps-first-and-reveals-second ()
  (md-block-id-tests--with "|- one{1}\n- two{2}\n"
    (md-block-id-tests--keys "C-e C-d")
    (should (equal (md-block-id-tests--source) "- one- two{2}{1}\n"))
    (should (equal (md-block-id-tests--ids (md-block-id-tests--source)) '("1")))
    (should (string-search "mb-2222" (md-block-id-tests--visible)))
    (should-not (string-search "mb-1111" (md-block-id-tests--visible)))))

(ert-deftest md-block-id-edits-undo-in-one-step ()
  (pcase-dolist (`(,text ,keys)
                 '(("|Para{1}\nsecond\n" "C-e C-d")
                   ("Pa|ra{1}\nsecond\n" "RET")
                   ("Pa|ra{1}\nsecond\n" "C-k")
                   ("|Para{1}\nsecond\n" "C-k")
                   ("|Para{1}\nsecond\n" "C-e x y")))
    (md-block-id-tests--with text
      (let ((source (buffer-string)))
        (undo-boundary)
        (md-block-id-tests--keys keys)
        (should-not (equal (buffer-string) source))
        (undo-boundary)
        (setq last-command nil)
        (md-block-id-tests--keys "C-/")
        (should (equal (md-block-id-tests--source)
                       (md-block-id-tests--shrink source)))
        (should-not (string-search "md-block:" (md-block-id-tests--visible)))))))

(ert-deftest md-block-id-undo-of-marking-is-respected ()
  (md-block-id-tests--with "|Para\n"
    (cl-letf (((symbol-function 'yes-or-no-p) #'always))
      (md-block-id-tests--keys "M-x md-block-add-id RET"))
    (should (equal (md-block-id-tests--visible) "Para\n"))
    (should (string-search "md-block:mb-" (buffer-string)))
    (undo-boundary)
    (md-block-id-tests--keys "C-/")
    (should (equal (buffer-string) "Para\n"))))

;;;; Copying and cutting

(ert-deftest md-block-id-copy-drops-identities ()
  (dolist (shown '(nil t))
    (md-block-id-tests--with
        "|Para{1}\nmore\n\n# Head{2} ##\n\n```\ncode{1}\n```\n\n`x{2}`\n"
      (when shown (md-block-toggle-ids))
      (md-block-id-tests--keys "C-x h M-w M-> C-y")
      (should (equal (md-block-id-tests--shrink
                      (substring-no-properties (car kill-ring)))
                     "Para\nmore\n\n# Head ##\n\n```\ncode{1}\n```\n\n`x{2}`\n"))
      (should (equal (md-block-id-tests--ids (md-block-id-tests--source))
                     '("1" "2")))
      (md-mode-render)
      (md-block-id-tests--keys "C-x h M-w")
      (should-not (string-search "Head <!--" (car kill-ring)))
      (should-not (string-search "Para <!--" (car kill-ring)))
      (should (string-search "code <!-- md-block:mb-1111" (car kill-ring)))
      (should (eq shown (and (string-search
                              "Para <!--" (md-block-id-tests--visible))
                             t))))))

(ert-deftest md-block-id-copying-only-a-shown-comment-is-literal ()
  (dolist (render '(nil t))
    (dolist (offset '(0 1 19))
      (md-block-id-tests--with "|Para{1}\nmore\n"
        (md-block-toggle-ids)
        (when render (md-mode-render))
        (goto-char (+ 5 offset))
        (set-mark (point))
        (goto-char (+ 5 (length md-block-id-tests--one)))
        (md-block-id-tests--keys "M-w")
        (should-not (get-text-property 0 'invisible (car kill-ring)))
        (should (equal (substring-no-properties (car kill-ring))
                       (substring md-block-id-tests--one offset)))))))

(ert-deftest md-block-id-toggle-and-protection-are-independent ()
  (pcase-dolist (`(,text ,keys)
                 '(("|Para{1}\nmore\n" "C-e SPC x RET y")
                   ("|# Head{1} ##\n" "C-e SPC x RET y")
                   ("|- item{1}\n" "C-e SPC x M-RET y")))
    (let (results)
      (dolist (toggles '(0 1 2 3))
        (md-block-id-tests--with text
          (let ((source (buffer-string)))
            (dotimes (_ toggles) (md-block-toggle-ids))
            (should (equal (buffer-string) source))
            (should-not (buffer-modified-p))
            (md-block-id-tests--keys (concat keys " C-x h M-w"))
            (md-mode-render)
            (md-block-toggle-ids)
            (md-block-toggle-ids)
            (save-buffer)
            (md-mode-show-source)
            (push (list (md-block-id-tests--source)
                        (md-block-id-tests--shrink (md-block-tests--disk "a.md"))
                        (substring-no-properties (car kill-ring)))
                  results))))
      (should (= 1 (length (delete-dups results))))
      (pcase-let ((`(,source ,disk ,copied) (car results)))
        (should (equal source disk))
        (should (equal (md-block-id-tests--ids source) '("1")))
        (should (equal copied (string-replace "{1}" "" source)))))))

(ert-deftest md-block-id-cut-moves-identity-once ()
  (md-block-id-tests--with "|Para{1}\n\nEnd\n"
    (md-block-id-tests--keys "C-k C-k M-> RET C-y")
    (should (equal (md-block-id-tests--source) "\nEnd\n\nPara{1}\n"))
    (should-not (string-search "md-block:" (md-block-id-tests--visible)))
    (md-block-id-tests--keys "RET C-y")
    (should (equal (md-block-id-tests--source)
                   "\nEnd\n\nPara{1}\n\nPara\n"))))

(ert-deftest md-block-id-shown-cut-is-literal ()
  (pcase-dolist (`(,text ,keys ,result ,cut)
                 '(("Pa|ra{1}\nmore\n" "C-k" "Pa\nmore\n" "ra{1}")
                   ("Pa|ra{1}\nmore\n" "C-SPC C-e C-w" "Pa\nmore\n" "ra{1}")
                   ("Pa|ra{1}\nmore\n" "C-SPC C-n C-w" "Pare\n" "ra{1}\nmo")
                   ("|Para{1}\nmore\n" "C-k" "\nmore\n" "Para{1}")
                   ("|Para{1}\nmore\n" "C-S-<backspace>" "more\n" "Para{1}\n")
                   ("|Para{1}\nmore\n" "C-e C-k" "Para{1}more\n" "\n")
                   ("Para{1}\n|more\n" "C-SPC C-n C-w" "Para{1}\n" "more\n")
                   ("Para one|{1}\n" "M-DEL" "Para {1}\n" "one")
                   ("# He|ad{1} ##\n" "C-k" "# He\n" "ad{1} ##")))
    (md-block-id-tests--with text
      (let ((source (md-block-id-tests--source)))
        (md-block-toggle-ids)
        (undo-boundary)
        (md-block-id-tests--keys keys)
        (should (equal (list text keys (md-block-id-tests--source)
                             (md-block-id-tests--shrink
                              (substring-no-properties (car kill-ring))))
                       (list text keys result cut)))
        (undo-boundary)
        (setq last-command nil)
        (md-block-id-tests--keys "C-/")
        (should (equal (md-block-id-tests--source) source)))))
  ;; A cut that ends inside the comment takes exactly that part.
  (md-block-id-tests--with "Pa|ra{1}\nmore\n"
    (md-block-toggle-ids)
    (set-mark (point))
    (search-forward "<!-- ")
    (md-block-id-tests--keys "C-w")
    (should (equal (car kill-ring) "ra <!-- "))
    (should (string-prefix-p "Pamd-block:mb-1" (buffer-string)))))

(ert-deftest md-block-id-shown-paste-is-literal ()
  (let ((id "mb-11111111111111111111111111111111"))
    (md-block-id-tests--with "|Para{1}\n\nEnd\n"
      (md-block-toggle-ids)
      (md-block-id-tests--keys "C-k C-k M-> RET C-y")
      (should (equal (md-block-id-tests--source) "\nEnd\n\nPara{1}\n"))
      (should (md-block-resolve id))
      (md-block-id-tests--keys "RET C-y")
      (should (equal (md-block-id-tests--source)
                     "\nEnd\n\nPara{1}\n\nPara{1}\n"))
      ;; The existing check reports the duplicate instead of choosing one.
      (should-error (md-block-resolve id) :type 'user-error)
      ;; Hiding, or a later edit or paste, does not clean it up.
      (md-block-toggle-ids)
      (kill-new (md-block-id-tests--expand "New{2}\n"))
      (md-block-id-tests--keys "RET C-y x")
      (should (equal (md-block-id-tests--source)
                     "\nEnd\n\nPara{1}\n\nPara{1}\n\nNew{2}\nx")))
    ;; Pasting continues the line like typing; the pasted text is unchanged.
    (md-block-id-tests--with "|Para{1}\n"
      (md-block-toggle-ids)
      (kill-new (md-block-id-tests--expand " x\n\nNew{1}"))
      (md-block-id-tests--keys "C-e C-y")
      (should (equal (md-block-id-tests--source) "Para x{1}\n\nNew{1}\n")))))

(ert-deftest md-block-id-cut-hidden-then-pasted-shown ()
  (md-block-id-tests--with "|Para{1}\n\nEnd\n"
    (md-block-id-tests--keys "C-k")
    (md-block-toggle-ids)
    (md-block-id-tests--keys "M-> RET C-y RET C-y")
    (should (equal (md-block-id-tests--source) "\n\nEnd\n\nPara{1}\nPara{1}"))
    (md-block-toggle-ids)
    ;; Later protection must not mistake these for new insertions.
    (kill-new (md-block-id-tests--expand "New{2}"))
    (md-block-id-tests--keys "RET RET C-y")
    (should (equal (md-block-id-tests--source)
                   "\n\nEnd\n\nPara{1}\nPara{1}\n\nNew{2}"))))

(defun md-block-id-tests--native-fill (text shown)
  "Return shortened TEXT after `fill-paragraph' without any protection.
SHOWN says whether its identities are shown."
  (with-temp-buffer
    (insert (md-block-id-tests--expand text))
    (delay-mode-hooks (md-mode))
    (when shown (md-block-toggle-ids))
    (remove-hook 'post-command-hook #'md-block-ids--post-command t)
    (goto-char (point-min))
    (fill-paragraph)
    (md-block-id-tests--source)))

(ert-deftest md-block-id-fill-is-native ()
  (should (eq (key-binding (kbd "M-q")) #'fill-paragraph))
  (dolist (shown '(nil t))
    (dolist (text '("Para one{1}\nsecond line\n"
                    "Some words that nearly reach the fill column of this line{1}\n"
                    "One line that has many more words than fit before the fill column{1}\n"
                    "第一行{1}\n第二行\n"
                    "- item{1}\n  more\n"
                    "Short{1}\n"))
      (md-block-id-tests--with (concat "|" text)
        (when shown (md-block-toggle-ids))
        (md-block-id-tests--keys "M-q")
        (should (equal (list shown text (md-block-id-tests--source))
                       (list shown text
                             (md-block-id-tests--native-fill text shown)))))
      ;; Another command afterwards does not move the comment back either.
      (md-block-id-tests--with (concat "|" text)
        (when shown (md-block-toggle-ids))
        (md-block-id-tests--keys "M-q C-a C-f C-b")
        (should (equal (md-block-id-tests--source)
                       (md-block-id-tests--native-fill text shown))))))
  ;; Joining lines leaves the comment inside the text, so it is inactive.
  (dolist (shown '(nil t))
    (md-block-id-tests--with "|Para one{1}\nsecond line\n"
      (when shown (md-block-toggle-ids))
      (undo-boundary)
      (md-block-id-tests--keys "M-q")
      (should-not (md-block-id-tests--ids (md-block-id-tests--source)))
      (undo-boundary)
      (setq last-command nil)
      (md-block-id-tests--keys "C-/")
      (should (equal (md-block-id-tests--source)
                     "Para one{1}\nsecond line\n")))))

(ert-deftest md-block-id-cut-outside-commands-keeps-later-protection ()
  (md-block-id-tests--with "|Para{1}\n\nEnd\n"
    (md-block-toggle-ids)
    (kill-region (- (point-max) 4) (point-max))
    (md-block-ids-refresh)
    (md-block-id-tests--keys "C-e x")
    (should (equal (md-block-id-tests--source) "Parax{1}\n\n"))))

(ert-deftest md-block-id-cut-undone-then-pasted-is-a-copy ()
  (md-block-id-tests--with "|Para{1}\n\nEnd\n"
    (undo-boundary)
    (md-block-id-tests--keys "C-k")
    (undo-boundary)
    (md-block-id-tests--keys "C-/ M-> C-y")
    (should (equal (md-block-id-tests--source) "Para{1}\n\nEnd\nPara"))))

(ert-deftest md-block-id-cut-to-another-note ()
  (dolist (close '(nil t))
    (md-block-id-tests--with "|Para{1}\n\nEnd\n"
      (let ((first (current-buffer)))
        (md-block-id-tests--keys "C-k")
        (switch-to-buffer (md-block-tests--buffer "b.md"))
        (md-block-id-tests--keys "C-y RET RET")
        (should (equal (md-block-id-tests--source) "Para{1}\n\nOther\n"))
        (when close (save-buffer) (kill-buffer))
        (switch-to-buffer first)
        (md-block-id-tests--keys "M-> C-y")
        (should (equal (md-block-id-tests--source) "\n\nEnd\nPara"))))))

(ert-deftest md-block-id-duplicate-line-keeps-one-identity ()
  (dolist (shown '(nil t))
    (md-block-id-tests--with "|Para{1}\n"
      (when shown (md-block-toggle-ids))
      (duplicate-line)
      (md-block-id-tests--keys "C-a")
      (should (equal (md-block-id-tests--source) "Para{1}\nPara\n")))))

(ert-deftest md-block-id-existing-duplicates-are-left-alone ()
  (md-block-id-tests--with "|Para{1}\n\nCopy{1}\n"
    (md-block-id-tests--keys "x")
    (should (equal (md-block-id-tests--source) "xPara{1}\n\nCopy{1}\n"))
    (should-error (md-block-resolve "mb-11111111111111111111111111111111")
                  :type 'user-error)))

(ert-deftest md-block-id-reordering-commands-keep-identities ()
  (md-block-id-tests--with "- one{1}\n|- two{2}\n"
    (md-block-id-tests--keys "M-<up>")
    (should (equal (md-block-id-tests--source) "- two{2}\n- one{1}\n"))
    (goto-char (point-max)) (forward-line -1)
    (md-block-id-tests--keys "C-x C-t")
    (should (equal (md-block-id-tests--source) "- one{1}\n- two{2}\n")))
  (md-block-id-tests--with "# One{1}\n\na\n\n# |Two{2}\n\nb\n\n"
    (md-block-id-tests--keys "M-<up>")
    (should (equal (md-block-id-tests--ids (md-block-id-tests--source)) '("2" "1")))
    (md-block-id-tests--keys "M-<right>")
    (should (string-prefix-p "## Two{2}\n" (md-block-id-tests--source)))))

(ert-deftest md-block-id-region-markup-keeps-identity-outside ()
  (md-block-id-tests--with "Pa|ra{1}\n"
    (md-block-toggle-ids)
    (transient-mark-mode 1)
    (push-mark (pos-eol) t t)
    (md-mode-insert-link 'web "http://x.y")
    (md-block-id-tests--keys "C-a")
    (should (equal (md-block-id-tests--source) "Pa[ra](http://x.y){1}\n")))
  (md-block-id-tests--with "Pa|ra{1}\n"
    (transient-mark-mode 1)
    (push-mark (pos-eol) t t)
    (md-mode-insert-link 'web "http://x.y")
    (md-block-id-tests--keys "C-a")
    (should (equal (md-block-id-tests--source) "Pa[ra](http://x.y){1}\n")))
  (md-block-id-tests--with "|Para{1}\n"
    (transient-mark-mode 1)
    (push-mark (pos-eol) t t)
    (md-mode-insert-code)
    (md-block-id-tests--keys "C-a")
    (should (equal (md-block-id-tests--source) "`Para`{1}\n"))))

(ert-deftest md-block-id-indirect-clone-is-independent ()
  (md-block-id-tests--with "|Para{1}\nsecond\n"
    (let ((base (current-buffer)) (clone (clone-indirect-buffer "clone" nil)))
      (unwind-protect
          (progn
            (switch-to-buffer clone)
            (md-block-id-tests--keys "C-e x")
            (should (equal (md-block-id-tests--source) "Parax{1}\nsecond\n")))
        (kill-buffer clone))
      (switch-to-buffer base)
      (md-block-id-tests--keys "M-< C-e RET y")
      (should (memq #'md-block-ids--post-command post-command-hook))
      (should (equal (md-block-id-tests--source) "Parax{1}\ny\nsecond\n")))))

(ert-deftest md-block-id-inserted-link-hides-its-target ()
  (md-block-id-tests--with "|Para\n"
    (cl-letf (((symbol-function 'yes-or-no-p) #'always)
              ((symbol-function 'completing-read)
               (lambda (_ choices &rest _)
                 (car (cl-find-if (lambda (choice)
                                    (string-search "Other" (car choice)))
                                  choices)))))
      ;; The command has no key of its own; give it one in this buffer.
      (let ((map (make-sparse-keymap)))
        (keymap-set map "<f5>" #'md-block-insert-link)
        (use-local-map (make-composed-keymap map (current-local-map))))
      (md-block-id-tests--keys "C-e <f5>"))
    (should (string-match "Para\\[b\\](md-block:\\(mb-[0-9a-f]+\\))" (buffer-string)))
    (let ((id (match-string 1 (buffer-string))))
      (switch-to-buffer (md-block-tests--buffer "b.md"))
      (md-block-id-tests--keys "C-e x")
      (should (equal (md-block-id-tests--visible) "Otherx\n"))
      (should (equal (plist-get (md-block-resolve id) :file) buffer-file-name))
      (should (= 1 (length (md-block-backlinks id)))))))

(ert-deftest md-block-id-revert-is-not-edited ()
  (md-block-id-tests--with "|Para{1}\n"
    (let ((text (md-block-id-tests--expand "Para{1}\n\nCopy{1}\n")))
      (write-region text nil buffer-file-name nil 'silent)
      (revert-buffer t t)
      (md-block-id-tests--keys "C-a")
      (should (equal (buffer-string) text))
      (should-not (buffer-modified-p)))))

;;;; Block commands

(ert-deftest md-block-id-links-moves-and-undo-after-edits ()
  (dolist (shown '(nil t))
    (let ((id "mb-11111111111111111111111111111111"))
      (md-block-id-tests--with
       (format "|Para{1}\n\nLocal [p](md-block:%s)\n" id)
       (when shown (md-block-toggle-ids))
       (with-current-buffer (md-block-tests--buffer "b.md")
         (when shown (md-block-toggle-ids))
         (goto-char (point-max))
         (insert (format "\nFar [p](md-block:%s)\n" id)))
       (md-block-id-tests--keys "C-e SPC e d i t RET m o r e")
       (should (= 2 (length (md-block-backlinks id))))
       (md-block-open-link (concat "md-block:" id))
       (should (looking-at-p "Para edit"))
       ;; The special copy still has no identity, and hides nothing.
       (md-block-copy)
       (should (equal (car kill-ring) "Para edit\nmore\n"))
       ;; Same-note move and ordinary undo.
       (undo-boundary)
       (md-block-move (md-syntax-block-at) (current-buffer) (point-max))
       (md-block-id-tests--keys "C-a")
       (should (string-suffix-p "Para edit{1}\nmore\n" (md-block-id-tests--source)))
       (should (eq shown (and (string-search "<!--" (md-block-id-tests--visible))
                              t)))
       (undo-boundary)
       (setq last-command nil)
       (md-block-id-tests--keys "C-/")
       (should (string-prefix-p "Para edit{1}\nmore\n" (md-block-id-tests--source)))
       ;; Cross-note move and dedicated undo.
       (cl-letf (((symbol-function 'yes-or-no-p) #'always))
         (goto-char (point-min))
         (md-block-move (md-syntax-block-at) (md-block-tests--buffer "b.md")
                        (with-current-buffer (md-block-tests--buffer "b.md")
                          (point-max)))
         (should (string-suffix-p "b.md" (plist-get (md-block-resolve id) :file)))
         (should (= 2 (length (md-block-backlinks id))))
         (should (string-search id (md-block-tests--disk "b.md")))
         (md-block-id-tests--keys "C-a")
         (md-block-undo-move))
       (should (string-suffix-p "a.md" (plist-get (md-block-resolve id) :file)))
       (should (string-search id (md-block-tests--disk "a.md")))
       (should-not (string-search "<!-- md-block:" (md-block-tests--disk "b.md")))))))

(provide 'md-block-id-tests)

;;; md-block-id-tests.el ends here
