;;; emacs-anki-stats-native.el --- Statistics from the review log -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;;
;; `stats_report' returns a page Anki rendered, which is fine to look at and
;; cannot be asked a question.  "What is my mature retention" is the question
;; that decides whether a deck's settings are working, and it is not on that
;; page.  These functions aggregate the review log directly.
;;
;; The pure Emacs backend needs exactly this anyway: it has no Anki to render
;; a page for it, so its statistics have to come from the log or not exist.
;;
;; Conventions are Anki's, not invented here.  Its own statistics count a
;; review as mature at `lastIvl >= 21' and select on `type = 1', comparing the
;; raw interval so that the negative values it uses for sub-day learning steps
;; fall on the young side by arithmetic rather than by a special case.

;;; Code:

(require 'cl-lib)
(require 'emacs-anki-elisp-sched)

(defconst emacs-anki-stats-mature-interval 21
  "Interval in days at which Anki begins counting a card as mature.")

(defconst emacs-anki-stats-review-type 1
  "The `revlog.type' value marking an entry as a review.

Learning, relearning and manual reschedule entries share the table.  They are
not answers about recall: counting a reschedule as a lapse would make every
due-date change look like forgetting.")

(defun emacs-anki-stats--review-p (entry)
  "Return non-nil when ENTRY is a review rather than another kind of log line."
  (eql (alist-get 'type entry) emacs-anki-stats-review-type))

(defun emacs-anki-stats--mature-p (entry)
  "Return non-nil when ENTRY reviewed a mature card.
The interval is compared as stored: Anki writes sub-day steps as negative
seconds, which are below the threshold without needing to be special-cased."
  (>= (or (alist-get 'lastIvl entry) 0) emacs-anki-stats-mature-interval))

(defun emacs-anki-stats--passed-p (entry)
  "Return non-nil when ENTRY records a successful recall.
Ease 1 is Again; everything above it is a pass."
  (> (or (alist-get 'ease entry) 0) 1))

(defun emacs-anki-stats-retention (entries)
  "Summarise ENTRIES from the review log as a retention plist.

Returns `:young-total' `:young-passed' `:young-rate' and the mature
equivalents.  A rate is nil when nothing was reviewed in that class, because
no reviews and no successes are different answers and a zero would read as
the second."
  (let ((yt 0) (yp 0) (mt 0) (mp 0))
    (dolist (entry entries)
      (when (emacs-anki-stats--review-p entry)
        (let ((passed (emacs-anki-stats--passed-p entry)))
          (if (emacs-anki-stats--mature-p entry)
              (progn (cl-incf mt) (when passed (cl-incf mp)))
            (cl-incf yt)
            (when passed (cl-incf yp))))))
    (list :young-total yt :young-passed yp
          :young-rate (and (> yt 0) (/ (float yp) yt))
          :mature-total mt :mature-passed mp
          :mature-rate (and (> mt 0) (/ (float mp) mt)))))

(defun emacs-anki-stats--entry-day (entry crt)
  "Return ENTRY's review day as a collection day number counted from CRT.
`revlog.id' is the review's timestamp in milliseconds.  CRT is the
collection's creation second, which Anki sets at the hour its day rolls over,
so a day boundary is measured from it rather than from local midnight."
  (emacs-anki-elisp-sched--day-number (/ (or (alist-get 'id entry) 0) 1000) crt))

(defun emacs-anki-stats-day-label (day crt)
  "Return the ISO date collection day DAY began on, counting from CRT.
Calendar arithmetic on the date CRT falls on, not 86400 seconds per day, so a
daylight-saving change never moves the label to a neighbouring date."
  (let ((origin (decode-time (seconds-to-time crt))))
    (format-time-string
     "%F" (encode-time 0 0 12 (+ (decoded-time-day origin) day)
                       (decoded-time-month origin) (decoded-time-year origin)))))

(defun emacs-anki-stats-daily (entries crt)
  "Count ENTRIES per collection day, as an alist of day number to count.
Days are counted from CRT, the collection's creation second: see
`emacs-anki-stats--entry-day'.  `emacs-anki-stats-day-label' names a day.

The range is dense: a day between the first and last review with nothing in
it appears with a count of zero, because there the zero is the measurement.
An empty log yields nil rather than a fabricated range."
  (when entries
    (let* ((days (mapcar (lambda (entry) (emacs-anki-stats--entry-day entry crt))
                         entries))
           (first (apply #'min days))
           (last (apply #'max days))
           (counts (make-hash-table :test #'eql))
           result)
      (dolist (day days)
        (puthash day (1+ (gethash day counts 0)) counts))
      (cl-loop for day from last downto first
               do (push (cons day (gethash day counts 0)) result))
      result)))

(provide 'emacs-anki-stats-native)
;;; emacs-anki-stats-native.el ends here
