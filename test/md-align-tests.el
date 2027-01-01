;;; md-align-tests.el --- Test columns in proportional fonts -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Batch Emacs has no fonts, so characters get made-up widths: an i is 3
;; pixels wide, a W 12, Han characters 14 and everything else 7.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'md-align)
(require 'md-mode)

(defun md-align-tests--width (string &rest _)
  "Return the made-up pixel width of STRING, honoring fixed spaces."
  (cl-loop for i below (length string)
           for display = (get-text-property i 'display string)
           for char = (aref string i)
           sum (cond ((eq (car-safe display) 'space)
                      (car (plist-get (cdr display) :width)))
                     ((eq char #x200B) 0)
                     ((eq char ?i) 3)
                     ((eq char ?W) 12)
                     ((memq char '(?─ ?│ ?┌ ?┬ ?┐ ?├ ?┼ ?┤ ?└ ?┴ ?┘)) 7)
                     ((= (char-width char) 2) 14)
                     (t 7))))

(defmacro md-align-tests--graphical (&rest body)
  "Run BODY as if in a graphical frame with 7-pixel columns."
  (declare (indent 0) (debug t))
  `(save-window-excursion
     (with-temp-buffer
       (switch-to-buffer (current-buffer))
       (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
                 ((symbol-function 'window-font-width) (lambda (&rest _) 7))
                 ((symbol-function 'md-align-pixels) #'md-align-tests--width))
         ,@body))))

(ert-deftest md-align-table-rules-have-no-gaps ()
  (let ((widget (widget-convert 'md-render-table-widget :value
                                "| 名称 iii | W |\n| --- | ---: |\n| iiii | WWWW WWWW WWWW |\n| 中文 | `ii` |\n")))
    (md-align-tests--graphical
      (cl-letf (((symbol-function 'md-render--table-char-pixel-width) (lambda (_) 7))
                ((symbol-function 'md-render--window-columns) (lambda (_) 1000)))
        (dolist (width '(60 22 18))
          (let* ((text (md-render--table-widget-layout widget width))
                 (lines (split-string text "\n"))
                 (total (md-align-tests--width (car lines))))
            (should (<= total (* 7 width)))
            (dolist (line lines)
              (should (= total (md-align-tests--width line)))
              ;; Rules consist of glyphs alone.
              (when (string-match-p "─" line)
                (should-not (text-property-not-all 0 (length line) 'display nil line))))
            (dolist (word '("iiii" "中文" "WWWW"))
              (should (string-search word text)))))
        ;; Cells follow the font around the table; borders do not.
        (let* ((text (md-render--table-widget-layout widget 60))
               (faces (lambda (string)
                        (ensure-list (get-text-property (string-search string text) 'face text)))))
          (should-not (memq 'fixed-pitch (funcall faces "iiii")))
          (should (memq 'md-render-table (funcall faces "iiii")))
          (should (memq 'fixed-pitch (funcall faces "│")))
          (should (memq 'fixed-pitch (funcall faces "─"))))))))

;; The editable source shows table rows in `fixed-pitch'; rendering must not
;; carry that over.
(ert-deftest md-align-rendered-cells-leave-the-source-font ()
  (md-align-tests--graphical
    (cl-letf (((symbol-function 'md-render--table-char-pixel-width) (lambda (_) 7))
              ((symbol-function 'md-render--window-columns) (lambda (_) 60))
              ((symbol-function 'window-body-width) (lambda (&optional _ pixels) (if pixels 420 60)))
              ((symbol-function 'md-render--table-apply-height-scaling) #'identity))
      (insert "| Name | Code |\n| --- | --- |\n| **bold** plain | `code` |\n")
      (md-mode)
      (font-lock-ensure)
      (goto-char (point-min))
      (should (memq 'fixed-pitch (ensure-list (get-text-property (+ 2 (point)) 'face))))
      (md-mode-render)
      (dolist (word '("Name" "bold" "plain" "code"))
        (goto-char (point-min))
        (let (case-fold-search) (search-forward word))
        (let ((faces (ensure-list (get-text-property (match-beginning 0) 'face))))
          (should (memq 'md-render-table faces))
          (should-not (memq 'fixed-pitch faces))
          (pcase word
            ("bold" (should (memq 'md-render-bold faces)))
            ("code" (should (memq 'md-render-inline-code faces)))))))))

;; Stand in for the face of `markdown-mode', which may not be installed.
(defface md-align-tests-table '((t :inherit fixed-pitch :foreground "red" :weight bold))
  "Face with a color and a font."
  :group 'md-render)

(ert-deftest md-align-reuses-only-the-colors-of-markdown-tables ()
  (should (equal '(:foreground "red") (md-mode--face-colors 'md-align-tests-table)))
  (should-not (md-mode--face-colors 'fixed-pitch)))

(provide 'md-align-tests)
;;; md-align-tests.el ends here
