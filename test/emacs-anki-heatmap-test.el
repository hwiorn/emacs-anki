;;; emacs-anki-heatmap-test.el --- Terminal review heatmap -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Task 2)
;;
;; The addon this comes from draws a calendar widget.  The widget is not the
;; point: a streak is a two-dimensional array of day against count, and block
;; characters carry that in a terminal.  What the original cannot do without a
;; mouse, and this must, is say what the shading means -- a reader who cannot
;; hover has no other way to turn a shade back into a number.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-heatmap)

;;; Scale

(ert-deftest emacs-anki-heatmap-test-zero-is-distinct-from-least ()
  "A day with no reviews does not look like a day with the fewest.
Otherwise a broken streak reads as an unbroken one, which is the single thing
a heatmap exists to show."
  (let ((scale (emacs-anki-heatmap--scale 10)))
    (should-not (equal (emacs-anki-heatmap--glyph 0 scale)
                       (emacs-anki-heatmap--glyph 1 scale))))
  ;; And at a ratio where rounding down would erase the distinction: one
  ;; review against a peak of ten thousand is still a day that happened.
  (let ((scale (emacs-anki-heatmap--scale 10000)))
    (should (= (emacs-anki-heatmap--level 0 scale) 0))
    (should (>= (emacs-anki-heatmap--level 1 scale) 1))))

