;;; emacs-anki-io-editor.el --- Image Occlusion mask editor -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Author: emacs-anki contributors

(require 'cl-lib)
(require 'subr-x)
(require 'xml)

(declare-function image-size "image" (spec &optional pixels frame))
(declare-function emacs-anki--image-max-width-pixels "emacs-anki" ())
(declare-function emacs-anki-io--file-uri "emacs-anki-image-occlusion" (path))
(declare-function emacs-anki-io--can-show-images-p "emacs-anki-image-occlusion" ())
(declare-function emacs-anki-io--mask-significant-p "emacs-anki-image-occlusion" (mask canvas-width canvas-height))

(defvar emacs-anki-io-mask-fill)
(defvar emacs-anki-io-stroke-color)
(defvar emacs-anki-io-stroke-width)
(defvar emacs-anki-image-max-width-ratio)

;;; Buffer-local variables

(defvar-local emacs-anki-io-editor--overlay nil)
(defvar-local emacs-anki-io-editor--image-path nil)
(defvar-local emacs-anki-io-editor--image-data-uri nil
  "Base64 data URI of the background image for SVG embedding.")
(defvar-local emacs-anki-io-editor--image-width nil)
(defvar-local emacs-anki-io-editor--image-height nil)
(defvar-local emacs-anki-io-editor--masks nil
  "List of mask plists.")
(defvar-local emacs-anki-io-editor--mode "ao")
(defvar-local emacs-anki-io-editor--current-tool 'rect)
(defvar-local emacs-anki-io-editor--selected nil
  "Selected mask plist or nil.")
(defvar-local emacs-anki-io-editor--callback nil
  "Called with (masks mode) on finish.")
(defvar-local emacs-anki-io-editor--undo-stack nil)
(defvar-local emacs-anki-io-editor--redo-stack nil)
(defvar-local emacs-anki-io-editor--next-id 1)
(defvar-local emacs-anki-io-editor--drag-start nil
  "Cons (svg-x . svg-y) or nil.")
(defvar-local emacs-anki-io-editor--drag-shape nil
  "Preview shape plist during drag.")
(defvar-local emacs-anki-io-editor--scale 1.0
  "Display scale factor.")
(defvar-local emacs-anki-io-editor--initial-scale 1.0
  "Initial scale factor computed to fit window.")
(defvar-local emacs-anki-io-editor--path-points nil
  "List of (x . y) points for path tool.")
(defvar-local emacs-anki-io-editor--move-start nil
  "Cons (svg-x . svg-y) at move drag start.")
(defvar-local emacs-anki-io-editor--move-orig nil
  "Original mask plist before move.")
(defvar-local emacs-anki-io-editor--drag-handle nil
  "Handle being dragged for resize, or nil.  One of: nw ne sw se.")
(defvar-local emacs-anki-io-editor--origin-buffer nil
  "Buffer from which the editor was opened.")
(defvar-local emacs-anki-io-editor--group-pending nil
  "Mask plist waiting to be grouped with another, or nil.")
(defvar-local emacs-anki-io-editor--translucent nil
  "When non-nil, masks are rendered semi-transparent to see underlying image.")

;;; Coordinate Transform

(defun emacs-anki-io-editor--pixel-to-svg (event &optional use-end)
  "Convert mouse EVENT to SVG coordinates (x . y).
When USE-END is non-nil, use `event-end' (for drag release position)."
  (let* ((posn (if (and use-end (event-end event))
                   (event-end event)
                 (event-start event)))
         (xy (posn-x-y posn))
         (px (car xy))
         (py (cdr xy))
         (scale emacs-anki-io-editor--scale))
    (cons (/ (float px) scale)
          (/ (float py) scale))))

;;; Shape Creation

(defun emacs-anki-io-editor--create-shape (tool x1 y1 x2 y2)
  "Create a mask plist from bounding box coordinates.
TOOL is \\='rect or \\='ellipse.  X1 Y1 X2 Y2 define the bounding box."
  (let ((id emacs-anki-io-editor--next-id))
    (cl-incf emacs-anki-io-editor--next-id)
    (pcase tool
      ('rect
       (let ((x (min x1 x2)) (y (min y1 y2))
             (w (abs (- x2 x1))) (h (abs (- y2 y1))))
         (list :id id :type 'rect :x x :y y :width w :height h)))
      ('ellipse
       (let ((cx (/ (+ x1 x2) 2.0)) (cy (/ (+ y1 y2) 2.0))
             (rx (/ (abs (- x2 x1)) 2.0)) (ry (/ (abs (- y2 y1)) 2.0)))
         (list :id id :type 'ellipse :cx cx :cy cy :rx rx :ry ry))))))

(defun emacs-anki-io-editor--points-to-svg-d (points)
  "Convert list of (x . y) POINTS to SVG path d attribute."
  (when points
    (let ((first (car points))
          (rest (cdr points)))
      (concat (format "M%s,%s" (car first) (cdr first))
              (mapconcat (lambda (p) (format " L%s,%s" (car p) (cdr p))) rest "")
              " Z"))))

(defun emacs-anki-io-editor--parse-path-d (d-string)
  "Parse SVG path d attribute into list of (x . y) cons cells.
Handles M, L commands and basic coordinate pairs."
  (let ((points nil)
        (nums (mapcar #'string-to-number
                      (split-string
                       (replace-regexp-in-string "[MLZmlz,]" " " (or d-string ""))
                       "[ \t\n]+" t))))
    (while (>= (length nums) 2)
      (push (cons (pop nums) (pop nums)) points))
    (nreverse points)))

(defun emacs-anki-io-editor--create-path-shape (points)
  "Create a path mask plist from POINTS list of (x . y)."
  (when (>= (length points) 3)
    (let ((id emacs-anki-io-editor--next-id))
      (cl-incf emacs-anki-io-editor--next-id)
      (list :id id :type 'path :d (emacs-anki-io-editor--points-to-svg-d points)
            :points (copy-tree points)))))

;;; Mask Bounds / Handle Hit-Test / Resize

(defun emacs-anki-io-editor--mask-bounds (mask)
  "Return bounding box (x y width height) for MASK."
  (pcase (plist-get mask :type)
    ('rect (list (plist-get mask :x) (plist-get mask :y)
                 (plist-get mask :width) (plist-get mask :height)))
    ('ellipse (let ((cx (plist-get mask :cx)) (cy (plist-get mask :cy))
                    (rx (plist-get mask :rx)) (ry (plist-get mask :ry)))
                (list (- cx rx) (- cy ry) (* 2 rx) (* 2 ry))))
    ('path
     (let* ((points (plist-get mask :points))
            (xs (mapcar #'car points))
            (ys (mapcar #'cdr points)))
       (when (and xs ys)
         (let ((min-x (apply #'min xs)) (min-y (apply #'min ys))
               (max-x (apply #'max xs)) (max-y (apply #'max ys)))
           (list min-x min-y (- max-x min-x) (- max-y min-y))))))
    ('group
     (let* ((children (plist-get mask :children))
            (child-bounds (delq nil (mapcar #'emacs-anki-io-editor--mask-bounds children))))
       (when child-bounds
         (let ((min-x (apply #'min (mapcar (lambda (b) (nth 0 b)) child-bounds)))
               (min-y (apply #'min (mapcar (lambda (b) (nth 1 b)) child-bounds)))
               (max-x (apply #'max (mapcar (lambda (b) (+ (nth 0 b) (nth 2 b))) child-bounds)))
               (max-y (apply #'max (mapcar (lambda (b) (+ (nth 1 b) (nth 3 b))) child-bounds))))
           (list min-x min-y (- max-x min-x) (- max-y min-y))))))
    (_ nil)))

(defun emacs-anki-io-editor--handle-at (x y)
  "Return handle symbol if (X, Y) is on a selection handle, nil otherwise.
Returns one of: nw, ne, sw, se."
  (when emacs-anki-io-editor--selected
    (let* ((mask emacs-anki-io-editor--selected)
           (bounds (emacs-anki-io-editor--mask-bounds mask))
           (bx (nth 0 bounds)) (by (nth 1 bounds))
           (bw (nth 2 bounds)) (bh (nth 3 bounds))
           (hs 6)  ;; half handle size in SVG coords
           (corners `((nw . (,bx . ,by))
                      (ne . (,(+ bx bw) . ,by))
                      (sw . (,bx . ,(+ by bh)))
                      (se . (,(+ bx bw) . ,(+ by bh))))))
      (when bounds
        (cl-loop for (name . (cx . cy)) in corners
                 when (and (<= (abs (- x cx)) hs) (<= (abs (- y cy)) hs))
                 return name)))))

