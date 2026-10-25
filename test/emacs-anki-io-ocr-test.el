;;; emacs-anki-io-ocr-test.el --- OCR-proposed Image Occlusion masks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-io-ocr-masking.allium
;; Spec:     docs/specs/2026-09-15-io-ocr-masking-design.md
;;
;; Every step but two is a pure function from tesseract's own tsv column
;; layout to mask plists, so almost all of this file drives fixture tsv
;; strings with no tesseract process and no image file.  The two edges that
;; touch the outside world (`executable-find', `call-process') are stubbed
;; with `cl-letf' everywhere except the one real-tesseract test at the
;; bottom, which needs `tesseract' and `rsvg-convert' on PATH and is skipped
;; -- or, with EMACS_ANKI_REQUIRE_TESSERACT=1, failed -- when either is
;; missing.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-image-occlusion)
(require 'emacs-anki-io-ocr)
(require 'org)

;;; Fixture builders

(defun emacs-anki-io-ocr-test--row (level block par line word left top width height conf text)
  "Build one tesseract tsv row string."
  (mapconcat #'identity
             (list (number-to-string level) "1"
                   (number-to-string block) (number-to-string par)
                   (number-to-string line) (number-to-string word)
                   (number-to-string left) (number-to-string top)
                   (number-to-string width) (number-to-string height)
                   (number-to-string conf) text)
             "\t"))

(defconst emacs-anki-io-ocr-test--header
  "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext")

(defun emacs-anki-io-ocr-test--tsv (&rest rows)
  "Join ROWS (each a `emacs-anki-io-ocr-test--row' string) under the header."
  (mapconcat #'identity (cons emacs-anki-io-ocr-test--header rows) "\n"))

;;; Task 1 -- parsing

(ert-deftest emacs-anki-io-ocr-test-parses-word-level-rows-only ()
  "Only level-5 (word) rows come back; summary rows at other levels do not."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 1 0 0 0 0 0 0 1000 800 -1 "")
               (emacs-anki-io-ocr-test--row 2 1 0 0 0 80 45 300 60 -1 "")
               (emacs-anki-io-ocr-test--row 3 1 1 0 0 80 45 300 60 -1 "")
               (emacs-anki-io-ocr-test--row 4 1 1 1 0 80 45 300 60 -1 "")
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 80 45 60 20 95.5 "Hello")
               (emacs-anki-io-ocr-test--row 5 1 1 1 2 145 47 70 18 93.2 "World")))
         (words (emacs-anki-io-ocr--parse-tsv tsv)))
    (should (equal (length words) 2))
    (let ((first (car words)))
      (should (equal (plist-get first :left) 80))
      (should (equal (plist-get first :top) 45))
      (should (equal (plist-get first :width) 60))
      (should (equal (plist-get first :height) 20))
      (should (equal (plist-get first :conf) 95.5))
      (should (equal (plist-get first :text) "Hello"))
      (should (equal (plist-get first :block) 1))
      (should (equal (plist-get first :par) 1))
      (should (equal (plist-get first :line) 1)))))

(ert-deftest emacs-anki-io-ocr-test-drops-blank-words ()
  "A word row whose text is empty after trimming is not returned."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 80 45 60 20 95.5 "  ")
               (emacs-anki-io-ocr-test--row 5 1 1 1 2 145 47 70 18 93.2 "Real")))
         (words (emacs-anki-io-ocr--parse-tsv tsv)))
    (should (equal (length words) 1))
    (should (equal (plist-get (car words) :text) "Real"))))

(ert-deftest emacs-anki-io-ocr-test-rejects-non-word-level-rows-even-with-text ()
  "A summary row (level 1-4) is never a word candidate, even when it
happens to carry non-empty text -- distinct from `-parses-word-level-rows-
only' above, whose summary rows all have blank text and so would still be
filtered out by the blank-text rule alone with the level check removed."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 4 1 1 1 0 80 45 300 60 -1 "block-summary-text")
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 80 45 60 20 95.5 "Real")))
         (words (emacs-anki-io-ocr--parse-tsv tsv)))
    (should (equal (length words) 1))
    (should (equal (plist-get (car words) :text) "Real"))))

(ert-deftest emacs-anki-io-ocr-test-parse-tsv-includes-page ()
  "The tsv's own page_num column is carried into each word plist, so
`--group-lines' can tell apart two pages whose block/par/line numbering
happens to restart at the same values."
  (let* ((tsv (concat emacs-anki-io-ocr-test--header "\n"
                       "5\t2\t1\t1\t1\t1\t80\t45\t60\t20\t95.5\tHello"))
         (word (car (emacs-anki-io-ocr--parse-tsv tsv))))
    (should (equal (plist-get word :page) 2))))

;;; Task 2 -- filters and line grouping

(ert-deftest emacs-anki-io-ocr-test-drops-low-confidence ()
  (let ((words (list (list :block 1 :par 1 :line 1 :left 0 :top 0 :width 10 :height 10 :conf 40.0 :text "Low")
                      (list :block 1 :par 1 :line 1 :left 20 :top 0 :width 10 :height 10 :conf 90.0 :text "High"))))
    (let ((kept (emacs-anki-io-ocr--filter-words words 60)))
      (should (equal (length kept) 1))
      (should (equal (plist-get (car kept) :text) "High")))))

(ert-deftest emacs-anki-io-ocr-test-drops-short-words ()
  (let ((words (list (list :block 1 :par 1 :line 1 :left 0 :top 0 :width 10 :height 3 :conf 90.0 :text "Tiny")
                      (list :block 1 :par 1 :line 1 :left 20 :top 0 :width 10 :height 20 :conf 90.0 :text "Tall"))))
    (let ((kept (emacs-anki-io-ocr--filter-words words nil 6)))
      (should (equal (length kept) 1))
      (should (equal (plist-get (car kept) :text) "Tall")))))

(ert-deftest emacs-anki-io-ocr-test-drops-leader-line-noise ()
  "A word with no alphanumeric character is noise; a real word starting
with a hyphen is not."
  (let ((words (list (list :block 1 :par 1 :line 1 :left 0 :top 0 :width 40 :height 10 :conf 90.0 :text "----")
                      (list :block 1 :par 1 :line 1 :left 60 :top 0 :width 10 :height 10 :conf 90.0 :text "···")
                      (list :block 1 :par 1 :line 1 :left 80 :top 0 :width 40 :height 10 :conf 90.0 :text "-continued"))))
    (let ((kept (emacs-anki-io-ocr--filter-words words)))
      (should (equal (length kept) 1))
      (should (equal (plist-get (car kept) :text) "-continued")))))

(ert-deftest emacs-anki-io-ocr-test-groups-words-into-lines ()
  "Words sharing (block, par, line) union into one box; a different line
stays its own box."
  (let ((words (list (list :block 1 :par 1 :line 1 :left 80 :top 45 :width 60 :height 20 :conf 95.0 :text "Hello")
                      (list :block 1 :par 1 :line 1 :left 145 :top 47 :width 70 :height 18 :conf 93.0 :text "World")
                      (list :block 1 :par 1 :line 2 :left 80 :top 90 :width 50 :height 20 :conf 91.0 :text "Second"))))
    (let ((lines (emacs-anki-io-ocr--group-lines words)))
      (should (equal (length lines) 2))
      (let ((first (car lines)))
        (should (equal (plist-get first :left) 80))
        (should (equal (plist-get first :top) 45))
        ;; union right edge = max(80+60, 145+70) = 215; left = 80 -> width 135
        (should (equal (plist-get first :width) 135))
        ;; union bottom = max(45+20, 47+18) = 65; top = 45 -> height 20
        (should (equal (plist-get first :height) 20))
        (should (equal (plist-get first :text) "Hello World")))
      (should (equal (plist-get (cadr lines) :text) "Second")))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-same-block-across-pages ()
  "Two different pages sharing the same (block, par, line) numbering --
tesseract restarts that numbering on every page -- must not be unioned
into one box spanning both pages' unrelated positions."
  (let ((words (list (list :page 1 :block 1 :par 1 :line 1 :left 10 :top 10 :width 40 :height 20 :text "PageOne")
                      (list :page 2 :block 1 :par 1 :line 1 :left 300 :top 300 :width 40 :height 20 :text "PageTwo"))))
    (should (equal (length (emacs-anki-io-ocr--group-lines words)) 2))))

;;; Task 3 -- continuation-line merge, margin, overlap, mask emission

(ert-deftest emacs-anki-io-ocr-test-merges-continuation-lines ()
  "Lowercase, `(', and `-' starts merge into the previous box."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Hippocampus")
                      (list :block 1 :left 10 :top 30 :width 40 :height 15 :text "region A"))))
    (let ((merged (emacs-anki-io-ocr--merge-multiline lines t)))
      (should (equal (length merged) 1))
      (should (equal (plist-get (car merged) :text) "Hippocampus region A"))
      (should (equal (plist-get (car merged) :top) 10))
      ;; bottom = max(10+15, 30+15) = 45 -> height 35
      (should (equal (plist-get (car merged) :height) 35))))
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :block 1 :left 10 :top 30 :width 40 :height 15 :text "(alt name)"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 1)))
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :block 1 :left 10 :top 30 :width 40 :height 15 :text "-second"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 1))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-new-labels ()
  "A capitalized or digit-led line starts a new box."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "First Label")
                      (list :block 1 :left 10 :top 30 :width 40 :height 15 :text "Second Label"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2)))
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Step one")
                      (list :block 1 :left 10 :top 30 :width 40 :height 15 :text "2. Step two"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2))))

(ert-deftest emacs-anki-io-ocr-test-merge-off-keeps-every-line ()
  "With merging disabled, every line box is kept even when it would merge."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :block 1 :left 10 :top 30 :width 40 :height 15 :text "continues"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines nil)) 2))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-a-distant-lowercase-line ()
  "A lowercase-led line far below a label is a different, unrelated label
