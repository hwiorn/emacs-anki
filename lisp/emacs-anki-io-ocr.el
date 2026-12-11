;;; emacs-anki-io-ocr.el --- OCR-proposed Image Occlusion masks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Author: emacs-anki contributors

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-io-ocr-masking.allium
;; Spec:     docs/specs/2026-09-15-io-ocr-masking-design.md
;;
;; Runs `tesseract IMAGE stdout -l LANG --psm PSM tsv' and turns its output
;; into rect masks in this project's own internal coordinate convention
;; (absolute image pixels), reimplementing the AnkiWeb "Auto Image
;; Occlusion" add-on's rules -- group by block/par/line, filter by
;; confidence/height/leader-line noise, merge a wrapped label's continuation
;; line, pad, drop overlaps -- without reading that add-on's code.
;;
;; Every step from `--parse-tsv' through `--boxes-to-masks' is a pure
;; function.  The only two that touch the outside world are
;; `--tesseract-available-p' (`executable-find') and `--run'
;; (`call-process'); `emacs-anki-io-ocr-fill-masks' is their sole caller.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(declare-function emacs-anki-io--read-org-masks-block "emacs-anki-image-occlusion" ())
(declare-function emacs-anki-io--parse-org-masks-block "emacs-anki-image-occlusion" (block-text))
(declare-function emacs-anki-io--image-dimensions "emacs-anki-image-occlusion" (path))
(declare-function emacs-anki-io--replace-masks-block "emacs-anki-image-occlusion" (masks))
(declare-function emacs-anki--org-image-extension-p "emacs-anki" (path))
(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-end-of-subtree "org" (&optional invisible-ok to-heading))
(declare-function org-mode "org" ())

(require 'emacs-anki-image-occlusion)

;;; Customization

(defcustom emacs-anki-io-ocr-command "tesseract"
  "Path to (or name of) the tesseract executable."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-lang "eng"
  "tesseract language code (`-l' argument).
Only what `tesseract --list-langs' reports installed can be used;
`emacs-anki-io-ocr-fill-masks' refuses, naming the language, otherwise."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-psm 12
  "tesseract page segmentation mode (`--psm' argument).
12 is \"sparse text with OSD\", the add-on-reported default for scattered
diagram labels rather than a page of prose."
  :type 'integer :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-min-confidence 60
  "Minimum tesseract word confidence (0-100) to keep a word."
  :type 'number :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-min-height 6
  "Minimum word box height, in pixels, to keep a word.
Filters stray single-pixel-tall artifacts tesseract sometimes reads as
text."
  :type 'integer :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-leader-line-regexp "\\`[^[:alnum:]]+\\'"
  "Regexp matching a word that is leader-line noise, not text.
The default matches a word with no alphanumeric character in it at all --
the way a diagram's dashed pointer line or a printed rule is misread as a
\"word\"."
  :type 'regexp :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-merge-multiline t
  "Non-nil merges a wrapped label's continuation line into the box above it.
A line merges when tesseract put it in the same block as the box above,
its text starts with a lowercase letter, `(', or `-', it sits close beneath
that box and overlaps it horizontally, and it is about as tall as that
box's last line; see `emacs-anki-io-ocr--continuation-of-p'.  At the
default sparse `emacs-anki-io-ocr-psm' tesseract gives every line its own
block, so lines merge only at a page mode such as 6 -- where tesseract also
puts table rows, captions and stacked labels in one block, and they merge
too; check the masks after a run at such a mode."
  :type 'boolean :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-merge-max-gap-ratio 1.5
  "How many multiples of a box's last line's height a continuation may sit
below the box and still merge.  A wrapped label's second line sits close beneath
the first, at ordinary text line-spacing; a much larger gap means the
lowercase-led line below is an unrelated label, not a continuation."
  :type 'number :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-margin 4
  "Pixels of padding added to every side of each finished box."
  :type 'integer :group 'emacs-anki)

;;; Task 1 -- parsing tesseract's tsv

(defun emacs-anki-io-ocr--parse-tsv (tsv)
  "Parse tesseract TSV output into a list of word plists.

Only level-5 (word) rows are returned, each
\(:page N :block N :par N :line N :word N :left N :top N :width N :height N
 :conf F :text STRING\).  A row whose text is empty after trimming is
dropped.  `:page' is the tsv's own page_num column, carried through so a
multi-page run's block/par/line numbering -- which tesseract restarts on
every page -- cannot be mistaken for the same physical line across pages."
  (let (words)
    (dolist (line (split-string tsv "\n"))
      (let ((fields (split-string line "\t")))
        (when (and (>= (length fields) 12) (equal (nth 0 fields) "5"))
          (let ((text (string-trim (nth 11 fields))))
            (unless (string-empty-p text)
              (push (list :page (string-to-number (nth 1 fields))
                          :block (string-to-number (nth 2 fields))
                          :par (string-to-number (nth 3 fields))
                          :line (string-to-number (nth 4 fields))
                          :word (string-to-number (nth 5 fields))
                          :left (string-to-number (nth 6 fields))
                          :top (string-to-number (nth 7 fields))
                          :width (string-to-number (nth 8 fields))
                          :height (string-to-number (nth 9 fields))
                          :conf (string-to-number (nth 10 fields))
                          :text text)
                    words))))))
    (nreverse words)))

;;; Task 2 -- filters and line grouping

(defun emacs-anki-io-ocr--filter-words (words &optional min-confidence min-height leader-line-regexp)
  "Return the WORDS that survive the confidence, height, and noise filters.
MIN-CONFIDENCE, MIN-HEIGHT, and LEADER-LINE-REGEXP default to the
`emacs-anki-io-ocr-*' customizations."
  (let ((min-confidence (or min-confidence emacs-anki-io-ocr-min-confidence))
        (min-height (or min-height emacs-anki-io-ocr-min-height))
        (leader-line-regexp (or leader-line-regexp emacs-anki-io-ocr-leader-line-regexp)))
    (cl-remove-if-not
     (lambda (word)
       (and (>= (plist-get word :conf) min-confidence)
            (>= (plist-get word :height) min-height)
            (not (string-match-p leader-line-regexp (plist-get word :text)))))
     words)))

(defun emacs-anki-io-ocr--low-confidence-count (tsv)
  "Return how many words in tesseract TSV fall below the confidence threshold.
The same comparison `emacs-anki-io-ocr--filter-words' makes, so this is the
number of recognised words it drops for being too uncertain."
  (cl-count-if (lambda (word)
                 (< (plist-get word :conf) emacs-anki-io-ocr-min-confidence))
               (emacs-anki-io-ocr--parse-tsv tsv)))

(defun emacs-anki-io-ocr--dropped-note (dropped)
  "Return the clause telling the reader DROPPED words were left out, or \"\"."
  (if (> dropped 0)
      (format "; dropped %d word(s) below confidence %d"
              dropped emacs-anki-io-ocr-min-confidence)
    ""))

(defun emacs-anki-io-ocr--group-lines (words)
  "Group WORDS sharing (:page :block :par :line) into line boxes.

Each returned plist is \(:block :left :top :width :height :text\), the
bounds the union of its words' boxes and the text its words joined by a
space in the order WORDS were given.  `:block' is carried so a continuation
merge can require tesseract to have grouped the lines.  `:page' is part of
the grouping key so two pages' identically-numbered blocks/pars/lines are
never unioned into one box.  Group order follows each key's first
appearance."
  (let (keys (table (make-hash-table :test #'equal)))
    (dolist (word words)
      (let ((key (list (plist-get word :page) (plist-get word :block)
                        (plist-get word :par) (plist-get word :line))))
        (unless (gethash key table)
          (push key keys))
        (push word (gethash key table))))
    (mapcar
     (lambda (key)
       (let* ((group-words (nreverse (gethash key table)))
              (lefts (mapcar (lambda (w) (plist-get w :left)) group-words))
              (tops (mapcar (lambda (w) (plist-get w :top)) group-words))
              (rights (mapcar (lambda (w) (+ (plist-get w :left) (plist-get w :width))) group-words))
              (bottoms (mapcar (lambda (w) (+ (plist-get w :top) (plist-get w :height))) group-words))
              (left (apply #'min lefts))
              (top (apply #'min tops))
              (right (apply #'max rights))
              (bottom (apply #'max bottoms)))
         (list :block (plist-get (car group-words) :block)
               :left left :top top
               :width (- right left) :height (- bottom top)
               :text (mapconcat (lambda (w) (plist-get w :text)) group-words " "))))
     (nreverse keys))))

;;; Task 3 -- continuation-line merge, margin, overlap, mask emission

(defun emacs-anki-io-ocr--continuation-line-p (text)
  "Return non-nil when TEXT looks like a wrapped label's continuation.

Binds `case-fold-search' to nil: with it at its usual batch-Emacs default
of t, [[:lower:]] also matches an uppercase letter, which would merge every
new label into the one above it instead of only a real continuation."
  (let ((case-fold-search nil))
    (string-match-p "\\`\\(?:[[:lower:]]\\|(\\|-\\)" text)))

(defun emacs-anki-io-ocr--union-box (a b)
  "Return the bounding box union of boxes A and B, with A's text first.
Keeps A's `:block'; `:line-height' is B's last line's, the one a further
continuation follows."
  (let* ((left (min (plist-get a :left) (plist-get b :left)))
         (top (min (plist-get a :top) (plist-get b :top)))
         (right (max (+ (plist-get a :left) (plist-get a :width))
                      (+ (plist-get b :left) (plist-get b :width))))
         (bottom (max (+ (plist-get a :top) (plist-get a :height))
                       (+ (plist-get b :top) (plist-get b :height)))))
    (list :block (plist-get a :block)
          :line-height (or (plist-get b :line-height) (plist-get b :height))
          :left left :top top :width (- right left) :height (- bottom top)
          :text (string-trim (concat (plist-get a :text) " " (plist-get b :text))))))

(defun emacs-anki-io-ocr--horizontal-overlap-p (a b)
  "Return non-nil when boxes A and B's left/right spans overlap at all."
  (and (< (plist-get a :left) (+ (plist-get b :left) (plist-get b :width)))
       (< (plist-get b :left) (+ (plist-get a :left) (plist-get a :width)))))

(defconst emacs-anki-io-ocr--merge-max-height-ratio 1.5
  "How much taller one of two lines may be than the other and still merge.
A wrapped label's lines are set in one size; a caption under a title is not
their continuation.")

(defun emacs-anki-io-ocr--continuation-of-p (prev line)
  "Return non-nil when LINE is PREV's wrapped continuation, not just a
line whose text happens to start with a lowercase letter, `(', or `-'.
Also requires LINE's top to be no farther below PREV's bottom than
`emacs-anki-io-ocr-merge-max-gap-ratio' times the height of PREV's last
line, the two to overlap horizontally, and that last line and LINE to be
of similar height (`emacs-anki-io-ocr--merge-max-height-ratio').

Before all that, tesseract must have put both lines in one block.  At the
sparse `--psm 12' and 11 it never does, so each line is its own mask there:
round four measured stacked diagram labels, a one-column table and a title
over its caption merged by geometry alone, indistinguishable from a wrapped
label by gap, overlap or height.  A wrong merge silently loses a card; a
wrong split leaves two masks to join by hand."
  (let ((prev-line-height (or (plist-get prev :line-height) (plist-get prev :height)))
        (height (plist-get line :height)))
    (and (emacs-anki-io-ocr--continuation-line-p (plist-get line :text))
         (equal (plist-get prev :block) (plist-get line :block))
         (<= (- (plist-get line :top) (+ (plist-get prev :top) (plist-get prev :height)))
             (* prev-line-height emacs-anki-io-ocr-merge-max-gap-ratio))
         (<= (max prev-line-height height)
             (* emacs-anki-io-ocr--merge-max-height-ratio (min prev-line-height height)))
         (emacs-anki-io-ocr--horizontal-overlap-p prev line))))

(defun emacs-anki-io-ocr--merge-multiline (lines &optional merge-p)
  "Merge a continuation LINE box into the one before it.
MERGE-P is honored literally -- nil means every line stays its own box,
never a stand-in for \"unset\" -- so callers that want the customized
default pass `emacs-anki-io-ocr-merge-multiline' explicitly; see
`emacs-anki-io-ocr--tsv-to-masks'.  See
`emacs-anki-io-ocr--continuation-of-p' for what counts as a continuation."
  (let (result)
    (dolist (line lines)
      (if (and merge-p result
               (emacs-anki-io-ocr--continuation-of-p (car result) line))
          (setcar result (emacs-anki-io-ocr--union-box (car result) line))
        (push line result)))
    (nreverse result)))

(defun emacs-anki-io-ocr--side-margins (box others margin)
  "Return BOX's (LEFT TOP RIGHT BOTTOM) padding among OTHERS, each up to MARGIN.

A side gets the full MARGIN unless another box lies on that side within
twice MARGIN and close enough across -- its own padding would reach this
one's -- and then only half the gap between them, rounded down, so the two
padded boxes meet at most.  Both stay whole: each covers its own text."
  (let* ((l (plist-get box :left)) (tp (plist-get box :top))
         (r (+ l (plist-get box :width))) (b (+ tp (plist-get box :height)))
         (reach (* 2 margin))
         (sides (list margin margin margin margin)))
    (dolist (o others sides)
      (let* ((ol (plist-get o :left)) (ot (plist-get o :top))
             (or* (+ ol (plist-get o :width))) (ob (+ ot (plist-get o :height)))
             ;; Gaps along each axis; negative when the spans overlap.
             (x-gap (max (- ol r) (- l or*)))
             (y-gap (max (- ot b) (- tp ob))))
        (when (and (< x-gap reach) (< y-gap reach))
          (when (>= x-gap 0)
            (let ((half (/ x-gap 2)))
              (if (>= ol r)
                  (setf (nth 2 sides) (min (nth 2 sides) half))
                (setf (nth 0 sides) (min (nth 0 sides) half)))))
          (when (>= y-gap 0)
            (let ((half (/ y-gap 2)))
              (if (>= ot b)
                  (setf (nth 3 sides) (min (nth 3 sides) half))
                (setf (nth 1 sides) (min (nth 1 sides) half))))))))))

(defun emacs-anki-io-ocr--add-margins (boxes margin &optional img-width img-height)
  "Return BOXES each padded by up to MARGIN, without padding into a neighbour.
See `emacs-anki-io-ocr--side-margins'; clamped to the image when
IMG-WIDTH and IMG-HEIGHT are given."
  (mapcar
   (lambda (box)
     (pcase-let* ((`(,ml ,mt ,mr ,mb)
                   (emacs-anki-io-ocr--side-margins box (remq box boxes) margin))
                  (left (max 0 (- (plist-get box :left) ml)))
                  (top (max 0 (- (plist-get box :top) mt)))
                  (right (+ (plist-get box :left) (plist-get box :width) mr))
                  (bottom (+ (plist-get box :top) (plist-get box :height) mb))
                  (right (if img-width (min right img-width) right))
                  (bottom (if img-height (min bottom img-height) bottom)))
       (list :left left :top top :width (max 0 (- right left))
             :height (max 0 (- bottom top)) :text (plist-get box :text))))
   boxes))

(defun emacs-anki-io-ocr--boxes-overlap-p (a b)
  "Return non-nil when boxes A and B are not disjoint on either axis.
Two ordinary (positive-width, positive-height) boxes satisfy this exactly
when they share a positive-area intersection, which is the common case
this exists for.  A degenerate zero-width or zero-height box is a special
case, though: it registers as overlapping whenever it sits inside, or on
the boundary of, the other box, because none of the four edge checks
below -- each testing whether one box lies entirely to one side of the
other -- come out true for it.  `emacs-anki-io-ocr--drop-zero-area' is
this pipeline's actual, explicit cleanup for a degenerate box; this
function is not relied on to filter one out."
  (let ((a-right (+ (plist-get a :left) (plist-get a :width)))
        (a-bottom (+ (plist-get a :top) (plist-get a :height)))
        (b-right (+ (plist-get b :left) (plist-get b :width)))
        (b-bottom (+ (plist-get b :top) (plist-get b :height))))
    (not (or (<= a-right (plist-get b :left))
             (<= b-right (plist-get a :left))
             (<= a-bottom (plist-get b :top))
             (<= b-bottom (plist-get a :top))))))

(defun emacs-anki-io-ocr--remove-overlaps (boxes)
  "Merge a later BOXES entry into an already-kept one it overlaps.
Dropping the later box outright, as this once did, leaves whatever text it
covered unmasked -- exposing it, the way two labels close enough that
margin padding makes their boxes touch would leak the second label's word
(the review's M2 finding).  Unioning them instead guarantees the result
still covers everything either original box covered.

A zero-area box (width or height 0) may or may not overlap something else
here, depending on whether anything else is near it (see
`emacs-anki-io-ocr--boxes-overlap-p'); either way it ends up with no
positive area of its own, so a standalone one is caught afterward by
`emacs-anki-io-ocr--drop-zero-area', not relied on to be filtered here."
  (let ((kept (list nil)))
    ;; KEPT is a list with a dummy head, in reading order.  A merged box takes
    ;; the place of the first box it merged into, so mask ids -- the order of
    ;; the cards -- still follow reading order; and a union can reach a box
    ;; kept elsewhere, so it absorbs those too until it overlaps nothing.
    (dolist (box boxes)
      (let ((cell (cl-loop for tail on (cdr kept)
                           when (emacs-anki-io-ocr--boxes-overlap-p box (car tail))
                           return tail)))
        (if (null cell)
            (nconc kept (list box))
          (setcar cell (emacs-anki-io-ocr--union-box (car cell) box))
          (let (other)
            (while (setq other (cl-find-if
                                (lambda (k) (and (not (eq k (car cell)))
                                                 (emacs-anki-io-ocr--boxes-overlap-p
                                                  (car cell) k)))
                                (cdr kept)))
              (setcdr kept (delq other (cdr kept)))
              (setcar cell (emacs-anki-io-ocr--union-box (car cell) other)))))))
    (cdr kept)))

(defun emacs-anki-io-ocr--drop-zero-area (boxes)
  "Drop a BOXES entry whose width or height is not positive.
A wrong or unknown image size clamps `emacs-anki-io-ocr--add-margins'
output down to nothing for every box on that image; returning those
zero-area masks and reporting success would hide the failure instead of
surfacing it, so they are dropped here and a `message' names how many."
  (let (kept (dropped 0))
    (dolist (box boxes)
      (if (and (> (plist-get box :width) 0) (> (plist-get box :height) 0))
          (push box kept)
        (cl-incf dropped)))
    (when (> dropped 0)
      (message "[emacs-anki-io-ocr] dropped %d zero-area mask(s); check the image's dimensions" dropped))
    (nreverse kept)))

(defun emacs-anki-io-ocr--boxes-to-masks (boxes)
  "Convert BOXES to `:type rect' mask plists, absolute image pixels.
Ids are assigned in order starting at 1; each mask's `:ocr-text' is the
box's recognized text, kept for a reviewer reading the org source.

This is deliberately not `:label' -- `emacs-anki-io--mask-to-svg-element-
with-label' draws `:label' as a `<text>' element on top of the mask itself
in the generated IOE SVG (Question and Original images included), so
putting OCR's own recognized text there would print the answer directly
onto the occlusion it is supposed to hide."
  (let ((id 0))
    (mapcar
     (lambda (box)
       (cl-incf id)
       (list :id id :type 'rect
             :x (plist-get box :left) :y (plist-get box :top)
             :width (plist-get box :width) :height (plist-get box :height)
             :ocr-text (plist-get box :text)))
     boxes)))

(defun emacs-anki-io-ocr--tsv-to-masks (tsv &optional img-width img-height)
  "Run the full pure pipeline from tesseract TSV to mask plists.
IMG-WIDTH and IMG-HEIGHT, when given, clamp the margin step to the image.
When nil (the image's size could not be determined), the margin step does
not clamp at all rather than guessing a size and clamping against it."
  (let* ((words (emacs-anki-io-ocr--parse-tsv tsv))
         (words (emacs-anki-io-ocr--filter-words words))
         (lines (emacs-anki-io-ocr--group-lines words))
         (merged (emacs-anki-io-ocr--merge-multiline lines emacs-anki-io-ocr-merge-multiline))
         ;; Text that overlaps is one mask; text that is merely close
         ;; stays two, padded only up to the middle of the gap between.
         (kept (emacs-anki-io-ocr--remove-overlaps merged))
         (padded (emacs-anki-io-ocr--add-margins
                  kept emacs-anki-io-ocr-margin img-width img-height))
         (padded (emacs-anki-io-ocr--drop-zero-area padded)))
    (emacs-anki-io-ocr--boxes-to-masks padded)))

;;; Task 4 -- running tesseract

(defun emacs-anki-io-ocr--tesseract-available-p (&optional command)
  "Return non-nil when COMMAND (default `emacs-anki-io-ocr-command') is found."
  (and (executable-find (or command emacs-anki-io-ocr-command)) t))

(defun emacs-anki-io-ocr--available-langs (&optional command)
  "Return the languages COMMAND `--list-langs' reports installed."
  (with-temp-buffer
    (call-process (or command emacs-anki-io-ocr-command) nil t nil "--list-langs")
    (let (langs)
      (dolist (line (split-string (buffer-string) "\n" t))
        (unless (string-match-p "\\`List of available languages" line)
          (push (string-trim line) langs)))
      (nreverse langs))))

(defun emacs-anki-io-ocr--lang-available-p (lang &optional command)
  "Return non-nil when LANG is among COMMAND's installed languages."
  (and (member lang (emacs-anki-io-ocr--available-langs command)) t))

(defun emacs-anki-io-ocr--run (image-path &optional lang psm command)
  "Run tesseract on IMAGE-PATH and return its tsv output as a string.
LANG, PSM, and COMMAND default to the `emacs-anki-io-ocr-*' customizations.
tesseract's stderr is redirected to its own temp file, separate from its
tsv stdout -- a progress or warning line on stderr can then never land
inside the tsv buffer and get misparsed as one of its rows.  (`call-
process' only accepts a file name, not a buffer, as the error-destination
element of its DESTINATION list.)  A nonzero exit signals a `user-error'
\(not a raw `error'\) naming what tesseract wrote to stderr, so callers and
tests can tell \"tesseract itself failed\" apart from a bug here by the
error type."
  (let ((command (or command emacs-anki-io-ocr-command))
        (lang (or lang emacs-anki-io-ocr-lang))
        (psm (or psm emacs-anki-io-ocr-psm))
        (stderr-file (make-temp-file "emacs-anki-io-ocr-stderr")))
    (unwind-protect
        (with-temp-buffer
          (let ((status (call-process command nil (list t stderr-file) nil
                                      image-path "stdout" "-l" lang "--psm" (number-to-string psm) "tsv")))
            (unless (equal status 0)
              (user-error "tesseract exited %s: %s" status
                          (string-trim (with-temp-buffer
                                         (insert-file-contents stderr-file)
                                         (buffer-string))))))
          (buffer-string))
      (ignore-errors (delete-file stderr-file)))))

;;; The org-facing command

;;;###autoload
(cl-defun emacs-anki-io-ocr-fill-masks ()
  "Fill the current Image Occlusion heading's masks block from OCR.

Reads ANKI_IO_IMAGE and runs tesseract *before* deciding whether to ask:
if OCR finds nothing, the existing block is left exactly as it was and
nothing is written, rather than asking to replace it and then overwriting
it with an empty result.  When OCR does find masks and the block already
holds one or more, asks before replacing them, naming how many OCR found;
a non-empty block left untouched when declined.  Needs no image to be
shown and no graphical frame."
  (interactive)
  (require 'org)
  (require 'emacs-anki)
  (unless (derived-mode-p 'org-mode)
    (user-error "Must be in org-mode buffer"))
  (org-back-to-heading t)
  (let* ((image-path (org-entry-get (point) "ANKI_IO_IMAGE" t)))
    (when (or (null image-path) (string-empty-p (string-trim image-path)))
      (user-error "No ANKI_IO_IMAGE property on this heading"))
    (setq image-path (expand-file-name image-path))
    (unless (file-exists-p image-path)
      (user-error "Image not found: %s" image-path))
    (unless (emacs-anki--org-image-extension-p image-path)
      (user-error "Not an image file: %s" image-path))
    (unless (emacs-anki-io-ocr--tesseract-available-p)
      (user-error "tesseract not found (%s); install it and set emacs-anki-io-ocr-command if needed"
                  emacs-anki-io-ocr-command))
    (unless (emacs-anki-io-ocr--lang-available-p emacs-anki-io-ocr-lang)
      (user-error "tesseract language %s not installed; run %s --list-langs to see what is"
                  emacs-anki-io-ocr-lang emacs-anki-io-ocr-command))
    (let* ((block-text (emacs-anki-io--read-org-masks-block)))
      (when (null block-text)
        (user-error "No #+begin_io_masks block on this heading"))
      (let* ((existing (condition-case err
                            (emacs-anki-io--parse-org-masks-block block-text)
                          (error
                           (user-error "Existing #+begin_io_masks block could not be read (%s); fix or clear it before running OCR"
                                       (error-message-string err)))))
             (tsv (emacs-anki-io-ocr--run image-path))
             (dims (ignore-errors (emacs-anki-io--image-dimensions image-path)))
             (masks (emacs-anki-io-ocr--tsv-to-masks tsv (car-safe dims) (cdr-safe dims)))
             (dropped-note (emacs-anki-io-ocr--dropped-note
                            (emacs-anki-io-ocr--low-confidence-count tsv))))
        (when (null masks)
          (message "OCR found no masks; existing masks kept%s" dropped-note)
          (cl-return-from emacs-anki-io-ocr-fill-masks nil))
        (when (and existing
                   (not (yes-or-no-p (format "OCR found %d mask(s); replace %d existing mask(s) with them? "
                                              (length masks) (length existing)))))
          (message "OCR masks not written; existing masks kept")
          (cl-return-from emacs-anki-io-ocr-fill-masks nil))
        (emacs-anki-io--replace-masks-block masks)
        (message "OCR proposed %d mask(s)%s" (length masks) dropped-note)))))

(provide 'emacs-anki-io-ocr)
;;; emacs-anki-io-ocr.el ends here
