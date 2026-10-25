;;; emacs-anki-heatmap.el --- Review history as terminal blocks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;;
;; The addon this comes from draws a calendar widget, and the widget is not
;; what makes it useful: a streak is a day-against-count array, and block
;; characters carry that without a graphical frame.
;;
;; Two things the original gets for free and this has to earn.  A day with no
;; reviews must not look like a day with the fewest, or a broken streak reads
;; as an unbroken one -- which is the single thing the display exists to show.
;; And there is nothing to hover in a terminal, so the legend is not a nicety:
;; without it a shade cannot be turned back into a number, and the row is
;; decoration.
;;
;; Counts come from `emacs-anki-stats-daily'.

;;; Code:

(require 'cl-lib)
(require 'seq)

(defconst emacs-anki-heatmap-glyphs
  [?\s ?░ ?▒ ?▓ ?█]
  "Marks from no reviews to the busiest day, lightest first.
Index 0 is reserved for zero: it is a distinct state, not the bottom of the
scale.")

(defun emacs-anki-heatmap--scale (peak)
  "Return a scale for a range whose busiest day had PEAK reviews.
Nil when nothing was reviewed: there is no peak to scale against, and
inventing one would shade an empty range."
  (and (> peak 0) (max 1 peak)))

(defun emacs-anki-heatmap--level (count scale)
  "Return the glyph index for COUNT under SCALE.

Zero is always level 0 and a non-zero count never is, so the two stay
distinguishable however small the busiest day was.  `ceiling' is what
guarantees the second half: one review against a peak of ten thousand still
rounds up to level 1 rather than down into the zero mark.  The peak always
takes the top level, so a quiet week stays legible instead of collapsing into
a single shade."
  (let ((top (1- (length emacs-anki-heatmap-glyphs))))
    (cond
     ((or (null scale) (<= count 0)) 0)
     ((>= count scale) top)
     (t (ceiling (* top (/ (float count) scale)))))))

(defun emacs-anki-heatmap--glyph (count scale)
  "Return the mark for COUNT under SCALE, as a one-character string."
  (char-to-string (aref emacs-anki-heatmap-glyphs
                        (emacs-anki-heatmap--level count scale))))

(defun emacs-anki-heatmap--peak (days)
  "Return the highest count in DAYS, an alist of day number to count."
  (apply #'max 0 (mapcar #'cdr days)))

(defcustom emacs-anki-heatmap-row-width 66
  "Marks per line before the heatmap wraps.

A dense history is one mark per day, so three years is over a thousand of
them.  On a single line that is unreadable in a terminal, which is what this
project renders for by default.  The default leaves room for an ISO date
heading each line within 80 columns."
  :type 'integer
  :group 'emacs-anki)

(defun emacs-anki-heatmap--row (days &optional label)
  "Render DAYS as one mark per day, oldest first, wrapped to fit a terminal.

Lines are headed with LABEL, a function of the day a line starts at that
defaults to the number itself, because a wrapped grid with no scale leaves the
reader unable to say which mark is which day."
  (let* ((scale (emacs-anki-heatmap--scale (emacs-anki-heatmap--peak days)))
         (width (max 1 emacs-anki-heatmap-row-width))
         (lines nil)
         (remaining days))
    (while remaining
      (let* ((chunk (seq-take remaining width))
             (marks (mapconcat (lambda (day)
                                 (emacs-anki-heatmap--glyph (cdr day) scale))
                               chunk "")))
        (push (format "%6s %s"
                      (funcall (or label #'number-to-string) (car (car chunk)))
                      marks)
              lines)
        (setq remaining (seq-drop remaining width))))
    (mapconcat #'identity (nreverse lines) "\n")))

(defun emacs-anki-heatmap--legend (scale)
  "Return a line explaining what each mark in the row stands for under SCALE.

Level L holds the counts up to `floor' of L times SCALE over the top level:
`emacs-anki-heatmap--level' rounds a count up, so the largest count it still
puts at L is the floor, not the ceiling.  A level too narrow to hold any whole
count is left out, since no day is drawn with its mark."
  (let* ((top (1- (length emacs-anki-heatmap-glyphs)))
         (scale (or scale 0))
         (previous 0)
         (parts (list (format "%s none"
                              (char-to-string (aref emacs-anki-heatmap-glyphs 0))))))
    (cl-loop for level from 1 to top
             for upper = (/ (* level scale) top)
             when (> upper previous)
             do (push (format "%s <=%d"
                              (char-to-string (aref emacs-anki-heatmap-glyphs level))
                              upper)
                      parts)
             do (setq previous upper))
    (mapconcat #'identity (nreverse parts) "  ")))

(defun emacs-anki-heatmap-render (days &optional label)
  "Render DAYS as a heatmap row with its legend.
DAYS is an alist of day number to count, as `emacs-anki-stats-daily' returns.
LABEL turns a day number into the text heading a row.
An empty history is reported in words: a row of blanks would read as a run of
days with nothing done, which is a different statement from having no history."
  (if (null days)
      "No reviews recorded."
    (let ((scale (emacs-anki-heatmap--scale (emacs-anki-heatmap--peak days))))
      (concat (emacs-anki-heatmap--row days label)
              "\n"
              (emacs-anki-heatmap--legend scale)))))

(provide 'emacs-anki-heatmap)
;;; emacs-anki-heatmap.el ends here