that happens to start lowercase -- not that label's wrapped continuation.
Reproduces the review's M1 finding, where \"Tom Jerry\" 336x119 merged with
an \"aorta\" label far down the diagram purely because \"aorta\" starts
lowercase."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Tom Jerry")
                      (list :block 1 :left 10 :top 400 :width 40 :height 15 :text "aorta"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-across-blocks ()
  "Lines tesseract put in different blocks stay two masks, however close.

Round four measured stacked diagram labels with leader lines, a one-column
table and a title over its caption, all merged by geometry alone at the
default --psm 12 -- where tesseract gives every line its own block -- and
none of them told apart from a wrapped label by gap, overlap or height.  A
wrong merge silently loses a card; a wrong split leaves two masks to join
by hand, so only tesseract's own grouping merges."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Label")
                     (list :block 2 :left 10 :top 27 :width 50 :height 15 :text "continues"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-table-cells ()
  "Stacked lowercase table cells are not merged into one another.

A line is compared only with the box just before it, and tesseract gives a
table row by row at psm 12 and 11 (measured on round three's fixture), so
the cell before a cell is its left neighbour, which it does not overlap.  At
psm 6 it reads whole rows as one block's lines, and they merge."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Organ")
                     (list :block 1 :left 130 :top 10 :width 50 :height 15 :text "Size")
                     (list :block 1 :left 10 :top 32 :width 40 :height 15 :text "liver")
                     (list :block 1 :left 130 :top 32 :width 40 :height 15 :text "large"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 4))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-text-of-another-size ()
  "A line much smaller or larger than the one above is not its continuation."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 200 :height 40 :text "TITLE")
                     (list :block 1 :left 10 :top 55 :width 80 :height 12 :text "caption"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-without-horizontal-overlap ()
  "A lowercase-led line close vertically still does not merge when it does
not sit under the label at all -- horizontally disjoint boxes are not a
wrapped continuation."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :block 1 :left 400 :top 27 :width 50 :height 15 :text "continues"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2))))

(ert-deftest emacs-anki-io-ocr-test-still-merges-a-close-same-block-continuation ()
  "The positive case survives the gap and overlap conditions: a close,
horizontally overlapping lowercase-led line still merges."
  (let ((lines (list (list :block 1 :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :block 1 :left 10 :top 27 :width 40 :height 15 :text "continues"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 1))))

(ert-deftest emacs-anki-io-ocr-test-merge-boundaries ()
  "The merge conditions at their exact limits.
Edges that only touch do not overlap; a gap of exactly the allowed ratio of
line height, and heights exactly the allowed ratio apart, still merge."
  (let ((merge (lambda (&rest lines) (length (emacs-anki-io-ocr--merge-multiline lines t)))))
    ;; Edges that meet, on either side.
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                        (list :block 1 :left 60 :top 32 :width 50 :height 20 :text "continues"))
               2))
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                        (list :block 1 :left -40 :top 32 :width 50 :height 20 :text "continues"))
               2))
    ;; A third line is compared with the second line's height, not the first's.
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 28 :text "Label")
                        (list :block 1 :left 10 :top 40 :width 50 :height 20 :text "continues")
                        (list :block 1 :left 10 :top 62 :width 50 :height 14 :text "and ends"))
               1))
    ;; Gap 30 = 1.5 x 20.
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                        (list :block 1 :left 10 :top 60 :width 50 :height 20 :text "continues"))
               1))
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                        (list :block 1 :left 10 :top 61 :width 50 :height 20 :text "continues"))
               2))
    ;; Heights 20 and 30: exactly 1.5 apart.
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                        (list :block 1 :left 10 :top 32 :width 50 :height 30 :text "continues"))
               1))
    (should (= (funcall merge (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                        (list :block 1 :left 10 :top 32 :width 50 :height 31 :text "continues"))
               2))))

