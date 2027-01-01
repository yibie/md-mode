;;; md-align.el --- Line up columns of text in any font -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Columns padded with spaces line up only when every character is one or
;; two cells wide.  Measuring each text as it is drawn lines them up in any
;; mix of fonts, scripts and sizes.
;;
;; This file knows nothing about Markdown and depends only on Emacs.  Text
;; terminals have no pixels to measure; callers keep their own fallback.

;;; Code:

(require 'subr-x)

;;;; Measurement

(defun md-align-pixels (string &optional window face append)
  "Return the width of STRING in pixels, as drawn in the current buffer.
Measure in WINDOW and the buffer that it shows, if given; that honors
the fonts and the text scale of the buffer in every Emacs version.  Add
FACE to STRING first, below its own faces when APPEND is non-nil.
Buffer, point and undo history are left untouched."
  (cond
   ((string-empty-p string) 0)
   ((not window)
    (let ((probe (copy-sequence string)))
      (when face (add-face-text-property 0 (length probe) face append probe))
      ;; Emacs 31 added the buffer, which may remap its default face.
      (apply #'string-pixel-width probe
             (when (>= emacs-major-version 31) (list (current-buffer))))))
   (t
    (with-current-buffer (window-buffer window)
      (let ((probe (copy-sequence string))
            (display-line-numbers nil))
        (when face (add-face-text-property 0 (length probe) face append probe))
        (put-text-property 0 (length probe) 'fontified t probe)
        (remove-text-properties 0 (length probe)
                                '(line-prefix nil wrap-prefix nil) probe)
        (save-excursion
          (save-restriction
            (widen)
            (with-silent-modifications
              (let ((start (point-max)))
                (goto-char start)
                (insert probe)
                (unwind-protect
                    (let ((end (point)))
                      (narrow-to-region start end)
                      (car (window-text-pixel-size window start end 100000)))
                  (delete-region start (+ start (length probe)))))))))))))

;;;; Grapheme clusters

(defun md-align--grapheme-end (text start)
  "Return the end of the grapheme cluster of TEXT that begins at START."
  (let* ((length (length text))
         (end (1+ start))
         (regional (lambda (char) (and char (<= #x1F1E6 char #x1F1FF)))))
    (when (and (< end length)
               (funcall regional (aref text start))
               (funcall regional (aref text end)))
      (setq end (1+ end)))
    (let ((done nil))
      (while (and (not done) (< end length))
        (let ((char (aref text end)))
          (cond
           ((eq char #x200D) (setq end (min length (+ end 2))))
           ((or (zerop (char-width char)) (<= #x1F3FB char #x1F3FF))
            (setq end (1+ end)))
           (t (setq done t))))))
    end))

(defun md-align-grapheme-ends (text start)
  "Return the ends of the grapheme clusters of TEXT after START."
  (let ((ends nil)
        (pos start))
    (while (< pos (length text))
      (setq pos (md-align--grapheme-end text pos))
      (push pos ends))
    (nreverse ends)))

(provide 'md-align)
;;; md-align.el ends here
