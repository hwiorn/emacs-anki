;;; emacs-anki-stats-native-test.el --- Review-log statistics -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Tasks 1 and 2)
;;
;; `stats_report' currently returns Anki's own rendered HTML, which cannot
;; answer "what is my mature retention".  These aggregate the review log
;; directly, which is also what the pure Emacs backend will need, since it has
;; no Anki to render a page for it.
;;
;; The distinction the tests exist to protect: no reviews is a different answer
;; from no successes.  A period with nothing in it must not report a retention
;; of zero, which reads as total failure.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-stats-native)

;;; Retention

(ert-deftest emacs-anki-stats-native-test-splits-young-and-mature ()
  "Retention is reported separately for young and mature cards."
  (let* ((revlog '(((type . 1) (ease . 3) (lastIvl . 5))     ; young, passed
                   ((type . 1) (ease . 1) (lastIvl . 9))     ; young, failed
                   ((type . 1) (ease . 2) (lastIvl . 40))    ; mature, passed
                   ((type . 1) (ease . 1) (lastIvl . 60))))  ; mature, failed
         (r (emacs-anki-stats-retention revlog)))
    (should (= (plist-get r :young-total) 2))
    (should (= (plist-get r :young-passed) 1))
    (should (= (plist-get r :mature-total) 2))
    (should (= (plist-get r :mature-passed) 1))
    (should (= (plist-get r :young-rate) 0.5))
    (should (= (plist-get r :mature-rate) 0.5))))

(ert-deftest emacs-anki-stats-native-test-empty-is-not-zero ()
  "No reviews reports no reviews, not a retention of zero."
  (let ((r (emacs-anki-stats-retention nil)))
    (should (= (plist-get r :young-total) 0))
    (should (null (plist-get r :young-rate)))
    (should (null (plist-get r :mature-rate)))))

(ert-deftest emacs-anki-stats-native-test-maturity-boundary ()
  "Twenty-one days is mature, twenty is not.
The boundary is Anki's own: stats.py counts `lastIvl >= 21' as mature."
  (should (= 1 (plist-get (emacs-anki-stats-retention
                           '(((type . 1) (ease . 3) (lastIvl . 21))))
                          :mature-total)))
  (should (= 1 (plist-get (emacs-anki-stats-retention
                           '(((type . 1) (ease . 3) (lastIvl . 20))))
                          :young-total))))

(ert-deftest emacs-anki-stats-native-test-negative-interval-is-seconds ()
  "A negative lastIvl is a learning step in seconds and is never mature.
Anki stores sub-day intervals as negative seconds, and its own query compares
the raw value, so taking the magnitude would call a ninety-second step a
three-month interval."
  (let ((r (emacs-anki-stats-retention '(((type . 1) (ease . 3) (lastIvl . -90))))))
    (should (= (plist-get r :young-total) 1))
    (should (= (plist-get r :mature-total) 0))))

(ert-deftest emacs-anki-stats-native-test-counts-reviews-only ()
  "Only review entries count toward retention.
Anki's own statistics filter on `type = 1'; learning, relearning and manual
reschedule entries share the table but are not answers about recall, and
counting them would make every due-date change look like a lapse."
  (let ((r (emacs-anki-stats-retention
            '(((type . 0) (ease . 1) (lastIvl . 30))   ; learning
              ((type . 4) (ease . 0) (lastIvl . 30))   ; manual reschedule
              ((type . 1) (ease . 3) (lastIvl . 30)))))) ; the only review
    (should (= (plist-get r :mature-total) 1))
    (should (= (plist-get r :mature-passed) 1))))

;;; Daily histogram

(defun emacs-anki-stats-native-test--epoch (day hour minute &optional month year)
  "Return the local DAY HOUR:MINUTE of MONTH YEAR (default June 2026) in seconds."
  (float-time (encode-time 0 minute hour day (or month 6) (or year 2026))))

(defun emacs-anki-stats-native-test--entry (seconds)
  "Return a revlog entry for a review at SECONDS since the epoch."
  `((id . ,(truncate (* 1000 seconds)))))

(ert-deftest emacs-anki-stats-native-test-daily-buckets-by-day ()
  "Reviews are bucketed into collection days, and a day with none is a real zero."
  (let* ((day (* 24 60 60))
         (crt (emacs-anki-stats-native-test--epoch 1 4 0))
         (t0 (+ crt (* 8 3600)))
         (entries (mapcar #'emacs-anki-stats-native-test--entry
                          (list t0 t0
                                ;; nothing on day 2
                                (+ t0 (* 2 day)))))
         (days (emacs-anki-stats-daily entries crt)))
    (should (= (length days) 3))
    (should (equal (mapcar #'cdr days) '(2 0 1)))
    (should (equal (mapcar #'car days) '(0 1 2)))))

(ert-deftest emacs-anki-stats-native-test-daily-splits-at-the-rollover ()
  "A day ends where the collection's day ends, not at local midnight.

With the day starting at 04:00, a review at 23:00 and one at 03:30 the next
morning are the same study day, and one at 04:30 is the next.  Splitting at
midnight reports the late-night session as two days, which breaks a streak
that was kept."
  (let* ((crt (emacs-anki-stats-native-test--epoch 1 4 0))
         (entries (mapcar #'emacs-anki-stats-native-test--entry
                          (list (emacs-anki-stats-native-test--epoch 1 23 0)
                                (emacs-anki-stats-native-test--epoch 2 3 30)
                                (emacs-anki-stats-native-test--epoch 2 4 30))))
         (days (emacs-anki-stats-daily entries crt)))
    (should (equal days '((0 . 2) (1 . 1))))))

(ert-deftest emacs-anki-stats-native-test-day-label-is-an-iso-date ()
  "A day is labelled with the date it began on, across month and year ends."
  (let ((crt (emacs-anki-stats-native-test--epoch 1 4 0)))
    (should (equal (emacs-anki-stats-day-label 0 crt) "2026-06-01"))
    (should (equal (emacs-anki-stats-day-label 1 crt) "2026-06-02"))
    (should (equal (emacs-anki-stats-day-label 30 crt) "2026-07-01"))
    (should (equal (emacs-anki-stats-day-label -1 crt) "2026-05-31")))
  (let ((crt (emacs-anki-stats-native-test--epoch 30 23 0 12 2026)))
    (should (equal (emacs-anki-stats-day-label 3 crt) "2027-01-02"))))

(ert-deftest emacs-anki-stats-native-test-daily-handles-empty ()
  "No reviews yields no days rather than a fabricated range."
  (should (null (emacs-anki-stats-daily nil 0))))

(provide 'emacs-anki-stats-native-test)
;;; emacs-anki-stats-native-test.el ends here