(defun emacs-anki-io-editor--resize-mask (mask handle _start-x _start-y cur-x cur-y)
  "Return resized MASK based on HANDLE drag to (CUR-X, CUR-Y)."
  (let* ((bounds (emacs-anki-io-editor--mask-bounds mask))
         (bx (nth 0 bounds)) (by (nth 1 bounds))
         (bw (nth 2 bounds)) (bh (nth 3 bounds))
         (new-bounds
          (pcase handle
            ('nw (let ((nr (+ bx bw)) (nb (+ by bh)))
                   (list (min cur-x nr) (min cur-y nb)
                         (abs (- nr cur-x)) (abs (- nb cur-y)))))
            ('ne (let ((nl bx) (nb (+ by bh)))
                   (list (min nl cur-x) (min cur-y nb)
                         (abs (- cur-x nl)) (abs (- nb cur-y)))))
            ('sw (let ((nr (+ bx bw)) (nt by))
                   (list (min cur-x nr) (min nt cur-y)
                         (abs (- nr cur-x)) (abs (- cur-y nt)))))
            ('se (list bx by (max 1 (- cur-x bx)) (max 1 (- cur-y by))))))
         (nx (nth 0 new-bounds)) (ny (nth 1 new-bounds))
         (nw (max 1 (nth 2 new-bounds))) (nh (max 1 (nth 3 new-bounds))))
    (pcase (plist-get mask :type)
      ('rect (plist-put (plist-put (plist-put (plist-put (copy-tree mask)
                         :x nx) :y ny) :width nw) :height nh))
      ('ellipse (plist-put (plist-put (plist-put (plist-put (copy-tree mask)
                            :cx (+ nx (/ nw 2.0))) :cy (+ ny (/ nh 2.0)))
                           :rx (/ nw 2.0)) :ry (/ nh 2.0)))
      ('path
       (let* ((points (plist-get mask :points))
              (old-bounds (emacs-anki-io-editor--mask-bounds mask))
              (ox (nth 0 old-bounds)) (oy (nth 1 old-bounds))
              (ow (max 1 (nth 2 old-bounds))) (oh (max 1 (nth 3 old-bounds)))
              (new-points
               (mapcar (lambda (p)
                         (cons (+ nx (* (/ (- (car p) ox) (float ow)) nw))
                               (+ ny (* (/ (- (cdr p) oy) (float oh)) nh))))
                       points))
              (new-d (emacs-anki-io-editor--points-to-svg-d new-points))
              (result (copy-tree mask)))
         (plist-put result :points new-points)
         (plist-put result :d new-d)
         result))
      (_ mask))))

;;; Hit Testing

