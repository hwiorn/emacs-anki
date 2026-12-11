;;; emacs-anki-image-occlusion.el --- Image Occlusion support -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Author: emacs-anki contributors

(require 'cl-lib)
(require 'subr-x)
(require 'dom)
(require 'xml)

(declare-function emacs-anki--media-dir "emacs-anki" ())
(declare-function emacs-anki--media-file-path "emacs-anki" (filename))
(declare-function emacs-anki--media-base-url "emacs-anki" ())
(declare-function emacs-anki--rpc "emacs-anki" (method &optional args timeout))
(declare-function emacs-anki--image-max-width-pixels "emacs-anki" ())
(declare-function image-size "image" (spec &optional pixels frame))
(declare-function emacs-anki-io-editor-open "emacs-anki-io-editor"
  (image-path &optional masks mode callback))

(defcustom emacs-anki-io-default-format 'builtin
  "IO card creation format."
  :type '(choice (const builtin) (const ioe))
  :group 'emacs-anki)

(defcustom emacs-anki-io-default-mode "ao"
  "IO card generation mode."
  :type '(choice (const "ao") (const "oa"))
  :group 'emacs-anki)

(defcustom emacs-anki-io-mask-fill "#FFEBA2"
  "Default mask fill color."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-question-fill "#FF7E7E"
  "Question target mask fill color."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-stroke-color "#2D2D2D"
  "Mask stroke color."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-stroke-width 3
  "Mask stroke width in pixels."
  :type 'integer :group 'emacs-anki)

(defun emacs-anki-io--jpeg-dimensions-from-bytes (bytes)
  "Return (WIDTH . HEIGHT) read from a JPEG's SOF0/SOF2 marker in BYTES.
Walks the marker segments directly instead of trusting a decoder's or
`file's text summary, so a JFIF/EXIF density field -- which has nothing to
do with pixel dimensions, and is not always \"1x1\" -- is never mistaken
for the image size the way a naive \"first NxN in the text\" regex can be.
Returns nil when BYTES does not start with a JPEG SOI marker, or no
frame-start (SOF) marker is found."
  (let ((len (length bytes)))
    (when (and (>= len 4) (eq (aref bytes 0) #xff) (eq (aref bytes 1) #xd8))
      (let ((pos 2) result)
        (while (and (not result) (< (1+ pos) len))
          (if (/= (aref bytes pos) #xff)
              (cl-incf pos)
            (let ((marker (aref bytes (1+ pos))))
              (cond
               ;; A fill byte: T.81 B.1.1.2 lets 0xFF repeat before a marker.
               ((eq marker #xff)
                (cl-incf pos))
               ;; Markers with no length field of their own.
               ((or (memq marker '(#xd8 #xd9 #x01))
                    (and (>= marker #xd0) (<= marker #xd7)))
                (cl-incf pos 2))
               ((> (+ pos 4) len)
                (setq pos len))
               (t
                (let ((seg-len (+ (ash (aref bytes (+ pos 2)) 8) (aref bytes (+ pos 3)))))
                  (if (and (>= marker #xc0) (<= marker #xcf)
                           (not (memq marker '(#xc4 #xc8 #xcc))))
                      (if (>= len (+ pos 9))
                          (setq result
                                (cons (+ (ash (aref bytes (+ pos 7)) 8) (aref bytes (+ pos 8)))
                                      (+ (ash (aref bytes (+ pos 5)) 8) (aref bytes (+ pos 6)))))
                        (setq pos len))
                    (setq pos (+ pos 2 seg-len)))))))))
        result))))

(defun emacs-anki-io--uint (bytes offset count &optional big-endian)
  "Return the COUNT-byte unsigned integer at OFFSET in BYTES, or nil."
  (when (<= (+ offset count) (length bytes))
    (cl-loop for i below count
             sum (ash (aref bytes (+ offset i))
                      (* 8 (if big-endian (- count i 1) i))))))

(defun emacs-anki-io--header-dimensions (bytes)
  "Return (WIDTH . HEIGHT) read from the header of the image in BYTES, or nil.

The format is recognised by its signature, not by the file's name: PNG, JPEG,
GIF, BMP and WebP -- the formats an occlusion image may be.  Each size is the
one its format defines; nothing is taken from a program's text summary,
because those print other number pairs beside the size (`file -b' gives a
JPEG's density before it and a BMP's resolution after it)."
  (let ((size
         (cond
          ((string-prefix-p "\211PNG\r\n\032\n" bytes)
           (let ((w (emacs-anki-io--uint bytes 16 4 t))
                 (h (emacs-anki-io--uint bytes 20 4 t)))
             (and w h (cons w h))))
          ((string-prefix-p "\377\330" bytes)
           (emacs-anki-io--jpeg-dimensions-from-bytes bytes))
          ((string-prefix-p "GIF8" bytes)
           (let ((w (emacs-anki-io--uint bytes 6 2))
                 (h (emacs-anki-io--uint bytes 8 2)))
             (and w h (cons w h))))
          ((string-prefix-p "BM" bytes)
           ;; Signed 32-bit sizes; a negative height marks a top-down
           ;; bitmap.  A negative width, or the 16-bit sizes of an OS/2
           ;; header read this way, come out past the bound below.
           (let ((w (emacs-anki-io--uint bytes 18 4))
                 (h (emacs-anki-io--uint bytes 22 4)))
             (and w h (cons w (abs (if (>= h #x80000000) (- h #x100000000) h))))))
          ((and (string-prefix-p "RIFF" bytes) (>= (length bytes) 30)
                (equal (substring bytes 8 12) "WEBP"))
           (pcase (substring bytes 12 16)
             ("VP8X" (cons (1+ (emacs-anki-io--uint bytes 24 3))
                           (1+ (emacs-anki-io--uint bytes 27 3))))
             ("VP8L" (let ((bits (emacs-anki-io--uint bytes 21 4)))
                       (and (eq (aref bytes 20) #x2f) bits
                            (cons (1+ (logand bits #x3fff))
                                  (1+ (logand (ash bits -14) #x3fff))))))
             ("VP8 " (and (equal (substring bytes 23 26) "\235\001\052")
                          (cons (logand (emacs-anki-io--uint bytes 26 2) #x3fff)
                                (logand (emacs-anki-io--uint bytes 28 2) #x3fff)))))))))
    (and size (> (car size) 0) (> (cdr size) 0) size)))

(defconst emacs-anki-io--max-side 65535
  "The largest width or height taken as an image's size.
A JPEG or GIF cannot exceed it and a WebP stops at 16383; a larger number
read from a PNG or BMP header is far more often damage than an image, and
tesseract refuses such an image anyway.")

(defun emacs-anki-io--usable-size-p (size)
  "Return non-nil when SIZE, a (WIDTH . HEIGHT), is within the bound."
  (and size (<= (car size) emacs-anki-io--max-side)
       (<= (cdr size) emacs-anki-io--max-side)))

;;; Image Dimensions

(defun emacs-anki-io--image-dimensions (path)
  "Return the (WIDTH . HEIGHT) of the image at PATH, or nil when unknown.
A frame that can show images measures it; otherwise the file's own header
is read, see `emacs-anki-io--header-dimensions'.  Never guesses: a caller
scaling or clamping against a guessed size places every mask wrongly
without a sign that anything failed."
  (or
   ;; In a batch or terminal Emacs `image-size' returns nil or signals;
   ;; either way the header is read instead.
   (ignore-errors
     ;; At scale 1: without it Emacs 29 scales by `image-scaling-factor', and
     ;; a display with a large font would report an enlarged size.
     (let ((size (image-size (create-image path nil nil :scale 1) t)))
       (when (and size (> (car size) 0) (> (cdr size) 0)
                  (emacs-anki-io--usable-size-p size))
         size)))
   (let ((size (emacs-anki-io--file-header-dimensions path)))
     (and (emacs-anki-io--usable-size-p size) size))))

(defun emacs-anki-io--file-header-dimensions (path)
  "Return the size the header of the image file at PATH declares, or nil."
  (ignore-errors
    (emacs-anki-io--header-dimensions
     (with-temp-buffer
       (set-buffer-multibyte nil)
       (insert-file-contents-literally path)
       (buffer-string)))))

(defun emacs-anki-io--export-dimensions (path)
  "Return the (WIDTH . HEIGHT) of the image at PATH, or refuse to export it.
Built-in occlusions are fractions of the image and IOE masks are drawn on a
viewBox of its size, so a card made without the size has its masks in the
wrong place and nothing says so."
  (or (emacs-anki-io--image-dimensions path)
      (let ((declared (emacs-anki-io--file-header-dimensions path)))
        (and declared
             (user-error "%s declares %dx%d, larger than %d on a side; no card \
was made" (abbreviate-file-name path) (car declared) (cdr declared)
                         emacs-anki-io--max-side)))
      (user-error "Cannot read the size of %s; occlusions are placed relative \
to it, so no card was made (PNG, JPEG, GIF, BMP and WebP can be read)"
                  (abbreviate-file-name path))))

;;; UUID Generation

(defun emacs-anki-io--generate-uuid ()
  "Generate a unique ID string."
  (secure-hash 'md5 (format "%s%s%s%s" (emacs-pid) (float-time) (random most-positive-fixnum) (gensym))))

;;; Data Model

(cl-defun emacs-anki-io--make-mask-set (&key image-file image-width image-height mode masks)
  "Create an internal mask set structure."
  (let ((uuid (emacs-anki-io--generate-uuid)))
    (list :uuid uuid
          :image-file image-file
          :image-width image-width
          :image-height image-height
          :mode (or mode emacs-anki-io-default-mode)
          :masks masks)))

(defun emacs-anki-io--mask-significant-p (mask canvas-width canvas-height)
  "Return non-nil if MASK area exceeds 0.01% of canvas."
  (let* ((canvas-area (* canvas-width canvas-height))
         (threshold (* canvas-area 0.0001))
         (mask-area
          (pcase (plist-get mask :type)
            ('rect (* (or (plist-get mask :width) 0)
                      (or (plist-get mask :height) 0)))
            ('ellipse (* float-pi
                        (or (plist-get mask :rx) 0)
                        (or (plist-get mask :ry) 0)))
            (_ (1+ threshold)))))  ;; unknown types always pass
    (> mask-area threshold)))

(defun emacs-anki-io--mask-bounding-box (mask)
  "Return (min-x min-y max-x max-y) bounding box for MASK."
  (pcase (plist-get mask :type)
    ('rect (list (plist-get mask :x) (plist-get mask :y)
                 (+ (plist-get mask :x) (plist-get mask :width))
                 (+ (plist-get mask :y) (plist-get mask :height))))
    ('ellipse (list (- (plist-get mask :cx) (plist-get mask :rx))
                    (- (plist-get mask :cy) (plist-get mask :ry))
                    (+ (plist-get mask :cx) (plist-get mask :rx))
                    (+ (plist-get mask :cy) (plist-get mask :ry))))
    ('group
     (let* ((children (plist-get mask :children))
            (bounds (mapcar #'emacs-anki-io--mask-bounding-box children)))
       (if bounds
           (list (apply #'min (mapcar #'car bounds))
                 (apply #'min (mapcar #'cadr bounds))
                 (apply #'max (mapcar #'caddr bounds))
                 (apply #'max (mapcar #'cadddr bounds)))
         (list 0 0 0 0))))
    (_ (list 0 0 0 0))))

(defun emacs-anki-io--file-uri (path)
  "Convert absolute file PATH to a file:// URI with proper encoding."
  (concat "file://"
          (mapconcat (lambda (c)
                       (if (or (and (>= c ?a) (<= c ?z))
                               (and (>= c ?A) (<= c ?Z))
                               (and (>= c ?0) (<= c ?9))
                               (memq c '(?/ ?. ?- ?_ ?~)))
                           (char-to-string c)
                         (format "%%%02X" c)))
                     path "")))

;;; IOE SVG Parser

(defun emacs-anki-io--parse-svg-element (node tag ordinal)
  "Parse SVG element NODE into mask plist. Handles rect, ellipse, path, g (group)."
  (pcase tag
    ('rect
     (let ((x (string-to-number (or (dom-attr node 'x) "0")))
           (y (string-to-number (or (dom-attr node 'y) "0")))
           (w (string-to-number (or (dom-attr node 'width) "0")))
           (h (string-to-number (or (dom-attr node 'height) "0")))
           (id (dom-attr node 'id))
           (fill (dom-attr node 'fill))
           (stroke (dom-attr node 'stroke)))
       (list :type 'rect
             :id id
             :ordinal ordinal
             :x x :y y
             :width w :height h
             :fill fill
             :stroke stroke)))
    ('ellipse
     (let ((cx (string-to-number (or (dom-attr node 'cx) "0")))
           (cy (string-to-number (or (dom-attr node 'cy) "0")))
           (rx (string-to-number (or (dom-attr node 'rx) "0")))
           (ry (string-to-number (or (dom-attr node 'ry) "0")))
           (id (dom-attr node 'id))
           (fill (dom-attr node 'fill))
           (stroke (dom-attr node 'stroke)))
       (list :type 'ellipse
             :id id
             :ordinal ordinal
             :cx cx :cy cy
             :rx rx :ry ry
             :fill fill
             :stroke stroke)))
    ('path
     (let ((d (dom-attr node 'd))
           (id (dom-attr node 'id))
           (fill (dom-attr node 'fill))
           (stroke (dom-attr node 'stroke)))
       (list :type 'path
             :id id
             :ordinal ordinal
             :d d
             :fill fill
             :stroke stroke)))
    ('g
     ;; group: recurse into children
     (let ((children (dom-children node))
           (idx 0)
           result)
       (dolist (child children)
         (when (listp child)
           (let ((child-tag (dom-tag child)))
             (when (memq child-tag '(rect ellipse path))
               (let ((parsed (emacs-anki-io--parse-svg-element child child-tag (+ ordinal idx))))
                 (when parsed
                   (push parsed result)
                   (cl-incf idx)))))))
       (nreverse result)))
    (_ nil)))

(defun emacs-anki-io--parse-ioe-svg (svg-string)
  "Parse IOE Original SVG string into internal representation.
Returns plist (:uuid :mode :image-width :image-height :masks)."
  (with-temp-buffer
    (insert svg-string)
    (let* ((dom (libxml-parse-xml-region (point-min) (point-max)))
           (svg (if (eq (dom-tag dom) 'svg) dom
                  (car (dom-by-tag dom 'svg))))
           (width (string-to-number (or (dom-attr svg 'width) "0")))
           (height (string-to-number (or (dom-attr svg 'height) "0")))
           ;; masks layer is the LAST <g> child
           (g-children (cl-remove-if-not
                        (lambda (n) (and (listp n) (eq (dom-tag n) 'g)))
                        (dom-children svg)))
           (masks-g (car (last g-children)))
           (mask-nodes (when masks-g
                         (cl-remove-if-not
                          (lambda (n) (and (listp n)
                                          (memq (dom-tag n) '(rect ellipse path g))))
                          (dom-children masks-g))))
           uuid mode masks ordinal)
      ;; Extract uuid and mode from the first shape's ID: {uuid}-{mode}-{ordinal}
      (setq ordinal 1)
      (dolist (node mask-nodes)
        (let* ((tag (dom-tag node))
               (parsed (emacs-anki-io--parse-svg-element node tag ordinal)))
          (when parsed
            ;; For groups, parsed is a list of masks
            (if (and (listp parsed) (listp (car parsed)))
                (dolist (m parsed)
                  (push m masks)
                  (cl-incf ordinal))
              (push parsed masks)
              (cl-incf ordinal)))))
      (setq masks (nreverse masks))
      ;; Extract uuid and mode from first mask's :id
      (when masks
        (let* ((first-id (plist-get (car masks) :id))
               (parts (when first-id (split-string first-id "-"))))
          ;; ID format: {uuid-part1}-{uuid-part2}-...-{mode}-{ordinal}
          ;; uuid is md5 (32 hex chars), mode is "ao" or "oa", ordinal is number
          ;; So last two parts are mode and ordinal, rest is uuid
          (when (and parts (>= (length parts) 3))
            (setq mode (nth (- (length parts) 2) parts))
            ;; uuid is everything except last two parts
            (setq uuid (mapconcat #'identity
                                  (cl-subseq parts 0 (- (length parts) 2))
                                  "-")))))
      (list :uuid uuid
            :mode (or mode emacs-anki-io-default-mode)
            :image-width width
            :image-height height
            :masks masks))))

;;; Built-in IO Cloze Parser

(defun emacs-anki-io--parse-builtin-cloze (cloze-string &optional img-width img-height)
  "Parse Anki built-in IO cloze text into list of mask plists.

Anki stores the geometry normalised to 0.0-1.0.  When IMG-WIDTH and
IMG-HEIGHT are supplied the masks come back in absolute image pixels and
the result carries `:coords' `pixels'; otherwise the normalised values are
returned unchanged and `:coords' is `normalized', so a caller cannot mistake
one for the other.

The mode follows Anki's own encoder: it writes `oi=1' on every shape when
the note hides the inactive masks, and omits the key entirely otherwise."
  (let* ((masks nil)
         (pos 0)
         (scaled (and img-width img-height))
         (w (float (or img-width 1)))
         (h (float (or img-height 1)))
         (mode "ao")
         (saw-shape nil)
         (saw-occlude-inactive nil)
         (saw-legacy-hide-one nil))
    ;; Find all {{cN::image-occlusion:...}} tokens
    (while (string-match "{{c\\([0-9]+\\)::\\(image-occlusion:[^}]*\\)}}" cloze-string pos)
      (let* ((ordinal (string-to-number (match-string 1 cloze-string)))
             (content (match-string 2 cloze-string))
             (next-pos (match-end 0))  ;; save before inner string-match overwrites
             ;; content = "image-occlusion:shape:key=val:key=val..."
             (parts (split-string content ":"))
             ;; parts[0] = "image-occlusion", parts[1] = shape type, rest = key=val pairs
             (shape-type (when (>= (length parts) 2) (nth 1 parts)))
             (params (when (>= (length parts) 3) (cddr parts)))
             (param-alist nil))
        ;; Parse key=value pairs
        (dolist (kv params)
          (when (string-match "\\([^=]+\\)=\\(.*\\)" kv)
            (push (cons (match-string 1 kv) (match-string 2 kv)) param-alist)))
        ;; Mode: Anki marks hide-all with oi=1 on every shape and writes no
        ;; oi key at all for hide-one.  Value 0 is never emitted upstream.
        (setq saw-shape t)
        (when (equal (cdr (assoc "oi" param-alist)) "1")
          (setq saw-occlude-inactive t))
        ;; Earlier emacs-anki versions emitted oi=1 for both modes and marked
        ;; hide-one with hideinactive=0.  Anki writes no such key, so finding
        ;; one identifies a note this program wrote before the encoding was
        ;; corrected, and its intent takes precedence over the oi it also set.
        (when (equal (cdr (assoc "hideinactive" param-alist)) "0")
          (setq saw-legacy-hide-one t))
        ;; Build mask plist
        (let* ((shape (intern (or shape-type "rect")))
               (mask
                (pcase shape
                  ('rect
                   (let ((x (* w (string-to-number (or (cdr (assoc "left" param-alist)) "0"))))
                         (y (* h (string-to-number (or (cdr (assoc "top" param-alist)) "0"))))
                         (mw (* w (string-to-number (or (cdr (assoc "width" param-alist)) "0"))))
                         (mh (* h (string-to-number (or (cdr (assoc "height" param-alist)) "0"))))
                         (fill (cdr (assoc "fill" param-alist))))
                     (list :type 'rect
                           :ordinal ordinal
                           :x x :y y
                           :width mw :height mh
                           :fill fill)))
                  ('ellipse
                   ;; built-in IO uses left/top/width/height bounding box for ellipse
                   (let* ((left (* w (string-to-number (or (cdr (assoc "left" param-alist)) "0"))))
                          (top (* h (string-to-number (or (cdr (assoc "top" param-alist)) "0"))))
                          (mw (* w (string-to-number (or (cdr (assoc "width" param-alist)) "0"))))
                          (mh (* h (string-to-number (or (cdr (assoc "height" param-alist)) "0"))))
                          (fill (cdr (assoc "fill" param-alist)))
                          (cx (+ left (/ mw 2.0)))
                          (cy (+ top (/ mh 2.0)))
                          (rx (/ mw 2.0))
                          (ry (/ mh 2.0)))
                     (list :type 'ellipse
                           :ordinal ordinal
                           :cx cx :cy cy
                           :rx rx :ry ry
                           :fill fill)))
                  (_
                   (list :type shape
                         :ordinal ordinal)))))
          (when mask
            (push mask masks)))
        (setq pos next-pos)))
    (when saw-shape
      (setq mode (cond (saw-legacy-hide-one "oa")
                       (saw-occlude-inactive "ao")
                       (t "oa"))))
    (list :mode mode
          :coords (if scaled 'pixels 'normalized)
          :masks (nreverse masks))))

;;; IOE SVG Generator

(defun emacs-anki-io--mask-to-svg-element (mask uuid mode idx &optional fill)
  "Convert mask plist to SVG element string."
  (let* ((id (format "%s-%s-%d" uuid mode idx))
         (effective-fill (or fill
                             (plist-get mask :fill)
                             emacs-anki-io-mask-fill))
         (stroke (or (plist-get mask :stroke) emacs-anki-io-stroke-color))
         (stroke-w emacs-anki-io-stroke-width))
    (pcase (plist-get mask :type)
      ('rect
       (format "<rect id=\"%s\" x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               id
               (plist-get mask :x)
               (plist-get mask :y)
               (plist-get mask :width)
               (plist-get mask :height)
               effective-fill stroke stroke-w))
      ('ellipse
       (format "<ellipse id=\"%s\" cx=\"%s\" cy=\"%s\" rx=\"%s\" ry=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               id
               (plist-get mask :cx)
               (plist-get mask :cy)
               (plist-get mask :rx)
               (plist-get mask :ry)
               effective-fill stroke stroke-w))
      ('path
       (format "<path id=\"%s\" d=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               id
               (or (plist-get mask :d) "")
               effective-fill stroke stroke-w))
      ('group
       (let ((children-svg
              (mapconcat
               (lambda (child)
                 (emacs-anki-io--mask-to-svg-element child uuid mode idx fill))
               (plist-get mask :children) "\n")))
         (format "  <g id=\"%s\">\n%s\n  </g>" id children-svg)))
      (_ nil))))

(defun emacs-anki-io--mask-to-svg-element-with-label (mask uuid mode idx &optional fill)
  "Generate SVG for MASK, including label text if present.
The label is XML-escaped before being written into the `<text>' element --
an unescaped `&', `<', or `>' in a user-set `:label' (e.g. \"R&D\", \"<T>\")
would otherwise break the surrounding SVG's XML."
  (let ((svg (emacs-anki-io--mask-to-svg-element mask uuid mode idx fill))
        (label (plist-get mask :label)))
    (if (and svg label (not (string-empty-p label)))
        (let* ((bounds (emacs-anki-io--mask-bounding-box mask))
               (tx (/ (+ (nth 0 bounds) (nth 2 bounds)) 2.0))
               (ty (/ (+ (nth 1 bounds) (nth 3 bounds)) 2.0)))
          (concat svg
                  (format "\n  <text x=\"%s\" y=\"%s\" text-anchor=\"middle\" dominant-baseline=\"central\" font-family=\"Arial\" font-size=\"24\" fill=\"#000\">%s</text>"
                          tx ty (xml-escape-string label))))
      svg)))

(defun emacs-anki-io--wrap-svg (width height body)
  "Wrap mask elements in IOE-compatible SVG."
  (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%s\" height=\"%s\">\n <!-- Created with emacs-anki Image Occlusion -->\n <g>\n  <title>Labels</title>\n </g>\n <g>\n  <title>Masks</title>\n%s\n </g>\n</svg>"
          width height body))

(defun emacs-anki-io--generate-mask-svgs (masks mode uuid width height)
  "Generate IOE O/Q/A SVG data for each mask.
Returns alist ((idx . (:original str :question str :answer str)) ...)."
  (let* ((masks (cl-remove-if-not
                 (lambda (m) (emacs-anki-io--mask-significant-p m width height))
                 masks))
         (result nil))
    (dotimes (i (length masks))
      (let* ((idx (1+ i))
             (target (nth i masks))
             ;; Original: all masks in default fill
             (original-body
              (mapconcat
               #'identity
               (delq nil
                     (mapcar (lambda (m)
                               (let ((j (1+ (cl-position m masks :test #'eq))))
                                 (emacs-anki-io--mask-to-svg-element-with-label
                                  m uuid mode j emacs-anki-io-mask-fill)))
                             masks))
               ""))
             ;; Question and answer depend on mode
             (question-body
              (pcase mode
                ("ao"
                 ;; All masks: target in red, others in yellow
                 (mapconcat
                  #'identity
                  (delq nil
                        (mapcar (lambda (m)
                                  (let* ((j (1+ (cl-position m masks :test #'eq)))
                                         (fill (if (eq m target)
                                                   emacs-anki-io-question-fill
                                                 emacs-anki-io-mask-fill)))
                                    (emacs-anki-io--mask-to-svg-element-with-label m uuid mode j fill)))
                                masks))
                  ""))
                ("oa"
                 ;; Only target mask present (in red)
                 (let ((elem (emacs-anki-io--mask-to-svg-element-with-label
                              target uuid mode idx emacs-anki-io-question-fill)))
                   (or elem "")))
                (_ "")))
             (answer-body
              (pcase mode
                ("ao"
                 ;; Target mask removed, others retained
                 (mapconcat
                  #'identity
                  (delq nil
                        (mapcar (lambda (m)
                                  (unless (eq m target)
                                    (let ((j (1+ (cl-position m masks :test #'eq))))
                                      (emacs-anki-io--mask-to-svg-element-with-label
                                       m uuid mode j emacs-anki-io-mask-fill))))
                                masks))
                  ""))
                ("oa"
                 ;; All masks removed (empty)
                 "")
                (_ ""))))
        (push (cons idx
                    (list :original (emacs-anki-io--wrap-svg width height original-body)
                          :question (emacs-anki-io--wrap-svg width height question-body)
                          :answer (emacs-anki-io--wrap-svg width height answer-body)))
              result)))
    (nreverse result)))

;;; Built-in IO Cloze Generator

(defun emacs-anki-io--generate-builtin-cloze (masks mode &optional img-width img-height)
  "Generate Anki built-in IO cloze text from mask list.
Coordinates are normalized to 0.0-1.0 relative to IMG-WIDTH/IMG-HEIGHT."
  (let ((oa-p (equal mode "oa"))
        (ordinal 0)
        (w (float (or img-width 1)))
        (h (float (or img-height 1))))
    (mapconcat
     (lambda (mask)
       (cl-incf ordinal)
       (let* ((bounds (emacs-anki-io--mask-bounding-box mask))
              (left (if bounds (/ (float (nth 0 bounds)) w) 0))
              (top (if bounds (/ (float (nth 1 bounds)) h) 0))
              (mw (if bounds (/ (float (- (nth 2 bounds) (nth 0 bounds))) w) 0))
              (mh (if bounds (/ (float (- (nth 3 bounds) (nth 1 bounds))) h) 0))
              ;; Anki writes oi=1 on every shape to hide the inactive masks and
              ;; omits the key for hide-one.  It never writes oi=0.
              (occlude-inactive-part (if oa-p "" ":oi=1")))
         (format "{{c%d::image-occlusion:rect:left=%s:top=%s:width=%s:height=%s%s}}"
                 ordinal left top mw mh occlude-inactive-part)))
     masks
     "<br>")))

;;; Note Type Specs

(defun emacs-anki-io-note-type-spec (&optional format name)
  "Return note type spec for Image Occlusion.
FORMAT is \\='builtin (default) or \\='ioe.  NAME overrides the default name."
  (let ((fmt (or format emacs-anki-io-default-format)))
    (pcase fmt
      ('ioe
       (let ((note-name (or name "Image Occlusion Enhanced")))
         (list
          (cons 'name note-name)
          (cons 'type "basic")
          (cons 'fields '("ID (hidden)" "Header" "Image" "Question Mask" "Footer"
                          "Remarks" "Sources" "Extra 1" "Extra 2"
                          "Answer Mask" "Original Mask"))
          (cons 'templates
                (list
                 (list (cons 'name "Forward")
                       (cons 'qfmt
"{{#Image}}
<div id=\"io-header\">{{Header}}</div>
<div id=\"io-wrapper\">
  <div id=\"io-overlay\">{{Question Mask}}</div>
  <div id=\"io-original\">{{Image}}</div>
</div>
<div id=\"io-footer\">{{Footer}}</div>
<script>
aFade = 50, qFade = 0;
var mask = document.querySelector('#io-overlay>img');
function loaded() {
    var original = document.querySelector('#io-original');
    original.style.visibility = \"visible\";
}
if (mask === null || mask.complete) { loaded(); }
else { mask.addEventListener('load', loaded); }
</script>
{{/Image}}")
                       (cons 'afmt
"{{#Image}}
<div id=\"io-header\">{{Header}}</div>
<div id=\"io-wrapper\">
  <div id=\"io-overlay\">{{Answer Mask}}</div>
  <div id=\"io-original\">{{Image}}</div>
</div>
{{#Footer}}<div id=\"io-footer\">{{Footer}}</div>{{/Footer}}
<button id=\"io-revl-btn\" onclick=\"toggle();\">Toggle Masks</button>
<div id=\"io-extra-wrapper\">
  <div id=\"io-extra\">
    {{#Remarks}}<div class=\"io-extra-entry\"><div class=\"io-field-descr\">Remarks</div>{{Remarks}}</div>{{/Remarks}}
    {{#Sources}}<div class=\"io-extra-entry\"><div class=\"io-field-descr\">Sources</div>{{Sources}}</div>{{/Sources}}
    {{#Extra 1}}<div class=\"io-extra-entry\"><div class=\"io-field-descr\">Extra 1</div>{{Extra 1}}</div>{{/Extra 1}}
    {{#Extra 2}}<div class=\"io-extra-entry\"><div class=\"io-field-descr\">Extra 2</div>{{Extra 2}}</div>{{/Extra 2}}
  </div>
</div>
<script>
var toggle = function() {
  var amask = document.getElementById('io-overlay');
  if (amask.style.display === 'block' || amask.style.display === '')
    amask.style.display = 'none';
  else
    amask.style.display = 'block'
}
aFade = 50, qFade = 0;
var mask = document.querySelector('#io-overlay>img');
function loaded() {
    var original = document.querySelector('#io-original');
    original.style.visibility = \"visible\";
}
if (mask === null || mask.complete) { loaded(); }
else { mask.addEventListener('load', loaded); }
</script>
{{/Image}}"))))
          (cons 'css
"#io-wrapper { position: relative; }
#io-overlay { position: absolute; top: 0; left: 0; z-index: 3; }
#io-original { position: relative; z-index: 2; visibility: hidden; }
.io-extra-entry { margin-top: 0.5em; }
.io-field-descr { font-size: 0.8em; color: #888; }
#io-revl-btn { margin-top: 0.5em; }"))))
      (_
       ;; builtin: use Anki's native "Image Occlusion" type, no provisioning needed
       nil))))

;;; SVG Compositing for Study Rendering

(defun emacs-anki-io--include-mask-p (mode idx target-idx is-back)
  "Return non-nil if mask IDX should be included.
ao mode: question=all, answer=all except target.
oa mode: question=target only, answer=none."
  (pcase mode
    ("ao"
     (if is-back
         (not (= idx target-idx))
       t))
    ("oa"
     (if is-back
         nil
       (= idx target-idx)))
    (_ t)))

(defun emacs-anki-io--mask-fill-for (_mode idx target-idx is-back)
  "Return fill color for mask IDX.
Target mask on question side = red, everything else = yellow."
  (if (and (not is-back) (= idx target-idx))
      emacs-anki-io-question-fill
    emacs-anki-io-mask-fill))

(defun emacs-anki-io--mask-to-svg-inline (mask fill)
  "Convert mask plist to SVG element string with given FILL color."
  (let ((stroke emacs-anki-io-stroke-color)
        (stroke-w emacs-anki-io-stroke-width))
    (pcase (plist-get mask :type)
      ('rect
       (format "<rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               (plist-get mask :x)
               (plist-get mask :y)
               (plist-get mask :width)
               (plist-get mask :height)
               fill stroke stroke-w))
      ('ellipse
       (format "<ellipse cx=\"%s\" cy=\"%s\" rx=\"%s\" ry=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               (plist-get mask :cx)
               (plist-get mask :cy)
               (plist-get mask :rx)
               (plist-get mask :ry)
               fill stroke stroke-w))
      ('path
       (format "<path d=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               (or (plist-get mask :d) "")
               fill stroke stroke-w))
      ('group
       (let ((children-svg
              (mapconcat
               (lambda (child)
                 (emacs-anki-io--mask-to-svg-inline child fill))
               (plist-get mask :children) "\n")))
         (format "<g>\n%s\n</g>" children-svg)))
      (_ nil))))

(defun emacs-anki-io--image-to-data-uri (path)
  "Convert image file at PATH to a base64 data URI.
Cached per session to avoid re-reading the same image."
  (let* ((ext (downcase (or (file-name-extension path) "png")))
         (mime (pcase ext
                 ("jpg" "image/jpeg") ("jpeg" "image/jpeg")
                 ("gif" "image/gif") ("webp" "image/webp")
                 (_ "image/png")))
         (b64 (with-temp-buffer
                (set-buffer-multibyte nil)
                (insert-file-contents-literally path)
                (base64-encode-region (point-min) (point-max) t)
                (buffer-string))))
    (concat "data:" mime ";base64," b64)))

(defun emacs-anki-io--composite-svg (image-path width height masks mode target-idx is-back)
  "Composite original image + masks into a single SVG string.
IMAGE-PATH is absolute path.  TARGET-IDX is 1-based questioned mask index.
IS-BACK non-nil means answer side."
  (let* ((image-uri (if (file-exists-p image-path)
                        (emacs-anki-io--image-to-data-uri image-path)
                      (emacs-anki-io--file-uri image-path)))
         (mask-elements
          (mapconcat
           #'identity
           (delq nil
                 (let ((idx 0))
                   (mapcar (lambda (mask)
                             (cl-incf idx)
                             (when (emacs-anki-io--include-mask-p mode idx target-idx is-back)
                               (let ((fill (emacs-anki-io--mask-fill-for mode idx target-idx is-back)))
                                 (emacs-anki-io--mask-to-svg-inline mask fill))))
                           masks)))
           "\n    ")))
    (let* ((max-w (or (ignore-errors (emacs-anki--image-max-width-pixels)) width))
           (scale (min 1.0 (/ (float max-w) (float width))))
           (display-w (round (* width scale)))
           (display-h (round (* height scale))))
      (format "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %s %s\">\n  <image xlink:href=\"%s\" width=\"%s\" height=\"%s\"/>\n  <g>\n    %s\n  </g>\n</svg>"
              display-w display-h width height image-uri width height mask-elements))))

;;; Study rendering helpers

(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-end-of-subtree "org" (&optional invisible-ok to-heading))

(defvar emacs-anki--study-card)

(defun emacs-anki-io--family-p (&optional card)
  "Return non-nil if CARD is an Image Occlusion card."
  (let* ((target (or card (bound-and-true-p emacs-anki--study-card)))
         (note-type (downcase (format "%s" (or (alist-get 'noteType target nil nil #'equal) "")))))
    (or (string-match-p "image occlusion" note-type)
        (string-match-p "image.occlusion" note-type))))

(defun emacs-anki-io--detect-format (card)
  "Detect whether CARD uses IOE or built-in IO format."
  (let ((note-type (downcase (format "%s" (or (alist-get 'noteType card nil nil #'equal) "")))))
    (if (string-match-p "enhanced" note-type) 'ioe 'builtin)))

(defun emacs-anki-io--extract-img-src (html)
  "Extract src attribute from an <img> HTML string."
  (when (and html (string-match "src=[\"']\\([^\"']+\\)[\"']" html))
    (match-string 1 html)))

(defun emacs-anki-io--field (fields name)
  "Return the value of field NAME in FIELDS, or the empty string.

FIELDS may key NAME by string or by symbol: an alist parsed from JSON has
symbols, and the study code builds string-keyed ones.  The terminal fallback
used to ask for symbols only, so a string-keyed card lost its header and
every note on its back."
  (or (alist-get name fields nil nil #'equal)
      (alist-get (intern name) fields)
      ""))

(defun emacs-anki-io--can-show-images-p ()
  "Return non-nil when the selected frame can show an occlusion image.

Both halves are needed.  `image-type-available-p' says whether this Emacs was
built to draw SVG; `display-graphic-p' says whether the frame in use can show
an image at all.  An Emacs built with SVG support and run in a terminal
answers yes to the first and no to the second -- and the IO code used to ask
only the first, so a terminal was handed images it could not draw."
  (and (display-graphic-p) (image-type-available-p 'svg)))

(cl-defun emacs-anki-io--render-card (card is-back)
  "Render an Image Occlusion card as composited SVG image.
Returns propertized string with image, or nil if rendering not possible."
  (let* ((fmt (emacs-anki-io--detect-format card))
         (fields (alist-get 'fields card nil nil #'equal))
         (image-html (or (alist-get "Image" fields nil nil #'equal)
                         (alist-get 'Image fields nil nil #'equal)))
         (image-src (emacs-anki-io--extract-img-src image-html))
         (media-dir (emacs-anki--media-dir))
         (image-path (and image-src media-dir
                          (expand-file-name image-src media-dir))))
    (when (and image-path (file-exists-p image-path))
      (let (masks mode target-idx img-width img-height)
        (pcase fmt
          ('ioe
           (let* ((omask-html (or (alist-get "Original Mask" fields nil nil #'equal)
                                  (alist-get 'Original\ Mask fields nil nil #'equal)))
                  (omask-src (emacs-anki-io--extract-img-src omask-html))
                  (omask-path (and omask-src media-dir
                                   (expand-file-name omask-src media-dir))))
             (when (and omask-path (file-exists-p omask-path))
               (let* ((svg-str (with-temp-buffer
                                 (insert-file-contents omask-path)
                                 (buffer-string)))
                      (parsed (emacs-anki-io--parse-ioe-svg svg-str))
                      ;; For IOE, extract ordinal from ID field (format: uuid-mode-N)
                      (id-field (or (alist-get "ID" fields nil nil #'equal)
                                    (alist-get "ID (hidden)" fields nil nil #'equal)
                                    (alist-get 'ID fields nil nil #'equal)
                                    (alist-get 'ID\ \(hidden\) fields nil nil #'equal)
                                    ""))
                      (ioe-ord (if (string-match "-\\([0-9]+\\)\\'" id-field)
                                   (string-to-number (match-string 1 id-field))
                                 1)))
                 (setq masks (plist-get parsed :masks)
                       mode (plist-get parsed :mode)
                       img-width (plist-get parsed :image-width)
                       img-height (plist-get parsed :image-height)
                       target-idx ioe-ord)))))
          ('builtin
           (let* ((occlusion (or (alist-get "Occlusion" fields nil nil #'equal)
                                 (alist-get 'Occlusion fields nil nil #'equal)))
                  ;; Built-in geometry is normalised, so the image must be
                  ;; measured before parsing rather than after.
                  (size (emacs-anki-io--image-dimensions image-path))
                  (bw (or (car-safe size) 800))
                  (bh (or (cdr-safe size) 600))
                  (parsed (emacs-anki-io--parse-builtin-cloze (or occlusion "") bw bh))
                  (card-ord (1+ (or (alist-get 'ord card nil nil #'equal) 0))))
             ;; Masks are drawn onto a viewBox measured in image pixels.  If the
             ;; parser reports anything else, drawing them would silently place
             ;; every mask in the wrong spot, which is worse than not drawing.
             (if (eq (plist-get parsed :coords) 'pixels)
                 (setq masks (plist-get parsed :masks))
               (message "[emacs-anki] occlusion geometry is %s, not pixels; masks skipped"
                        (plist-get parsed :coords))
               (setq masks nil))
             (setq mode (plist-get parsed :mode)
                   img-width bw
                   img-height bh
                   target-idx card-ord))))
        ;; Get image dimensions if not from SVG
        (unless (and img-width img-height)
          (let ((size (emacs-anki-io--image-dimensions image-path)))
            (setq img-width (or (and size (car size)) 800)
                  img-height (or (and size (cdr size)) 600))))
        ;; Terminal fallback -- whenever this frame cannot show the image,
        ;; which includes a terminal running an SVG-capable build.
        (unless (emacs-anki-io--can-show-images-p)
          (let* ((header (emacs-anki-io--field fields "Header"))
                 (footer (emacs-anki-io--field fields "Footer"))
                 (back-extra (emacs-anki-io--field fields "Back Extra"))
                 (remarks (emacs-anki-io--field fields "Remarks"))
                 (sources (emacs-anki-io--field fields "Sources"))
                 (parts nil))
            (when (not (string-empty-p header))
              (push (concat header "\n") parts))
            (push (format "[Image Occlusion: %s — card %d/%d (%s mode)]"
                          (or image-src "image") (or target-idx 1)
                          (length (or masks '(nil))) (or mode "ao"))
                  parts)
            (when (not (string-empty-p footer))
              (push (concat "\n" footer) parts))
            (when is-back
              (dolist (pair `(("Remarks" . ,remarks) ("Sources" . ,sources)
                              ("Back Extra" . ,back-extra)))
                (when (not (string-empty-p (cdr pair)))
                  (push (format "\n--- %s ---\n%s" (car pair) (cdr pair)) parts))))
            (cl-return-from emacs-anki-io--render-card
              (mapconcat #'identity (nreverse parts) "\n"))))
        (when masks
          (let* ((svg (emacs-anki-io--composite-svg
                       image-path img-width img-height masks mode target-idx is-back))
                 ;; Collect field values for header/footer/extras
                 (header (or (alist-get "Header" fields nil nil #'equal)
                             (alist-get 'Header fields nil nil #'equal) ""))
                 (footer (or (alist-get "Footer" fields nil nil #'equal)
                             (alist-get 'Footer fields nil nil #'equal) ""))
                 (back-extra (or (alist-get "Back Extra" fields nil nil #'equal)
                                 (alist-get 'Back\ Extra fields nil nil #'equal) ""))
                 (remarks (or (alist-get "Remarks" fields nil nil #'equal) ""))
                 (sources (or (alist-get "Sources" fields nil nil #'equal) ""))
                 (extra1 (or (alist-get "Extra 1" fields nil nil #'equal) ""))
                 (extra2 (or (alist-get "Extra 2" fields nil nil #'equal) ""))
                 (result
                  (with-temp-buffer
                    ;; Header
                    (when (and header (not (string-empty-p header)))
                      (insert header "\n\n"))
                    ;; SVG image — use create-image so the string carries the display property
                    (let ((img (create-image svg 'svg t
                                            :width (min (or (ignore-errors
                                                              (emacs-anki--image-max-width-pixels))
                                                            img-width)
                                                        img-width))))
                      (insert-image img "[Image Occlusion]"))
                    (insert "\n")
                    ;; Footer
                    (when (and footer (not (string-empty-p footer)))
                      (insert "\n" footer))
                    ;; Answer-side extras
                    (when is-back
                      (dolist (pair `(("Remarks" . ,remarks) ("Sources" . ,sources)
                                      ("Extra 1" . ,extra1) ("Extra 2" . ,extra2)
                                      ("Back Extra" . ,back-extra)))
                        (when (and (cdr pair) (not (string-empty-p (cdr pair))))
                          (insert (format "\n\n--- %s ---\n%s" (car pair) (cdr pair))))))
                    (buffer-string))))
            ;; Mark as pre-rendered so insert-rendered-html bypasses shr
            (propertize result 'emacs-anki-io-rendered t)))))))

;;; Org integration helpers

(declare-function org-map-entries "org" (func &optional match scope &rest skip))
(declare-function org-outline-level "org" ())
(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))
(declare-function org-end-of-meta-data "org" (&optional full))

(defun emacs-anki-io--read-org-sub-fields ()
  "Read child headings as field name-value pairs from current IO heading."
  (save-excursion
    (org-back-to-heading t)
    (let ((base-level (org-outline-level))
          fields)
      (org-map-entries
       (lambda ()
         (when (= (org-outline-level) (1+ base-level))
           (let* ((name (string-trim (org-get-heading t t t t)))
                  (value (save-excursion
                           (org-end-of-meta-data t)
                           (let ((start (point))
                                 (end (save-excursion (org-end-of-subtree t t) (point))))
                             (string-trim-right (buffer-substring-no-properties start end))))))
             (when (and (not (string-empty-p name)) (not (string-empty-p value)))
               (push (cons name value) fields)))))
       nil 'tree)
      (nreverse fields))))

(defun emacs-anki-io--parse-org-masks-block (block-text)
  "Parse s-expression masks from org #+begin_io_masks block."
  (car (read-from-string (concat "(" (string-trim block-text) ")"))))

(defconst emacs-anki-io--masks-begin-regexp "^[ \t]*#\\+begin_io_masks[ \t]*$"
  "Matches the line that opens a masks block, and only a whole line.
Anchored at both ends: a marker inside a mask's text, mid-line, is not one.")

(defconst emacs-anki-io--masks-end-regexp "^[ \t]*#\\+end_io_masks[ \t]*$"
  "Matches the line that closes a masks block, as a whole line only.")

(defun emacs-anki-io--print-mask (mask)
  "Return MASK printed on one line.
Newlines and control characters are escaped, so no line of the printed text
can be a block marker whatever a mask's `:ocr-text' holds."
  (let ((print-escape-control-characters t))
    (format "%S" mask)))

(defun emacs-anki-io--read-org-masks-block ()
  "Read the #+begin_io_masks block from current org subtree."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (org-end-of-subtree t t) (point))))
      (when (re-search-forward emacs-anki-io--masks-begin-regexp end t)
        (let ((start (1+ (line-end-position))))
          (when (re-search-forward emacs-anki-io--masks-end-regexp end t)
            (let ((block-end (line-beginning-position)))
              (buffer-substring-no-properties start block-end))))))))

(defun emacs-anki-io--org-subtree-fields (&optional _settings)
  "Generate fields from an IO org heading."
  (save-excursion
    (org-back-to-heading t)
    (let* ((image-path (org-entry-get (point) "ANKI_IO_IMAGE" t))
           (io-mode (or (org-entry-get (point) "ANKI_IO_MODE" t) emacs-anki-io-default-mode))
           (io-format (let ((raw (org-entry-get (point) "ANKI_IO_FORMAT" t)))
                        (if (and raw (string= (downcase raw) "ioe")) 'ioe 'builtin)))
           (block-text (emacs-anki-io--read-org-masks-block))
           (masks (and block-text (emacs-anki-io--parse-org-masks-block block-text))))
      (when (and image-path masks)
        (let ((img-dims (emacs-anki-io--export-dimensions (expand-file-name image-path))))
          (pcase io-format
            ('builtin
             (let* ((img-name (file-name-nondirectory image-path))
                    (media-dir (emacs-anki--media-dir))
                    (sub-fields (emacs-anki-io--read-org-sub-fields)))
               ;; Copy image to media
               (when media-dir
                 (let ((dest (expand-file-name img-name media-dir)))
                   (unless (file-exists-p dest)
                     (copy-file (expand-file-name image-path) dest t))))
               (let* ((cloze-text (emacs-anki-io--generate-builtin-cloze
                                   masks io-mode (car img-dims) (cdr img-dims)))
                      (img-tag (format "<img src=\"%s\">" img-name)))
                 (list :fields (append (list (cons "Occlusion" cloze-text)
                                             (cons "Image" img-tag))
                                       ;; Include Header, Back Extra, etc. from sub-headings
                                       (cl-remove-if (lambda (f) (member (car f) '("Occlusion" "Image")))
                                                     sub-fields))))))
            ('ioe
             (let* ((uuid (emacs-anki-io--generate-uuid))
                    (img-name (file-name-nondirectory image-path))
                    (img-tag (format "<img src=\"%s\">" img-name))
                    (width (car img-dims))
                    (height (cdr img-dims))
                    (svgs (emacs-anki-io--generate-mask-svgs masks io-mode uuid width height))
                    (svg-files nil)
                    (notes nil)
                    (media-dir (emacs-anki--media-dir))
                    (deck (or (org-entry-get (point) "ANKI_DECK" t) "Default"))
                    (note-type-spec (emacs-anki-io-note-type-spec 'ioe))
                    (sub-fields (emacs-anki-io--read-org-sub-fields)))
               ;; Copy image to media
               (when media-dir
                 (let ((dest (expand-file-name img-name media-dir)))
                   (unless (file-exists-p dest)
                     (copy-file (expand-file-name image-path) dest t))))
               ;; Collect SVG files
               (dolist (entry svgs)
                 (let ((idx (car entry)) (data (cdr entry)))
                   (push `((name . ,(format "%s-%s-%d-Q.svg" uuid io-mode idx))
                           (data . ,(plist-get data :question))) svg-files)
                   (push `((name . ,(format "%s-%s-%d-A.svg" uuid io-mode idx))
                           (data . ,(plist-get data :answer))) svg-files)))
               (push `((name . ,(format "%s-%s-O.svg" uuid io-mode))
                       (data . ,(plist-get (cdr (car svgs)) :original))) svg-files)
               ;; Delete old notes if re-pushing
               (let ((old-ids-raw (org-entry-get (point) "ANKI_IO_NOTE_IDS" nil)))
                 (when (and old-ids-raw (not (string-empty-p old-ids-raw)))
                   (let ((old-ids (mapcar #'string-to-number
                                          (split-string old-ids-raw "," t))))
                     (when old-ids
                       (ignore-errors
                         (emacs-anki--rpc "notes_delete"
                                          `((noteIds . ,(vconcat old-ids)))))))))
               ;; Write SVGs to media
               (emacs-anki--rpc "media_write_batch" `((files . ,(vconcat (nreverse svg-files)))))
               ;; Build notes — include sub-heading fields (Header, Footer, Remarks, etc.)
               (let ((ioe-reserved '("ID (hidden)" "Image" "Question Mask" "Answer Mask" "Original Mask")))
                 (dolist (entry svgs)
                   (let ((idx (car entry)))
                     (push `((deck . ,deck)
                             (noteType . "Image Occlusion Enhanced")
                             (fields . ,(append
                                         (list (cons "ID (hidden)" (format "%s-%s-%d" uuid io-mode idx))
                                               (cons "Image" img-tag)
                                               (cons "Question Mask" (format "<img src=\"%s-%s-%d-Q.svg\">" uuid io-mode idx))
                                               (cons "Answer Mask" (format "<img src=\"%s-%s-%d-A.svg\">" uuid io-mode idx))
                                               (cons "Original Mask" (format "<img src=\"%s-%s-O.svg\">" uuid io-mode)))
                                         (cl-remove-if (lambda (f) (member (car f) ioe-reserved))
                                                       sub-fields)))
                             (noteTypeSpec . ,note-type-spec))
                           notes))))
               ;; Create all notes
               (let ((result (emacs-anki--rpc "notes_create_batch"
                                              `((notes . ,(vconcat (nreverse notes)))))))
                 ;; Store note IDs — result is ((count . N) (results ...) ...)
                 (let* ((result-rows (alist-get 'results result))
                        (note-ids (mapcar (lambda (r)
                                            (alist-get 'noteId (alist-get 'result r)))
                                          result-rows)))
                   (when note-ids
                     (org-entry-put (point) "ANKI_IO_NOTE_IDS"
                                    (mapconcat (lambda (id) (format "%s" id)) note-ids ","))
                     (org-entry-put (point) "ANKI_NOTE_ID"
                                    (format "%s" (car note-ids))))))
               ;; Return sentinel fields so pipeline doesn't error on nil
               (list :fields (list (cons "_io_handled" "true")))))))))))

;;; Interactive Commands

(declare-function org-mode "org" ())
(declare-function org-entry-put "org" (pom property value))

;;;###autoload
(defun emacs-anki-image-occlusion-create ()
  "Create Image Occlusion cards from an image file.
Opens the mask editor.  On finish, creates cards or org heading."
  (interactive)
  (require 'emacs-anki-io-editor)
  (let* ((image-path (expand-file-name
                      (read-file-name "Image file: " nil nil t nil
                                      (lambda (f)
                                        (or (file-directory-p f)
                                            (member (downcase (or (file-name-extension f) ""))
                                                    '("png" "jpg" "jpeg" "gif" "bmp" "webp")))))))
         (in-org (derived-mode-p 'org-mode))
         (origin-buffer (current-buffer))
         (origin-marker (copy-marker (point))))
    (unless (file-exists-p image-path)
      (user-error "Image file not found: %s" image-path))
    (if (not (emacs-anki-io--can-show-images-p))
        ;; No drawing surface.  The org masks block is the one way to author an
        ;; occlusion without one, and it already exports -- so offer it rather
        ;; than opening an editor that cannot draw here.
        (if (not in-org)
            (user-error "%s" (concat "This frame cannot show images, so masks "
                                     "cannot be drawn.  Run this from an org "
                                     "buffer to get a heading with a "
                                     "#+begin_io_masks block to write them in"))
          (emacs-anki-io--insert-org-heading image-path nil
                                             emacs-anki-io-default-mode)
          (message "%s" (concat "No drawing surface here: write each mask in the "
                                "#+begin_io_masks block, one per line, e.g. "
                                "(:id 1 :type rect :x 10 :y 20 :width 30 :height 40) "
                                "in image pixels")))
    (emacs-anki-io-editor-open
     image-path nil emacs-anki-io-default-mode
     (lambda (masks mode)
       (if in-org
           (with-current-buffer (marker-buffer origin-marker)
             (goto-char origin-marker)
             (emacs-anki-io--insert-org-heading image-path masks mode))
         (emacs-anki-io--create-cards-direct image-path masks mode))
       ;; Return focus to original buffer
       (when (buffer-live-p origin-buffer)
         (pop-to-buffer origin-buffer)))))))

(defun emacs-anki-io--insert-org-heading (image-path masks mode)
  "Insert an org heading with IO metadata for IMAGE-PATH, MASKS, MODE."
  (let* ((img-name (file-name-nondirectory image-path))
         (format-name (if (eq emacs-anki-io-default-format 'ioe) "ioe" "builtin"))
         (note-type (if (eq emacs-anki-io-default-format 'ioe)
                        "Image Occlusion Enhanced"
                      "Image Occlusion"))
         (deck (or (bound-and-true-p emacs-anki-org-default-deck) "Default"))
         (masks-sexp (mapconcat #'emacs-anki-io--print-mask masks "\n ")))
    (goto-char (point-max))
    (unless (bolp) (insert "\n"))
    (insert (format "* Image Occlusion: %s\n" (file-name-sans-extension img-name)))
    (insert ":PROPERTIES:\n")
    (insert (format ":ANKI_NOTE_TYPE: %s\n" note-type))
    (insert (format ":ANKI_DECK: %s\n" deck))
    (insert ":ANKI_STYLE: image-occlusion\n")
    (insert (format ":ANKI_IO_MODE: %s\n" mode))
    (insert (format ":ANKI_IO_FORMAT: %s\n" format-name))
    (insert (format ":ANKI_IO_IMAGE: %s\n" image-path))
    (insert ":ANKI_NOTE_ID:\n")
    (insert ":ANKI_IO_NOTE_IDS:\n")
    (insert ":END:\n\n")
    (insert "#+begin_io_masks\n")
    (insert (format "%s\n" masks-sexp))
    (insert "#+end_io_masks\n")
    (message "Image Occlusion heading created with %d masks" (length masks))))

(defun emacs-anki-io--create-cards-direct (image-path masks mode)
  "Create IO cards directly via bridge RPC."
  (let* ((format emacs-anki-io-default-format)
         (img-dims (emacs-anki-io--export-dimensions image-path))
         (img-name (file-name-nondirectory image-path))
         (media-dir (emacs-anki--media-dir)))
    ;; Copy image to media
    (when media-dir
      (let ((dest (expand-file-name img-name media-dir)))
        (unless (file-exists-p dest)
          (copy-file image-path dest t))))
    (pcase format
      ('builtin
       (let* ((cloze (emacs-anki-io--generate-builtin-cloze
                      masks mode (car img-dims) (cdr img-dims)))
              (fields `(("Occlusion" . ,cloze)
                        ("Image" . ,(format "<img src=\"%s\">" img-name)))))
         (condition-case err
             (progn
               (emacs-anki--rpc "note_create"
                                `((deck . ,(or (bound-and-true-p emacs-anki-org-default-deck) "Default"))
                                  (noteType . "Image Occlusion")
                                  (fields . ,fields)))
               (message "Created Image Occlusion card with %d masks (built-in format)" (length masks)))
           (error
            (if (string-match-p "Note type not found" (format "%s" err))
                (user-error "Anki에 'Image Occlusion' 노트타입이 없습니다. Anki에서 먼저 IO 카드를 1개 생성해주세요 (Add → Image Occlusion)")
              (signal (car err) (cdr err)))))))
      ('ioe
       (let* ((uuid (emacs-anki-io--generate-uuid))
              (width (car img-dims))
              (height (cdr img-dims))
              (svgs (emacs-anki-io--generate-mask-svgs masks mode uuid width height))
              (svg-files nil)
              (notes nil))
         ;; Collect SVG files
         (dolist (entry svgs)
           (let ((idx (car entry))
                 (data (cdr entry)))
             (push `((name . ,(format "%s-%s-%d-Q.svg" uuid mode idx))
                     (data . ,(plist-get data :question)))
                   svg-files)
             (push `((name . ,(format "%s-%s-%d-A.svg" uuid mode idx))
                     (data . ,(plist-get data :answer)))
                   svg-files)))
         ;; Add original SVG (shared)
         (push `((name . ,(format "%s-%s-O.svg" uuid mode))
                 (data . ,(plist-get (cdr (car svgs)) :original)))
               svg-files)
         ;; Write SVG files to media
         (emacs-anki--rpc "media_write_batch" `((files . ,(vconcat svg-files))))
         ;; Create notes
         (dolist (entry svgs)
           (let* ((idx (car entry))
                  (fields `(("ID (hidden)" . ,(format "%s-%s-%d" uuid mode idx))
                            ("Image" . ,(format "<img src=\"%s\">" img-name))
                            ("Question Mask" . ,(format "<img src=\"%s-%s-%d-Q.svg\">" uuid mode idx))
                            ("Answer Mask" . ,(format "<img src=\"%s-%s-%d-A.svg\">" uuid mode idx))
                            ("Original Mask" . ,(format "<img src=\"%s-%s-O.svg\">" uuid mode)))))
             (push `((deck . ,(or (bound-and-true-p emacs-anki-org-default-deck) "Default"))
                     (noteType . "Image Occlusion Enhanced")
                     (fields . ,fields)
                     (noteTypeSpec . ,(emacs-anki-io-note-type-spec 'ioe)))
                   notes)))
         (emacs-anki--rpc "notes_create_batch" `((notes . ,(vconcat (nreverse notes)))))
         (message "Created %d Image Occlusion cards (IOE format)" (length svgs)))))))

(defun emacs-anki-io--replace-masks-block (masks)
  "Replace the #+begin_io_masks block in the subtree at point with MASKS.
Point must already be on the heading (e.g. after `org-back-to-heading').
Deletes the whole existing block -- its #+begin_io_masks and #+end_io_masks
lines included -- before inserting the new one; a caller that skipped the
delete would leave the old s-expressions sitting above the new block
instead of being replaced by it.  Returns non-nil when a block was found
and replaced; nil, touching nothing, when the subtree has no
#+begin_io_masks block at all.

Shared by `emacs-anki-io-ocr-fill-masks' and
`emacs-anki-image-occlusion-edit', which used to each carry their own copy
of this logic."
  (save-excursion
    (let ((end (save-excursion (org-end-of-subtree t t) (point))))
      (when (re-search-forward emacs-anki-io--masks-begin-regexp end t)
        (let ((block-start (line-beginning-position)))
          (when (re-search-forward emacs-anki-io--masks-end-regexp end t)
            (let ((block-end (1+ (line-end-position))))
              (delete-region block-start block-end)
              (goto-char block-start)
              (insert "#+begin_io_masks\n")
              (insert (format "%s\n"
                              (mapconcat #'emacs-anki-io--print-mask masks "\n ")))
              (insert "#+end_io_masks\n")
              t)))))))

;;;###autoload
(defun emacs-anki-image-occlusion-edit ()
  "Re-edit masks for the IO heading at point.
Reads ANKI_IO_IMAGE and #+begin_io_masks block, opens editor."
  (interactive)
  (require 'org)
  (require 'emacs-anki-io-editor)
  (unless (derived-mode-p 'org-mode)
    (user-error "Must be in org-mode buffer"))
  (org-back-to-heading t)
  (let* ((raw-image-path (org-entry-get (point) "ANKI_IO_IMAGE" t))
         (image-path
          (if (or (null raw-image-path) (string-empty-p (string-trim raw-image-path)))
              ;; Prompt for image path if missing
              (let ((selected (expand-file-name
                               (read-file-name "Image file (ANKI_IO_IMAGE is empty): " nil nil t nil
                                               (lambda (f)
                                                 (or (file-directory-p f)
                                                     (member (downcase (or (file-name-extension f) ""))
                                                             '("png" "jpg" "jpeg" "gif" "bmp" "webp"))))))))
                (org-entry-put (point) "ANKI_IO_IMAGE" selected)
                selected)
            raw-image-path))
         (io-mode (or (org-entry-get (point) "ANKI_IO_MODE" t) emacs-anki-io-default-mode))
         (block-text (emacs-anki-io--read-org-masks-block))
         (masks (and block-text (emacs-anki-io--parse-org-masks-block block-text)))
         (heading-marker (copy-marker (point))))
    (unless (file-exists-p (expand-file-name image-path))
      (user-error "Image not found: %s" image-path))
    (emacs-anki-io-editor-open
     (expand-file-name image-path) masks io-mode
     (lambda (new-masks new-mode)
       (with-current-buffer (marker-buffer heading-marker)
         (goto-char heading-marker)
         (org-entry-put (point) "ANKI_IO_MODE" new-mode)
         (emacs-anki-io--replace-masks-block new-masks)
         (message "Updated IO masks: %d masks, mode=%s" (length new-masks) new-mode))))))

(provide 'emacs-anki-image-occlusion)

;;; emacs-anki-image-occlusion.el ends here