(ert-deftest emacs-anki-heatmap-test-glyph-is-monotonic ()
  "More reviews never produce a lighter mark."
  (let* ((scale (emacs-anki-heatmap--scale 40))
         (levels (mapcar (lambda (n) (emacs-anki-heatmap--level n scale))
                         '(0 1 5 10 20 40))))
    (should (equal levels (sort (copy-sequence levels) #'<)))
    (should (= (car levels) 0))
    (should (= (car (last levels)) (1- (length emacs-anki-heatmap-glyphs))))))

(ert-deftest emacs-anki-heatmap-test-peak-is-the-top-level ()
  "The busiest day in the range takes the darkest mark, whatever its size."
  (dolist (peak '(1 3 250))
    (let ((scale (emacs-anki-heatmap--scale peak)))
      (should (= (emacs-anki-heatmap--level peak scale)
                 (1- (length emacs-anki-heatmap-glyphs)))))))

(ert-deftest emacs-anki-heatmap-test-empty-history-has-no-scale ()
  "With nothing reviewed there is no peak to scale against."
  (should (null (emacs-anki-heatmap--scale 0))))

;;; Rendering

(ert-deftest emacs-anki-heatmap-test-renders-one-glyph-per-day ()
  "Every day in the range gets exactly one mark, gaps included."
  (let* ((days '((100 . 3) (101 . 0) (102 . 7)))
         (row (emacs-anki-heatmap--row days)))
    ;; The row carries the day it starts at, then one mark per day.  Counting
    ;; glyphs across the whole string would count the label's spaces, because
    ;; the mark for a day with no reviews is itself a space.
    (should (string-prefix-p "   100 " row))
    (should (= (length (substring row 7)) 3))))

(ert-deftest emacs-anki-heatmap-test-legend-explains-the-shading ()
  "The legend names the range each mark stands for.
In a terminal there is nothing to hover, so a shade the reader cannot decode
is decoration rather than information."
  (let ((legend (emacs-anki-heatmap--legend (emacs-anki-heatmap--scale 40))))
    (should (stringp legend))
    (should (string-match-p "0" legend))
    (should (string-match-p "40" legend))
    (dolist (glyph (append emacs-anki-heatmap-glyphs nil))
      (should (string-match-p (regexp-quote (char-to-string glyph)) legend)))))

(defun emacs-anki-heatmap-test--legend-bounds (scale)
  "Return the legend for SCALE as an alist of glyph to its stated upper bound."
  (let ((legend (emacs-anki-heatmap--legend scale))
        (start 0)
        bounds)
    (while (string-match "\\(.\\) <=\\([0-9]+\\)" legend start)
      (push (cons (string-to-char (match-string 1 legend))
                  (string-to-number (match-string 2 legend)))
            bounds)
      (setq start (match-end 0)))
    (nreverse bounds)))

(ert-deftest emacs-anki-heatmap-test-legend-agrees-with-every-glyph ()
  "Each count renders the mark whose legend range holds it.

The legend rounded its bounds up while the marks round the level up, so with
a peak of ten a count of 3 drew one shade and the legend said that shade
stopped at 2 -- and 8 drew the top block while the legend ended the one below
at 8.  Checked for every count up to every peak, since the disagreement moves
with the peak."
  (dolist (peak (number-sequence 1 40))
    (let ((scale (emacs-anki-heatmap--scale peak))
          (bounds (emacs-anki-heatmap-test--legend-bounds peak)))
      (should (string-match-p "none" (emacs-anki-heatmap--legend scale)))
      (cl-loop for count from 1 to peak
               for glyph = (aref emacs-anki-heatmap-glyphs
                                 (emacs-anki-heatmap--level count scale))
               for stated = (car (seq-find (lambda (entry) (>= (cdr entry) count))
                                           bounds))
               do (should (equal (list peak count glyph)
                                 (list peak count stated))))
      ;; The legend names no mark that no count can draw.
      (dolist (entry bounds)
        (should (cl-some (lambda (count)
                           (= (aref emacs-anki-heatmap-glyphs
                                    (emacs-anki-heatmap--level count scale))
                              (car entry)))
                         (number-sequence 1 peak)))))))

(ert-deftest emacs-anki-heatmap-test-empty-history-says-so ()
  "No reviews is reported in words, not as a row of empty marks."
  (let ((rendered (emacs-anki-heatmap-render nil)))
    (should (stringp rendered))
    (should (string-match-p "No reviews" rendered))))

(ert-deftest emacs-anki-heatmap-test-render-includes-legend ()
  "A rendered heatmap carries its own legend."
  (let ((rendered (emacs-anki-heatmap-render '((100 . 1) (101 . 4)))))
    (should (string-match-p "4" rendered))))

(ert-deftest emacs-anki-heatmap-test-labels-rows-with-the-given-labeller ()
  "A labeller turns the day a row starts at into the text that heads it.

A bare day number says nothing to a reader; the caller knows the calendar."
  (let* ((rendered (emacs-anki-heatmap-render
                    '((10 . 1) (11 . 2))
                    (lambda (day) (format "2026-06-%02d" (- day 9)))))
         (row (car (split-string rendered "\n"))))
    (should (string-prefix-p "2026-06-01 " row))
    (should-not (string-match-p "\\b10\\b" row))))

(ert-deftest emacs-anki-heatmap-test-dated-rows-fit-a-terminal ()
  "A row headed with an ISO date still fits 80 columns.

The date heads each line, and it is wider than a bare day number, so the marks
per line have to leave room for it."
  (let* ((days (mapcar (lambda (i) (cons i (mod i 5))) (number-sequence 1 400)))
         (lines (split-string
                 (emacs-anki-heatmap-render
                  days (lambda (day) (format "2026-06-%02d" (1+ (mod day 28)))))
                 "\n")))
    (dolist (line lines)
      (should (<= (length line) 80)))))

(ert-deftest emacs-anki-heatmap-test-wraps-long-histories ()
  "A long history wraps instead of becoming one unreadable line.

Three years of daily reviews is 1,095 marks.  On one line, inside a `<pre>\=',
that is a row nobody can read in a terminal -- and a terminal is the default
this project renders for."
  (let* ((days (mapcar (lambda (i) (cons i (mod i 5))) (number-sequence 1 1095)))
         (lines (split-string (emacs-anki-heatmap-render days) "\n")))
    (should (> (length lines) 2))
    (dolist (line lines)
      (should (<= (length line) 100)))))

(ert-deftest emacs-anki-heatmap-test-wrapped-rows-keep-every-day ()
  "Wrapping changes the shape, not the data: every day still has its mark."
  (let* ((days (mapcar (lambda (i) (cons i 1)) (number-sequence 1 200)))
         (rows (butlast (split-string (emacs-anki-heatmap-render days) "\n")))
         (marks (apply #'+ (mapcar (lambda (row) (length (substring row 7))) rows))))
    (should (= marks 200))))

(provide 'emacs-anki-heatmap-test)
;;; emacs-anki-heatmap-test.el ends here
