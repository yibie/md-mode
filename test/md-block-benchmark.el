;;; md-block-benchmark.el --- Isolated end-to-end measurement -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Run manually with -L test and an existing TextUI load path.  Generation and
;; cleanup are outside the timer; the filesystem cache is warm from creation.

;;; Code:

(require 'md-block-tests)

(defun md-block-benchmark-run (count)
  "Measure keyboard selection, move, lookup, backlinks and undo across COUNT notes."
  (let ((id md-block-tests--id))
    (md-block-tests--notes
     `(("a.md" . ,(format "Payload <!-- md-block:%s -->\n" id))
       ("b.md" . "Destination\n")
       ("links.md" . ,(format "[Original hint](md-block:%s)\n" id)))
     (dotimes (index (- count 3))
       (write-region (format "Note %d\n\nOrdinary text.\n" index) nil
                     (expand-file-name (format "sample-%05d.md" index) root)
                     nil 'silent))
     (let ((start (float-time)) moved resolved finished)
       (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                 ((symbol-function 'completing-read)
                  (lambda (prompt collection &rest _)
                    (if (string-prefix-p "Landing" prompt)
                        (car (seq-find (lambda (entry)
                                         (string-prefix-p "b.md" (car entry)))
                                       collection))
                      "after"))))
         (with-current-buffer (md-block-tests--buffer "a.md")
           (goto-char 1)
           (call-interactively #'md-block-move-to))
         (setq moved (float-time))
         (should (equal (file-name-nondirectory
                         (plist-get (md-block-resolve id) :file)) "b.md"))
         (should (= 1 (length (md-block-backlinks id))))
         (setq resolved (float-time))
         (md-block-undo-move)
         (setq finished (float-time)))
       (princ (format
               "notes=%d selection+move=%.3fs resolve+backlinks=%.3fs undo=%.3fs end-to-end=%.3fs\n"
               count (- moved start) (- resolved moved)
               (- finished resolved) (- finished start)))))))

(provide 'md-block-benchmark)
;;; md-block-benchmark.el ends here
