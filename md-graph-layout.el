;;; md-graph-layout.el --- Arrange and draw a concept map -*- lexical-binding: t; -*-

;; Copyright (C) 2026 yibie
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Layout is a bounded, deterministic computation on visible objects.
;; A short spring pass follows a topology-based seed.  There is no idle
;; simulation, source parsing or index access while drawing or dragging.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'svg)

(cl-defstruct (md-graph--dot (:constructor md-graph--make-dot))
  "One visible concept.  ITEM is the original action target."
  key title item half x y home color peers (dx 0.0) (dy 0.0))

(cl-defstruct (md-graph--scene (:constructor md-graph--make-scene))
  "A single page's geometry and directed, labelled edges."
  width height dots edges)

(defun md-graph--clamp (n lo hi)
  "Clamp N to the range from LO to HI."
  (max lo (min n hi)))

(defun md-graph--place (scene dot x y)
  "Position DOT in SCENE at X and Y, keeping its label in bounds."
  (let ((margin (+ 14 (md-graph--dot-half dot))))
    (setf (md-graph--dot-x dot)
          (md-graph--clamp x margin (- (md-graph--scene-width scene) margin))
          (md-graph--dot-y dot)
          (md-graph--clamp y 32 (- (md-graph--scene-height scene) 32)))))

