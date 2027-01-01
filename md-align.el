;;; md-align.el --- Line up columns of text in any font -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Columns padded with spaces line up only when every character is one or
;; two cells wide.  Here each text is measured as it is drawn, cut to the
;; room it has, and followed by a stretch of space that ends at an absolute
;; position.  Errors therefore never add up along a line, whatever fonts,
;; scripts and sizes it mixes.
;;
;; This file knows nothing about Markdown and depends only on Emacs.  Text
;; terminals have no pixels to measure; callers keep their own fallback.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)

;;;; Measurement

(defun md-align-window ()
  "Return a graphical window showing the current buffer, or nil."
  (when-let* ((window (get-buffer-window (current-buffer) t))
              ((display-graphic-p (window-frame window))))
    window))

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

(defun md-align-unit (&optional window)
  "Return the pixels of one column of `:align-to' in WINDOW.
This is the width of a character of the frame, whatever the font or the
text scale of a buffer."
  (frame-char-width (and window (window-frame window))))

(defun md-align-scale (&optional window)
  "Return how many columns one digit of text takes in WINDOW, at least 1.
It exceeds 1 where the text of the buffer is scaled up."
  (if (or window (display-graphic-p))
      (max 1 (/ (md-align-pixels "0000000000" window)
                (* 10.0 (md-align-unit window))))
    1))

;;;; Cutting text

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

(defun md-align-fit (text pixels &optional window)
  "Return TEXT, cut with an ellipsis where it is wider than PIXELS.
Measure in WINDOW as `md-align-pixels' does, and keep grapheme clusters
whole.  At least the ellipsis remains."
  (if (<= (md-align-pixels text window) pixels)
      text
    (let* ((ends (vconcat [0] (md-align-grapheme-ends text 0)))
           (cut (lambda (i)
                  (let ((end (aref ends i)))
                    (concat (substring text 0 end)
                            (propertize "…" 'face (get-text-property
                                                   (max 0 (1- end)) 'face text))))))
           (low 0)
           (high (- (length ends) 2)))
      ;; LOW always fits, or is the ellipsis alone.
      (while (< low high)
        (let ((middle (/ (+ low high 1) 2)))
          (if (<= (md-align-pixels (funcall cut middle) window) pixels)
              (setq low middle)
            (setq high (1- middle)))))
      (funcall cut low))))

;;;; Tables of Tabulated List mode

(defun md-align-print-entry (id columns)
  "Insert the entry ID with its COLUMNS at point.
Use this as `tabulated-list-printer'.  Unlike the default, which counts
characters, it cuts and aligns cells by the pixels they take, so wide
text never pushes the following columns away.  The header line uses the
same positions.  Leave text terminals and entries with buttons or images
to `tabulated-list-print-entry'."
  (let ((window (md-align-window)))
    (if (and (or window (and (display-graphic-p)
                             (not (get-buffer-window (current-buffer) t))))
             (seq-every-p #'stringp columns))
        (md-align--insert-entry id columns window)
      (tabulated-list-print-entry id columns))))

(defun md-align--insert-entry (id columns window)
  "Insert the entry ID with COLUMNS, measured in WINDOW."
  (let* ((unit (md-align-unit window))
         (column (max 0 tabulated-list-padding))
         (beginning (point))
         (from beginning)
         (used 0)
         (last (1- (length tabulated-list-format)))
         (inhibit-read-only t)
         previous)
    (cl-loop
     for cell across columns
     for (name width _sort . properties) across tabulated-list-format
     for n from 0
     ;; A mark such as % may be wider than its one-column cell.  It has
     ;; the padding to grow into, and an ellipsis would say nothing.
     for text = (if (or (= n last) (<= (string-width cell) 1)) cell
                  (md-align-fit cell (* width unit) window))
     for padding = (max 1 (- column used))
     for stop = (if (plist-get properties :right-align)
                    (- (* (+ column width) unit) (md-align-pixels text window))
                  (* column unit))
     do
     ;; Keep enough spaces for a readable plain copy of the line.
     (insert (propertize (make-string padding ?\s)
                         'display `(space :align-to (,stop))))
     (when previous
       (put-text-property from (point) 'tabulated-list-column-name previous)
       (setq from (point)))
     (setq previous name
           used (+ used padding (string-width text))
           column (+ column width (or (plist-get properties :pad-right) 1)))
     (insert (if (or (string-empty-p text) (get-text-property 0 'help-echo text))
                 (bidi-string-mark-left-to-right text)
               (propertize (bidi-string-mark-left-to-right text)
                           'help-echo (concat name ": " cell)))))
    (when previous
      (put-text-property from (point) 'tabulated-list-column-name previous))
    (insert ?\n)
    (add-text-properties beginning (point)
                         `(tabulated-list-id ,id tabulated-list-entry ,columns))))

(provide 'md-align)
;;; md-align.el ends here
