;;; md-store-benchmark.el --- Measure local note indexes -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run each size in a fresh batch process.  Only synthetic notes under a
;; temporary root are used.  Creation and cleanup are outside the timers;
;; the filesystem cache is warm, the Elisp index starts empty.

;;; Code:

(require 'cl-lib)
(require 'md-mode)
(require 'md-database)

(declare-function md-store-sync "md-store" (&optional full file))
(declare-function md-store-query "md-store" (store query))
(declare-function md-store-count "md-store" (store))
(defvar md-store--current)
(defvar md-store-cache-directory)
(defvar md-store-background)
(declare-function md-store-block-count "md-store" (store))
(declare-function md-store-update "md-store" (file))
(declare-function md-store-network "md-store" (store))
(declare-function md-store-relations "md-store" (store file))
(declare-function md-store-clear "md-store" ())

(defvar md-store-benchmark-extra-paragraphs 0
  "Additional ordinary paragraphs per fixture for denser workloads.")

(defun md-store-benchmark--note (i count)
  "Make fixture I in a ring of COUNT short Chinese and English notes."
  (concat
   (format (concat "---\ncategory: c%d\nstatus: %s\nrating: %d\ntags: topic%d\n---\n\n"
                   "# 笔记 %d\n\n清晨在海边读书。 #reading [next](md-block:mb-%032x)"
                   " <!-- md-block:mb-%032x -->\n")
           (% i 10) (if (zerop (% i 3)) "open" "closed")
           (1+ (% (/ i 10) 5)) (% i 30) i (% (1+ i) count) i)
   (cl-loop repeat md-store-benchmark-extra-paragraphs
            concat (concat "\n" (make-string 70 ?海) "。\n"))))

(defun md-store-benchmark--rss ()
  "Return resident memory in MiB when the host reports it."
  (/ (or (alist-get 'rss (process-attributes (emacs-pid))) 0) 1024.0))

(defun md-store-benchmark--measure (name repeats fn)
  "Time FN over REPEATS, printing NAME and milliseconds; return last value."
  (let ((gc-start gcs-done) (gc-time gc-elapsed) times result)
    (dotimes (_ repeats)
      (let ((start (current-time)))
        (setq result (funcall fn))
        (when (and (display-graphic-p) (derived-mode-p 'md-database-mode))
          (redisplay t))
        (push (* 1000 (float-time (time-subtract (current-time) start))) times)))
    (setq times (sort times #'<))
    (princ (format "%s n=%d median=%.3f p95=%.3f max=%.3f gc=%d gc-ms=%.3f\n"
                   name repeats (nth (/ repeats 2) times)
                   (nth (1- (ceiling (* repeats 0.95))) times)
                   (car (last times)) (- gcs-done gc-start)
                   (* 1000 (- gc-elapsed gc-time))))
    result))

(defun md-store-benchmark--type (name)
  "Measure typing with forced redisplay in a disposable GUI note under NAME."
  (when (display-graphic-p)
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (insert "清晨在海边读书。\n\n")
        (md-mode)
        (goto-char 5)
        (redisplay t)
        (let ((inhibit-message t))
          (md-store-benchmark--measure
           name 200 (lambda () (execute-kbd-macro "x") (redisplay t))))))))

(defun md-store-benchmark--index (count file)
  "Benchmark the index over COUNT notes, including changes to FILE."
  (garbage-collect)
  (let* ((initial (md-store-benchmark--rss))
         (measure #'md-store-benchmark--measure)
         (store (funcall measure "cold" 1 #'md-store-sync))
         (query '(and (= "category" "c0") (= "status" "open") (>= "rating" 4)))
         (matches (cl-loop for i below count by 30
                           count (>= (1+ (% (/ i 10) 5)) 4))))
    (unless (and (= (md-store-count store) count)
                 (= (md-store-block-count store)
                    (* count (+ 2 md-store-benchmark-extra-paragraphs))))
      (error "Wrong index size"))
    (funcall measure "forced-gc" 3 #'garbage-collect)
    (princ (format "blocks=%d rss-before=%.1f rss-index=%.1f diff=%.1f\n"
                   (md-store-block-count store) initial
                   (md-store-benchmark--rss) (- (md-store-benchmark--rss) initial)))
    (funcall measure "warm-sync" 51 #'md-store-sync)
    (funcall measure "full-reconcile" 1 (lambda () (md-store-sync t)))
    (let ((hits (funcall measure "compound" 101
                         (lambda () (md-store-query store query)))))
      (unless (= matches (length hits)) (error "Wrong query results"))
      (princ (format "hits=%d\n" matches)))
    (let ((rows (funcall measure "relations" 101
                         (lambda () (md-store-relations store file)))))
      (unless (and (= 1 (length (car rows))) (= 1 (length (cadr rows))))
        (error "Wrong relationship counts")))
    (let ((iteration 0))
      (funcall measure "change-one-including-write" 31
               (lambda ()
                 (write-region
                  (concat (md-store-benchmark--note 0 count)
                          (make-string (cl-incf iteration) ?x))
                  nil file nil 'silent)
                 (md-store-update file))))
    (let ((net (funcall measure "graph" 1 (lambda () (md-store-network store)))))
      (unless (= count (length (plist-get net :edges)))
        (error "Wrong number of edges")))
    (princ (format "rss-graph=%.1f\n" (md-store-benchmark--rss)))))

(defun md-store-benchmark-run (count &optional baseline)
  "Measure COUNT new files; use BASELINE for the pre-index implementation."
  (let* ((root (file-truename (make-temp-file "md-store-measure-" t)))
         (md-block-directory root)
         (md-store--current nil)
         (md-store-background nil)
         (md-store-cache-directory (make-temp-file "md-benchmark-cache-" t))
         (default-directory (file-name-as-directory root))
         (gc-cons-percentage 0.1)
         (coding-system-for-write 'utf-8-unix)
         (file (expand-file-name "n00000.md" root)))
    (unwind-protect
        (progn
          (princ (format "Emacs %s count=%d baseline=%s bytes/sample=%d\n"
                         emacs-version count baseline
                         (string-bytes (md-store-benchmark--note 0 count))))
          (dotimes (i count)
            (write-region (md-store-benchmark--note i count)
                          nil (format "n%05d.md" i) nil 'silent))
          (md-store-benchmark--type "gui-before")
          (if baseline
              (let ((net (md-store-benchmark--measure
                          "old-graph" 1 #'md-notes--network)))
                (unless (= count (length (plist-get net :edges)))
                  (error "Invalid baseline graph")))
            (md-store-benchmark--index count file))
          (garbage-collect)
          (md-store-benchmark--type "gui-indexed")
          (with-temp-buffer
            (md-database-mode)
            (when (display-graphic-p) (switch-to-buffer (current-buffer)))
            (md-store-benchmark--measure
             "open-table" 1 (if baseline #'md-database-refresh
                               (lambda () (md-database-refresh 'warm))))
            (princ (format "rendered-rows=%d\n" (length tabulated-list-entries)))
            (md-store-benchmark--measure
             "filter+redraw" 5 (lambda () (md-database-filter "·category" "c0")))
            (unless baseline
              (setq md-database--filter nil
                    md-database--conditions '((= "category" "c0")
                                              (= "status" "open") (>= "rating" 4)))
              (md-store-benchmark--measure "compound+redraw" 21 #'md-database--draw)
              (unless (= md-database--count
                         (cl-loop for i below count by 30
                                  count (>= (1+ (% (/ i 10) 5)) 4)))
                (error "Filtered table disagrees with query")))
            (princ (format "rss-table=%.1f\n" (md-store-benchmark--rss)))))
      (unless baseline (md-store-clear))
      (delete-directory md-store-cache-directory t)
      (delete-directory root t))))

(provide 'md-store-benchmark)
;;; md-store-benchmark.el ends here
