;;; emacs-anki-elisp-study.el --- Answering a card, written to the collection -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;;
;; One answer, two tables.  The card moves forward and a review is recorded,
;; and a collection where only one of those happened is a collection whose
;; history has a hole in it that nothing afterwards can find.  So both happen
;; together or neither does.
;;
;; The scheduling is next door in `emacs-anki-elisp-sched.el', which knows
;; FSRS and no SQL.  This file knows SQL and no FSRS.

;;; Code:

(require 'cl-lib)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-queue)
(require 'emacs-anki-elisp-sched)
(require 'emacs-anki-elisp-sync-apply)

(defconst emacs-anki-elisp-study--unsent -1
  "Update number marking a row as changed here and not yet sent to a server.
A review left carrying a server's number is one the next sync skips, so it
would never leave this machine.")

(defun emacs-anki-elisp-study-parameters (db deck-id)
  "Return the FSRS settings DECK-ID is configured with in DB.

A plist of `:desired-retention' and `:parameters'.  Both are nil when the
collection says nothing, and the scheduler then uses its own defaults -- and
says that it did.

Schema 11 keeps deck configuration as JSON in the `col' row, keyed by the
configuration group a deck names in its `conf' field."
  (let* ((deck (emacs-anki-elisp-db-deck db deck-id))
         (group (or (alist-get 'conf deck) 1))
         (config (emacs-anki-elisp-db--by-id
                  (emacs-anki-elisp-db--col-json db "dconf") group))
         (parameters (or (alist-get 'fsrsParams6 config)
                         (alist-get 'fsrsParams5 config)
                         (alist-get 'fsrsWeights config)))
         (retention (alist-get 'desiredRetention config)))
    (list :desired-retention (and (numberp retention) retention)
          ;; An empty list is what Anki stores when the user has never had
          ;; parameters computed.  It is not a parameter set.
          :parameters (and parameters
                           (> (length parameters) 0)
                           (vconcat (mapcar #'float (append parameters nil)))))))

(defun emacs-anki-elisp-study--card (db card-id)
  "Return the columns of CARD-ID in DB that answering needs, or signal."
  (or (car (sqlite-select
            (emacs-anki-elisp-db-handle db)
            "select did, type, queue, due, ivl, reps, lapses, data \
from cards where id = ?"
            (list card-id)))
      (user-error "No card %s in this collection" card-id)))

(defun emacs-anki-elisp-study--previous-interval (queue due ivl crt now)
  "Return in seconds how long the card waited before this review.

A review card's wait is its interval in days.  A learning card's is the gap
between now and when it was last due, which is in seconds -- and if it is
being answered early that gap is negative, so it is floored at zero rather
than recorded as a review that happened before it was scheduled."
  (cond
   ((= queue 2) (* (max ivl 0) 86400))
   ((= queue 3) (* (max ivl 0) 86400))
   (t (max 0 (- now (if (> due (* 365 86400)) due (+ crt (* due 86400))))))))

(defun emacs-anki-elisp-study--free-revlog-id (db at-ms)
  "Return the first review id at or after AT-MS that DB does not already hold.

Measured from Anki 26.8.1: four cards answered inside one millisecond were
logged as consecutive ids a millisecond apart.  The id is a timestamp nudged
forward until it is free, and that nudge is what makes two reviews written in
the same instant two reviews instead of one."
  (let ((handle (emacs-anki-elisp-db-handle db))
        (id at-ms))
    (while (sqlite-select handle "select 1 from revlog where id = ?" (list id))
      (setq id (1+ id)))
    id))

(defun emacs-anki-elisp-study--write-review (db row)
  "Write ROW, the nine values of a review, into DB.

Plainly, not tolerantly.  The sync path tolerates a review id it already
holds, because a server resending history must not fail a sync.  Here the id
was just established as free, so a collision is a bug -- and a review dropped
without a word is the thing this path exists to prevent."
  (emacs-anki-elisp-sync-apply--check-width row 9 "review")
  (sqlite-execute
   (emacs-anki-elisp-db-handle db)
   "insert into revlog (id, cid, usn, ease, ivl, lastIvl, factor, time, type) \
values (?,?,?,?,?,?,?,?,?)"
   (append row nil)))

(defun emacs-anki-elisp-study-answer (db card-id rating &rest options)
  "Answer CARD-ID in DB with RATING, and write what follows.

OPTIONS carries `:taken-ms', how long the answer took, `:now', the second it
happened, and `:now-ms', that same moment in milliseconds -- the resolution a
review id is kept at, because several cards are answered inside one second
and each of them is its own review.

The card's new state and the review that produced it are written together.
Either both land or neither does: a card moved forward with no review
recorded has a hole in its history, and a review with no card moved forward
schedules it twice."
  (let* ((now (or (plist-get options :now) (floor (float-time))))
         (row (emacs-anki-elisp-study--card db card-id))
         (deck-id (nth 0 row))
         (queue (nth 2 row))
         (due (nth 3 row))
         (ivl (nth 4 row))
         (reps (nth 5 row))
         (lapses (nth 6 row))
         (data (nth 7 row))
         (crt (or (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                       "select crt from col"))
                  0))
         (settings (emacs-anki-elisp-study-parameters db deck-id))
         (scheduled (apply #'emacs-anki-elisp-sched-answer
                           :memory-state (emacs-anki-elisp-sched-memory-state data)
                           :rating rating
                           :now now
                           (append
                            (when (plist-get settings :desired-retention)
                              (list :desired-retention
                                    (plist-get settings :desired-retention)))
                            (when (plist-get settings :parameters)
                              (list :parameters (plist-get settings :parameters))))))
         (columns (emacs-anki-elisp-sched-card-columns scheduled :crt crt))
         (waited (emacs-anki-elisp-study--previous-interval queue due ivl crt now)))
    (emacs-anki-elisp-sync-apply-transaction
     db
     (lambda ()
       (let* ((handle (emacs-anki-elisp-db-handle db))
              (review (emacs-anki-elisp-sched-revlog-row
                       :card-id card-id
                       :rating rating
                       :taken-ms (or (plist-get options :taken-ms) 0)
                       :interval-seconds (- (plist-get scheduled :due-seconds) now)
                       :last-interval-seconds waited
                       :at-ms (emacs-anki-elisp-study--free-revlog-id
                               db (or (plist-get options :now-ms)
                                      (floor (* 1000 (float-time)))))
                       :difficulty (plist-get scheduled :difficulty)
                       :kind (if (eq (plist-get scheduled :state) :review)
                                 :review
                               :learn))))
         (sqlite-execute
          handle
          "update cards set type = ?, queue = ?, due = ?, ivl = ?, reps = ?, \
lapses = ?, mod = ?, usn = ?, data = ? where id = ?"
          (list (plist-get columns :type) (plist-get columns :queue)
                (plist-get columns :due) (plist-get columns :ivl)
                (1+ reps)
                (if (eq rating :again) (1+ lapses) lapses)
                now emacs-anki-elisp-study--unsent
                (emacs-anki-elisp-sched-store-memory-state data scheduled)
                card-id))
         (emacs-anki-elisp-study--write-review db review)
         ;; What the card was before this answer is what it counts against:
         ;; a new card answered is a new card studied today, however it is
         ;; scheduled afterwards.
         (emacs-anki-elisp-queue-record-studied
          db deck-id (cond ((= queue 0) 'new) ((= queue 2) 'review) (t 'learning)))
         (emacs-anki-elisp-db-touch db)
         (list :state (plist-get scheduled :state)
               :due (plist-get columns :due)
               :interval-days (plist-get columns :ivl)
               :parameters-from (plist-get scheduled :parameters-from)))))))

(provide 'emacs-anki-elisp-study)
;;; emacs-anki-elisp-study.el ends here