(ert-deftest emacs-anki-io-ocr-test-margin-trim-boundaries ()
  "A neighbour exactly twice the margin away leaves the full margin."
  (let* ((a (list :left 10 :top 10 :width 20 :height 10 :text "a"))
         (far (list :left 38 :top 10 :width 20 :height 10 :text "b"))
         (near (list :left 37 :top 10 :width 20 :height 10 :text "b")))
    (should (equal (emacs-anki-io-ocr--side-margins a (list far) 4) '(4 4 4 4)))
    (should (equal (emacs-anki-io-ocr--side-margins a (list near) 4) '(4 4 3 4)))))

(ert-deftest emacs-anki-io-ocr-test-a-union-is-checked-again ()
  "A union that now overlaps a box kept earlier is merged with it too.
Round four found a single pass leaving the union of two boxes overlapping a
third, so one card's mask covered another card's answer."
  (let ((kept (emacs-anki-io-ocr--remove-overlaps
               (list (list :left 0 :top 0 :width 10 :height 10 :text "a")
                     (list :left 15 :top 0 :width 10 :height 10 :text "c")
                     (list :left 8 :top 0 :width 9 :height 10 :text "b")))))
    (should (equal (length kept) 1))
    (should (equal (plist-get (car kept) :left) 0))
    (should (equal (plist-get (car kept) :width) 25)))
  ;; A merged box keeps the place of the box it merged into, so mask ids --
  ;; the cards' order -- still follow reading order.
  (should (equal (mapcar (lambda (box) (plist-get box :text))
                         (emacs-anki-io-ocr--remove-overlaps
                          (list (list :left 0 :top 0 :width 10 :height 10 :text "A")
                                (list :left 100 :top 0 :width 10 :height 10 :text "B")
                                (list :left 5 :top 5 :width 10 :height 10 :text "C"))))
                 '("A C" "B"))))

(ert-deftest emacs-anki-io-ocr-test-margin-trim-edge-cases ()
  "Touching boxes get no padding between them; a box near on one axis only
is no neighbour."
  (let ((a (list :left 10 :top 10 :width 20 :height 10 :text "a")))
    (should (equal (emacs-anki-io-ocr--side-margins
                    a (list (list :left 30 :top 10 :width 20 :height 10 :text "b")) 4)
                   '(4 4 0 4)))
    (should (equal (emacs-anki-io-ocr--side-margins
                    a (list (list :left -10 :top 10 :width 20 :height 10 :text "b")) 4)
                   '(0 4 4 4)))
    (should (equal (emacs-anki-io-ocr--side-margins
                    a (list (list :left 33 :top 200 :width 20 :height 10 :text "b")) 4)
                   '(4 4 4 4)))
    (should (equal (emacs-anki-io-ocr--side-margins
                    a (list (list :left 10 :top 20 :width 20 :height 10 :text "b")) 4)
                   '(4 4 4 0)))
    (should (equal (emacs-anki-io-ocr--side-margins
                    a (list (list :left 10 :top 0 :width 20 :height 10 :text "b")) 4)
                   '(4 0 4 4)))))

(ert-deftest emacs-anki-io-ocr-test-gap-is-measured-by-the-last-line ()
  "The allowed gap scales with the last merged line's height, not the box's."
  (should (= (length (emacs-anki-io-ocr--merge-multiline
                      (list (list :block 1 :left 10 :top 10 :width 50 :height 20 :text "Label")
                            (list :block 1 :left 10 :top 32 :width 50 :height 20 :text "more")
                            (list :block 1 :left 10 :top 87 :width 50 :height 20 :text "far"))
                      t))
             2)))

(ert-deftest emacs-anki-io-ocr-test-pads-with-margin ()
  (let ((box (list :left 10 :top 10 :width 20 :height 20 :text "x")))
    (let ((padded (car (emacs-anki-io-ocr--add-margins (list box) 4))))
      (should (equal (plist-get padded :left) 6))
      (should (equal (plist-get padded :top) 6))
      (should (equal (plist-get padded :width) 28))
      (should (equal (plist-get padded :height) 28)))))

(ert-deftest emacs-anki-io-ocr-test-margin-clamps-to-image-bounds ()
  (let ((box (list :left 1 :top 1 :width 20 :height 20 :text "x")))
    (let ((padded (car (emacs-anki-io-ocr--add-margins (list box) 4 100 100))))
      (should (equal (plist-get padded :left) 0))
      (should (equal (plist-get padded :top) 0))))
  (let ((box (list :left 90 :top 90 :width 8 :height 8 :text "x")))
    (let ((padded (car (emacs-anki-io-ocr--add-margins (list box) 4 100 100))))
      ;; right edge must not cross the 100px bound: 90+8+4=102 -> clamp to 100
      (should (equal (+ (plist-get padded :left) (plist-get padded :width)) 100))
      (should (equal (+ (plist-get padded :top) (plist-get padded :height)) 100)))))

(ert-deftest emacs-anki-io-ocr-test-merges-later-overlaps ()
  "An overlapping later box is unioned into the one it overlaps, not
dropped outright -- dropping it left whatever text or leader line it
covered unmasked, exposing it (the review's M2 finding).  The separate
box stays its own, untouched mask."
  (let ((boxes (list (list :left 0 :top 0 :width 50 :height 50 :text "A")
                      (list :left 20 :top 20 :width 50 :height 50 :text "B")  ; overlaps A
                      (list :left 200 :top 200 :width 50 :height 50 :text "C"))))  ; separate
    (let ((kept (emacs-anki-io-ocr--remove-overlaps boxes)))
      (should (equal (length kept) 2))
      (let ((merged (car kept)) (separate (cadr kept)))
        ;; The union covers both A's and B's original areas completely.
        (should (equal (plist-get merged :left) 0))
        (should (equal (plist-get merged :top) 0))
        (should (equal (+ (plist-get merged :left) (plist-get merged :width)) 70))
        (should (equal (+ (plist-get merged :top) (plist-get merged :height)) 70))
        (should (equal (plist-get separate :text) "C"))))))

(defun emacs-anki-io-ocr-test--covers-p (mask left top right bottom)
  "Return non-nil when MASK covers the box from LEFT, TOP to RIGHT, BOTTOM."
  (and (<= (plist-get mask :x) left) (<= (plist-get mask :y) top)
       (>= (+ (plist-get mask :x) (plist-get mask :width)) right)
       (>= (+ (plist-get mask :y) (plist-get mask :height)) bottom)))

(ert-deftest emacs-anki-io-ocr-test-narrow-line-spacing-keeps-two-labels-apart ()
  "Two labels closer than twice the margin stay two masks, each covering its
own text, the padding between them split at the middle of the gap.

Unioning them whenever their padded boxes overlapped made one card of two
answers -- round three measured six such pairs in a four-by-five table.
Dropping the second, as before that, exposed its text."
  (let* ((emacs-anki-io-ocr-merge-multiline nil)
         (tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 16 90.0 "First")
               (emacs-anki-io-ocr-test--row 5 1 2 1 1 10 28 60 16 90.0 "Second")))
         (masks (emacs-anki-io-ocr--tsv-to-masks tsv)))
    (should (equal (length masks) 2))
    (should (emacs-anki-io-ocr-test--covers-p (nth 0 masks) 10 10 70 26))
    (should (emacs-anki-io-ocr-test--covers-p (nth 1 masks) 10 28 70 44))
    (should-not (emacs-anki-io-ocr--boxes-overlap-p
                 (list :left (plist-get (nth 0 masks) :x) :top (plist-get (nth 0 masks) :y)
                       :width (plist-get (nth 0 masks) :width)
                       :height (plist-get (nth 0 masks) :height))
                 (list :left (plist-get (nth 1 masks) :x) :top (plist-get (nth 1 masks) :y)
                       :width (plist-get (nth 1 masks) :width)
                       :height (plist-get (nth 1 masks) :height))))
    ;; The full margin still applies on the sides with nothing near.
    (should (equal (plist-get (nth 0 masks) :x) 6))
    (should (equal (plist-get (nth 0 masks) :y) 6))
    (should (equal (+ (plist-get (nth 1 masks) :y) (plist-get (nth 1 masks) :height)) 48))))

(ert-deftest emacs-anki-io-ocr-test-diagonal-neighbours-are-trimmed-too ()
  "Boxes near each other on both axes do not end up overlapping once padded."
  (let* ((emacs-anki-io-ocr-merge-multiline nil)
         (tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 20 16 90.0 "First")
               (emacs-anki-io-ocr-test--row 5 1 2 1 1 33 29 20 16 90.0 "Second")))
         (masks (emacs-anki-io-ocr--tsv-to-masks tsv))
         (as-box (lambda (m) (list :left (plist-get m :x) :top (plist-get m :y)
                                   :width (plist-get m :width) :height (plist-get m :height)))))
    (should (equal (length masks) 2))
    (should-not (emacs-anki-io-ocr--boxes-overlap-p (funcall as-box (nth 0 masks))
                                                    (funcall as-box (nth 1 masks))))
    (should (emacs-anki-io-ocr-test--covers-p (nth 0 masks) 10 10 30 26))
    (should (emacs-anki-io-ocr-test--covers-p (nth 1 masks) 33 29 53 45))))

(ert-deftest emacs-anki-io-ocr-test-overlapping-text-is-still-one-mask ()
  "Recognised boxes that overlap before any padding are one mask."
  (let* ((emacs-anki-io-ocr-merge-multiline nil)
         (tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 20 90.0 "First")
               (emacs-anki-io-ocr-test--row 5 1 2 1 1 40 25 60 20 90.0 "Second")))
         (masks (emacs-anki-io-ocr--tsv-to-masks tsv)))
    (should (equal (length masks) 1))
    (should (emacs-anki-io-ocr-test--covers-p (car masks) 10 10 100 45))))

(ert-deftest emacs-anki-io-ocr-test-boxes-overlap-p-touching-edges-do-not-overlap ()
  "Two boxes that merely share an edge (one's right equals the other's
left) have zero-area intersection, not a positive one -- `<=', not `<', is
the boundary this check needs."
  (should-not (emacs-anki-io-ocr--boxes-overlap-p
               (list :left 0 :top 0 :width 10 :height 10)
               (list :left 10 :top 0 :width 10 :height 10))))

(ert-deftest emacs-anki-io-ocr-test-boxes-overlap-p-identical-boxes-overlap ()
  "Two identical boxes have a fully positive-area intersection."
  (should (emacs-anki-io-ocr--boxes-overlap-p
           (list :left 0 :top 0 :width 10 :height 10)
           (list :left 0 :top 0 :width 10 :height 10))))

(ert-deftest emacs-anki-io-ocr-test-boxes-overlap-p-zero-area-box-inside-another-overlaps ()
  "A zero-area box positioned inside another box still registers as
overlapping it -- none of the four disjoint-edge conditions this check
tests for become true just because one side has no width or height, so a
degenerate box is not disjoint from the box around it.  This is why
`emacs-anki-io-ocr--drop-zero-area' exists as its own step afterward,
rather than the overlap check being relied on to filter zero-area boxes
out: a zero-area box with nothing else near it never triggers this check
at all."
  (should (emacs-anki-io-ocr--boxes-overlap-p
           (list :left 0 :top 0 :width 10 :height 10)
           (list :left 5 :top 5 :width 0 :height 0))))

(ert-deftest emacs-anki-io-ocr-test-tsv-to-masks-honors-merge-multiline-off ()
  "The full pipeline forwards `emacs-anki-io-ocr-merge-multiline' into the
continuation-merge step rather than always merging -- letting it stay nil
must keep two lines that would otherwise merge as two separate masks.  The
gap between them (15px, under a 20px-tall line) is close enough to pass
the continuation-merge gap check but, after margin padding, still too far
apart to trigger the *overlap* merge from M2 -- isolating this test to
`emacs-anki-io-ocr-merge-multiline' alone."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 100 100 80 20 90.0 "Hippocampus")
               (emacs-anki-io-ocr-test--row 5 1 1 2 1 100 135 60 20 90.0 "region")))
         (emacs-anki-io-ocr-merge-multiline nil))
    (should (equal (length (emacs-anki-io-ocr--tsv-to-masks tsv)) 2))))

(ert-deftest emacs-anki-io-ocr-test-fill-masks-forwards-image-dimensions ()
  "`emacs-anki-io-ocr-fill-masks' actually passes the measured image size
into the masking pipeline, clamping the written mask to it -- a call site
that dropped those arguments would silently stop clamping against the
real image at all."
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io--image-dimensions) (lambda (&rest _) '(40 . 40)))
              ((symbol-function 'emacs-anki-io-ocr--run)
               (lambda (&rest _)
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 60 90.0 "Big")))))
      (emacs-anki-io-ocr-fill-masks)
      (let* ((masks (emacs-anki-io--parse-org-masks-block
                     (emacs-anki-io--read-org-masks-block)))
             (mask (car masks)))
        ;; Unclamped, the right/bottom edge would be 10+60+4=74; clamped
        ;; to the stubbed 40x40 image it must not exceed 40.
        (should (<= (+ (plist-get mask :x) (plist-get mask :width)) 40))
        (should (<= (+ (plist-get mask :y) (plist-get mask :height)) 40))))))

;; Reporting words dropped below the confidence threshold

(defun emacs-anki-io-ocr-test--fill-messages (&rest rows)
  "Run `emacs-anki-io-ocr-fill-masks' on a heading whose OCR finds ROWS.
Return the messages it showed, oldest first."
  (let (messages)
    (emacs-anki-io-ocr-test--with-heading
      (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
                ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
                ((symbol-function 'emacs-anki-io--image-dimensions)
                 (lambda (&rest _) '(400 . 400)))
                ((symbol-function 'emacs-anki-io-ocr--run)
                 (lambda (&rest _) (apply #'emacs-anki-io-ocr-test--tsv rows)))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq messages (append messages
                                          (list (apply #'format format-string args)))))))
        (emacs-anki-io-ocr-fill-masks)))
    messages))

(ert-deftest emacs-anki-io-ocr-test-counts-words-below-the-confidence-threshold ()
  (let ((tsv (emacs-anki-io-ocr-test--tsv
              (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 20 90.0 "Kept")
              (emacs-anki-io-ocr-test--row 5 1 2 1 1 10 100 60 20 59.0 "Low")
              (emacs-anki-io-ocr-test--row 5 1 3 1 1 10 200 60 20 10.0 "Lower")
              (emacs-anki-io-ocr-test--row 5 1 4 1 1 10 300 60 20 60.0 "Edge"))))
    (should (= (emacs-anki-io-ocr--low-confidence-count tsv) 2))
    (let ((emacs-anki-io-ocr-min-confidence 95))
      (should (= (emacs-anki-io-ocr--low-confidence-count tsv) 4)))))

(ert-deftest emacs-anki-io-ocr-test-success-says-when-words-were-dropped ()
  "The success message names how many words fell below the threshold.

Dropping them is right, but silently: a mask quietly missing from the block
looks like a label OCR never saw, and the reader has no way to know a lower
`emacs-anki-io-ocr-min-confidence' would have kept it."
  (let ((messages (emacs-anki-io-ocr-test--fill-messages
                   (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 20 90.0 "Kept")
                   (emacs-anki-io-ocr-test--row 5 1 2 1 1 10 100 60 20 30.0 "Faint")
                   (emacs-anki-io-ocr-test--row 5 1 3 1 1 10 200 60 20 20.0 "Fainter"))))
    (should (string-search "OCR proposed 1 mask(s)" (car (last messages))))
    (should (string-search "dropped 2 word(s)" (car (last messages))))
    (should (string-search "below confidence 60" (car (last messages))))))

(ert-deftest emacs-anki-io-ocr-test-success-is-quiet-when-nothing-was-dropped ()
  (let ((messages (emacs-anki-io-ocr-test--fill-messages
                   (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 20 90.0 "Kept"))))
    (should (equal (car (last messages)) "OCR proposed 1 mask(s)"))))

(ert-deftest emacs-anki-io-ocr-test-finding-nothing-says-when-words-were-dropped ()
  "When every word was too uncertain, the empty result says so."
  (let ((messages (emacs-anki-io-ocr-test--fill-messages
                   (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 60 20 30.0 "Faint"))))
    (should (string-search "OCR found no masks" (car (last messages))))
    (should (string-search "dropped 1 word(s) below confidence 60"
                           (car (last messages))))))

(ert-deftest emacs-anki-io-ocr-test-emits-pixel-rects ()
  (let ((boxes (list (list :left 10 :top 20 :width 30 :height 40 :text "One")
                      (list :left 50 :top 60 :width 10 :height 10 :text "Two"))))
    (let ((masks (emacs-anki-io-ocr--boxes-to-masks boxes)))
      (should (equal (length masks) 2))
      (let ((first (car masks)))
        (should (equal (plist-get first :id) 1))
        (should (eq (plist-get first :type) 'rect))
        (should (equal (plist-get first :x) 10))
        (should (equal (plist-get first :y) 20))
        (should (equal (plist-get first :width) 30))
        (should (equal (plist-get first :height) 40))
        (should (equal (plist-get first :ocr-text) "One")))
      (should (equal (plist-get (cadr masks) :id) 2)))))

(ert-deftest emacs-anki-io-ocr-test-recognized-text-does-not-become-a-rendered-label ()
  "OCR text lands in `:ocr-text', a key IOE SVG rendering never reads.
`:label' is the key `emacs-anki-io--mask-to-svg-element-with-label' draws as
a `<text>' on top of the mask; writing recognized text there would print
the answer directly onto the question image (the review's C1 finding)."
  (let* ((boxes (list (list :left 10 :top 20 :width 30 :height 40 :text "HIPPOCAMPUS")))
         (mask (car (emacs-anki-io-ocr--boxes-to-masks boxes))))
    (should (equal (plist-get mask :ocr-text) "HIPPOCAMPUS"))
    (should (null (plist-get mask :label)))))

;;; The full pure pipeline

(ert-deftest emacs-anki-io-ocr-test-tsv-to-masks-end-to-end ()
  "Filtering, grouping, merging, margin, and overlap removal all run in
order and produce the expected final masks."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 100 100 80 20 90.0 "Hippocampus")
               (emacs-anki-io-ocr-test--row 5 1 1 2 1 100 122 60 20 90.0 "region")
               (emacs-anki-io-ocr-test--row 5 1 2 1 1 400 400 90 20 10.0 "junk")))  ; low confidence, dropped
         (masks (emacs-anki-io-ocr--tsv-to-masks tsv)))
    (should (equal (length masks) 1))
    (let ((mask (car masks)))
      (should (eq (plist-get mask :type) 'rect))
      (should (equal (plist-get mask :ocr-text) "Hippocampus region"))
      (should (null (plist-get mask :label)))
      ;; padded by the default margin on every side
      (should (equal (plist-get mask :x) (- 100 emacs-anki-io-ocr-margin)))
      (should (equal (plist-get mask :y) (- 100 emacs-anki-io-ocr-margin))))))

;;; Task 5 -- image dimensions and zero-area masks (review finding C2)

(defun emacs-anki-io-ocr-test--fake-jpeg-bytes (width height)
  "Build minimal JPEG marker bytes: SOI, an APP0/JFIF segment whose density
is 1x1 (the misleading value the C2 finding's `file -b' output led with),
and a real SOF0 segment carrying WIDTH/HEIGHT."
  (apply #'unibyte-string
         (append
          (list #xff #xd8)                        ; SOI
          (list #xff #xe0 #x00 #x10                ; APP0/JFIF, density 1x1
                ?J ?F ?I ?F #x00 #x01 #x01 #x01
                #x00 #x01 #x00 #x01 #x00 #x00)
          (list #xff #xc0 #x00 #x11 #x08            ; SOF0, precision 8
                (ash height -8) (logand height #xff)
                (ash width -8) (logand width #xff)
                #x03
                #x01 #x11 #x00
                #x02 #x11 #x01
                #x03 #x11 #x01)
          (list #xff #xd9))))                       ; EOI

(ert-deftest emacs-anki-io-ocr-test-jpeg-dimensions-ignore-density-metadata ()
  "A JPEG's real size comes from its own SOF0 marker, not from scraping a
decoder's text summary -- reproducing the C2 finding, where `file -b'
reports the JFIF density (\"1x1\") as an NxN-shaped substring in its
output, well before the real \"800x600\", so a naive first-match regex
reads the density as the size and clamps every OCR mask on the image down
to nothing while still reporting success.  `shell-command-to-string' is
stubbed out so the size can only come from the marker."
  (let ((path (make-temp-file "emacs-anki-io-ocr-test-jpeg" nil ".jpg")))
    (unwind-protect
        (progn
          (with-temp-file path
            (set-buffer-multibyte nil)
            (insert (emacs-anki-io-ocr-test--fake-jpeg-bytes 800 600)))
          (cl-letf (((symbol-function 'shell-command-to-string) (lambda (&rest _) "")))
            (should (equal (emacs-anki-io--image-dimensions path) '(800 . 600)))))
      (delete-file path))))

(ert-deftest emacs-anki-io-ocr-test-image-dimensions-nil-when-truly-unknown ()
  "When nothing can determine an image's size, `--image-dimensions' returns
nil instead of a guessed 800x600 -- a wrong guess silently clamps every OCR
mask to bounds that have nothing to do with the real image, which was the
other half of the C2 finding."
  (let ((path (make-temp-file "emacs-anki-io-ocr-test-unknown" nil ".bin")))
    (unwind-protect
        (progn
          (with-temp-file path (insert "not an image, just bytes"))
          (should (null (emacs-anki-io--image-dimensions path))))
      (delete-file path))))

(defun emacs-anki-io-ocr-test--le (n bytes)
  "Return N as BYTES little-endian bytes, two's complement when negative."
  (let ((n (if (< n 0) (+ n (ash 1 (* 8 bytes))) n)))
    (cl-loop for i below bytes collect (logand (ash n (* -8 i)) #xff))))

(defun emacs-anki-io-ocr-test--dimensions-of (bytes extension)
  "Return what `emacs-anki-io--image-dimensions' reads from BYTES.
The file is named with EXTENSION.  Any shell command fails the test: the
answer has to come from the file's own header, because `file -b' reports a
BMP's resolution after its size and a JPEG's density before it."
  (let ((path (make-temp-file "emacs-anki-io-dims" nil extension)))
    (unwind-protect
        (progn
          (with-temp-file path
            (set-buffer-multibyte nil)
            (insert bytes))
          (cl-letf (((symbol-function 'shell-command-to-string)
                     (lambda (&rest args) (error "Shell called: %S" args))))
            (emacs-anki-io--image-dimensions path)))
      (delete-file path))))

(defun emacs-anki-io-ocr-test--bmp-bytes (width height)
  "Return a BMP file header and BITMAPINFOHEADER for WIDTH by HEIGHT."
  (apply #'unibyte-string
         (append (list ?B ?M) (emacs-anki-io-ocr-test--le 70 4) '(0 0 0 0)
                 (emacs-anki-io-ocr-test--le 54 4) (emacs-anki-io-ocr-test--le 40 4)
                 (emacs-anki-io-ocr-test--le width 4) (emacs-anki-io-ocr-test--le height 4)
                 '(1 0 24 0) (make-list 24 0)
                 ;; `file' prints this as `resolution 3780 x 3780 px/m'.
                 )))

(ert-deftest emacs-anki-io-ocr-test-bmp-dimensions-come-from-its-header ()
  "A BMP's size is read from its header, bottom-up or top-down.
`file -b' prints `321 x 123 x 24, ..., resolution 3780 x 3780 px/m', and
taking its last NxN pair made every mask on a BMP about a twelfth of its
size."
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (emacs-anki-io-ocr-test--bmp-bytes 321 123) ".bmp")
                 '(321 . 123)))
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (emacs-anki-io-ocr-test--bmp-bytes 321 -123) ".bmp")
                 '(321 . 123))))

(ert-deftest emacs-anki-io-ocr-test-gif-and-webp-dimensions-come-from-their-headers ()
  "GIF and the three WebP forms are read from their headers too."
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (apply #'unibyte-string
                         (append (string-to-list "GIF89a")
                                 (emacs-anki-io-ocr-test--le 640 2)
                                 (emacs-anki-io-ocr-test--le 480 2) '(0 0 0)))
                  ".gif")
                 '(640 . 480)))
  ;; VP8X: 24-bit width-1 and height-1.
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (apply #'unibyte-string
                         (append (string-to-list "RIFF") '(30 0 0 0) (string-to-list "WEBPVP8X")
                                 '(10 0 0 0) '(0 0 0 0)
                                 (emacs-anki-io-ocr-test--le 1999 3)
                                 (emacs-anki-io-ocr-test--le 899 3)))
                  ".webp")
                 '(2000 . 900)))
  ;; VP8L: signature 0x2f, then 14-bit width-1 and height-1.
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (apply #'unibyte-string
                         (append (string-to-list "RIFF") '(30 0 0 0) (string-to-list "WEBPVP8L")
                                 '(10 0 0 0) '(#x2f)
                                 (emacs-anki-io-ocr-test--le
                                  (logior (1- 300) (ash (1- 200) 14)) 4)
                                 (make-list 8 0)))
                  ".webp")
                 '(300 . 200)))
  ;; VP8: frame tag, start code 9d 01 2a, then 14-bit width and height.
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (apply #'unibyte-string
                         (append (string-to-list "RIFF") '(30 0 0 0) (string-to-list "WEBPVP8 ")
                                 '(10 0 0 0) '(0 0 0) '(#x9d #x01 #x2a)
                                 (emacs-anki-io-ocr-test--le 320 2)
                                 (emacs-anki-io-ocr-test--le 240 2)))
                  ".webp")
                 '(320 . 240))))

(ert-deftest emacs-anki-io-ocr-test-webp-headers-are-checked ()
  "A VP8 frame needs its start code and a VP8L stream its signature; the
two top bits of a VP8 size are its scale, not its size."
  (let ((vp8 (lambda (code w)
               (apply #'unibyte-string
                      (append (string-to-list "RIFF") '(30 0 0 0) (string-to-list "WEBPVP8 ")
                              '(10 0 0 0) '(0 0 0) code
                              (emacs-anki-io-ocr-test--le w 2)
                              (emacs-anki-io-ocr-test--le 240 2))))))
    (should (null (emacs-anki-io-ocr-test--dimensions-of (funcall vp8 '(#x9d #x01 #x2b) 320) ".webp")))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (funcall vp8 '(#x9d #x01 #x2a) (logior 320 #xc000)) ".webp")
                   '(320 . 240)))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (apply #'unibyte-string
                           (append (string-to-list "RIFF") '(30 0 0 0) (string-to-list "WEBPVP8 ")
                                   '(10 0 0 0) '(0 0 0) '(#x9d #x01 #x2a)
                                   (emacs-anki-io-ocr-test--le 320 2)
                                   (emacs-anki-io-ocr-test--le (logior 240 #xc000) 2)))
                    ".webp")
                   '(320 . 240))))
  (should (null (emacs-anki-io-ocr-test--dimensions-of
                 (apply #'unibyte-string
                        (append (string-to-list "RIFF") '(30 0 0 0) (string-to-list "WEBPVP8L")
                                '(10 0 0 0) '(#x2e)
                                (emacs-anki-io-ocr-test--le (logior 299 (ash 199 14)) 4)
                                (make-list 8 0)))
                 ".webp"))))

(ert-deftest emacs-anki-io-ocr-test-jpeg-fill-bytes-and-bad-frames ()
  "Fill bytes before a marker are skipped; a zero or missing frame size is nil.

T.81 B.1.1.2 lets any marker be preceded by 0xFF fill bytes.  Reading the
second 0xFF as the marker took the segment length from the marker byte and
lost the frame, and the size then came from `file''s density 1x1."
  (let ((jpeg (emacs-anki-io-ocr-test--fake-jpeg-bytes 800 600)))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (concat (substring jpeg 0 20) (unibyte-string #xff) (substring jpeg 20))
                    ".jpg")
                   '(800 . 600)))
    (should (null (emacs-anki-io-ocr-test--dimensions-of
                   (emacs-anki-io-ocr-test--fake-jpeg-bytes 2000 0) ".jpg")))
    (should (null (emacs-anki-io-ocr-test--dimensions-of
                   (concat (substring jpeg 0 20) (unibyte-string #xff #xd9)) ".jpg")))))

(ert-deftest emacs-anki-io-ocr-test-jpeg-segments-are-walked-by-length ()
  "The frame is found by walking segment lengths, whatever precedes it.

A progressive frame (SOF2) counts; a Huffman table (DHT, 0xC4) sitting in the
frame-marker range does not; and an EXIF segment carrying its thumbnail's
own frame marker is skipped whole, so the thumbnail's size is never read."
  (let* ((sof (lambda (marker w h)
                (list #xff marker #x00 #x11 #x08 (ash h -8) (logand h #xff)
                      (ash w -8) (logand w #xff) #x03
                      #x01 #x11 #x00 #x02 #x11 #x01 #x03 #x11 #x01)))
         (jpeg (lambda (&rest segments)
                 (apply #'unibyte-string
                        (append '(#xff #xd8) (apply #'append segments) '(#xff #xd9))))))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (funcall jpeg (funcall sof #xc2 640 480)) ".jpg")
                   '(640 . 480)))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (funcall jpeg '(#xff #xc4 #x00 #x09 #x00 #x01 #x00 #x01 #x00 #x01 #x00)
                             (funcall sof #xc0 640 480))
                    ".jpg")
                   '(640 . 480)))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (funcall jpeg
                             (append '(#xff #xe1 #x00 #x1b) (string-to-list "Exif") '(0 0)
                                     (funcall sof #xc0 160 120))
                             (funcall sof #xc0 640 480))
                    ".jpg")
                   '(640 . 480)))
    ;; A payload ending in bytes that read as a frame marker: only its length
    ;; says where the next segment starts.
    (should (equal (emacs-anki-io-ocr-test--dimensions-of
                    (funcall jpeg '(#xff #xe1 #x00 #x06 ?a ?b #xff #xc0)
                             (funcall sof #xc0 640 480))
                    ".jpg")
                   '(640 . 480)))))

(ert-deftest emacs-anki-io-ocr-test-png-dimensions-are-big-endian-width-then-height ()
  "A PNG's IHDR holds width then height, each four bytes big-endian."
  (should (equal (emacs-anki-io-ocr-test--dimensions-of
                  (apply #'unibyte-string
                         (append '(#x89 ?P ?N ?G ?\r ?\n #x1a ?\n 0 0 0 13) (string-to-list "IHDR")
                                 '(0 0 #x03 #x20) '(0 0 #x01 #x2c) '(8 6 0 0 0)))
                  ".png")
                 '(800 . 300))))

(ert-deftest emacs-anki-io-ocr-test-an-implausible-header-size-is-nil ()
  "A size no real image has is no size: over 65535 on a side, which is also
what a negative BMP width or an OS/2 BMP's 16-bit sizes read as."
  (should (null (emacs-anki-io-ocr-test--dimensions-of
                 (emacs-anki-io-ocr-test--bmp-bytes -321 123) ".bmp")))
  (should (null (emacs-anki-io-ocr-test--dimensions-of
                 (emacs-anki-io-ocr-test--bmp-bytes 70000 123) ".bmp")))
  (should (null (emacs-anki-io-ocr-test--dimensions-of
                 (apply #'unibyte-string
                        (append (list ?B ?M) (emacs-anki-io-ocr-test--le 26 4) '(0 0 0 0)
                                (emacs-anki-io-ocr-test--le 26 4) (emacs-anki-io-ocr-test--le 12 4)
                                '(1 3 44 1 1 0 24 0) (make-list 12 0)))
                 ".bmp")))
  (should (null (emacs-anki-io-ocr-test--dimensions-of
                 (apply #'unibyte-string
                        (append '(#x89 ?P ?N ?G ?\r ?\n #x1a ?\n 0 0 0 13) (string-to-list "IHDR")
                                '(#xff #xff #xff #xff) '(0 0 1 0) '(8 6 0 0 0)))
                 ".png"))))

(ert-deftest emacs-anki-io-ocr-test-a-frame-measures-the-image-unscaled ()
  "A frame's measurement asks for the image at scale 1.

Emacs 29's `create-image' adds a `:scale' from `image-scaling-factor' when
none is given, so on a display with a large default font `image-size'
reports the enlarged size, and masks in image pixels would be exported
shrunk.  Round four found it by reading image.el; no GUI was at hand."
  (let ((props nil))
    (cl-letf (((symbol-function 'create-image)
               (lambda (&rest args) (setq props (nthcdr 3 args)) '(image)))
              ((symbol-function 'image-size) (lambda (&rest _) '(640 . 480))))
      (should (equal (emacs-anki-io--image-dimensions "/nonexistent.png") '(640 . 480))))
    (should (equal (plist-get props :scale) 1)))
  ;; The frame's answer is held to the same bound as a header's.
  (cl-letf (((symbol-function 'create-image) (lambda (&rest _) '(image)))
            ((symbol-function 'image-size) (lambda (&rest _) '(70000 . 480)))
            ((symbol-function 'emacs-anki-io--file-header-dimensions) (lambda (_) nil)))
    (should (null (emacs-anki-io--image-dimensions "/nonexistent.png")))))

(ert-deftest emacs-anki-io-ocr-test-header-size-bound-is-65535-each-side ()
  "65535 on a side is a size; 65536, in width or in height, is not."
  (let ((png (lambda (w h)
               (apply #'unibyte-string
                      (append '(#x89 ?P ?N ?G ?\r ?\n #x1a ?\n 0 0 0 13) (string-to-list "IHDR")
                              (reverse (emacs-anki-io-ocr-test--le w 4))
                              (reverse (emacs-anki-io-ocr-test--le h 4)) '(8 6 0 0 0))))))
    (should (equal (emacs-anki-io-ocr-test--dimensions-of (funcall png 65535 65535) ".png")
                   '(65535 . 65535)))
    (should (null (emacs-anki-io-ocr-test--dimensions-of (funcall png 65536 10) ".png")))
    (should (null (emacs-anki-io-ocr-test--dimensions-of (funcall png 10 65536) ".png")))))

(ert-deftest emacs-anki-io-ocr-test-an-oversized-image-is-refused-by-its-size ()
  "An image readable but larger than the bound is refused saying so, not
as one whose size cannot be read."
  (let ((path (make-temp-file "emacs-anki-io-big" nil ".png")))
    (unwind-protect
        (progn
          (with-temp-file path
            (set-buffer-multibyte nil)
            (insert (apply #'unibyte-string
                           (append '(#x89 ?P ?N ?G ?\r ?\n #x1a ?\n 0 0 0 13) (string-to-list "IHDR")
                                   '(0 1 #x11 #x70) '(0 0 0 120) '(8 6 0 0 0)))))
          (let ((err (should-error (emacs-anki-io--export-dimensions path) :type 'user-error)))
            (should (string-search "70000" (error-message-string err)))))
      (delete-file path))))

(ert-deftest emacs-anki-io-ocr-test-a-format-no-header-reader-knows-is-nil ()
  "An image this file cannot read the header of has no size, whatever its
name; no shell summary is consulted."
  (should (null (emacs-anki-io-ocr-test--dimensions-of "<svg width='10'/>" ".svg")))
  (should (null (emacs-anki-io-ocr-test--dimensions-of "garbage" ".png"))))

(ert-deftest emacs-anki-io-ocr-test-drops-zero-area-masks-and-warns ()
  "A wrong (or unknown, then guessed) image size clamps every box down to
zero width or height; those masks are dropped rather than silently kept
and reported as a success, and a warning names how many were dropped."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 40 20 90.0 "A")
               (emacs-anki-io-ocr-test--row 5 1 2 1 1 100 100 40 20 90.0 "B")))
         (messages nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
      ;; img-width/img-height of 1x1 clamps every box's margin to nothing.
      (let ((masks (emacs-anki-io-ocr--tsv-to-masks tsv 1 1)))
        (should (equal masks nil))
        (should (cl-some (lambda (m) (string-match-p "zero-area" m)) messages))))))

(ert-deftest emacs-anki-io-ocr-test-keeps-positive-area-masks-without-warning ()
  "With real dimensions, masks keep positive area and no warning fires."
  (let* ((tsv (emacs-anki-io-ocr-test--tsv
               (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 40 20 90.0 "A")))
         (messages nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
      (let ((masks (emacs-anki-io-ocr--tsv-to-masks tsv 1000 800)))
        (should (equal (length masks) 1))
        (should (null messages))))))

(ert-deftest emacs-anki-io-ocr-test-ioe-question-svg-never-shows-ocr-text ()
  "A mask built by the OCR pipeline, rendered through the IOE SVG path, does
not print its recognized text on the question mask -- reproducing the
review's run3.el finding that `:label' leaked the answer onto the image."
  (let* ((masks (emacs-anki-io-ocr--tsv-to-masks
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "HIPPOCAMPUS"))))
         (svgs (emacs-anki-io--generate-mask-svgs masks "ao" "uuid" 800 600))
         (question (plist-get (cdr (car svgs)) :question))
         (original (plist-get (cdr (car svgs)) :original)))
    (should-not (string-search "HIPPOCAMPUS" question))
    (should-not (string-search "HIPPOCAMPUS" original))))

(ert-deftest emacs-anki-io-ocr-test-svg-label-escapes-xml-special-characters ()
  "A user-set label containing XML-significant characters must not corrupt
the generated SVG -- reproducing run5.el's \"R&D\"/\"<T>\" finding.  This
exercises `emacs-anki-io--mask-to-svg-element-with-label' directly with a
hand-set `:label', which is unaffected by the `:ocr-text' change above."
  (let* ((mask (list :id 1 :type 'rect :x 0 :y 0 :width 40 :height 20 :label "R&D <T>"))
         (svg (emacs-anki-io--mask-to-svg-element-with-label mask "uuid" "ao" 1)))
    (should (string-search "R&amp;D &lt;T&gt;" svg))
    (with-temp-buffer
      (insert (emacs-anki-io--wrap-svg 800 600 svg))
      (should (libxml-parse-xml-region (point-min) (point-max))))))

;;; Task 4 -- running tesseract

(ert-deftest emacs-anki-io-ocr-test-tesseract-available-p ()
  (cl-letf (((symbol-function 'executable-find) (lambda (_cmd) nil)))
    (should-not (emacs-anki-io-ocr--tesseract-available-p)))
  (cl-letf (((symbol-function 'executable-find) (lambda (_cmd) "/usr/bin/tesseract")))
    (should (emacs-anki-io-ocr--tesseract-available-p))))

(ert-deftest emacs-anki-io-ocr-test-lang-available-p ()
  (cl-letf (((symbol-function 'emacs-anki-io-ocr--available-langs) (lambda (&optional _cmd) '("eng" "osd"))))
    (should (emacs-anki-io-ocr--lang-available-p "eng"))
    (should-not (emacs-anki-io-ocr--lang-available-p "kor"))))

(ert-deftest emacs-anki-io-ocr-test-parses-list-langs-output ()
  (cl-letf (((symbol-function 'call-process)
             (lambda (_cmd _infile destination _display &rest _args)
               ;; `--available-langs' passes t (current buffer), same as
               ;; real `call-process' destination semantics.
               (with-current-buffer (if (eq destination t) (current-buffer) destination)
                 (insert "List of available languages in \"/usr/share/tesseract/tessdata/\" (2):\neng\nosd\n"))
               0)))
    (should (equal (emacs-anki-io-ocr--available-langs) '("eng" "osd")))))

(ert-deftest emacs-anki-io-ocr-test-run-separates-stderr-from-tsv-stdout ()
  "tesseract's stderr is captured apart from its tsv stdout, so a warning
line on stderr can never land inside the tsv buffer and get misparsed as
one of its rows.  `call-process' takes the error-destination as a file
name, not a buffer, so the mock below writes to the file `--run' passes."
  (cl-letf (((symbol-function 'call-process)
             (lambda (_cmd _infile destination _display &rest _args)
               (let ((stdout-buffer (if (consp destination) (car destination) destination))
                     (stderr-file (and (consp destination) (cadr destination))))
                 (with-current-buffer (if (eq stdout-buffer t) (current-buffer) stdout-buffer)
                   (insert (emacs-anki-io-ocr-test--tsv
                            (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 10 20 20 90.0 "Word"))))
                 (when (stringp stderr-file)
                   (with-temp-file stderr-file (insert "Warning: some tesseract progress line\n"))))
               0)))
    (let ((tsv (emacs-anki-io-ocr--run "/tmp/whatever.png")))
      (should-not (string-search "Warning" tsv))
      (should (string-search "Word" tsv)))))

(ert-deftest emacs-anki-io-ocr-test-run-signals-user-error-with-stderr-summary ()
  "A nonzero tesseract exit is a named `user-error', not a raw `error' --
callers and tests can tell \"tesseract itself failed\" apart from an
emacs-anki bug by the error type -- and its message summarizes what
tesseract wrote to stderr."
  (cl-letf (((symbol-function 'call-process)
             (lambda (_cmd _infile destination _display &rest _args)
               (when (and (consp destination) (stringp (cadr destination)))
                 (with-temp-file (cadr destination) (insert "Error: could not decode image\n")))
               1)))
    (let ((err (should-error (emacs-anki-io-ocr--run "/tmp/whatever.png") :type 'user-error)))
      (should (string-search "could not decode image" (error-message-string err))))))

;;; The org-facing command

(defmacro emacs-anki-io-ocr-test--with-heading (&rest body)
  "Run BODY in an org buffer at a freshly created Image Occlusion heading."
  (declare (indent 0))
  `(let ((dir (make-temp-file "emacs-anki-io-ocr-test" t)))
     (unwind-protect
         (let ((image (expand-file-name "io.png" dir)))
           (with-temp-file image (insert "not a real png, path only"))
           (with-temp-buffer
             (org-mode)
             (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) image)))
               (emacs-anki-image-occlusion-create))
             (goto-char (point-min))
             (re-search-forward "^\\* ")
             ,@body))
       (delete-directory dir t))))

(ert-deftest emacs-anki-io-ocr-test-an-export-refuses-an-image-of-unknown-size ()
  "Exporting occlusions needs the image's size, and refuses without it.

Built-in masks are fractions of the image and IOE masks are drawn on a
viewBox of its size.  With no size the built-in export divided by 1 and
wrote pixel values as fractions, and the IOE export assumed 800x600 --
either way a card with its masks in the wrong place, and nothing said so.
Nothing is copied into the media folder and nothing is sent."
  (dolist (format '("builtin" "ioe"))
    (emacs-anki-io-ocr-test--with-heading
      (let ((media (make-temp-file "emacs-anki-io-media" t))
            (sent nil))
        (unwind-protect
            (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
                      ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
                      ((symbol-function 'emacs-anki-io-ocr--run)
                       (lambda (&rest _)
                         (emacs-anki-io-ocr-test--tsv
                          (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "Label"))))
                      ((symbol-function 'emacs-anki--media-dir) (lambda () media))
                      ((symbol-function 'emacs-anki--rpc) (lambda (&rest args) (push args sent))))
              (emacs-anki-io-ocr-fill-masks)
              (org-set-property "ANKI_IO_FORMAT" format)
              (let ((err (should-error (emacs-anki-io--org-subtree-fields) :type 'user-error)))
                (should (string-search "size" (error-message-string err))))
              (let ((image (org-entry-get (point) "ANKI_IO_IMAGE"))
                    (emacs-anki-io-default-format (intern format)))
                (should-error (emacs-anki-io--create-cards-direct
                               image '((:id 1 :type rect :x 1 :y 1 :width 5 :height 5)) "ao")
                              :type 'user-error))
              (should (null (directory-files media nil "\\`[^.]")))
              (should (null sent)))
          (delete-directory media t))))))

(ert-deftest emacs-anki-io-ocr-test-a-buffer-push-names-an-occlusion-it-refuses ()
  "Pushing a whole buffer stops at an occlusion heading it cannot export.

A heading that is not a note is passed over when a buffer is walked, and
the size refusal of an occlusion was passed over with it: round four saw the
buffer's other note sent and the occlusion left out without a word."
  (let* ((dir (make-temp-file "emacs-anki-io-walk" t))
         (image (expand-file-name "io.png" dir)))
    (unwind-protect
        (with-temp-buffer
          (with-temp-file image (insert "not a real png"))
          (org-mode)
          (insert "* Basic note\n:PROPERTIES:\n:ANKI_NOTE_TYPE: Basic\n:END:\n"
                  "** Front\nq\n** Back\na\n"
                  "* IO\n:PROPERTIES:\n:ANKI_STYLE: image-occlusion\n"
                  ":ANKI_IO_IMAGE: " image "\n:ANKI_IO_FORMAT: builtin\n:END:\n"
                  "#+begin_io_masks\n(:id 1 :type rect :x 1 :y 1 :width 5 :height 5)\n"
                  "#+end_io_masks\n")
          (cl-letf (((symbol-function 'emacs-anki--org-ensure-context) #'ignore)
                    ((symbol-function 'emacs-anki--media-dir) (lambda () nil)))
            (let ((err (should-error (emacs-anki--org-collect-note-specs) :type 'user-error)))
              (should (string-search "size" (error-message-string err))))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-io-ocr-test-refuses-missing-tesseract ()
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () nil)))
      (let ((err (should-error (emacs-anki-io-ocr-fill-masks) :type 'user-error)))
        (should (string-search "tesseract" (error-message-string err)))))))

(ert-deftest emacs-anki-io-ocr-test-refuses-missing-language ()
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) nil)))
      (let ((err (should-error (emacs-anki-io-ocr-fill-masks) :type 'user-error)))
        (should (string-search emacs-anki-io-ocr-lang (error-message-string err)))))))

(ert-deftest emacs-anki-io-ocr-test-refuses-non-image-file ()
  "ANKI_IO_IMAGE pointing at a file that is not a recognized image
extension is refused by name *before* tesseract ever runs on it -- `--run'
is stubbed to signal a plain `error' if called at all, so this fails
loudly instead of accidentally passing on a coincidentally similar-looking
message if the real tesseract binary is ever invoked here and itself
fails to read the file."
  (let ((dir (make-temp-file "emacs-anki-io-ocr-test-nonimage" t)))
    (unwind-protect
        (let ((path (expand-file-name "notes.txt" dir)))
          (with-temp-file path (insert "just text"))
          (with-temp-buffer
            (org-mode)
            (insert (format "* IO\n:PROPERTIES:\n:ANKI_IO_IMAGE: %s\n:END:\n#+begin_io_masks\n#+end_io_masks\n" path))
            (goto-char (point-min))
            (re-search-forward "^\\* ")
            (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
                      ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
                      ((symbol-function 'emacs-anki-io-ocr--run)
                       (lambda (&rest _) (error "tesseract must not run on a non-image file"))))
              (let ((err (should-error (emacs-anki-io-ocr-fill-masks) :type 'user-error)))
                (should (string-search "Not an image file" (error-message-string err)))))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-io-ocr-test-malformed-existing-block-gives-a-clear-error ()
  "A #+begin_io_masks block that exists but cannot be read as masks (here,
an unbalanced s-expression) signals a clear `user-error' naming the
problem, not a raw Lisp reader error and not the unrelated \"No
#+begin_io_masks block\" message -- a block IS there, it just cannot be
parsed."
  (let ((dir (make-temp-file "emacs-anki-io-ocr-test-malformed" t)))
    (unwind-protect
        (let ((image (expand-file-name "io.png" dir)))
          (with-temp-file image (insert "not a real png, path only"))
          (with-temp-buffer
            (org-mode)
            (insert (format "* IO\n:PROPERTIES:\n:ANKI_IO_IMAGE: %s\n:END:\n#+begin_io_masks\n(:id 1 :type rect\n#+end_io_masks\n" image))
            (goto-char (point-min))
            (re-search-forward "^\\* ")
            (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
                      ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t)))
              (let ((err (should-error (emacs-anki-io-ocr-fill-masks) :type 'user-error)))
                (should-not (string-search "No #+begin_io_masks block" (error-message-string err)))))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-io-ocr-test-fills-an-empty-block ()
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io-ocr--run)
               (lambda (&rest _)
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "Label")))))
      (emacs-anki-io-ocr-fill-masks)
      (let ((masks (emacs-anki-io--parse-org-masks-block
                    (emacs-anki-io--read-org-masks-block))))
        (should (equal (length masks) 1))
        (should (eq (plist-get (car masks) :type) 'rect))))))

(ert-deftest emacs-anki-io-ocr-test-asks-before-overwrite ()
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io-ocr--run)
               (lambda (&rest _)
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "First")))))
      ;; Seed the block with one manual mask first.
      (emacs-anki-io-ocr-fill-masks)
      (cl-letf (((symbol-function 'emacs-anki-io-ocr--run)
                 (lambda (&rest _)
                   (emacs-anki-io-ocr-test--tsv
                    (emacs-anki-io-ocr-test--row 5 1 1 1 1 90 90 30 40 90.0 "Second"))))
                ((symbol-function 'yes-or-no-p) (lambda (_prompt) nil)))
        (emacs-anki-io-ocr-fill-masks)
        (let ((masks (emacs-anki-io--parse-org-masks-block
                      (emacs-anki-io--read-org-masks-block))))
          (should (equal (plist-get (car masks) :ocr-text) "First"))))
      (cl-letf (((symbol-function 'emacs-anki-io-ocr--run)
                 (lambda (&rest _)
                   (emacs-anki-io-ocr-test--tsv
                    (emacs-anki-io-ocr-test--row 5 1 1 1 1 90 90 30 40 90.0 "Second"))))
                ((symbol-function 'yes-or-no-p) (lambda (_prompt) t)))
        (emacs-anki-io-ocr-fill-masks)
        (let ((masks (emacs-anki-io--parse-org-masks-block
                      (emacs-anki-io--read-org-masks-block))))
          (should (equal (plist-get (car masks) :ocr-text) "Second")))))))

(ert-deftest emacs-anki-io-ocr-test-does-not-lose-existing-masks-when-ocr-finds-nothing ()
  "OCR runs before the overwrite question is asked, and when it finds
nothing, the existing block is left exactly as it was and nothing is
written -- reproducing the review's M3 finding, where confirming the
overwrite (because existing masks were present) happened before OCR ran,
so a zero-result run still replaced the block with an empty one.  The
confirmation prompt is never even shown, since there is nothing to offer
in its place."
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io-ocr--run)
               (lambda (&rest _)
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "First")))))
      ;; Seed the block with one manual mask first.
      (emacs-anki-io-ocr-fill-masks))
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io-ocr--run) (lambda (&rest _) emacs-anki-io-ocr-test--header))
              ((symbol-function 'yes-or-no-p)
               (lambda (_prompt) (error "yes-or-no-p must not be asked when OCR found nothing"))))
      (emacs-anki-io-ocr-fill-masks)
      (let ((masks (emacs-anki-io--parse-org-masks-block
                    (emacs-anki-io--read-org-masks-block))))
        (should (equal (length masks) 1))
        (should (equal (plist-get (car masks) :ocr-text) "First"))))))

(ert-deftest emacs-anki-io-ocr-test-confirm-prompt-names-the-new-count ()
  "The overwrite prompt names how many masks OCR actually found, not the
count of masks already there."
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io-ocr--run)
               (lambda (&rest _)
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "First")
                  (emacs-anki-io-ocr-test--row 5 1 2 1 1 90 90 30 40 90.0 "Second")))))
      (emacs-anki-io-ocr-fill-masks))
    (let (prompt)
      (cl-letf (((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
                ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
                ((symbol-function 'emacs-anki-io-ocr--run)
                 (lambda (&rest _)
                   (emacs-anki-io-ocr-test--tsv
                    (emacs-anki-io-ocr-test--row 5 1 1 1 1 5 5 30 40 90.0 "Only"))))
                ((symbol-function 'yes-or-no-p) (lambda (p) (setq prompt p) nil)))
        (emacs-anki-io-ocr-fill-masks))
      (should (string-match-p "\\b1\\b" prompt))
      (should (string-match-p "\\b2\\b" prompt)))))

;;; The shared block-replace helper (review finding: duplicated block-
;;; replace code in `emacs-anki-io-ocr-fill-masks' and
;;; `emacs-anki-image-occlusion-edit', neither test proving the old block
;;; is actually deleted rather than left behind alongside the new one)

(ert-deftest emacs-anki-io-ocr-test-replace-masks-block-removes-old-content ()
  "Replacing the block deletes the old s-expressions -- a `delete-region'
skipped, whether by a slip or a future refactor, would leave them sitting
above the new block instead of gone."
  (emacs-anki-io-ocr-test--with-heading
    (emacs-anki-io--replace-masks-block
     (list (list :id 1 :type 'rect :x 1 :y 1 :width 5 :height 5 :ocr-text "Stale")))
    (goto-char (point-min))
    (emacs-anki-io--replace-masks-block
     (list (list :id 1 :type 'rect :x 9 :y 9 :width 9 :height 9 :ocr-text "Fresh")))
    (should-not (string-search "Stale" (buffer-string)))
    (should (string-search "Fresh" (buffer-string)))
    (let ((masks (emacs-anki-io--parse-org-masks-block
                  (emacs-anki-io--read-org-masks-block))))
      (should (equal (length masks) 1))
      (should (equal (plist-get (car masks) :ocr-text) "Fresh")))))

(ert-deftest emacs-anki-io-ocr-test-masks-block-survives-terminator-inside-text ()
  "OCR text holding the block markers, mid-line or after a newline, round-trips.

The terminator was searched for anywhere on a line, so a recognized `#+end_io_masks'
inside a mask's `:ocr-text' ended the block early and the rest of the s-expression
landed in the user's file as org text."
  (let* ((texts '("see #+end_io_masks here" "a #+begin_io_masks b"
                  "line\n#+end_io_masks\n* Injected"))
         (masks (emacs-anki-io-ocr--boxes-to-masks
                 (mapcar (lambda (text) (list :left 1 :top 1 :width 5 :height 5 :text text))
                         texts))))
    (emacs-anki-io-ocr-test--with-heading
      (goto-char (point-min))
      (emacs-anki-io--replace-masks-block masks)
      (should (equal (count-matches "^\\*" (point-min) (point-max)) 1))
      (should (equal (mapcar (lambda (m) (plist-get m :ocr-text))
                             (emacs-anki-io--parse-org-masks-block
                              (emacs-anki-io--read-org-masks-block)))
                     texts))
      (goto-char (point-min))
      (emacs-anki-io--replace-masks-block (list (list :id 1 :type 'rect :ocr-text "Fresh")))
      (should (equal (count-matches "^\\*" (point-min) (point-max)) 1))
      (should (equal (mapcar (lambda (m) (plist-get m :ocr-text))
                             (emacs-anki-io--parse-org-masks-block
                              (emacs-anki-io--read-org-masks-block)))
                     '("Fresh"))))))

(defconst emacs-anki-io-ocr-test--marker-in-prose
  (concat "* Notes on #+begin_io_masks\n"
          ":PROPERTIES:\n:ANKI_IO_IMAGE: /x.png\n:END:\n"
          "Write the masks after #+begin_io_masks and before #+end_io_masks.\n"
          "#+begin_io_masks opens the block, then one mask per line.\n")
  "Lines that name the opening marker without being one.
The heading ends with it, one sentence holds it mid-line and one starts with
it and goes on, so a search anchored at neither end of the line, or at only
one, matches one of them.")

(ert-deftest emacs-anki-io-ocr-test-an-opening-marker-in-prose-does-not-start-a-block ()
  "A `#+begin_io_masks' inside a heading or a sentence is not a block.

With the opening marker matched anywhere on a line the reader took a heading
that merely mentioned it for the block's start, and the writer deleted from
that heading's line, taking the heading and its properties with it."
  (let ((block "#+begin_io_masks\n(:id 1 :type rect :x 1 :y 1 :width 5 :height 5)\n#+end_io_masks\n"))
    (with-temp-buffer
      (org-mode)
      (insert emacs-anki-io-ocr-test--marker-in-prose block)
      (goto-char (point-min))
      (should (equal (emacs-anki-io--read-org-masks-block)
                     "(:id 1 :type rect :x 1 :y 1 :width 5 :height 5)\n"))
      (should (emacs-anki-io--replace-masks-block
               (list (list :id 1 :type 'rect :x 2 :y 2 :width 6 :height 6
                           :ocr-text "see #+begin_io_masks here"))))
      (should (string-prefix-p emacs-anki-io-ocr-test--marker-in-prose (buffer-string)))
      (should (equal (plist-get (car (emacs-anki-io--parse-org-masks-block
                                      (emacs-anki-io--read-org-masks-block)))
                                :ocr-text)
                     "see #+begin_io_masks here")))
    (with-temp-buffer
      (org-mode)
      (insert emacs-anki-io-ocr-test--marker-in-prose)
      (goto-char (point-min))
      (let ((before (buffer-string)))
        (should-not (emacs-anki-io--read-org-masks-block))
        (should-not (emacs-anki-io--replace-masks-block (list (list :id 1 :type 'rect))))
        (should (equal (buffer-string) before))))))

(ert-deftest emacs-anki-io-ocr-test-replace-masks-block-nil-without-a-block ()
  "Returns nil and touches nothing when the subtree has no masks block."
  (emacs-anki-io-ocr-test--with-heading
    ;; `--with-heading' always creates an empty masks block; strip it so
    ;; this exercises the true no-block case.
    (goto-char (point-min))
    (let ((block-start (progn (re-search-forward "#\\+begin_io_masks")
                               (line-beginning-position)))
          (block-end (progn (re-search-forward "#\\+end_io_masks")
                             (1+ (line-end-position)))))
      (delete-region block-start block-end))
    (goto-char (point-min))
    (re-search-forward "^\\* ")
    (let ((before (buffer-string)))
      (should (null (emacs-anki-io--replace-masks-block
                     (list (list :id 1 :type 'rect :x 1 :y 1 :width 5 :height 5)))))
      (should (equal (buffer-string) before)))))

(ert-deftest emacs-anki-io-ocr-test-edit-flow-also-deletes-the-old-block ()
  "`emacs-anki-image-occlusion-edit' shares the same replace helper, so its
callback also deletes stale masks instead of leaving them behind -- the
second of the review's two duplicated block-replace call sites."
  (require 'emacs-anki-image-occlusion)
  (emacs-anki-io-ocr-test--with-heading
    (emacs-anki-io--replace-masks-block
     (list (list :id 1 :type 'rect :x 1 :y 1 :width 5 :height 5 :ocr-text "Stale")))
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki-io-editor-open)
               (lambda (_image-path _masks _mode callback)
                 (funcall callback
                          (list (list :id 1 :type 'rect :x 9 :y 9 :width 9 :height 9 :label "Fresh"))
                          "ao"))))
      (emacs-anki-image-occlusion-edit))
    (should-not (string-search "Stale" (buffer-string)))
    (should (string-search "Fresh" (buffer-string)))
    (let ((masks (emacs-anki-io--parse-org-masks-block
                  (emacs-anki-io--read-org-masks-block))))
      (should (equal (length masks) 1)))))

(ert-deftest emacs-anki-io-ocr-test-works-without-a-frame ()
  (emacs-anki-io-ocr-test--with-heading
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki-io-ocr--tesseract-available-p) (lambda () t))
              ((symbol-function 'emacs-anki-io-ocr--lang-available-p) (lambda (_lang) t))
              ((symbol-function 'emacs-anki-io-ocr--run)
               (lambda (&rest _)
                 (emacs-anki-io-ocr-test--tsv
                  (emacs-anki-io-ocr-test--row 5 1 1 1 1 10 20 30 40 90.0 "Label")))))
      (emacs-anki-io-ocr-fill-masks)
      (should (equal (length (emacs-anki-io--parse-org-masks-block
                              (emacs-anki-io--read-org-masks-block)))
                     1)))))

;;; Task 6 -- one real tesseract run

(defun emacs-anki-io-ocr-test--rsvg-convert-png (text path)
  "Rasterize TEXT onto a white background PNG at PATH via `rsvg-convert'.
Returns non-nil on success."
  (let* ((svg (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"400\" height=\"120\">\n  <rect width=\"400\" height=\"120\" fill=\"white\"/>\n  <text x=\"20\" y=\"70\" font-family=\"sans-serif\" font-size=\"36\" fill=\"black\">%s</text>\n</svg>" text))
         (svg-file (make-temp-file "emacs-anki-io-ocr-test" nil ".svg" svg)))
    (unwind-protect
        (equal 0 (call-process "rsvg-convert" nil nil nil "-o" path svg-file))
      (delete-file svg-file))))

(ert-deftest emacs-anki-io-ocr-test-real-tesseract-run ()
  "Runs real tesseract against a real image built inside the test.

ImageMagick (`convert'/`magick') is not installed on the machine this suite
was written against (see the design doc's measurement table); `rsvg-convert'
is, so the fixture is an SVG label rasterized through it instead."
  (let* ((tesseract (emacs-anki-io-ocr--tesseract-available-p))
         (rsvg (executable-find "rsvg-convert"))
         (ready (and tesseract rsvg)))
    (if (getenv "EMACS_ANKI_REQUIRE_TESSERACT")
        (should ready)
      (skip-unless ready))
    (let* ((dir (make-temp-file "emacs-anki-io-ocr-test-real" t))
           (image (expand-file-name "label.png" dir)))
      (unwind-protect
          (progn
            (should (emacs-anki-io-ocr-test--rsvg-convert-png "HIPPOCAMPUS" image))
            (let* ((tsv (emacs-anki-io-ocr--run image "eng" emacs-anki-io-ocr-psm))
                   (masks (emacs-anki-io-ocr--tsv-to-masks tsv)))
              (should masks)
              (should (cl-some (lambda (m)
                                 (string-search "HIPPOCAMPUS" (upcase (or (plist-get m :ocr-text) ""))))
                               masks))))
        (delete-directory dir t)))))

(defmacro emacs-anki-io-ocr-test--with-real-tesseract (&rest body)
  "Run BODY when tesseract and `rsvg-convert' are both installed.
Skips otherwise, and fails under EMACS_ANKI_REQUIRE_TESSERACT.  A macro
because `skip-unless' exists only inside a test's body."
  (declare (indent 0))
  `(let ((ready (and (emacs-anki-io-ocr--tesseract-available-p)
                     (executable-find "rsvg-convert"))))
     (if (getenv "EMACS_ANKI_REQUIRE_TESSERACT")
         (should ready)
       (skip-unless ready))
     ,@body))

(defun emacs-anki-io-ocr-test--real-masks (svg &optional psm)
  "Rasterize SVG with `rsvg-convert', run real tesseract at PSM, return masks.
PSM defaults to `emacs-anki-io-ocr-psm'."
  (progn
    (let* ((dir (make-temp-file "emacs-anki-io-ocr-test-real" t))
           (svg-file (expand-file-name "fixture.svg" dir))
           (image (expand-file-name "fixture.png" dir)))
      (unwind-protect
          (progn
            (with-temp-file svg-file (insert svg))
            (should (equal 0 (call-process "rsvg-convert" nil nil nil "-o" image svg-file)))
            (emacs-anki-io-ocr--tsv-to-masks
             (emacs-anki-io-ocr--run image "eng" (or psm emacs-anki-io-ocr-psm))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-io-ocr-test-real-tesseract-merges-only-what-it-groups ()
  "A wrapped label merges where tesseract groups its lines, and stacked
labels never do.

Round three's wrapped label (20px text, lines 30px apart) is one mask at
--psm 6, which puts both lines in one block, and two at the sparse --psm 12,
which does not.  Round four's five stacked labels with leader lines (18px,
28px apart) are five masks at --psm 12; at 6 tesseract reads them as one
paragraph and they merge, which is why 12 is the default."
  (emacs-anki-io-ocr-test--with-real-tesseract
    (let ((wrapped (concat "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"400\" height=\"160\">"
                           "<rect width=\"400\" height=\"160\" fill=\"white\"/>"
                           "<text x=\"40\" y=\"60\" font-family=\"DejaVu Sans\" font-size=\"20\">Hippocampus</text>"
                           "<text x=\"40\" y=\"90\" font-family=\"DejaVu Sans\" font-size=\"20\">region of brain</text>"
                           "</svg>"))
          (stacked (concat "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"460\" height=\"300\">"
                           "<rect width=\"460\" height=\"300\" fill=\"white\"/>"
                           "<ellipse cx=\"120\" cy=\"150\" rx=\"80\" ry=\"120\" fill=\"none\" stroke=\"black\" stroke-width=\"3\"/>"
                           (mapconcat
                            (lambda (i)
                              (let ((y (+ 70 (* 28 i))))
                                (format "<line x1=\"170\" y1=\"%d\" x2=\"260\" y2=\"%d\" stroke=\"black\"/><text x=\"270\" y=\"%d\" font-family=\"DejaVu Sans\" font-size=\"18\">%s</text>"
                                        y (- y 6) y (nth i '("femur" "tibia" "fibula" "patella" "talus")))))
                            (number-sequence 0 4) "")
                           "</svg>")))
      (should (equal (mapcar (lambda (m) (plist-get m :ocr-text))
                             (emacs-anki-io-ocr-test--real-masks wrapped 6))
                     '("Hippocampus region of brain")))
      (should (equal (length (emacs-anki-io-ocr-test--real-masks wrapped 12)) 2))
      (should (equal (mapcar (lambda (m) (plist-get m :ocr-text))
                             (emacs-anki-io-ocr-test--real-masks stacked 12))
                     '("femur" "tibia" "fibula" "patella" "talus"))))))

(ert-deftest emacs-anki-io-ocr-test-real-tesseract-keeps-table-cells-apart ()
  "A borderless table of lowercase cells gives one mask per cell, in order.
Round three's fixture: 16px text, rows 22px apart; six pairs of cells in
one column used to become single masks."
  (emacs-anki-io-ocr-test--with-real-tesseract
   (let* ((rows '(("Name" "Organ" "Size") ("alpha" "liver" "large")
                  ("beta" "heart" "small") ("gamma" "lung" "medium")))
          (masks (emacs-anki-io-ocr-test--real-masks
                  (concat "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"380\" height=\"110\">"
                          "<rect width=\"380\" height=\"110\" fill=\"white\"/>"
                          (mapconcat
                           (lambda (row)
                             (let ((y (+ 30 (* 22 (cl-position row rows)))))
                               (mapconcat
                                (lambda (cell)
                                  (format "<text x=\"%d\" y=\"%d\" font-family=\"DejaVu Sans\" font-size=\"16\">%s</text>"
                                          (+ 10 (* 120 (cl-position cell row))) y cell))
                                row "")))
                           rows "")
                          "</svg>")))
          (texts (mapcar (lambda (m) (plist-get m :ocr-text)) masks)))
     (should (equal texts (apply #'append rows))))))

(ert-deftest emacs-anki-io-ocr-test-the-command-runs-after-loading-only-this-module ()
  "The command calls into `emacs-anki' itself, so it loads it rather than
trusting the caller to have: a clean Emacs that requires only this module
gets as far as looking for tesseract, which is set to something absent."
  (let* ((lisp (file-name-directory (locate-library "emacs-anki-io-ocr")))
         (emacs (expand-file-name invocation-name invocation-directory))
         (dir (make-temp-file "emacs-anki-io-ocr-test" t))
         (image (expand-file-name "p.png" dir))
         (form `(progn
                  (require 'emacs-anki-io-ocr)
                  (require 'org)
                  (setq emacs-anki-io-ocr-command "no-such-tesseract-for-this-test")
                  (princ (with-temp-buffer
                           (org-mode)
                           (insert (format "* IO\n:PROPERTIES:\n:ANKI_IO_IMAGE: %s\n:END:\n%s"
                                           ,image
                                           "#+begin_io_masks\n#+end_io_masks\n"))
                           (goto-char (point-min))
                           (condition-case err
                               (emacs-anki-io-ocr-fill-masks)
                             (user-error (error-message-string err))
                             (error (car err))))))))
    (unwind-protect
        (progn
          (with-temp-file image (insert "not a real png, path only"))
          (with-temp-buffer
            (should (= 0 (call-process emacs nil '(t nil) nil "-Q" "--batch" "-L" lisp
                                       "-L" (expand-file-name "vendor" lisp)
                                       "--eval" (prin1-to-string form))))
            (should (string-prefix-p "tesseract not found" (buffer-string)))))
      (delete-directory dir t))))

(provide 'emacs-anki-io-ocr-test)
;;; emacs-anki-io-ocr-test.el ends here
