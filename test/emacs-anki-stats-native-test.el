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
         (r (emacs-anki-stats--retention revlog)))
    (should (= (plist-get r :young-total) 2))
    (should (= (plist-get r :young-passed) 1))
    (should (= (plist-get r :mature-total) 2))
    (should (= (plist-get r :mature-passed) 1))
    (should (= (plist-get r :young-rate) 0.5))
    (should (= (plist-get r :mature-rate) 0.5))))

(ert-deftest emacs-anki-stats-native-test-empty-is-not-zero ()
  "No reviews reports no reviews, not a retention of zero."
  (let ((r (emacs-anki-stats--retention nil)))
    (should (= (plist-get r :young-total) 0))
    (should (null (plist-get r :young-rate)))
    (should (null (plist-get r :mature-rate)))))

(ert-deftest emacs-anki-stats-native-test-maturity-boundary ()
  "Twenty-one days is mature, twenty is not.
The boundary is Anki's own: stats.py counts `lastIvl >= 21' as mature."
  (should (= 1 (plist-get (emacs-anki-stats--retention
                           '(((type . 1) (ease . 3) (lastIvl . 21))))
                          :mature-total)))
  (should (= 1 (plist-get (emacs-anki-stats--retention
                           '(((type . 1) (ease . 3) (lastIvl . 20))))
                          :young-total))))

(ert-deftest emacs-anki-stats-native-test-negative-interval-is-seconds ()
  "A negative lastIvl is a learning step in seconds and is never mature.
Anki stores sub-day intervals as negative seconds, and its own query compares
the raw value, so taking the magnitude would call a ninety-second step a
three-month interval."
  (let ((r (emacs-anki-stats--retention '(((type . 1) (ease . 3) (lastIvl . -90))))))
    (should (= (plist-get r :young-total) 1))
    (should (= (plist-get r :mature-total) 0))))

(ert-deftest emacs-anki-stats-native-test-counts-reviews-only ()
  "Only review entries count toward retention.
Anki's own statistics filter on `type = 1'; learning, relearning and manual
reschedule entries share the table but are not answers about recall, and
counting them would make every due-date change look like a lapse."
  (let ((r (emacs-anki-stats--retention
            '(((type . 0) (ease . 1) (lastIvl . 30))   ; learning
              ((type . 4) (ease . 0) (lastIvl . 30))   ; manual reschedule
              ((type . 1) (ease . 3) (lastIvl . 30)))))) ; the only review
    (should (= (plist-get r :mature-total) 1))
    (should (= (plist-get r :mature-passed) 1))))

;;; Daily histogram

(ert-deftest emacs-anki-stats-native-test-daily-buckets-by-day ()
  "Reviews are bucketed into local days, and a day with none is a real zero."
  (let* ((day (* 24 60 60))
         (t0 (float-time (encode-time 0 0 12 1 6 2026)))
         (entries (list `((id . ,(truncate (* 1000 t0))))
                        `((id . ,(truncate (* 1000 t0))))
                        ;; nothing on day 2
                        `((id . ,(truncate (* 1000 (+ t0 (* 2 day))))))))
         (days (emacs-anki-stats--daily entries)))
    (should (= (length days) 3))
    (should (equal (mapcar #'cdr days) '(2 0 1)))))

(ert-deftest emacs-anki-stats-native-test-daily-handles-empty ()
  "No reviews yields no days rather than a fabricated range."
  (should (null (emacs-anki-stats--daily nil))))

(provide 'emacs-anki-stats-native-test)
;;; emacs-anki-stats-native-test.el ends here