(defun md-graph--seed (scene)
  "Grow branches from the first concept in SCENE, then place other islands."
  (let* ((dots (md-graph--scene-dots scene))
         (width (md-graph--scene-width scene))
         (height (md-graph--scene-height scene))
         (island 0)
         (color 0))
    (dolist (root dots)
      (unless (md-graph--dot-x root)
        (let ((angle (* island 2.39996))
              (radius (if (zerop island) 0.0 (+ 0.19 (* 0.08 (% island 4))))))
          (md-graph--place scene root
                           (* width (+ 0.5 (* radius (cos angle))))
                           (* height (+ 0.5 (* radius (sin angle)))))
          (when (> island 0) (setf (md-graph--dot-color root) (cl-incf color)))
          (cl-incf island)
          (let ((queue (list (cons root angle))))
            (while queue
              (pcase-let* ((`(,parent . ,bearing) (pop queue))
                           (children (seq-remove #'md-graph--dot-x
                                                 (md-graph--dot-peers parent)))
                           (n (length children))
                           (spread (cond ((eq root parent) float-pi)
                                         ((> n 4) 2.62)
                                         (t 1.48))))
                (cl-loop for child in children for i from 0
                         for theta = (+ bearing (* spread (- (/ (+ i 0.5) n) 0.5) 2)
                                        (if (eq root parent) 0.36 0.0))
                         for reach = (if (eq root parent)
                                         (+ 0.29 (* 0.065 (% i 3))) 0.28)
                         do
                         (setf (md-graph--dot-color child)
                               (or (md-graph--dot-color parent) (cl-incf color)))
                         (md-graph--place
                          scene child
                          (+ (md-graph--dot-x parent) (* width reach (cos theta)))
                          (+ (md-graph--dot-y parent) (* height reach (sin theta))))
                         (setq queue (nconc queue (list (cons child theta)))))))))))))

(defun md-graph--force (a b)
  "Accumulate a spring and spacing force for concepts A and B."
  (let* ((dx (- (md-graph--dot-x a) (md-graph--dot-x b)))
         (dy (- (md-graph--dot-y a) (md-graph--dot-y b)))
         (dist (max 1.0 (sqrt (+ (* dx dx) (* dy dy)))))
         (pad (+ (md-graph--dot-half a) (md-graph--dot-half b)))
         (length (+ 108 (* pad (/ (abs dx) dist))))
         (force (- (/ 38000.0 (+ 200 (* dist dist)))
                   (if (memq b (md-graph--dot-peers a))
                       (* 0.055 (- dist length)) 0.0)))
         (fx (* force (/ dx dist)))
         (fy (* force (/ dy dist)))
         (ox (- (+ pad 26) (abs dx)))
         (oy (- 77 (abs dy))))
    (when (and (> ox 0) (> oy 0))
      (if (< ox oy)
          (cl-incf fx (* ox (if (< dx 0) -0.45 0.45)))
        (cl-incf fy (* oy (if (< dy 0) -0.45 0.45)))))
    (cl-incf (md-graph--dot-dx a) fx)
    (cl-incf (md-graph--dot-dy a) fy)
    (cl-decf (md-graph--dot-dx b) fx)
    (cl-decf (md-graph--dot-dy b) fy)))

(defun md-graph--free-p (dot others x y)
  "Return non-nil if DOT fits among OTHERS at X and Y."
  (not (cl-some
        (lambda (other)
          (and (not (eq other dot))
               (< (abs (- y (md-graph--dot-y other))) 49)
               (< (abs (- x (md-graph--dot-x other)))
                  (+ 10 (md-graph--dot-half dot) (md-graph--dot-half other)))))
        others)))

(defun md-graph--fit (scene)
  "Use spare horizontal space in SCENE without shrinking label gaps."
  (let* ((dots (md-graph--scene-dots scene))
         (width (md-graph--scene-width scene))
         (xs (mapcar #'md-graph--dot-x dots))
         (left (seq-min xs)) (right (seq-max xs))
         (span (- right left))
         (scale (md-graph--clamp (/ (- width 158.0) (max 1 span)) 1 2.6)))
    (when (and (>= (length dots) 5) (> scale 1))
      (dolist (dot dots)
        (md-graph--place scene dot
                         (+ (/ width 2.0) (* scale (- (md-graph--dot-x dot)
                                                      (/ (+ left right) 2.0))))
                         (md-graph--dot-y dot))))))

(defun md-graph--settle (scene)
  "Relax SCENE and separate remaining overlapping labels."
  (let ((dots (md-graph--scene-dots scene)) placed)
    (dotimes (round 32)
      (cl-loop for (a . rest) on dots do
               (dolist (b rest) (md-graph--force a b)))
      (dolist (dot dots)
        (let ((step (- 0.9 (* round 0.022))))
          (unless (eq dot (car dots))
            (md-graph--place
             scene dot
             (+ (md-graph--dot-x dot) (* step (md-graph--dot-dx dot)))
             (+ (md-graph--dot-y dot) (* step (md-graph--dot-dy dot)))))
          (setf (md-graph--dot-dx dot) 0.0 (md-graph--dot-dy dot) 0.0))))
    (when dots (md-graph--fit scene))
    (dolist (dot dots)
      (let ((x (md-graph--dot-x dot)) (y (md-graph--dot-y dot)))
        (cl-loop for i below 90
                 until (md-graph--free-p dot placed (md-graph--dot-x dot)
                                         (md-graph--dot-y dot))
                 for theta = (* 2.39996 i) for radius = (* 20 (sqrt (1+ i)))
                 do (md-graph--place scene dot (+ x (* radius (cos theta)))
                                     (+ y (* radius (sin theta)))))
        ;; A long chain can collect at one edge.  If its neighborhood is
        ;; full, find the nearest gap elsewhere instead of stacking labels.
        (unless (md-graph--free-p dot placed (md-graph--dot-x dot)
                                  (md-graph--dot-y dot))
          (let ((margin (ceiling (+ 14 (md-graph--dot-half dot))))
                (best most-positive-fixnum))
            (cl-loop for cy from 32 to (- (md-graph--scene-height scene) 32) by 12
                     do (cl-loop for cx from margin
                                 to (- (md-graph--scene-width scene) margin) by 16
                                 for dist = (+ (abs (- cx x)) (abs (- cy y)))
                                 when (and (< dist best) (md-graph--free-p dot placed cx cy))
                                 do (setq best dist)
                                 (md-graph--place scene dot cx cy))))))
      (setf (md-graph--dot-home dot) (cons (md-graph--dot-x dot) (md-graph--dot-y dot)))
      (push dot placed))))

(defun md-graph--layout (objects links width height)
  "Place OBJECTS connected by LINKS in WIDTH by HEIGHT pixels.
Objects are (KEY TITLE ITEM).  Links are (FROM TO LABEL).  Only the
first object is anchored.  Neither titles nor labels establish identity."
  (let* ((table (make-hash-table :test #'equal))
         (pairs (make-hash-table :test #'equal))
         (size (md-graph--clamp (/ width 53) 10 20))
         (dots
          (cl-loop for (key title item) in objects
                   for text = (truncate-string-to-width
                               (if (string-empty-p title) "Untitled" title) size nil nil "…")
                   for dot = (md-graph--make-dot
                              :key key :title text :item item
                              :half (max 36 (+ 17 (* 4.2 (string-width text)))))
                   collect (puthash key dot table)))
         edges)
    (pcase-dolist (`(,from ,to ,label) links)
      (let ((a (gethash from table)) (b (gethash to table))
            (key (cons from to)))
        (when (and a b (not (eq a b)))
          (if-let* ((edge (gethash key pairs)))
              (cl-pushnew label (nth 2 edge) :test #'equal)
            (cl-pushnew b (md-graph--dot-peers a))
            (cl-pushnew a (md-graph--dot-peers b))
            (push (puthash key (list a b (list label)) pairs) edges)))))
    (let ((scene (md-graph--make-scene :width width :height height
                                       :dots dots :edges (nreverse edges))))
      (md-graph--seed scene)
      (md-graph--settle scene)
      scene)))

(defun md-graph--hit (scene xy)
  "Find the concept in SCENE at image coordinates XY."
  (seq-find (lambda (dot)
              (and (<= (abs (- (car xy) (md-graph--dot-x dot)))
                       (md-graph--dot-half dot))
                   (<= (abs (- (cdr xy) (md-graph--dot-y dot))) 20)))
            (md-graph--scene-dots scene)))

(defun md-graph--port (dot dx dy)
  "Intersect the capsule of DOT with a ray in direction DX, DY."
  (let* ((r 21.0)
         (span (- (md-graph--dot-half dot) 19.0))
         (len (max 1.0 (sqrt (+ (* dx dx) (* dy dy)))))
         (ux (/ dx len)) (uy (/ dy len))
         (dist (if (<= (* r (abs ux)) (* span (abs uy)))
                   (/ r (max 0.001 (abs uy)))
                 (+ (* span (abs ux))
                    (sqrt (max 0.0 (- (* r r) (* span span uy uy))))))))
    (cons (+ (md-graph--dot-x dot) (* ux dist))
          (+ (md-graph--dot-y dot) (* uy dist)))))

(defun md-graph--bend (scene a b)
  "Choose a short bend between A and B that avoids other nodes in SCENE."
  (let* ((x (md-graph--dot-x a)) (y (md-graph--dot-y a))
         (dx (- (md-graph--dot-x b) x)) (dy (- (md-graph--dot-y b) y))
         (width (md-graph--scene-width scene))
         (height (md-graph--scene-height scene))
         (peers (md-graph--scene-dots scene)))
    (or (cl-loop for bend in '(0.11 -0.11 0.29 -0.29 0.47 -0.47)
                 when
                 (cl-loop for f in '(0.5 0.35 0.65 0.2 0.8 0.1 0.9)
                          for shift = (* 2 bend f (- 1 f))
                          for px = (+ x (* f dx) (- (* shift dy)))
                          for py = (+ y (* f dy) (* shift dx))
                          always
                          (and (< 9 px (- width 9)) (< 9 py (- height 9))
                               (not (cl-loop for dot in peers
                                             thereis
                                             (and (not (eq dot a)) (not (eq dot b))
                                                  (< (abs (- py (md-graph--dot-y dot))) 26)
                                                  (< (abs (- px (md-graph--dot-x dot)))
                                                     (+ (md-graph--dot-half dot) 6)))))))
                 return bend)
        0.11)))

(defun md-graph--curve (svg edge bend ink)
  "Draw EDGE on SVG using BEND and INK.
Return the start, quadratic control point and end for the label."
  (let* ((a (car edge)) (b (cadr edge))
         (dx (- (md-graph--dot-x b) (md-graph--dot-x a)))
         (dy (- (md-graph--dot-y b) (md-graph--dot-y a)))
         (cx (- (/ (+ (md-graph--dot-x a) (md-graph--dot-x b)) 2.0) (* dy bend)))
         (cy (+ (/ (+ (md-graph--dot-y a) (md-graph--dot-y b)) 2.0) (* dx bend)))
         (start (md-graph--port a (- cx (md-graph--dot-x a))
                                (- cy (md-graph--dot-y a))))
         (end (md-graph--port b (- cx (md-graph--dot-x b))
                              (- cy (md-graph--dot-y b))))
         (angle (atan (- (cdr end) cy) (- (car end) cx)))
         (u (cos angle)) (v (sin angle))
         (x (- (car end) (* u 8))) (y (- (cdr end) (* v 8))))
    (svg-path svg (list (list 'moveto (list start))
                        (list 'quadratic-bezier-curveto (list (list cx cy (car end) (cdr end)))))
              :stroke ink :stroke-width 1.6 :fill "none" :opacity 0.76)
    (svg-polygon svg (list end (cons (+ x (* 3.6 v)) (- y (* 3.6 u)))
                           (cons (- x (* 3.6 v)) (+ y (* 3.6 u)))) :fill ink)
    (list start (cons cx cy) end)))

(defun md-graph--label-position (scene curve half occupied)
  "Fit a label in SCENE on CURVE with radius HALF outside OCCUPIED areas."
  (pcase-let ((`((,sx . ,sy) (,cx . ,cy) (,ex . ,ey)) curve))
    (cl-loop for f in '(0.5 0.36 0.64 0.25 0.75)
             for g = (- 1 f)
             for x = (+ (* g g sx) (* 2 g f cx) (* f f ex))
             for y = (+ (* g g sy) (* 2 g f cy) (* f f ey))
             when (and (< half x (- (md-graph--scene-width scene) half))
                       (< 10 y (- (md-graph--scene-height scene) 10))
                       (not (cl-some
                             (pcase-lambda (`(,ox ,oy ,w ,h))
                               (and (< (abs (- x ox)) (+ w half 4))
                                    (< (abs (- y oy)) (+ h 12))))
                             occupied)))
             return (list x y half 10))))

(defun md-graph--picture (scene)
  "Draw the current SCENE as an SVG with directional relationship labels."
  (let* ((dark (eq (frame-parameter nil 'background-mode) 'dark))
         (paper (if dark "#17222c" "#f8f9f6"))
         (ink (if dark "#ecf4f5" "#193449"))
         (palette (if dark ["#87cfc0" "#c3b4ff" "#efb28b" "#90c6f4" "#e6aac5"]
                    ["#087e77" "#7158ab" "#af5b2a" "#326ea0" "#a44968"]))
         (svg (svg-create (md-graph--scene-width scene) (md-graph--scene-height scene)))
         (dots (md-graph--scene-dots scene))
         (occupied (cl-loop for dot in dots
                            collect (list (md-graph--dot-x dot) (md-graph--dot-y dot)
                                          (+ 4 (md-graph--dot-half dot)) 23)))
         labels)
    (svg-rectangle svg 0 0 (md-graph--scene-width scene) (md-graph--scene-height scene)
                   :rx 15 :fill paper)
    (cl-labels ((color (dot)
                  (if-let* ((n (md-graph--dot-color dot)))
                      (aref palette (% (1- n) (length palette))) ink)))
      (dolist (edge (md-graph--scene-edges scene))
        (let* ((a (car edge)) (b (cadr edge)) (names (nth 2 edge))
               (line (color (if (md-graph--dot-color b) b a)))
               (curve (md-graph--curve svg edge (md-graph--bend scene a b) line))
               (name (truncate-string-to-width (string-join (reverse names) " · ")
                                               16 nil nil "…"))
               (half (+ 6 (* 3.4 (string-width name)))))
          (when-let* ((box (md-graph--label-position scene curve half occupied)))
            (push box occupied)
            (push (list box name line) labels))))
      (pcase-dolist (`((,x ,y ,half ,_) ,name ,line) labels)
        (svg-rectangle svg (- x half) (- y 10) (* 2 half) 20 :rx 8 :fill paper)
        (svg-text svg name :x x :y (+ y 4) :font-size 12 :font-family "sans-serif"
                  :text-anchor "middle" :fill line))
      (dolist (dot dots)
        (let* ((x (md-graph--dot-x dot)) (y (md-graph--dot-y dot))
               (w (md-graph--dot-half dot))
               (main (not (md-graph--dot-color dot)))
               (line (color dot)))
          (svg-rectangle svg (- x w) (- y 19) (* 2 w) 38 :rx 19 :fill paper)
          (svg-rectangle svg (- x w) (- y 19) (* 2 w) 38 :rx 19
                         :fill line :fill-opacity (if main 1 0.08)
                         :stroke line :stroke-width (if main 2 1.3))
          (svg-text svg (md-graph--dot-title dot) :x x :y (+ y 5)
                    :text-anchor "middle" :font-family "sans-serif"
                    :font-size (if main 16 14) :font-weight (if main 650 500)
                    :fill (if main paper ink)))))
    svg))

(provide 'md-graph-layout)
;;; md-graph-layout.el ends here
