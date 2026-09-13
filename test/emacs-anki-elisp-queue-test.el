;;; emacs-anki-elisp-queue-test.el --- Choosing the next card -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;; Spec:     docs/research/2026-09-14-study-queue-order.md
;;
;; The order was measured from Anki 26.8.1 on seeded collections rather than
;; read off the scheduler.  What is reproduced here is which cards are due,
;; that learning comes first, that reviews go oldest-first and new cards go in
;; position order, and that the daily limits hold.  The exact interleaving of
;; new cards among reviews is not Anki's; see the spec.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-queue-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-queue-test--root)))
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-queue)
(require 'emacs-anki-elisp-fixture)

(defun emacs-anki-elisp-queue-test--add (db id &rest options)
  "Insert card ID into DB with the queue columns in OPTIONS."
  (sqlite-execute
   (emacs-anki-elisp-db-handle db)
   "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,0,0,-1,?,?,?,0,2500,0,0,0,0,0,0,'{}')"
   (list id id (or (plist-get options :deck) 2)
         (or (plist-get options :type) 0)
         (or (plist-get options :queue) 0)
         (or (plist-get options :due) 0))))

(defmacro emacs-anki-elisp-queue-test--with (db &rest body)
  "Bind DB to an empty schema-11 collection whose day zero is 30 days ago."
  (declare (indent 1))
  `(let* ((path (emacs-anki-elisp-fixture-make 11))
          (,db (emacs-anki-elisp-db-open path)))
     (unwind-protect
         (progn
           (sqlite-execute (emacs-anki-elisp-db-handle ,db)
                           "update col set crt = ?"
                           (list (- (truncate (float-time)) (* 30 86400))))
           ,@body)
       (emacs-anki-elisp-db-close ,db)
       (when (file-exists-p path) (delete-file path)))))

(defun emacs-anki-elisp-queue-test--order (db &rest options)
  "Return the card ids DB offers, answering nothing, by removing each in turn."
  (let ((seen nil) (card t))
    (while (and card (< (length seen) 12))
      (setq card (apply #'emacs-anki-elisp-queue-next db options))
      (when card
        (push (plist-get card :card-id) seen)
        ;; Studying records the day's progress on the deck, and that is what
        ;; makes a daily allowance shrink.  Taking the card out of the queue
        ;; without recording it would let a limited deck go on offering cards
        ;; until it ran out of them.
        (let ((deck (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                         "select did from cards where id = ?"
                                         (list (plist-get card :card-id))))))
          (emacs-anki-elisp-queue-record-studied db deck (plist-get card :kind)))
        (sqlite-execute (emacs-anki-elisp-db-handle db)
                        "update cards set queue = -1 where id = ?"
                        (list (plist-get card :card-id)))))
    (nreverse seen)))

(ert-deftest emacs-anki-elisp-queue-test-a-learning-card-comes-first ()
  "A learning card that is due outranks both reviews and new cards.

Measured: with one of each due, Anki offered the learning card first."
  (emacs-anki-elisp-queue-test--with db
    (let ((today (emacs-anki-elisp-db-today db)))
      (emacs-anki-elisp-queue-test--add db 10 :type 0 :queue 0 :due 1)
      (emacs-anki-elisp-queue-test--add db 11 :type 2 :queue 2 :due today)
      (emacs-anki-elisp-queue-test--add db 12 :type 1 :queue 1
                                        :due (- (truncate (float-time)) 60)))
    (should (= (plist-get (emacs-anki-elisp-queue-next db) :card-id) 12))))

(ert-deftest emacs-anki-elisp-queue-test-a-learning-card-far-out-is-not-due ()
  "A learning card past the collapse window is not offered.

Measured: a learning card due an hour out was never presented, while the
rest of the collection was."
  (emacs-anki-elisp-queue-test--with db
    (emacs-anki-elisp-queue-test--add db 13 :type 1 :queue 1
                                      :due (+ (truncate (float-time)) 3600))
    (should (null (emacs-anki-elisp-queue-next db)))))

(ert-deftest emacs-anki-elisp-queue-test-reviews-come-oldest-first ()
  "Two due reviews are offered by due date ascending, not by id."
  (emacs-anki-elisp-queue-test--with db
    (let ((today (emacs-anki-elisp-db-today db)))
      ;; The older card is given the larger id, so id order would reverse it.
      (emacs-anki-elisp-queue-test--add db 20 :type 2 :queue 2 :due today)
      (emacs-anki-elisp-queue-test--add db 21 :type 2 :queue 2 :due (- today 5)))
    (should (equal (emacs-anki-elisp-queue-test--order db) '(21 20)))))

(ert-deftest emacs-anki-elisp-queue-test-new-cards-come-in-position-order ()
  "New cards are offered by their position, which is what `due' holds."
  (emacs-anki-elisp-queue-test--with db
    (emacs-anki-elisp-queue-test--add db 30 :type 0 :queue 0 :due 7)
    (emacs-anki-elisp-queue-test--add db 31 :type 0 :queue 0 :due 2)
    (should (equal (emacs-anki-elisp-queue-test--order db) '(31 30)))))

(ert-deftest emacs-anki-elisp-queue-test-a-review-not-due-yet-is-not-offered ()
  "A review due tomorrow is not part of today's queue."
  (emacs-anki-elisp-queue-test--with db
    (emacs-anki-elisp-queue-test--add db 40 :type 2 :queue 2
                                      :due (+ (emacs-anki-elisp-db-today db) 1))
    (should (null (emacs-anki-elisp-queue-next db)))))

(ert-deftest emacs-anki-elisp-queue-test-suspended-and-buried-are-never-offered ()
  "Negative queues are out of the study loop entirely."
  (emacs-anki-elisp-queue-test--with db
    (emacs-anki-elisp-queue-test--add db 50 :type 0 :queue -1 :due 1)
    (emacs-anki-elisp-queue-test--add db 51 :type 0 :queue -2 :due 2)
    (emacs-anki-elisp-queue-test--add db 52 :type 0 :queue -3 :due 3)
    (should (null (emacs-anki-elisp-queue-next db)))))

(ert-deftest emacs-anki-elisp-queue-test-the-daily-new-limit-holds ()
  "No more new cards are offered than the deck's configuration allows.

Studying past the limit is not a display difference: it schedules cards the
user asked not to see today, and every one of them comes back tomorrow."
  (emacs-anki-elisp-queue-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set dconf = ?"
                    (list "{\"1\":{\"id\":1,\"new\":{\"perDay\":2},\
\"rev\":{\"perDay\":200}}}"))
    (dolist (id '(60 61 62 63))
      (emacs-anki-elisp-queue-test--add db id :type 0 :queue 0 :due id))
    (should (= (length (emacs-anki-elisp-queue-test--order db)) 2))))

(ert-deftest emacs-anki-elisp-queue-test-what-was-studied-today-counts-against-it ()
  "The limit counts what the deck already did today, not only this session.

Schema 11 keeps that in the deck's own `newToday' as a day and a count, and
a limit that ignored it would reset every time Emacs was restarted."
  (emacs-anki-elisp-queue-test--with db
    (let ((today (emacs-anki-elisp-db-today db)))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update col set dconf = ?"
                      (list "{\"1\":{\"id\":1,\"new\":{\"perDay\":3},\
\"rev\":{\"perDay\":200}}}"))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update col set decks = ?"
                      (list (format "{\"2\":{\"id\":2,\"name\":\"JP::Core\",\
\"conf\":1,\"newToday\":[%d,2]}}" today)))
      (dolist (id '(70 71 72 73))
        (emacs-anki-elisp-queue-test--add db id :type 0 :queue 0 :due id))
      (should (= (length (emacs-anki-elisp-queue-test--order db)) 1)))))

(ert-deftest emacs-anki-elisp-queue-test-yesterdays-progress-does-not-count ()
  "A count recorded on an earlier day is spent, not carried forward."
  (emacs-anki-elisp-queue-test--with db
    (let ((today (emacs-anki-elisp-db-today db)))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update col set dconf = ?"
                      (list "{\"1\":{\"id\":1,\"new\":{\"perDay\":3},\
\"rev\":{\"perDay\":200}}}"))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update col set decks = ?"
                      (list (format "{\"2\":{\"id\":2,\"name\":\"JP::Core\",\
\"conf\":1,\"newToday\":[%d,3]}}" (- today 1))))
      (dolist (id '(80 81 82))
        (emacs-anki-elisp-queue-test--add db id :type 0 :queue 0 :due id))
      (should (= (length (emacs-anki-elisp-queue-test--order db)) 3)))))

(ert-deftest emacs-anki-elisp-queue-test-both-kinds-get-shown ()
  "With reviews and new cards both waiting, neither waits for the other.

Offering every review before any new card is what a queue that simply sorts
by kind does, and it means a user with a backlog never sees a new card."
  (emacs-anki-elisp-queue-test--with db
    (let ((today (emacs-anki-elisp-db-today db)))
      (dolist (id '(90 91 92 93))
        (emacs-anki-elisp-queue-test--add db id :type 2 :queue 2 :due (- today 1)))
      (dolist (id '(94 95))
        (emacs-anki-elisp-queue-test--add db id :type 0 :queue 0 :due id)))
    (let* ((order (emacs-anki-elisp-queue-test--order db))
           (position (cl-position 94 order)))
      (should (= (length order) 6))
      (should position)
      ;; Not last, and not first: spread through the reviews.
      (should (> position 0))
      (should (< position 5)))))

(ert-deftest emacs-anki-elisp-queue-test-another-deck-is-left-alone ()
  "Naming a deck studies that deck and the decks beneath it, and no others."
  (emacs-anki-elisp-queue-test--with db
    (emacs-anki-elisp-queue-test--add db 100 :deck 2 :type 0 :queue 0 :due 1)
    (emacs-anki-elisp-queue-test--add db 101 :deck 5 :type 0 :queue 0 :due 2)
    (should (equal (emacs-anki-elisp-queue-test--order db :deck-id 2) '(100)))))

(ert-deftest emacs-anki-elisp-queue-test-a-child-deck-is-studied-with-its-parent ()
  "Studying `JP' studies `JP::Core' too, as Anki's deck tree does."
  (emacs-anki-elisp-queue-test--with db
    (emacs-anki-elisp-queue-test--add db 110 :deck 2 :type 0 :queue 0 :due 1)
    (should (equal (emacs-anki-elisp-queue-test--order db :deck-id 3) '(110)))))

(ert-deftest emacs-anki-elisp-queue-test-an-empty-collection-offers-nothing ()
  "Nothing due is nil, not an error and not an empty card."
  (emacs-anki-elisp-queue-test--with db
    (should (null (emacs-anki-elisp-queue-next db)))))

(ert-deftest emacs-anki-elisp-queue-test-the-counts-come-with-the-card ()
  "The card carries what is left, because the frontend shows those numbers."
  (emacs-anki-elisp-queue-test--with db
    (let ((today (emacs-anki-elisp-db-today db)))
      (emacs-anki-elisp-queue-test--add db 120 :type 2 :queue 2 :due today)
      (emacs-anki-elisp-queue-test--add db 121 :type 0 :queue 0 :due 1)
      (emacs-anki-elisp-queue-test--add db 122 :type 1 :queue 1
                                        :due (- (truncate (float-time)) 5)))
    (let ((remaining (plist-get (emacs-anki-elisp-queue-next db) :remaining)))
      (should (= (plist-get remaining :new) 1))
      (should (= (plist-get remaining :learning) 1))
      (should (= (plist-get remaining :review) 1)))))

(provide 'emacs-anki-elisp-queue-test)
;;; emacs-anki-elisp-queue-test.el ends here
