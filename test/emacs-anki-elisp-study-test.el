;;; emacs-anki-elisp-study-test.el --- Writing a review -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;;
;; Answering a card writes to two tables and has to leave both consistent.
;; The tests that matter are the ones about what happens when it does not
;; finish, and about the due column, whose unit depends on the queue.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-study-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-study-test--root)))
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-study)
(require 'emacs-anki-elisp-fixture)

(defmacro emacs-anki-elisp-study-test--with (db &rest body)
  "Bind DB to a collection holding one new card in deck 2."
  (declare (indent 1))
  `(let* ((path (emacs-anki-elisp-fixture-make 11))
          (,db (emacs-anki-elisp-db-open path)))
     (unwind-protect
         (progn
           (sqlite-execute (emacs-anki-elisp-db-handle ,db)
                           "update col set crt = ?"
                           (list (- (truncate (float-time)) (* 30 86400))))
           (sqlite-execute
            (emacs-anki-elisp-db-handle ,db)
            "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) \
values (100,200,2,0,0,5,0,0,1,0,2500,0,0,0,0,0,0,'{\"pos\":1}')")
           (sqlite-execute
            (emacs-anki-elisp-db-handle ,db)
            "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) \
values (200,'g200',7,0,5,'','front\x1fback','front',0,0,'')")
           ,@body)
       (emacs-anki-elisp-db-close ,db)
       (when (file-exists-p path) (delete-file path)))))

(ert-deftest emacs-anki-elisp-study-test-answering-schedules-the-card ()
  "Answering a new card moves it out of the new queue and gives it a state."
  (emacs-anki-elisp-study-test--with db
    (emacs-anki-elisp-study-answer db 100 :good)
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select type, queue, reps, data from cards \
where id = 100"))))
      (should (memq (nth 0 row) '(1 2)))
      (should (memq (nth 1 row) '(1 2)))
      (should (= (nth 2 row) 1))
      (let ((data (json-parse-string (nth 3 row) :object-type 'alist)))
        (should (alist-get 's data))
        (should (alist-get 'd data))
        ;; The position the card had as a new card is not this scheduler's to
        ;; discard.
        (should (= (alist-get 'pos data) 1))))))

(ert-deftest emacs-anki-elisp-study-test-due-uses-the-queues-unit ()
  "A learning card is due at a second; a review card on a day number.

Read back from the collection rather than from the scheduler, because the
unit is a property of the column and this is the write that chooses it."
  (emacs-anki-elisp-study-test--with db
    (emacs-anki-elisp-study-answer db 100 :easy)
    (let* ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select queue, due from cards where id = 100")))
           (queue (nth 0 row))
           (due (nth 1 row))
           (today (emacs-anki-elisp-db-today db)))
      (if (= queue 2)
          ;; A day number: near today, not near the epoch second.
          (should (< due (+ today 4000)))
        ;; Seconds: in the future, on the wall clock.
        (should (> due (truncate (float-time))))))))

(ert-deftest emacs-anki-elisp-study-test-a-review-is-recorded ()
  "Answering writes a review-log row carrying the button and the intervals."
  (emacs-anki-elisp-study-test--with db
    (emacs-anki-elisp-study-answer db 100 :hard :taken-ms 4200)
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select cid, usn, ease, time from revlog"))))
      (should (= (nth 0 row) 100))
      (should (= (nth 1 row) -1))
      (should (= (nth 2 row) 2))
      (should (= (nth 3 row) 4200)))))

(ert-deftest emacs-anki-elisp-study-test-the-review-is-marked-unsent ()
  "The card and the review are both marked as changed here and not yet synced.

A row left carrying a server's number would be skipped by the next sync, and
the review would never leave this machine."
  (emacs-anki-elisp-study-test--with db
    (emacs-anki-elisp-study-answer db 100 :good)
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select usn from cards where id = 100")) -1))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select usn from revlog")) -1))))

(ert-deftest emacs-anki-elisp-study-test-an-unknown-card-is-refused ()
  "Answering a card the collection does not hold is refused, and writes nothing."
  (emacs-anki-elisp-study-test--with db
    (should-error (emacs-anki-elisp-study-answer db 999 :good))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from revlog")) 0))))

(ert-deftest emacs-anki-elisp-study-test-a-failure-writes-neither-table ()
  "If writing the review fails, the card is not left rescheduled either.

Two tables, one answer.  A card moved forward with no review recorded is a
card whose history has a hole in it, and nothing afterwards can tell."
  (emacs-anki-elisp-study-test--with db
    (let ((before (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select type, queue, due, data from cards \
where id = 100"))))
      (cl-letf (((symbol-function 'emacs-anki-elisp-sched-revlog-row)
                 (lambda (&rest _) (error "the review could not be written"))))
        (should-error (emacs-anki-elisp-study-answer db 100 :good)))
      (should (equal (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                         "select type, queue, due, data from cards \
where id = 100"))
                     before))
      (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select count(*) from revlog")) 0)))))

(ert-deftest emacs-anki-elisp-study-test-the-collection-clock-moves ()
  "Answering advances the collection's modification time, as any write does."
  (emacs-anki-elisp-study-test--with db
    (let ((before (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                       "select mod from col"))))
      (emacs-anki-elisp-study-answer db 100 :good)
      (should (> (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select mod from col"))
                 before)))))

(ert-deftest emacs-anki-elisp-study-test-two-reviews-build-on-each-other ()
  "A second answer starts from what the first one established.

The interval after two successes must exceed the interval after one, or the
memory state is not being read back."
  (emacs-anki-elisp-study-test--with db
    (emacs-anki-elisp-study-answer db 100 :easy)
    (let ((first (emacs-anki-elisp-sched-memory-state
                  (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                       "select data from cards where id = 100")))))
      (emacs-anki-elisp-study-answer db 100 :easy)
      (let ((second (emacs-anki-elisp-sched-memory-state
                     (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select data from cards where id = 100")))))
        (should (> (plist-get second :stability) (plist-get first :stability)))))))

(ert-deftest emacs-anki-elisp-study-test-deck-parameters-are-used ()
  "The deck's own desired retention reaches the scheduler.

A collection where the user asked for 0.97 must schedule sooner than the
default 0.9, and nothing but reading the deck configuration makes that so."
  (emacs-anki-elisp-study-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set dconf = ?"
                    (list "{\"1\":{\"id\":1,\"desiredRetention\":0.97}}"))
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set decks = ?"
                    (list "{\"2\":{\"id\":2,\"name\":\"JP::Core\",\"conf\":1}}"))
    (let ((used (emacs-anki-elisp-study-parameters db 2)))
      (should (< (abs (- (plist-get used :desired-retention) 0.97)) 0.0001)))))

(ert-deftest emacs-anki-elisp-study-test-answers-in-one-second-keep-every-review ()
  "Two cards answered within the same second leave two reviews, not one.

A review id is a millisecond, and the second is the coarsest clock that must
never be mistaken for one: answering a handful of cards inside a single
second is ordinary study, and a collision that drops a row loses the review
without any error to notice."
  (emacs-anki-elisp-study-test--with db
    (sqlite-execute
     (emacs-anki-elisp-db-handle db)
     "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) \
values (101,200,2,1,0,5,0,0,2,0,2500,0,0,0,0,0,0,'{\"pos\":2}')")
    (let ((second (truncate (float-time))))
      ;; Both pinned to one millisecond, so only the id rule can keep them
      ;; apart -- a clock that happened to tick between two calls would hide
      ;; the defect this test is about.
      (emacs-anki-elisp-study-answer db 100 :good :now second
                                     :now-ms (* 1000 second))
      (emacs-anki-elisp-study-answer db 101 :good :now second
                                     :now-ms (* 1000 second)))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from revlog")) 2))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(distinct id) from revlog")) 2))))

(ert-deftest emacs-anki-elisp-study-test-a-taken-review-id-is-stepped-past ()
  "A review whose id is already in use takes the next free one.

Measured from Anki 26.8.1: four cards answered inside one millisecond were
logged as consecutive ids a millisecond apart.  The id is a timestamp that
gets nudged forward until it is free, and nothing already written moves."
  (emacs-anki-elisp-study-test--with db
    (let* ((second (truncate (float-time)))
           (taken (* 1000 second)))
      (sqlite-execute
       (emacs-anki-elisp-db-handle db)
       "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) \
values (?,?,?,?,?,?,?,?,?)"
       (list taken 100 7 3 5 1 2500 900 1))
      (emacs-anki-elisp-study-answer db 100 :good :now second :now-ms taken)
      (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select count(*) from revlog")) 2))
      ;; The row that was already there is the one the server sent: usn 7.
      (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select usn from revlog where id = ?"
                                      (list taken)))
                 7))
      (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select min(id) from revlog where usn = -1"))
                 (1+ taken))))))

(ert-deftest emacs-anki-elisp-study-test-the-days-progress-is-recorded ()
  "Answering counts against the deck's allowance for the day.

Schema 11 keeps the tally on the deck, Anki reads it, and the daily limit is
only a limit while something maintains it: without this the queue recomputes
the same allowance from the same stale count every time and goes on offering
new cards until the deck runs out of them."
  (emacs-anki-elisp-study-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set decks = ?"
                    (list "{\"2\":{\"id\":2,\"name\":\"JP::Core\",\"conf\":1}}"))
    (emacs-anki-elisp-study-answer db 100 :good)
    (let* ((decks (emacs-anki-elisp-db--col-json db "decks"))
           (deck (emacs-anki-elisp-db--by-id decks 2))
           (today (emacs-anki-elisp-db-today db))
           (entry (alist-get 'newToday deck)))
      ;; Card 100 is new, so it is the new tally that moves.
      (should (equal (append entry nil) (list today 1))))))

(provide 'emacs-anki-elisp-study-test)
;;; emacs-anki-elisp-study-test.el ends here
