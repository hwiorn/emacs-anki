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

;;; Task 3 -- continuation-line merge, margin, overlap, mask emission

(ert-deftest emacs-anki-io-ocr-test-merges-continuation-lines ()
  "Lowercase, `(', and `-' starts merge into the previous box."
  (let ((lines (list (list :left 10 :top 10 :width 50 :height 15 :text "Hippocampus")
                      (list :left 10 :top 30 :width 40 :height 15 :text "region A"))))
    (let ((merged (emacs-anki-io-ocr--merge-multiline lines t)))
      (should (equal (length merged) 1))
      (should (equal (plist-get (car merged) :text) "Hippocampus region A"))
      (should (equal (plist-get (car merged) :top) 10))
      ;; bottom = max(10+15, 30+15) = 45 -> height 35
      (should (equal (plist-get (car merged) :height) 35))))
  (let ((lines (list (list :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :left 10 :top 30 :width 40 :height 15 :text "(alt name)"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 1)))
  (let ((lines (list (list :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :left 10 :top 30 :width 40 :height 15 :text "-second"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 1))))

(ert-deftest emacs-anki-io-ocr-test-does-not-merge-new-labels ()
  "A capitalized or digit-led line starts a new box."
  (let ((lines (list (list :left 10 :top 10 :width 50 :height 15 :text "First Label")
                      (list :left 10 :top 30 :width 40 :height 15 :text "Second Label"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2)))
  (let ((lines (list (list :left 10 :top 10 :width 50 :height 15 :text "Step one")
                      (list :left 10 :top 30 :width 40 :height 15 :text "2. Step two"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines t)) 2))))

(ert-deftest emacs-anki-io-ocr-test-merge-off-keeps-every-line ()
  "With merging disabled, every line box is kept even when it would merge."
  (let ((lines (list (list :left 10 :top 10 :width 50 :height 15 :text "Label")
                      (list :left 10 :top 30 :width 40 :height 15 :text "continues"))))
    (should (equal (length (emacs-anki-io-ocr--merge-multiline lines nil)) 2))))

(ert-deftest emacs-anki-io-ocr-test-pads-with-margin ()
  (let ((box (list :left 10 :top 10 :width 20 :height 20 :text "x")))
    (let ((padded (emacs-anki-io-ocr--add-margin box 4)))
      (should (equal (plist-get padded :left) 6))
      (should (equal (plist-get padded :top) 6))
      (should (equal (plist-get padded :width) 28))
      (should (equal (plist-get padded :height) 28)))))

(ert-deftest emacs-anki-io-ocr-test-margin-clamps-to-image-bounds ()
  (let ((box (list :left 1 :top 1 :width 20 :height 20 :text "x")))
    (let ((padded (emacs-anki-io-ocr--add-margin box 4 100 100)))
      (should (equal (plist-get padded :left) 0))
      (should (equal (plist-get padded :top) 0))))
  (let ((box (list :left 90 :top 90 :width 8 :height 8 :text "x")))
    (let ((padded (emacs-anki-io-ocr--add-margin box 4 100 100)))
      ;; right edge must not cross the 100px bound: 90+8+4=102 -> clamp to 100
      (should (equal (+ (plist-get padded :left) (plist-get padded :width)) 100))
      (should (equal (+ (plist-get padded :top) (plist-get padded :height)) 100)))))

(ert-deftest emacs-anki-io-ocr-test-drops-later-overlaps ()
  (let ((boxes (list (list :left 0 :top 0 :width 50 :height 50 :text "A")
                      (list :left 20 :top 20 :width 50 :height 50 :text "B")  ; overlaps A
                      (list :left 200 :top 200 :width 50 :height 50 :text "C"))))  ; separate
    (let ((kept (emacs-anki-io-ocr--remove-overlaps boxes)))
      (should (equal (length kept) 2))
      (should (equal (mapcar (lambda (b) (plist-get b :text)) kept) '("A" "C"))))))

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
        (should (equal (plist-get first :label) "One")))
      (should (equal (plist-get (cadr masks) :id) 2)))))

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
      (should (equal (plist-get mask :label) "Hippocampus region"))
      ;; padded by the default margin on every side
      (should (equal (plist-get mask :x) (- 100 emacs-anki-io-ocr-margin)))
      (should (equal (plist-get mask :y) (- 100 emacs-anki-io-ocr-margin))))))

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
          (should (equal (plist-get (car masks) :label) "First"))))
      (cl-letf (((symbol-function 'emacs-anki-io-ocr--run)
                 (lambda (&rest _)
                   (emacs-anki-io-ocr-test--tsv
                    (emacs-anki-io-ocr-test--row 5 1 1 1 1 90 90 30 40 90.0 "Second"))))
                ((symbol-function 'yes-or-no-p) (lambda (_prompt) t)))
        (emacs-anki-io-ocr-fill-masks)
        (let ((masks (emacs-anki-io--parse-org-masks-block
                      (emacs-anki-io--read-org-masks-block))))
          (should (equal (plist-get (car masks) :label) "Second")))))))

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
                                 (string-search "HIPPOCAMPUS" (upcase (or (plist-get m :label) ""))))
                               masks))))
        (delete-directory dir t)))))

(provide 'emacs-anki-io-ocr-test)
;;; emacs-anki-io-ocr-test.el ends here
