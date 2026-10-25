;;; emacs-anki-io-llm.el --- LLM-proposed Image Occlusion masks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Author: emacs-anki contributors

;;; Commentary:
;; Contract: docs/requirements/2026-10-25-io-llm-masking.allium
;; Spec:     docs/specs/2026-10-25-io-llm-masking-design.md
;;
;; A vision model is shown the heading's image and asked for the regions
;; worth occluding as JSON boxes; they become the same `:type rect' pixel
;; masks the OCR command writes (emacs-anki-io-ocr.el), into the same org
;; `#+begin_io_masks' block, which is the review surface.
;;
;; Off by default (`emacs-anki-io-llm-function' is nil).  Sending an image
;; to a third party is explicit: see `emacs-anki-io-llm-confirm-send'.  The
;; reply is data: it is parsed with `json-parse-string' and nothing in it is
;; ever read as Lisp.
;;
;; A security review must read this module before it is released.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

;;; Customization

(defcustom emacs-anki-io-llm-coordinates 'normalized
  "How the model is asked to express box coordinates.
`normalized' is fractions 0..1 of the image width and height, origin at
the top left.  It survives a provider downscaling a large image before the
model sees it, which an absolute pixel answer does not.  `pixel' asks for
absolute pixels of the file and states the file's size in the prompt."
  :type '(choice (const normalized) (const pixel))
  :group 'emacs-anki)

(defcustom emacs-anki-io-llm-max-masks 100
  "Most masks one reply may produce; boxes beyond that are dropped and counted."
  :type 'integer :group 'emacs-anki)

;;; Reply parsing

(defconst emacs-anki-io-llm--max-reply-chars 100000
  "Longest reply that is searched for JSON; a longer one is refused.")

(defconst emacs-anki-io-llm--max-candidates 64
  "Most bracket groups of one reply tried as the JSON before giving up.")

(defconst emacs-anki-io-llm--box-list-keys '(masks regions boxes)
  "Keys under which an object reply may hold its list of boxes.")

(defun emacs-anki-io-llm--balanced-end (text start)
  "Return the index just past the bracket group at START in TEXT, or nil.
String literals are skipped, so a bracket inside a label does not count."
  (let ((depth 0) (in-string nil) (escaped nil) (i start) (end nil)
        (len (length text)))
    (while (and (< i len) (not end))
      (let ((c (aref text i)))
        (cond
         (in-string
          (cond (escaped (setq escaped nil))
                ((eq c ?\\) (setq escaped t))
                ((eq c ?\") (setq in-string nil))))
         ((eq c ?\") (setq in-string t))
         ((memq c '(?\[ ?\{)) (cl-incf depth))
         ((memq c '(?\] ?\}))
          (cl-decf depth)
          (when (= depth 0) (setq end (1+ i))))))
      (cl-incf i))
    end))

(defun emacs-anki-io-llm--json-object-p (value)
  "Return non-nil when VALUE is a parsed JSON object (an alist)."
  (and (consp value) (cl-every #'consp value)))

(defun emacs-anki-io-llm--boxes-of (value)
  "Return (BOXES) when parsed JSON VALUE holds a list of box objects, else nil.
The one-element wrapper tells an empty list of boxes, which is a valid
answer, from a value that is not a list of boxes at all."
  (cond
   ((vectorp value)
    (when (cl-every #'emacs-anki-io-llm--json-object-p value)
      (list (append value nil))))
   ((emacs-anki-io-llm--json-object-p value)
    (cl-some (lambda (key)
               (let ((inner (alist-get key value)))
                 (and (vectorp inner) (emacs-anki-io-llm--boxes-of inner))))
             emacs-anki-io-llm--box-list-keys))))

(defun emacs-anki-io-llm--parse-reply (text)
  "Return the list of box alists the model's reply TEXT holds.
Every `[' or `{' is tried, left to right, as the start of a bracket-balanced
JSON value, so a code fence, prose before or after the JSON, and a bracketed
number in the prose (`[1]') are all passed over.  The first value that is a
list of objects, or an object holding one, is taken.  An empty list is a
valid answer.  Signals a `user-error' when there is none.  Nothing in TEXT
is read as Lisp: only `json-parse-string' looks at it."
  (let ((len (length text)) (start 0) (tried 0) found)
    (when (<= len emacs-anki-io-llm--max-reply-chars)
      (while (and (not found) (< tried emacs-anki-io-llm--max-candidates)
                  (string-match "[[{]" text start))
        (let* ((open (match-beginning 0))
               (end (emacs-anki-io-llm--balanced-end text open)))
          (setq start (1+ open))
          (cl-incf tried)
          (when end
            (setq found
                  (condition-case nil
                      (emacs-anki-io-llm--boxes-of
                       (json-parse-string (substring text open end)
                                          :object-type 'alist :array-type 'array
                                          :null-object nil :false-object nil))
                    (error nil)))))))
    (if found
        (car found)
      (user-error "The model's reply held no JSON list of regions: %s"
                  (truncate-string-to-width
                   (string-join (split-string text "[[:space:][:cntrl:]]+" t) " ")
                   80 nil nil "...")))))

;;; Boxes to masks

(defconst emacs-anki-io-llm--max-text-length 120
  "Longest text kept with a mask, in characters.")

(defun emacs-anki-io-llm--clean-text (text)
  "Return TEXT as one line of single-spaced printable text, bounded, or nil.
The org masks block is line-oriented: a reply holding a newline and
`#+end_io_masks' would otherwise end the block early and put the rest into
the user's file as org text.  `emacs-anki-io--read-org-masks-block' and
`emacs-anki-io--replace-masks-block' look for that terminator anywhere on a
line, not just at its start, so a `#+' is spaced apart even within one line."
  (when (stringp text)
    (let ((flat (replace-regexp-in-string
                 "#\\+" "# +"
                 (string-join (split-string text "[[:space:][:cntrl:]]+" t) " "))))
      (unless (string-empty-p flat)
        (truncate-string-to-width flat emacs-anki-io-llm--max-text-length)))))

(defun emacs-anki-io-llm--box-number (box key)
  "Return the finite number BOX holds under KEY, or nil."
  (let ((value (and (consp box) (alist-get key box))))
    (and (numberp value) (< (abs value) 1e9) value)))

(defun emacs-anki-io-llm--box-to-rect (box width height coordinates)
  "Return (X Y W H CLAMPED-P) in image pixels for BOX, or nil when unusable.
A box with a missing or non-numeric field, no positive size, or no area
inside the WIDTH x HEIGHT image is unusable; one partly outside is clamped."
  (let ((x (emacs-anki-io-llm--box-number box 'x))
        (y (emacs-anki-io-llm--box-number box 'y))
        (w (emacs-anki-io-llm--box-number box 'width))
        (h (emacs-anki-io-llm--box-number box 'height))
        (sx (if (eq coordinates 'pixel) 1 width))
        (sy (if (eq coordinates 'pixel) 1 height)))
    (when (and x y w h (> w 0) (> h 0))
      (let* ((left (round (* x sx))) (top (round (* y sy)))
             (right (round (* (+ x w) sx))) (bottom (round (* (+ y h) sy)))
             (cl-left (max 0 (min left width))) (cl-top (max 0 (min top height)))
             (cl-right (max 0 (min right width))) (cl-bottom (max 0 (min bottom height))))
        (when (and (> cl-right cl-left) (> cl-bottom cl-top))
          (list cl-left cl-top (- cl-right cl-left) (- cl-bottom cl-top)
                (not (and (= left cl-left) (= top cl-top)
                          (= right cl-right) (= bottom cl-bottom)))))))))

(defun emacs-anki-io-llm--boxes-to-masks (boxes width height &optional coordinates)
  "Convert BOXES to `:type rect' masks for a WIDTH x HEIGHT image.
COORDINATES is `normalized' or `pixel', default
`emacs-anki-io-llm-coordinates'.  Returns (:masks MASKS :dropped N
:clamped M).  Masks are absolute image pixels with ids from 1, as the OCR
masks are.  The model's words go in `:ocr-text', never `:label': the IOE
renderer draws `:label' on top of the mask, which would print the answer
onto the occlusion meant to hide it."
  (let ((coordinates (or coordinates emacs-anki-io-llm-coordinates))
        (dropped 0) (clamped 0) rects)
    (dolist (box boxes)
      (let ((rect (emacs-anki-io-llm--box-to-rect box width height coordinates)))
        (if (null rect)
            (cl-incf dropped)
          (when (nth 4 rect) (cl-incf clamped))
          (push (cons rect (emacs-anki-io-llm--clean-text
                            (and (consp box) (or (alist-get 'text box)
                                                 (alist-get 'label box)))))
                rects))))
    (setq rects (nreverse rects))
    (when (> (length rects) emacs-anki-io-llm-max-masks)
      (cl-incf dropped (- (length rects) emacs-anki-io-llm-max-masks))
      (setq rects (cl-subseq rects 0 emacs-anki-io-llm-max-masks)))
    (let ((id 0))
      (list :masks (mapcar
                    (lambda (entry)
                      (pcase-let ((`((,x ,y ,w ,h ,_) . ,text) entry))
                        (cl-incf id)
                        (append (list :id id :type 'rect :x x :y y :width w :height h)
                                (and text (list :ocr-text text)))))
                    rects)
            :dropped dropped :clamped clamped))))

(defun emacs-anki-io-llm--reply-to-masks (reply width height &optional coordinates)
  "Parse the model's REPLY into masks for a WIDTH x HEIGHT image.
See `emacs-anki-io-llm--parse-reply' and `emacs-anki-io-llm--boxes-to-masks'."
  (emacs-anki-io-llm--boxes-to-masks
   (emacs-anki-io-llm--parse-reply reply) width height coordinates))

(provide 'emacs-anki-io-llm)
;;; emacs-anki-io-llm.el ends here
