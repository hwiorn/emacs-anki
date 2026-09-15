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
A line merges when its text starts with a lowercase letter, `(', or `-'."
  :type 'boolean :group 'emacs-anki)

(defcustom emacs-anki-io-ocr-margin 4
  "Pixels of padding added to every side of each finished box."
  :type 'integer :group 'emacs-anki)

;;; Task 1 -- parsing tesseract's tsv

(defun emacs-anki-io-ocr--parse-tsv (tsv)
  "Parse tesseract TSV output into a list of word plists.

Only level-5 (word) rows are returned, each
\(:block N :par N :line N :word N :left N :top N :width N :height N
 :conf F :text STRING\).  A row whose text is empty after trimming is
dropped."
  (let (words)
    (dolist (line (split-string tsv "\n"))
      (let ((fields (split-string line "\t")))
        (when (and (>= (length fields) 12) (equal (nth 0 fields) "5"))
          (let ((text (string-trim (nth 11 fields))))
            (unless (string-empty-p text)
              (push (list :block (string-to-number (nth 2 fields))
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

(defun emacs-anki-io-ocr--group-lines (words)
  "Group WORDS sharing (:block :par :line) into line boxes.

Each returned plist is \(:left :top :width :height :text\), the bounds the
union of its words' boxes and the text its words joined by a space in the
order WORDS were given.  Group order follows each key's first appearance."
  (let (keys (table (make-hash-table :test #'equal)))
    (dolist (word words)
      (let ((key (list (plist-get word :block) (plist-get word :par) (plist-get word :line))))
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
         (list :left left :top top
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
  "Return the bounding box union of boxes A and B, with A's text first."
  (let* ((left (min (plist-get a :left) (plist-get b :left)))
         (top (min (plist-get a :top) (plist-get b :top)))
         (right (max (+ (plist-get a :left) (plist-get a :width))
                      (+ (plist-get b :left) (plist-get b :width))))
         (bottom (max (+ (plist-get a :top) (plist-get a :height))
                       (+ (plist-get b :top) (plist-get b :height)))))
    (list :left left :top top :width (- right left) :height (- bottom top)
          :text (string-trim (concat (plist-get a :text) " " (plist-get b :text))))))

(defun emacs-anki-io-ocr--merge-multiline (lines &optional merge-p)
  "Merge a continuation LINE box into the one before it.
MERGE-P is honored literally -- nil means every line stays its own box,
never a stand-in for \"unset\" -- so callers that want the customized
default pass `emacs-anki-io-ocr-merge-multiline' explicitly; see
`emacs-anki-io-ocr--tsv-to-masks'."
  (let (result)
    (dolist (line lines)
      (if (and merge-p result
               (emacs-anki-io-ocr--continuation-line-p (plist-get line :text)))
          (setcar result (emacs-anki-io-ocr--union-box (car result) line))
        (push line result)))
    (nreverse result)))

(defun emacs-anki-io-ocr--add-margin (box margin &optional img-width img-height)
  "Return BOX grown by MARGIN pixels on every side.
Clamped to [0, IMG-WIDTH] / [0, IMG-HEIGHT] when those are given."
  (let* ((left (max 0 (- (plist-get box :left) margin)))
         (top (max 0 (- (plist-get box :top) margin)))
         (right (+ (plist-get box :left) (plist-get box :width) margin))
         (bottom (+ (plist-get box :top) (plist-get box :height) margin))
         (right (if img-width (min right img-width) right))
         (bottom (if img-height (min bottom img-height) bottom)))
    (list :left left :top top :width (max 0 (- right left)) :height (max 0 (- bottom top))
          :text (plist-get box :text))))

(defun emacs-anki-io-ocr--boxes-overlap-p (a b)
  "Return non-nil when boxes A and B share a positive-area intersection."
  (let ((a-right (+ (plist-get a :left) (plist-get a :width)))
        (a-bottom (+ (plist-get a :top) (plist-get a :height)))
        (b-right (+ (plist-get b :left) (plist-get b :width)))
        (b-bottom (+ (plist-get b :top) (plist-get b :height))))
    (not (or (<= a-right (plist-get b :left))
             (<= b-right (plist-get a :left))
             (<= a-bottom (plist-get b :top))
             (<= b-bottom (plist-get a :top))))))

(defun emacs-anki-io-ocr--remove-overlaps (boxes)
  "Drop a later BOXES entry that overlaps one already kept."
  (let (kept)
    (dolist (box boxes)
      (unless (cl-some (lambda (k) (emacs-anki-io-ocr--boxes-overlap-p box k)) kept)
        (push box kept)))
    (nreverse kept)))

(defun emacs-anki-io-ocr--boxes-to-masks (boxes)
  "Convert BOXES to `:type rect' mask plists, absolute image pixels.
Ids are assigned in order starting at 1; each mask's `:label' is the box's
recognized text."
  (let ((id 0))
    (mapcar
     (lambda (box)
       (cl-incf id)
       (list :id id :type 'rect
             :x (plist-get box :left) :y (plist-get box :top)
             :width (plist-get box :width) :height (plist-get box :height)
             :label (plist-get box :text)))
     boxes)))

(defun emacs-anki-io-ocr--tsv-to-masks (tsv &optional img-width img-height)
  "Run the full pure pipeline from tesseract TSV to mask plists.
IMG-WIDTH and IMG-HEIGHT, when given, clamp the margin step to the image."
  (let* ((words (emacs-anki-io-ocr--parse-tsv tsv))
         (words (emacs-anki-io-ocr--filter-words words))
         (lines (emacs-anki-io-ocr--group-lines words))
         (merged (emacs-anki-io-ocr--merge-multiline lines emacs-anki-io-ocr-merge-multiline))
         (padded (mapcar (lambda (b) (emacs-anki-io-ocr--add-margin b emacs-anki-io-ocr-margin img-width img-height))
                          merged))
         (kept (emacs-anki-io-ocr--remove-overlaps padded)))
    (emacs-anki-io-ocr--boxes-to-masks kept)))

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
LANG, PSM, and COMMAND default to the `emacs-anki-io-ocr-*' customizations."
  (let ((command (or command emacs-anki-io-ocr-command))
        (lang (or lang emacs-anki-io-ocr-lang))
        (psm (or psm emacs-anki-io-ocr-psm)))
    (with-temp-buffer
      (let ((status (call-process command nil t nil
                                  image-path "stdout" "-l" lang "--psm" (number-to-string psm) "tsv")))
        (unless (equal status 0)
          (error "tesseract exited %s: %s" status (buffer-string))))
      (buffer-string))))

;;; The org-facing command

;;;###autoload
(cl-defun emacs-anki-io-ocr-fill-masks ()
  "Fill the current Image Occlusion heading's masks block from OCR.

Reads ANKI_IO_IMAGE, runs tesseract, and replaces the #+begin_io_masks
block with the resulting masks.  Asks before replacing a block that already
holds one or more masks; a non-empty block left untouched when declined.
Needs no image to be shown and no graphical frame."
  (interactive)
  (require 'org)
  (unless (derived-mode-p 'org-mode)
    (user-error "Must be in org-mode buffer"))
  (org-back-to-heading t)
  (let* ((image-path (org-entry-get (point) "ANKI_IO_IMAGE" t)))
    (when (or (null image-path) (string-empty-p (string-trim image-path)))
      (user-error "No ANKI_IO_IMAGE property on this heading"))
    (setq image-path (expand-file-name image-path))
    (unless (file-exists-p image-path)
      (user-error "Image not found: %s" image-path))
    (unless (emacs-anki-io-ocr--tesseract-available-p)
      (user-error "tesseract not found (%s); install it and set emacs-anki-io-ocr-command if needed"
                  emacs-anki-io-ocr-command))
    (unless (emacs-anki-io-ocr--lang-available-p emacs-anki-io-ocr-lang)
      (user-error "tesseract language %s not installed; run %s --list-langs to see what is"
                  emacs-anki-io-ocr-lang emacs-anki-io-ocr-command))
    (let* ((block-text (emacs-anki-io--read-org-masks-block)))
      (when (null block-text)
        (user-error "No #+begin_io_masks block on this heading"))
      (let ((existing (emacs-anki-io--parse-org-masks-block block-text)))
        (when (and existing (not (yes-or-no-p (format "Replace %d existing mask(s) with OCR results? " (length existing)))))
          (message "OCR masks not written; existing masks kept")
          (cl-return-from emacs-anki-io-ocr-fill-masks nil))))
    (let* ((tsv (emacs-anki-io-ocr--run image-path))
           (dims (ignore-errors (emacs-anki-io--image-dimensions image-path)))
           (masks (emacs-anki-io-ocr--tsv-to-masks tsv (car-safe dims) (cdr-safe dims))))
      (save-excursion
        (let ((end (save-excursion (org-end-of-subtree t t) (point))))
          (when (re-search-forward "#\\+begin_io_masks" end t)
            (let ((block-start (line-beginning-position)))
              (when (re-search-forward "#\\+end_io_masks" end t)
                (let ((block-end (1+ (line-end-position))))
                  (delete-region block-start block-end)
                  (goto-char block-start)
                  (insert "#+begin_io_masks\n")
                  (insert (format "%s\n"
                                  (mapconcat (lambda (m) (format "%S" m)) masks "\n ")))
                  (insert "#+end_io_masks\n")))))))
      (message "OCR proposed %d mask(s)" (length masks)))))

(provide 'emacs-anki-io-ocr)
;;; emacs-anki-io-ocr.el ends here