(defun emacs-anki-io-editor--hit-test (x y)
  "Find the topmost mask containing point (X, Y).
Returns mask plist or nil."
  (let ((found nil))
    (dolist (mask (reverse emacs-anki-io-editor--masks))
      (unless found
        (pcase (plist-get mask :type)
          ('rect
           (let ((mx (plist-get mask :x))
                 (my (plist-get mask :y))
                 (mw (plist-get mask :width))
                 (mh (plist-get mask :height)))
             (when (and (>= x mx) (<= x (+ mx mw))
                        (>= y my) (<= y (+ my mh)))
               (setq found mask))))
          ('ellipse
           (let* ((cx (plist-get mask :cx))
                  (cy (plist-get mask :cy))
                  (rx (plist-get mask :rx))
                  (ry (plist-get mask :ry))
                  (dx (- x cx))
                  (dy (- y cy)))
             (when (and (> rx 0) (> ry 0)
                        (<= (+ (/ (* dx dx) (* rx rx))
                                (/ (* dy dy) (* ry ry)))
                            1.0))
               (setq found mask))))
          ('path
           ;; Simplified: use bounding box of points
           (let ((points (plist-get mask :points)))
             (when points
               (let ((min-x (apply #'min (mapcar #'car points)))
                     (max-x (apply #'max (mapcar #'car points)))
                     (min-y (apply #'min (mapcar #'cdr points)))
                     (max-y (apply #'max (mapcar #'cdr points))))
                 (when (and (>= x min-x) (<= x max-x)
                            (>= y min-y) (<= y max-y))
                   (setq found mask))))))
          ('group
           (let ((bounds (emacs-anki-io-editor--mask-bounds mask)))
             (when bounds
               (let ((bx (nth 0 bounds)) (by (nth 1 bounds))
                     (bw (nth 2 bounds)) (bh (nth 3 bounds)))
                 (when (and (>= x bx) (<= x (+ bx bw))
                            (>= y by) (<= y (+ by bh)))
                   (setq found mask)))))))))
    found))

;;; Move

(defun emacs-anki-io-editor--move-mask (mask dx dy)
  "Return new mask with position shifted by (DX, DY)."
  (let ((moved (copy-tree mask)))
    (pcase (plist-get moved :type)
      ('rect
       (plist-put moved :x (+ (plist-get moved :x) dx))
       (plist-put moved :y (+ (plist-get moved :y) dy)))
      ('ellipse
       (plist-put moved :cx (+ (plist-get moved :cx) dx))
       (plist-put moved :cy (+ (plist-get moved :cy) dy)))
      ('path
       (let ((points (plist-get moved :points)))
         (when points
           (let ((new-points (mapcar (lambda (p)
                                       (cons (+ (car p) dx) (+ (cdr p) dy)))
                                     points)))
             (plist-put moved :points new-points)
             (plist-put moved :d (emacs-anki-io-editor--points-to-svg-d new-points))))))
      ('group
       (plist-put moved :children
                  (mapcar (lambda (child)
                            (emacs-anki-io-editor--move-mask child dx dy))
                          (plist-get moved :children)))))
    moved))

;;; Undo / Redo

(defun emacs-anki-io-editor--push-undo ()
  "Save current masks state to undo stack."
  (push (copy-tree emacs-anki-io-editor--masks) emacs-anki-io-editor--undo-stack)
  (setq emacs-anki-io-editor--redo-stack nil))

(defun emacs-anki-io-editor--undo ()
  "Restore previous masks state."
  (interactive)
  (if emacs-anki-io-editor--undo-stack
      (progn
        (push (copy-tree emacs-anki-io-editor--masks) emacs-anki-io-editor--redo-stack)
        (setq emacs-anki-io-editor--masks (pop emacs-anki-io-editor--undo-stack))
        (setq emacs-anki-io-editor--selected nil)
        (emacs-anki-io-editor--render))
    (message "Nothing to undo")))

(defun emacs-anki-io-editor--redo ()
  "Redo previously undone action."
  (interactive)
  (if emacs-anki-io-editor--redo-stack
      (progn
        (push (copy-tree emacs-anki-io-editor--masks) emacs-anki-io-editor--undo-stack)
        (setq emacs-anki-io-editor--masks (pop emacs-anki-io-editor--redo-stack))
        (setq emacs-anki-io-editor--selected nil)
        (emacs-anki-io-editor--render))
    (message "Nothing to redo")))

;;; SVG Building

(defun emacs-anki-io-editor--mask-to-svg (mask &optional selected-p ordinal)
  "Convert MASK plist to SVG element string.
If SELECTED-P, draw with selection highlight.
If ORDINAL is a positive integer, render a number badge on the mask."
  (let ((fill (or (plist-get mask :fill)
                  (bound-and-true-p emacs-anki-io-mask-fill)
                  "#FFEBA2"))
        (stroke (if selected-p "#0066FF"
                  (or (bound-and-true-p emacs-anki-io-stroke-color) "#2D2D2D")))
        (stroke-w (if selected-p 3
                    (or (bound-and-true-p emacs-anki-io-stroke-width) 3)))
        (opacity (cond
                  (emacs-anki-io-editor--translucent "0.2")
                  (selected-p "0.7")
                  (t "0.5"))))
    (let* ((shape-svg
            (pcase (plist-get mask :type)
              ('rect
               (format "<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\" fill-opacity=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
                       (plist-get mask :x) (plist-get mask :y)
                       (plist-get mask :width) (plist-get mask :height)
                       fill opacity stroke stroke-w))
              ('ellipse
               (format "<ellipse cx=\"%s\" cy=\"%s\" rx=\"%s\" ry=\"%s\" fill=\"%s\" fill-opacity=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
                       (plist-get mask :cx) (plist-get mask :cy)
                       (plist-get mask :rx) (plist-get mask :ry)
                       fill opacity stroke stroke-w))
              ('path
               (format "<path d=\"%s\" fill=\"%s\" fill-opacity=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
                       (or (plist-get mask :d) "")
                       fill opacity stroke stroke-w))
              ('group
               (let* ((children-svg (mapconcat
                                     (lambda (child)
                                       (emacs-anki-io-editor--mask-to-svg child))
                                     (plist-get mask :children) "\n"))
                      (bounds (emacs-anki-io-editor--mask-bounds mask)))
                 (if bounds
                     (format "%s\n<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\" fill-opacity=\"%s\" stroke=\"%s\" stroke-width=\"%d\" stroke-dasharray=\"6,3\"/>"
                             children-svg
                             (nth 0 bounds) (nth 1 bounds) (nth 2 bounds) (nth 3 bounds)
                             (if selected-p "#0066FF" "none")
                             (if selected-p "0.15" "0")
                             (if selected-p "#FF6600" "#0066FF")
                             (if selected-p 4 2))
                   children-svg)))
              (_ "")))
           (label (plist-get mask :label))
           (bounds (emacs-anki-io-editor--mask-bounds mask))
           ;; Group-pending highlight: blue translucent overlay + "G" badge
           (shape-svg
            (let ((in-group-pending
                   (and emacs-anki-io-editor--group-pending
                        (cl-find (plist-get mask :id)
                                 emacs-anki-io-editor--group-pending
                                 :test (lambda (id m)
                                         (equal id (plist-get m :id)))))))
              (if (and in-group-pending bounds)
                  (let ((bx (nth 0 bounds)) (by (nth 1 bounds))
                        (bw (nth 2 bounds)) (bh (nth 3 bounds)))
                    (concat shape-svg
                            ;; Semi-transparent blue overlay
                            (format "\n<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"#0066FF\" fill-opacity=\"0.25\" stroke=\"#0066FF\" stroke-width=\"3\" stroke-dasharray=\"8,4\"/>"
                                    bx by bw bh)
                            ;; "G" badge in top-left corner
                            (format "\n<circle cx=\"%s\" cy=\"%s\" r=\"10\" fill=\"#0066FF\"/><text x=\"%s\" y=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\" font-family=\"Arial\" font-size=\"12\" font-weight=\"bold\" fill=\"white\">G</text>"
                                    (+ bx 12) (+ by 12) (+ bx 12) (+ by 12))))
                shape-svg)))
           ;; Label text
           (shape-svg
            (if label
                (let* ((tx (if bounds (+ (nth 0 bounds) (/ (nth 2 bounds) 2.0)) 0))
                       (ty (if bounds (+ (nth 1 bounds) (/ (nth 3 bounds) 2.0)) 0)))
                  (concat shape-svg
                          (format "\n<text x=\"%s\" y=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\" font-family=\"Arial\" font-size=\"14\" fill=\"#000\">%s</text>"
                                  tx ty (xml-escape-string label))))
              shape-svg))
           ;; Ordinal number badge
           (shape-svg
            (if (and ordinal bounds)
                (let* ((cx (+ (nth 0 bounds) (/ (nth 2 bounds) 2.0)))
                       (cy (+ (nth 1 bounds) (/ (nth 3 bounds) 2.0))))
                  (concat shape-svg
                          (format "\n<circle cx=\"%s\" cy=\"%s\" r=\"12\" fill=\"white\" stroke=\"#333\" stroke-width=\"1.5\"/><text x=\"%s\" y=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\" font-family=\"Arial\" font-size=\"14\" font-weight=\"bold\" fill=\"#333\">%d</text>"
                                  cx cy cx cy ordinal)))
              shape-svg)))
      shape-svg)))

(defun emacs-anki-io-editor--selection-handles-svg (mask)
  "Generate SVG selection handles for MASK."
  (let (x y w h)
    (pcase (plist-get mask :type)
      ('rect
       (setq x (plist-get mask :x) y (plist-get mask :y)
             w (plist-get mask :width) h (plist-get mask :height)))
      ('ellipse
       (let ((cx (plist-get mask :cx)) (cy (plist-get mask :cy))
             (rx (plist-get mask :rx)) (ry (plist-get mask :ry)))
         (setq x (- cx rx) y (- cy ry) w (* 2 rx) h (* 2 ry))))
      ('path
       (let ((points (plist-get mask :points)))
         (when points
           (setq x (apply #'min (mapcar #'car points))
                 y (apply #'min (mapcar #'cdr points))
                 w (- (apply #'max (mapcar #'car points)) x)
                 h (- (apply #'max (mapcar #'cdr points)) y))))))
    (if (and x y w h)
        (let ((hs 4))  ;; handle half-size
          (format "<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"none\" stroke=\"#0066FF\" stroke-width=\"1\" stroke-dasharray=\"4,2\"/>%s%s%s%s"
                  x y w h
                  (format "<rect x=\"%s\" y=\"%s\" width=\"%d\" height=\"%d\" fill=\"#0066FF\"/>"
                          (- x hs) (- y hs) (* 2 hs) (* 2 hs))
                  (format "<rect x=\"%s\" y=\"%s\" width=\"%d\" height=\"%d\" fill=\"#0066FF\"/>"
                          (- (+ x w) hs) (- y hs) (* 2 hs) (* 2 hs))
                  (format "<rect x=\"%s\" y=\"%s\" width=\"%d\" height=\"%d\" fill=\"#0066FF\"/>"
                          (- x hs) (- (+ y h) hs) (* 2 hs) (* 2 hs))
                  (format "<rect x=\"%s\" y=\"%s\" width=\"%d\" height=\"%d\" fill=\"#0066FF\"/>"
                          (- (+ x w) hs) (- (+ y h) hs) (* 2 hs) (* 2 hs))))
      "")))

(defun emacs-anki-io-editor--build-svg ()
  "Build complete SVG string for display."
  (let* ((w emacs-anki-io-editor--image-width)
         (h emacs-anki-io-editor--image-height)
         (image-uri (or emacs-anki-io-editor--image-data-uri
                       (emacs-anki-io--file-uri emacs-anki-io-editor--image-path)))
         ;; Mask elements
         (mask-elements
          (let ((idx 0))
            (mapconcat
             (lambda (mask)
               (cl-incf idx)
               (emacs-anki-io-editor--mask-to-svg
                mask (eq mask emacs-anki-io-editor--selected) idx))
             emacs-anki-io-editor--masks
             "\n    ")))
         ;; UI elements: selection handles + drag preview + path preview
         (ui-parts nil))
    ;; Selection handles
    (when emacs-anki-io-editor--selected
      (push (emacs-anki-io-editor--selection-handles-svg
             emacs-anki-io-editor--selected)
            ui-parts))
    ;; Drag preview shape
    (when emacs-anki-io-editor--drag-shape
      (push (emacs-anki-io-editor--mask-to-svg emacs-anki-io-editor--drag-shape)
            ui-parts))
    ;; Path points preview
    (when emacs-anki-io-editor--path-points
      (let* ((points emacs-anki-io-editor--path-points)
             (d (concat
                 (format "M%s,%s" (car (car points)) (cdr (car points)))
                 (mapconcat (lambda (p) (format " L%s,%s" (car p) (cdr p)))
                            (cdr points) ""))))
        (push (format "<path d=\"%s\" fill=\"none\" stroke=\"#0066FF\" stroke-width=\"2\" stroke-dasharray=\"5,3\"/>"
                      d)
              ui-parts)
        ;; Draw dots at each point
        (dolist (p points)
          (push (format "<circle cx=\"%s\" cy=\"%s\" r=\"4\" fill=\"#0066FF\"/>"
                        (car p) (cdr p))
                ui-parts))))
    ;; Minimap: always show in top-left so it's visible when zoomed
    ;; Minimap: positioned at current scroll offset so it's always visible
    (let* ((minimap-w 160)
           (minimap-h (round (* minimap-w (/ (float h) w))))
           (mini-scale (/ (float minimap-w) w))
           (sc emacs-anki-io-editor--scale)
           (zoomed-p (> sc (* emacs-anki-io-editor--initial-scale 1.05)))
           (minimap-svg
            (when zoomed-p
              ;; Compute scroll offset in SVG coordinates
              (let* ((win (selected-window))
                     (hscroll-px (* (window-hscroll win) (frame-char-width)))
                     (vscroll-px (or (window-vscroll win t) 0))
                     (scroll-svg-x (/ hscroll-px sc))
                     (scroll-svg-y (/ vscroll-px sc))
                     ;; Position minimap at top-left of visible area, clamped to SVG bounds
                     (mx (max 0 (min (+ scroll-svg-x 10)
                                     (- w minimap-w 5))))
                     (my (max 0 (min (+ scroll-svg-y 10)
                                     (- h minimap-h 5))))
                     ;; Viewport indicator on minimap
                     (win-w (window-pixel-width win))
                     (win-h (window-pixel-height win))
                     (vp-x (* (/ scroll-svg-x (float w)) minimap-w))
                     (vp-y (* (/ scroll-svg-y (float h)) minimap-h))
                     (vp-w (* (/ (/ win-w sc) (float w)) minimap-w))
                     (vp-h (* (/ (/ win-h sc) (float h)) minimap-h))
                     ;; Clamp viewport rect
                     (vp-w (min vp-w minimap-w))
                     (vp-h (min vp-h minimap-h))
                     ;; Mask outlines in minimap
                     (mini-masks
                      (mapconcat
                       (lambda (mask)
                         (let ((bounds (emacs-anki-io-editor--mask-bounds mask)))
                           (if bounds
                               (format "<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"#FFEBA2\" fill-opacity=\"0.6\" stroke=\"#2D2D2D\" stroke-width=\"1\"/>"
                                       (* (nth 0 bounds) mini-scale)
                                       (* (nth 1 bounds) mini-scale)
                                       (* (nth 2 bounds) mini-scale)
                                       (* (nth 3 bounds) mini-scale))
                             "")))
                       emacs-anki-io-editor--masks "\n")))
                (format (concat
                         "<g transform=\"translate(%s,%s)\">"
                         ;; Background with border
                         "<rect width=\"%d\" height=\"%d\" fill=\"#000\" fill-opacity=\"0.5\" stroke=\"#fff\" stroke-width=\"1.5\" rx=\"3\"/>"
                         ;; Image area
                         "<rect width=\"%d\" height=\"%d\" fill=\"#666\" fill-opacity=\"0.4\"/>"
                         ;; Mask outlines
                         "%s"
                         ;; Viewport indicator
                         "<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"#fff\" fill-opacity=\"0.2\" stroke=\"#FF6600\" stroke-width=\"2\"/>"
                         ;; Label
                         "<text x=\"%d\" y=\"12\" font-family=\"Arial\" font-size=\"10\" fill=\"#fff\">Overview</text>"
                         "</g>")
                        mx my
                        minimap-w minimap-h
                        minimap-w minimap-h
                        mini-masks
                        vp-x vp-y vp-w vp-h
                        4)))))
      (when minimap-svg
        (push minimap-svg ui-parts))
      (let ((ui-elements (mapconcat #'identity (nreverse ui-parts) "\n    ")))
        (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%s\" height=\"%s\">\n  <image xlink:href=\"%s\" width=\"%s\" height=\"%s\"/>\n  <g id=\"masks\">\n    %s\n  </g>\n  <g id=\"ui\">\n    %s\n  </g>\n</svg>"
                w h image-uri w h mask-elements ui-elements)))))

;;; Render

(defun emacs-anki-io-editor--render ()
  "Rebuild SVG and refresh overlay display."
  (when (and emacs-anki-io-editor--overlay
             (overlay-buffer emacs-anki-io-editor--overlay))
    (let* ((svg-str (emacs-anki-io-editor--build-svg))
           (scaled-w (round (* emacs-anki-io-editor--image-width
                               emacs-anki-io-editor--scale)))
           (img (create-image svg-str 'svg t
                              :width scaled-w
                              :pointer (pcase emacs-anki-io-editor--current-tool
                                         ((or 'rect 'ellipse 'path) 'crosshair)
                                         ('select (if emacs-anki-io-editor--selected 'hand 'arrow))
                                         (_ 'arrow)))))
      (overlay-put emacs-anki-io-editor--overlay 'display img))
    (emacs-anki-io-editor--update-mode-line)))

(defun emacs-anki-io-editor--update-mode-line ()
  "Update mode-line with tool and mask info."
  (setq mode-line-format
        (list (format " Tool: %s | Masks: %d%s | Mode: %s"
                      (capitalize (symbol-name emacs-anki-io-editor--current-tool))
                      (length emacs-anki-io-editor--masks)
                      (if emacs-anki-io-editor--group-pending
                          (format " (grouping: %d)" (length emacs-anki-io-editor--group-pending))
                        "")
                      (if (equal emacs-anki-io-editor--mode "ao")
                          "Hide All (ao)" "Hide One (oa)"))))
  (force-mode-line-update))

;;; Tool Switching

(defun emacs-anki-io-editor--clear-tool-state ()
  "Clear all transient tool state for clean tool switching."
  (setq emacs-anki-io-editor--drag-start nil
        emacs-anki-io-editor--drag-shape nil
        emacs-anki-io-editor--drag-handle nil
        emacs-anki-io-editor--path-points nil
        emacs-anki-io-editor--move-start nil
        emacs-anki-io-editor--move-orig nil
        emacs-anki-io-editor--selected nil
        emacs-anki-io-editor--group-pending nil))

(defun emacs-anki-io-editor-tool-rect ()
  "Switch to rect drawing tool."
  (interactive)
  (emacs-anki-io-editor--clear-tool-state)
  (setq emacs-anki-io-editor--current-tool 'rect)
  (emacs-anki-io-editor--render)
  (message "Tool: [r]ect — drag to draw"))

(defun emacs-anki-io-editor-tool-ellipse ()
  "Switch to ellipse drawing tool."
  (interactive)
  (emacs-anki-io-editor--clear-tool-state)
  (setq emacs-anki-io-editor--current-tool 'ellipse)
  (emacs-anki-io-editor--render)
  (message "Tool: [e]llipse — drag to draw"))

(defun emacs-anki-io-editor-tool-path ()
  "Switch to path drawing tool."
  (interactive)
  (emacs-anki-io-editor--clear-tool-state)
  (setq emacs-anki-io-editor--current-tool 'path)
  (emacs-anki-io-editor--render)
  (message "Tool: [p]ath — click to add points, RET or double-click to close"))

(defun emacs-anki-io-editor-tool-select ()
  "Switch to select tool."
  (interactive)
  (emacs-anki-io-editor--clear-tool-state)
  (setq emacs-anki-io-editor--current-tool 'select)
  (emacs-anki-io-editor--render)
  (message "Tool: [s]elect — click to select, drag to move/resize"))

;;; Mouse Event Handlers

(defun emacs-anki-io-editor--minimap-click-p (svg-x svg-y)
  "Return (rel-x . rel-y) if SVG-X SVG-Y is within the minimap, nil otherwise.
The returned values are 0.0-1.0 relative positions within the minimap."
  (let* ((w emacs-anki-io-editor--image-width)
         (h emacs-anki-io-editor--image-height)
         (sc emacs-anki-io-editor--scale)
         (minimap-w 160)
         (minimap-h (round (* minimap-w (/ (float h) w))))
         (zoomed-p (> sc (* emacs-anki-io-editor--initial-scale 1.05)))
         ;; Compute current minimap position (same as in build-svg)
         (win (selected-window))
         (hscroll-px (* (window-hscroll win) (frame-char-width)))
         (vscroll-px (or (window-vscroll win t) 0))
         (mx (+ (/ hscroll-px sc) 10))
         (my (+ (/ vscroll-px sc) 10)))
    (when (and zoomed-p
               (>= svg-x mx) (<= svg-x (+ mx minimap-w))
               (>= svg-y my) (<= svg-y (+ my minimap-h)))
      (cons (/ (- svg-x mx) (float minimap-w))
            (/ (- svg-y my) (float minimap-h))))))

(defun emacs-anki-io-editor--scroll-to (rel-x rel-y)
  "Scroll the editor view so that relative position (REL-X REL-Y) is centered.
REL-X and REL-Y are 0.0-1.0 fractions of the full image."
  (let* ((scale emacs-anki-io-editor--scale)
         (img-w emacs-anki-io-editor--image-width)
         (img-h emacs-anki-io-editor--image-height)
         (pixel-x (* rel-x img-w scale))
         (pixel-y (* rel-y img-h scale))
         (win (selected-window))
         (win-w (window-pixel-width win))
         (win-h (window-pixel-height win))
         ;; Target: center the clicked point in the window
         (target-hscroll (max 0 (round (/ (- pixel-x (/ win-w 2.0))
                                          (frame-char-width)))))
         (target-vscroll (max 0 (round (- pixel-y (/ win-h 2.0))))))
    (set-window-hscroll win target-hscroll)
    (set-window-vscroll win target-vscroll t)))

(cl-defun emacs-anki-io-editor--mouse-down (event)
  "Handle mouse button press EVENT."
  (interactive "e")
  (let* ((coord (emacs-anki-io-editor--pixel-to-svg event))
         (x (car coord))
         (y (cdr coord))
         ;; Check minimap click first
         (minimap-rel (emacs-anki-io-editor--minimap-click-p x y)))
    (when minimap-rel
      (emacs-anki-io-editor--scroll-to (car minimap-rel) (cdr minimap-rel))
      (cl-return-from emacs-anki-io-editor--mouse-down))
    (pcase emacs-anki-io-editor--current-tool
      ((or 'rect 'ellipse)
       (setq emacs-anki-io-editor--drag-start coord
             emacs-anki-io-editor--drag-shape nil))
      ('select
       ;; Check handles first, then move, then select
       (let ((handle (emacs-anki-io-editor--handle-at x y)))
         (if handle
             ;; Start resize drag
             (setq emacs-anki-io-editor--drag-handle handle
                   emacs-anki-io-editor--drag-start coord
                   emacs-anki-io-editor--move-orig
                   (copy-tree emacs-anki-io-editor--selected))
           ;; Not a handle — check for move or selection change
           (let ((hit (emacs-anki-io-editor--hit-test x y)))
             (if (and hit emacs-anki-io-editor--selected
                      (equal (plist-get hit :id)
                             (plist-get emacs-anki-io-editor--selected :id)))
                 ;; Start moving selected mask
                 (setq emacs-anki-io-editor--move-start coord
                       emacs-anki-io-editor--move-orig
                       (copy-tree emacs-anki-io-editor--selected))
               ;; Select different mask or deselect
               (setq emacs-anki-io-editor--selected hit
                     emacs-anki-io-editor--move-start (when hit coord)
                     emacs-anki-io-editor--move-orig (when hit (copy-tree hit)))
               (emacs-anki-io-editor--render)))))))))

(defun emacs-anki-io-editor--mouse-move (event)
  "Handle mouse movement EVENT during drag."
  (interactive "e")
  (let* ((coord (emacs-anki-io-editor--pixel-to-svg event))
         (x (car coord))
         (y (cdr coord)))
    (pcase emacs-anki-io-editor--current-tool
      ((or 'rect 'ellipse)
       (when emacs-anki-io-editor--drag-start
         (let ((x1 (car emacs-anki-io-editor--drag-start))
               (y1 (cdr emacs-anki-io-editor--drag-start)))
           (setq emacs-anki-io-editor--drag-shape
                 (emacs-anki-io-editor--create-shape
                  emacs-anki-io-editor--current-tool x1 y1 x y))
           (emacs-anki-io-editor--render))))
      ('select
       (cond
        ;; Resize drag
        ((and emacs-anki-io-editor--drag-handle
              emacs-anki-io-editor--selected
              emacs-anki-io-editor--move-orig)
         (let* ((resized (emacs-anki-io-editor--resize-mask
                          emacs-anki-io-editor--move-orig
                          emacs-anki-io-editor--drag-handle
                          (car emacs-anki-io-editor--drag-start)
                          (cdr emacs-anki-io-editor--drag-start)
                          x y))
                (sel-id (plist-get emacs-anki-io-editor--selected :id)))
           (setq emacs-anki-io-editor--masks
                 (mapcar (lambda (m)
                           (if (equal (plist-get m :id) sel-id) resized m))
                         emacs-anki-io-editor--masks))
           (setq emacs-anki-io-editor--selected resized)
           (emacs-anki-io-editor--render)))
        ;; Move drag
        ((and emacs-anki-io-editor--move-start
              emacs-anki-io-editor--selected
              emacs-anki-io-editor--move-orig)
         (let* ((dx (- x (car emacs-anki-io-editor--move-start)))
                (dy (- y (cdr emacs-anki-io-editor--move-start)))
                (moved (emacs-anki-io-editor--move-mask
                        emacs-anki-io-editor--move-orig dx dy))
                (sel-id (plist-get emacs-anki-io-editor--selected :id)))
           ;; Replace in masks list
           (setq emacs-anki-io-editor--masks
                 (mapcar (lambda (m)
                           (if (equal (plist-get m :id) sel-id) moved m))
                         emacs-anki-io-editor--masks))
           (setq emacs-anki-io-editor--selected moved)
           (emacs-anki-io-editor--render))))))))

(defun emacs-anki-io-editor--mouse-up (event)
  "Handle mouse button release EVENT."
  (interactive "e")
  (let* ((coord (emacs-anki-io-editor--pixel-to-svg event t))
         (x (car coord))
         (y (cdr coord)))
    (pcase emacs-anki-io-editor--current-tool
      ((or 'rect 'ellipse)
       (when emacs-anki-io-editor--drag-start
         (let* ((x1 (car emacs-anki-io-editor--drag-start))
                (y1 (cdr emacs-anki-io-editor--drag-start))
                (dist (sqrt (+ (* (- x x1) (- x x1)) (* (- y y1) (- y y1))))))
           (when (> dist 3.0)
             (let ((shape (emacs-anki-io-editor--create-shape
                           emacs-anki-io-editor--current-tool x1 y1 x y)))
               (emacs-anki-io-editor--push-undo)
               (setq emacs-anki-io-editor--masks
                     (append emacs-anki-io-editor--masks (list shape)))))
           (setq emacs-anki-io-editor--drag-start nil
                 emacs-anki-io-editor--drag-shape nil)
           (emacs-anki-io-editor--render))))
      ('path
       ;; Add point (append to maintain drawing order)
       (setq emacs-anki-io-editor--path-points
             (append emacs-anki-io-editor--path-points (list (cons x y))))
       (emacs-anki-io-editor--render))
      ('select
       ;; End resize drag
       (when emacs-anki-io-editor--drag-handle
         (emacs-anki-io-editor--push-undo)
         (setq emacs-anki-io-editor--drag-handle nil
               emacs-anki-io-editor--drag-start nil
               emacs-anki-io-editor--move-orig nil))
       ;; End move: commit position
       (when (and emacs-anki-io-editor--move-start
                  emacs-anki-io-editor--move-orig
                  emacs-anki-io-editor--selected)
         (let* ((dx (- x (car emacs-anki-io-editor--move-start)))
                (dy (- y (cdr emacs-anki-io-editor--move-start)))
                (dist (sqrt (+ (* dx dx) (* dy dy)))))
           (when (> dist 1.0)
             (emacs-anki-io-editor--push-undo))))
       (setq emacs-anki-io-editor--move-start nil
             emacs-anki-io-editor--move-orig nil)
       ;; If no move happened, try selecting
       (unless emacs-anki-io-editor--selected
         (setq emacs-anki-io-editor--selected
               (emacs-anki-io-editor--hit-test x y))
         (emacs-anki-io-editor--render))
       ;; Group pending: toggle clicked mask in/out of pending list
       (when (and emacs-anki-io-editor--group-pending
                  emacs-anki-io-editor--selected)
         (let* ((clicked emacs-anki-io-editor--selected)
                (clicked-id (plist-get clicked :id))
                (already (cl-find clicked-id emacs-anki-io-editor--group-pending
                                  :test (lambda (id m)
                                          (equal id (plist-get m :id))))))
           (if already
               ;; Remove from pending (toggle off)
               (progn
                 (setq emacs-anki-io-editor--group-pending
                       (cl-remove-if (lambda (m)
                                       (equal (plist-get m :id) clicked-id))
                                     emacs-anki-io-editor--group-pending))
                 (message "Removed from group (%d selected)"
                          (length emacs-anki-io-editor--group-pending)))
             ;; Add to pending
             (push (copy-tree clicked) emacs-anki-io-editor--group-pending)
             (message "Added to group (%d selected, g or RET to confirm)"
                      (length emacs-anki-io-editor--group-pending)))
           (emacs-anki-io-editor--render)))))))

;;; Double-Click Handler

(defun emacs-anki-io-editor--handle-double-click ()
  "Handle a double-click.  In path mode, close the path."
  (interactive)
  (when (and (eq emacs-anki-io-editor--current-tool 'path)
             emacs-anki-io-editor--path-points
             (>= (length emacs-anki-io-editor--path-points) 3))
    (emacs-anki-io-editor-close-path)))

;;; Path Close

(defun emacs-anki-io-editor-close-path ()
  "Close current path and create mask from collected points."
  (interactive)
  (when (and (eq emacs-anki-io-editor--current-tool 'path)
             emacs-anki-io-editor--path-points)
    (let ((points emacs-anki-io-editor--path-points))
      (if (< (length points) 3)
          (message "Need at least 3 points for a path")
        (let ((shape (emacs-anki-io-editor--create-path-shape points)))
          (when shape
            (emacs-anki-io-editor--push-undo)
            (setq emacs-anki-io-editor--masks
                  (append emacs-anki-io-editor--masks (list shape)))))))
    (setq emacs-anki-io-editor--path-points nil)
    (emacs-anki-io-editor--render)))

;;; Delete

(defun emacs-anki-io-editor-delete ()
  "Delete selected shape."
  (interactive)
  (when emacs-anki-io-editor--selected
    (let ((sel-id (plist-get emacs-anki-io-editor--selected :id)))
      (emacs-anki-io-editor--push-undo)
      (setq emacs-anki-io-editor--masks
            (cl-remove-if (lambda (m) (equal (plist-get m :id) sel-id))
                          emacs-anki-io-editor--masks))
      (setq emacs-anki-io-editor--selected nil)
      (emacs-anki-io-editor--render)
      (message "Mask deleted"))))

;;; Label

(defun emacs-anki-io-editor-label ()
  "Add label to selected shape."
  (interactive)
  (if (not emacs-anki-io-editor--selected)
      (message "No mask selected")
    (let* ((current (plist-get emacs-anki-io-editor--selected :label))
           (label (read-string (format "Label%s: "
                                       (if current (format " [%s]" current) ""))
                               current)))
      (when label
        (emacs-anki-io-editor--push-undo)
        (if (string-empty-p label)
            (plist-put emacs-anki-io-editor--selected :label nil)
          (plist-put emacs-anki-io-editor--selected :label label))
        ;; Replace the mask in the masks list and re-render
        (let ((sel-id (plist-get emacs-anki-io-editor--selected :id)))
          (setq emacs-anki-io-editor--masks
                (mapcar (lambda (m)
                          (if (equal (plist-get m :id) sel-id)
                              emacs-anki-io-editor--selected m))
                        emacs-anki-io-editor--masks)))
        (emacs-anki-io-editor--render)
        (message "Label: %s" (or (plist-get emacs-anki-io-editor--selected :label) "(cleared)"))))))

;;; Group

(defun emacs-anki-io-editor-group ()
  "Group masks: press g, click masks to add, press g or RET to confirm."
  (interactive)
  (cond
   ;; Confirm pending group (2+ masks collected)
   ((and emacs-anki-io-editor--group-pending
         (>= (length emacs-anki-io-editor--group-pending) 2))
    (emacs-anki-io-editor--push-undo)
    (let* ((id emacs-anki-io-editor--next-id)
           (children (copy-tree emacs-anki-io-editor--group-pending))
           (child-ids (mapcar (lambda (m) (plist-get m :id)) children)))
      (cl-incf emacs-anki-io-editor--next-id)
      ;; Remove grouped masks from list
      (setq emacs-anki-io-editor--masks
            (cl-remove-if (lambda (m) (member (plist-get m :id) child-ids))
                          emacs-anki-io-editor--masks))
      ;; Add group
      (setq emacs-anki-io-editor--masks
            (append emacs-anki-io-editor--masks
                    (list (list :id id :type 'group :children children))))
      (setq emacs-anki-io-editor--group-pending nil
            emacs-anki-io-editor--selected nil)
      (emacs-anki-io-editor--render)
      (message "Grouped %d masks" (length children))))
   ;; Cancel pending with < 2 masks
   (emacs-anki-io-editor--group-pending
    (setq emacs-anki-io-editor--group-pending nil)
    (emacs-anki-io-editor--render)
    (message "Group cancelled"))
   ;; Start grouping: add selected mask to pending list
   (emacs-anki-io-editor--selected
    (setq emacs-anki-io-editor--group-pending
          (list (copy-tree emacs-anki-io-editor--selected)))
    (emacs-anki-io-editor--render)
    (message "Group mode: click more masks, then g or RET to confirm (g with <2 to cancel)"))
   (t (message "Select a mask first, then press g"))))

;;; Ungroup

(defun emacs-anki-io-editor-ungroup ()
  "Ungroup selected group mask back into individual masks."
  (interactive)
  (if (not emacs-anki-io-editor--selected)
      (message "No mask selected")
    (if (not (eq (plist-get emacs-anki-io-editor--selected :type) 'group))
        (message "Selected mask is not a group")
      (emacs-anki-io-editor--push-undo)
      (let* ((group emacs-anki-io-editor--selected)
             (group-id (plist-get group :id))
             (children (plist-get group :children)))
        ;; Assign new IDs to children
        (dolist (child children)
          (plist-put child :id emacs-anki-io-editor--next-id)
          (cl-incf emacs-anki-io-editor--next-id))
        ;; Replace group with children
        (setq emacs-anki-io-editor--masks
              (apply #'append
                     (mapcar (lambda (m)
                               (if (equal (plist-get m :id) group-id)
                                   children
                                 (list m)))
                             emacs-anki-io-editor--masks)))
        (setq emacs-anki-io-editor--selected nil)
        (emacs-anki-io-editor--render)
        (message "Ungrouped into %d masks" (length children))))))

;;; Mask Ordering

(defun emacs-anki-io-editor-move-back ()
  "Move selected mask backward (lower z-order)."
  (interactive)
  (when emacs-anki-io-editor--selected
    (let* ((sel-id (plist-get emacs-anki-io-editor--selected :id))
           (idx (cl-position sel-id emacs-anki-io-editor--masks
                             :test (lambda (id m) (equal id (plist-get m :id))))))
      (when (and idx (> idx 0))
        (emacs-anki-io-editor--push-undo)
        (let ((masks (copy-sequence emacs-anki-io-editor--masks)))
          (cl-rotatef (nth idx masks) (nth (1- idx) masks))
          (setq emacs-anki-io-editor--masks masks)
          (emacs-anki-io-editor--render)
          (message "Cloze order: #%d of %d" idx (length masks)))))))

(defun emacs-anki-io-editor-move-forward ()
  "Move selected mask forward (higher z-order)."
  (interactive)
  (when emacs-anki-io-editor--selected
    (let* ((sel-id (plist-get emacs-anki-io-editor--selected :id))
           (idx (cl-position sel-id emacs-anki-io-editor--masks
                             :test (lambda (id m) (equal id (plist-get m :id))))))
      (when (and idx (< idx (1- (length emacs-anki-io-editor--masks))))
        (emacs-anki-io-editor--push-undo)
        (let ((masks (copy-sequence emacs-anki-io-editor--masks)))
          (cl-rotatef (nth idx masks) (nth (1+ idx) masks))
          (setq emacs-anki-io-editor--masks masks)
          (emacs-anki-io-editor--render)
          (message "Cloze order: #%d of %d" (+ idx 2) (length masks)))))))

(defun emacs-anki-io-editor-set-order ()
  "Set selected mask to a specific cloze order number."
  (interactive)
  (if (not emacs-anki-io-editor--selected)
      (message "No mask selected")
    (let* ((sel-id (plist-get emacs-anki-io-editor--selected :id))
           (total (length emacs-anki-io-editor--masks))
           (cur-idx (cl-position sel-id emacs-anki-io-editor--masks
                                 :test (lambda (id m) (equal id (plist-get m :id)))))
           (target (read-number (format "Move to cloze # (1-%d, current: %d): "
                                        total (1+ (or cur-idx 0))))))
      (when (and cur-idx (>= target 1) (<= target total)
                 (/= (1- target) cur-idx))
        (emacs-anki-io-editor--push-undo)
        (let* ((masks (copy-sequence emacs-anki-io-editor--masks))
               (mask (nth cur-idx masks))
               (new-idx (1- target)))
          ;; Remove from current position
          (setq masks (append (cl-subseq masks 0 cur-idx)
                              (cl-subseq masks (1+ cur-idx))))
          ;; Insert at new position
          (setq masks (append (cl-subseq masks 0 new-idx)
                              (list mask)
                              (cl-subseq masks new-idx)))
          (setq emacs-anki-io-editor--masks masks)
          (emacs-anki-io-editor--render)
          (message "Cloze order: #%d of %d" target total))))))

;;; Color Customization

(defun emacs-anki-io-editor-change-color ()
  "Change fill color of selected mask."
  (interactive)
  (if (null emacs-anki-io-editor--selected)
      (message "No mask selected")
    (let ((color (read-color "Mask color: " t)))
      (when color
        (emacs-anki-io-editor--push-undo)
        (plist-put emacs-anki-io-editor--selected :fill color)
        (let ((sel-id (plist-get emacs-anki-io-editor--selected :id)))
          (setq emacs-anki-io-editor--masks
                (mapcar (lambda (m)
                          (if (equal (plist-get m :id) sel-id)
                              emacs-anki-io-editor--selected m))
                        emacs-anki-io-editor--masks)))
        (emacs-anki-io-editor--render)))))

;;; Zoom

(defun emacs-anki-io-editor-zoom-in ()
  "Zoom in by 10%."
  (interactive)
  (setq emacs-anki-io-editor--scale
        (min 3.0 (* emacs-anki-io-editor--scale 1.1)))
  (emacs-anki-io-editor--render))

(defun emacs-anki-io-editor-zoom-out ()
  "Zoom out by 10%."
  (interactive)
  (setq emacs-anki-io-editor--scale
        (max 0.1 (* emacs-anki-io-editor--scale 0.9)))
  (emacs-anki-io-editor--render))

(defun emacs-anki-io-editor-zoom-reset ()
  "Reset zoom to fit window."
  (interactive)
  (let* ((max-w (round (* (frame-pixel-width) 0.98)))
         (img-w emacs-anki-io-editor--image-width))
    (setq emacs-anki-io-editor--scale (min 1.0 (/ (float max-w) (float img-w)))))
  (emacs-anki-io-editor--render))

;;; Toggle Mode

(defun emacs-anki-io-editor-toggle-mode ()
  "Toggle between ao and oa mode."
  (interactive)
  (setq emacs-anki-io-editor--mode
        (if (equal emacs-anki-io-editor--mode "ao") "oa" "ao"))
  (emacs-anki-io-editor--render)
  (message "Mode: %s" emacs-anki-io-editor--mode))

(defun emacs-anki-io-editor-toggle-translucent ()
  "Toggle mask translucency to see underlying image."
  (interactive)
  (setq emacs-anki-io-editor--translucent
        (not emacs-anki-io-editor--translucent))
  (emacs-anki-io-editor--render)
  (message "Masks: %s" (if emacs-anki-io-editor--translucent "translucent" "opaque")))

;;; Finish / Cancel

(defun emacs-anki-io-editor-finish ()
  "Validate and finish editing."
  (interactive)
  (unless emacs-anki-io-editor--masks
    (user-error "No masks drawn. Create at least one mask"))
  (let* ((raw-masks emacs-anki-io-editor--masks)
         (filtered (cl-remove-if-not
                    (lambda (m) (emacs-anki-io--mask-significant-p
                                 m emacs-anki-io-editor--image-width
                                 emacs-anki-io-editor--image-height))
                    raw-masks))
         (n-removed (- (length raw-masks) (length filtered))))
    (when (> n-removed 0)
      (message "Filtered %d insignificant masks" n-removed))
    (unless filtered
      (user-error "No significant masks remain after filtering"))
    (let ((masks filtered)
          (mode emacs-anki-io-editor--mode)
          (cb emacs-anki-io-editor--callback)
          (origin emacs-anki-io-editor--origin-buffer))
      (kill-buffer)
      (when cb (funcall cb masks mode))
      (when (buffer-live-p origin)
        (pop-to-buffer origin)))))

(defun emacs-anki-io-editor-help ()
  "Show help for the IO mask editor."
  (interactive)
  (message (concat
            "IO Mask Editor: "
            "[r]ect [e]llipse [p]ath [s]elect | "
            "[d]elete [g]roup [u]ngroup [l]abel [c]olor [m]ode | "
            "[[] move back, []] move forward (z-order) | "
            "C-z undo, C-S-z redo | "
            "+/- zoom, 0 reset | "
            "C-c C-c finish, C-c C-k cancel")))

(defun emacs-anki-io-editor-cancel ()
  "Cancel editing without saving."
  (interactive)
  (when (yes-or-no-p "Discard masks and cancel? ")
    (let ((origin emacs-anki-io-editor--origin-buffer))
      (kill-buffer)
      (when (buffer-live-p origin)
        (pop-to-buffer origin)))))

(defun emacs-anki-io-editor--handle-ret ()
  "Handle RET: confirm group if pending, or close path."
  (interactive)
  (cond
   ((and emacs-anki-io-editor--group-pending
         (>= (length emacs-anki-io-editor--group-pending) 2))
    (emacs-anki-io-editor-group))
   ((and (eq emacs-anki-io-editor--current-tool 'path)
         emacs-anki-io-editor--path-points)
    (emacs-anki-io-editor-close-path))
   (t (message "Nothing to confirm"))))

;;; Keymap

(defvar emacs-anki-io-editor-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map "r" #'emacs-anki-io-editor-tool-rect)
    (define-key map "e" #'emacs-anki-io-editor-tool-ellipse)
    (define-key map "p" #'emacs-anki-io-editor-tool-path)
    (define-key map "s" #'emacs-anki-io-editor-tool-select)
    (define-key map "d" #'emacs-anki-io-editor-delete)
    (define-key map (kbd "DEL") #'emacs-anki-io-editor-delete)
    (define-key map "g" #'emacs-anki-io-editor-group)
    (define-key map "u" #'emacs-anki-io-editor-ungroup)
    (define-key map (kbd "[") #'emacs-anki-io-editor-move-back)
    (define-key map (kbd "]") #'emacs-anki-io-editor-move-forward)
    (define-key map (kbd "#") #'emacs-anki-io-editor-set-order)
    (define-key map "l" #'emacs-anki-io-editor-label)
    (define-key map "m" #'emacs-anki-io-editor-toggle-mode)
    (define-key map "t" #'emacs-anki-io-editor-toggle-translucent)
    (define-key map (kbd "C-z") #'emacs-anki-io-editor--undo)
    (define-key map (kbd "C-S-z") #'emacs-anki-io-editor--redo)
    (define-key map (kbd "M-z") #'emacs-anki-io-editor--redo)
    (define-key map (kbd "+") #'emacs-anki-io-editor-zoom-in)
    (define-key map (kbd "-") #'emacs-anki-io-editor-zoom-out)
    (define-key map (kbd "=") #'emacs-anki-io-editor-zoom-in)
    (define-key map (kbd "0") #'emacs-anki-io-editor-zoom-reset)
    (define-key map "c" #'emacs-anki-io-editor-change-color)
    (define-key map (kbd "?") #'emacs-anki-io-editor-help)
    (define-key map (kbd "C-c C-c") #'emacs-anki-io-editor-finish)
    (define-key map (kbd "C-c C-k") #'emacs-anki-io-editor-cancel)
    (define-key map (kbd "RET") #'emacs-anki-io-editor--handle-ret)
    (define-key map [down-mouse-1] #'emacs-anki-io-editor--mouse-down)
    (define-key map [mouse-1] #'emacs-anki-io-editor--mouse-up)
    (define-key map [drag-mouse-1] #'emacs-anki-io-editor--mouse-up)
    (define-key map [double-mouse-1] #'emacs-anki-io-editor--handle-double-click)
    (define-key map [mouse-movement] #'emacs-anki-io-editor--mouse-move)
    map)
  "Keymap for `emacs-anki-io-editor-mode'.")

;;; Major Mode

(define-derived-mode emacs-anki-io-editor-mode special-mode "IO-Editor"
  "Major mode for editing Image Occlusion masks.

\\{emacs-anki-io-editor-mode-map}"
  (setq buffer-read-only t
        cursor-type nil
        truncate-lines t)
  (setq-local track-mouse t)
  ;; Re-render minimap on scroll so it stays in viewport
  (add-hook 'window-scroll-functions
            (lambda (_win _pos)
              (when (and emacs-anki-io-editor--overlay
                         (> emacs-anki-io-editor--scale
                            (* emacs-anki-io-editor--initial-scale 1.05)))
                (emacs-anki-io-editor--render)))
            nil t)
  (setq header-line-format
        '(:eval
          (if emacs-anki-io-editor--group-pending
              (format " ** GROUP MODE (%d selected) ** | click masks to add/remove | [g] or RET to confirm | [g] with <2 to cancel"
                      (length emacs-anki-io-editor--group-pending))
            (format " %s %s %s %s | [d]el [g]roup [u]ngroup [l]abel [c]olor | [m]ode: %s | [t]ranslucent: %s | [#]cloze# C-z/C-S-z +/-/0 | C-c C-c | C-c C-k | [?]"
                    (if (eq emacs-anki-io-editor--current-tool 'rect) "[R]ect" " [r]ect")
                    (if (eq emacs-anki-io-editor--current-tool 'ellipse) "[E]llipse" " [e]llipse")
                    (if (eq emacs-anki-io-editor--current-tool 'path) "[P]ath" " [p]ath")
                    (if (eq emacs-anki-io-editor--current-tool 'select) "[S]elect" " [s]elect")
                    (if (equal emacs-anki-io-editor--mode "ao") "Hide All" "Hide One")
                    (if emacs-anki-io-editor--translucent "on" "off"))))))

;;; Entry Point

(defun emacs-anki-io-editor-open (image-path &optional masks mode callback)
  "Open the IO mask editor for IMAGE-PATH.
MASKS is optional list of existing masks (for re-editing).
MODE is \"ao\" or \"oa\".
CALLBACK is called with (masks mode) on finish."
  (when (or (null image-path) (string-empty-p image-path))
    (user-error "Cannot open editor: no image path provided"))
  (unless (file-exists-p image-path)
    (user-error "Cannot open editor: image not found: %s" image-path))
  ;; Asked before `create-image' and `image-size', which is where a frame that
  ;; cannot draw used to fail -- with "Window system frame should be used", an
  ;; internal error standing in for the user's answer.
  (unless (emacs-anki-io--can-show-images-p)
    (user-error "%s" (concat "Cannot open the mask editor: this frame cannot show "
                             "images.  In a terminal, write the masks in an org "
                             "heading's #+begin_io_masks block instead")))
  ;; Get image dimensions, at scale 1 as `emacs-anki-io--image-dimensions'
  ;; does: unscaled, a display with `image-scaling-factor' above 1 reports an
  ;; enlarged size and every stored mask is in pixels the exporter will not read.
  (let* ((origin-buf (current-buffer))
         (img (create-image image-path nil nil :scale 1))
         (size (image-size img t))
         (img-w (car size))
         (img-h (cdr size))
         ;; Calculate scale factor: fit to window, cap at 1.0
         (max-width-ratio (or (bound-and-true-p emacs-anki-image-max-width-ratio) 0.98))
         (win-pixel-w (window-pixel-width))
         (max-w (* max-width-ratio win-pixel-w))
         (scale (min 1.0 (/ (float max-w) (float img-w))))
         ;; Create buffer
         (buf (get-buffer-create (format "*IO Mask Editor: %s*" (file-name-nondirectory image-path)))))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert " \n"))
      (emacs-anki-io-editor-mode)
      ;; Set buffer-local variables
      ;; Pre-load image as base64 data URI (librsvg blocks file:// from in-memory SVGs)
      (setq emacs-anki-io-editor--image-data-uri
            (let* ((ext (downcase (or (file-name-extension image-path) "png")))
                   (mime (pcase ext
                           ("jpg" "image/jpeg")
                           ("jpeg" "image/jpeg")
                           ("gif" "image/gif")
                           ("webp" "image/webp")
                           (_ "image/png")))
                   (b64 (with-temp-buffer
                          (set-buffer-multibyte nil)
                          (insert-file-contents-literally image-path)
                          (base64-encode-region (point-min) (point-max) t)
                          (buffer-string))))
              (concat "data:" mime ";base64," b64)))
      (setq emacs-anki-io-editor--image-path (expand-file-name image-path)
            emacs-anki-io-editor--image-width img-w
            emacs-anki-io-editor--image-height img-h
            emacs-anki-io-editor--scale scale
            emacs-anki-io-editor--initial-scale scale
            emacs-anki-io-editor--masks
            (mapcar (lambda (m)
                      (if (and (eq (plist-get m :type) 'path)
                               (plist-get m :d)
                               (null (plist-get m :points)))
                          (plist-put (copy-tree m) :points
                                     (emacs-anki-io-editor--parse-path-d (plist-get m :d)))
                        m))
                    (or (copy-tree masks) nil))
            emacs-anki-io-editor--mode (or mode "ao")
            emacs-anki-io-editor--callback callback
            emacs-anki-io-editor--selected nil
            emacs-anki-io-editor--current-tool 'rect
            emacs-anki-io-editor--undo-stack nil
            emacs-anki-io-editor--redo-stack nil
            emacs-anki-io-editor--next-id
            (1+ (or (cl-loop for m in (or masks nil)
                             maximize (or (plist-get m :id) 0))
                    0))
            emacs-anki-io-editor--drag-start nil
            emacs-anki-io-editor--drag-shape nil
            emacs-anki-io-editor--path-points nil
            emacs-anki-io-editor--move-start nil
            emacs-anki-io-editor--move-orig nil
            emacs-anki-io-editor--drag-handle nil
            emacs-anki-io-editor--origin-buffer origin-buf)
      ;; Create overlay
      (let ((ov (make-overlay (point-min) (point-max) nil t nil)))
        (overlay-put ov 'keymap emacs-anki-io-editor-mode-map)
        (setq emacs-anki-io-editor--overlay ov))
      ;; Initial render
      (emacs-anki-io-editor--render))
    (switch-to-buffer buf)))

(provide 'emacs-anki-io-editor)

;;; emacs-anki-io-editor.el ends here
