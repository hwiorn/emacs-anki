;;; emacs-anki-elisp-sched-test.el --- Scheduling with FSRS -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;; Spec:     docs/research/2026-09-14-fsrs-in-anki-schema.md
;;
;; Scheduling is arithmetic; writing the result into an Anki collection is
;; where the mistakes live.  The shapes here were measured from Anki 26.8.1,
;; not inferred, and the test that matters most is the one about `due':
;; a learning card's due is epoch seconds and a review card's is a day number,
;; in the same column, decided by the queue.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-sched-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(add-to-list 'load-path (expand-file-name "lisp" emacs-anki-elisp-sched-test--root))
(add-to-list 'load-path (expand-file-name "lisp/vendor" emacs-anki-elisp-sched-test--root))
(add-to-list 'load-path (expand-file-name "test" emacs-anki-elisp-sched-test--root))
(require 'emacs-anki-elisp-sched)
(require 'emacs-anki-elisp-fixture)

;;; The memory state Anki keeps in cards.data

(ert-deftest emacs-anki-elisp-sched-test-reads-anki-memory-state ()
  "Stability, difficulty and last review come out of the card's data column.
Measured shape: {\"pos\":1,\"s\":8.2956,\"d\":1.0,\"dr\":0.9,\"decay\":0.154,
\"lrt\":1789315021}."
  (let ((state (emacs-anki-elisp-sched-memory-state
                "{\"pos\":1,\"s\":8.2956,\"d\":1.0,\"dr\":0.9,\"decay\":0.154,\"lrt\":1789315021}")))
    (should (< (abs (- (plist-get state :stability) 8.2956)) 0.0001))
    (should (< (abs (- (plist-get state :difficulty) 1.0)) 0.0001))
    (should (= (plist-get state :last-review) 1789315021))))

(ert-deftest emacs-anki-elisp-sched-test-a-new-card-has-no-memory-state ()
  "An empty data column means the card has never been answered.
Returning zeroes instead would start every new card as if it were already
known, which is the opposite of what it is."
  (dolist (data '("{}" "" nil))
    (let ((state (emacs-anki-elisp-sched-memory-state data)))
      (should-not (plist-get state :stability))
      (should-not (plist-get state :difficulty)))))

(ert-deftest emacs-anki-elisp-sched-test-writes-memory-state-in-ankis-shape ()
  "What goes back into the data column is the shape Anki reads.

And the keys it did not set are kept: `pos' is the card's original new-card
position, which nothing here knows how to recompute."
  (let* ((updated (emacs-anki-elisp-sched-store-memory-state
                   "{\"pos\":7,\"s\":1.0,\"d\":5.0,\"dr\":0.9,\"decay\":0.154,\"lrt\":1}"
                   '(:stability 12.5 :difficulty 3.25 :last-review 1789400000)))
         (parsed (json-parse-string updated :object-type 'alist)))
    (should (= (alist-get 'pos parsed) 7))
    (should (< (abs (- (alist-get 's parsed) 12.5)) 0.0001))
    (should (< (abs (- (alist-get 'd parsed) 3.25)) 0.0001))
    (should (= (alist-get 'lrt parsed) 1789400000))
    ;; The retention and decay the collection chose are not ours to drop.
    (should (< (abs (- (alist-get 'dr parsed) 0.9)) 0.0001))))

;;; Ratings

(ert-deftest emacs-anki-elisp-sched-test-buttons-are-one-based ()
  "The button numbers stored in the review log are 1 to 4.

Anki's Python enum is 0-based, which is a good way to be off by one in every
row: what lands in `revlog.ease' is 1 for Again through 4 for Easy, and this
project's own retention figures already read it that way."
  (should (= (emacs-anki-elisp-sched-ease :again) 1))
  (should (= (emacs-anki-elisp-sched-ease :hard) 2))
  (should (= (emacs-anki-elisp-sched-ease :good) 3))
  (should (= (emacs-anki-elisp-sched-ease :easy) 4))
  (should (eq (emacs-anki-elisp-sched-rating 1) :again))
  (should (eq (emacs-anki-elisp-sched-rating 4) :easy))
  (should-error (emacs-anki-elisp-sched-rating 9)))

;;; Due, which is the one that bites

(ert-deftest emacs-anki-elisp-sched-test-learning-due-is-seconds ()
  "A card still in learning is due at a wall-clock second."
  (let ((row (emacs-anki-elisp-sched-card-columns
              '(:state :learning :stability 1.0 :difficulty 5.0
                       :due-seconds 1789400000)
              :crt 1789000000)))
    (should (= (plist-get row :type) 1))
    (should (= (plist-get row :queue) 1))
    (should (= (plist-get row :due) 1789400000))
    (should (= (plist-get row :ivl) 0))))

(ert-deftest emacs-anki-elisp-sched-test-review-due-is-a-day-number ()
  "A card in review is due on a day counted from the collection's creation.

The same column, a different unit, decided by the queue.  Writing seconds
here puts the card thousands of years out; writing a day number in the
learning case makes it due in 1970."
  (let* ((crt 1789000000)
         (row (emacs-anki-elisp-sched-card-columns
               `(:state :review :stability 10.0 :difficulty 5.0
                        :due-seconds ,(+ crt (* 12 86400)))
               :crt crt)))
    (should (= (plist-get row :type) 2))
    (should (= (plist-get row :queue) 2))
    (should (= (plist-get row :due) 12))
    (should (= (plist-get row :ivl) 12))))

(ert-deftest emacs-anki-elisp-sched-test-relearning-is-its-own-type ()
  "A lapsed card is in relearning, which Anki numbers 3."
  (let ((row (emacs-anki-elisp-sched-card-columns
              '(:state :relearning :stability 1.0 :difficulty 8.0
                       :due-seconds 1789400000)
              :crt 1789000000)))
    (should (= (plist-get row :type) 3))
    (should (= (plist-get row :queue) 1))))

;;; The review log

(ert-deftest emacs-anki-elisp-sched-test-short-intervals-are-negative-seconds ()
  "An interval under a day is recorded as negative seconds, as Anki records it.
Storing 0 days instead would make every learning step look like a same-day
review with no gap, and the retention figures read that column."
  (should (= (emacs-anki-elisp-sched-revlog-interval 600) -600))
  (should (= (emacs-anki-elisp-sched-revlog-interval 86399) -86399))
  (should (= (emacs-anki-elisp-sched-revlog-interval 86400) 1))
  (should (= (emacs-anki-elisp-sched-revlog-interval (* 12 86400)) 12)))

(ert-deftest emacs-anki-elisp-sched-test-revlog-row-has-the-nine-values ()
  "A review-log row carries what the sync protocol's nine columns expect."
  (let ((row (emacs-anki-elisp-sched-revlog-row
              :card-id 42 :rating :good :taken-ms 3200
              :interval-seconds (* 3 86400) :last-interval-seconds 600
              :at-ms 1789400000000 :kind :review)))
    (should (= (length row) 9))
    (should (= (aref row 1) 42))                 ; cid
    (should (= (aref row 2) -1))                 ; usn: not yet synced
    (should (= (aref row 3) 3))                  ; ease
    (should (= (aref row 4) 3))                  ; ivl, days
    (should (= (aref row 5) -600))               ; lastIvl, seconds
    (should (= (aref row 7) 3200))               ; time taken
    (should (= (aref row 8) 1))))                ; type: review

;;; Applying FSRS to a card

(ert-deftest emacs-anki-elisp-sched-test-a-new-card-gets-its-first-schedule ()
  "Answering a card that has never been seen gives it a memory state.

FSRS has nothing to go on for a new card but the button pressed, so what it
produces is the initial stability and difficulty for that rating -- and both
have to end up in the card, or the next review starts from nothing again."
  (let ((result (emacs-anki-elisp-sched-answer
                 :memory-state (emacs-anki-elisp-sched-memory-state "{}")
                 :rating :good
                 :now 1789400000)))
    (should (plist-get result :stability))
    (should (plist-get result :difficulty))
    (should (> (plist-get result :stability) 0))
    (should (memq (plist-get result :state) '(:learning :review)))
    ;; Due is in the future, in seconds.
    (should (> (plist-get result :due-seconds) 1789400000))
    (should (= (plist-get result :last-review) 1789400000))))

(ert-deftest emacs-anki-elisp-sched-test-a-known-card-builds-on-what-it-knew ()
  "A card with memory state is scheduled from that state, not from scratch.

Two cards answered the same way, one with a long history of success and one
new, must not come out with the same interval -- that is the whole of what
FSRS is for."
  (let* ((fresh (emacs-anki-elisp-sched-answer
                 :memory-state (emacs-anki-elisp-sched-memory-state "{}")
                 :rating :good :now 1789400000))
         (known (emacs-anki-elisp-sched-answer
                 :memory-state '(:stability 60.0 :difficulty 3.0
                                            :last-review 1786000000)
                 :rating :good :now 1789400000)))
    (should (> (plist-get known :stability) (plist-get fresh :stability)))
    (should (> (plist-get known :due-seconds) (plist-get fresh :due-seconds)))))

(ert-deftest emacs-anki-elisp-sched-test-again-shortens-and-easy-lengthens ()
  "The button changes the answer in the direction it says.
A test that only checked a number came back would pass with the rating
ignored entirely."
  (let ((state '(:stability 20.0 :difficulty 5.0 :last-review 1786000000)))
    (let ((again (emacs-anki-elisp-sched-answer
                  :memory-state state :rating :again :now 1789400000))
          (good (emacs-anki-elisp-sched-answer
                 :memory-state state :rating :good :now 1789400000))
          (easy (emacs-anki-elisp-sched-answer
                 :memory-state state :rating :easy :now 1789400000)))
      (should (< (plist-get again :due-seconds) (plist-get good :due-seconds)))
      (should (< (plist-get good :due-seconds) (plist-get easy :due-seconds)))
      ;; And forgetting makes the card harder, not easier.
      (should (> (plist-get again :difficulty) (plist-get easy :difficulty))))))

(ert-deftest emacs-anki-elisp-sched-test-the-collections-parameters-are-used ()
  "Scheduling uses the retention the collection asked for, not a built-in one.

A user who set 0.95 wants shorter intervals than one who left it at 0.9, and
a scheduler that ignores the setting quietly gives them neither."
  (let* ((state '(:stability 20.0 :difficulty 5.0 :last-review 1786000000))
         (lax (emacs-anki-elisp-sched-answer
               :memory-state state :rating :good :now 1789400000
               :desired-retention 0.7))
         (strict (emacs-anki-elisp-sched-answer
                  :memory-state state :rating :good :now 1789400000
                  :desired-retention 0.97)))
    (should (> (plist-get lax :due-seconds) (plist-get strict :due-seconds)))))

(ert-deftest emacs-anki-elisp-sched-test-says-which-parameters-it-used ()
  "Which parameters were applied is answerable.
A review scheduled under the built-in defaults is not the same as one
scheduled under the user's own, and afterwards nothing else records which."
  (let* ((state '(:stability 5.0 :difficulty 5.0 :last-review 1786000000))
         ;; A valid set that is not the default one, so the flag and the
         ;; outcome can both be checked.  A test that only read the flag would
         ;; pass with the parameters accepted and then ignored.
         (with-own (emacs-anki-elisp-sched-answer
                    :memory-state state :rating :good :now 1789400000
                    :parameters fsrs-lower-bounds-parameters))
         (with-defaults (emacs-anki-elisp-sched-answer
                         :memory-state state :rating :good :now 1789400000)))
    (should (eq (plist-get with-own :parameters-from) 'collection))
    (should (eq (plist-get with-defaults :parameters-from) 'defaults))
    (should-not (equal (plist-get with-own :stability)
                       (plist-get with-defaults :stability)))))

(ert-deftest emacs-anki-elisp-sched-test-every-button-matches-anki ()
  "Each button schedules a first review exactly as Anki 26.8.1 does.

Measured on four fresh collections with FSRS enabled, one per button, reading
the stability and difficulty Anki stored in the card's data column.  Anki
rounds what it stores to four significant figures, which is why the
comparison is to four places and not to the bit.

The axis that makes this comparison possible is worth stating, because
getting it wrong makes a correct scheduler look one button out: Anki's
`build_answer' takes the rating 0-based -- 0 is Again, and 4 is rejected --
while `revlog.ease' stores 1 to 4.  Comparing against `build_answer(1)'
expecting Again lines every row up against its neighbour."
  (dolist (case '((:again 0.2120 6.4130 :learning)
                  (:hard 1.2931 5.1120 :learning)
                  (:good 2.3065 2.1180 :learning)
                  (:easy 8.2956 1.0000 :review)))
    (let ((out (emacs-anki-elisp-sched-answer
                :memory-state nil :rating (nth 0 case) :now 1789317122)))
      (should (< (abs (- (plist-get out :stability) (nth 1 case))) 0.0001))
      (should (< (abs (- (plist-get out :difficulty) (nth 2 case))) 0.001))
      (should (eq (plist-get out :state) (nth 3 case))))))

(ert-deftest emacs-anki-elisp-sched-test-the-review-carries-the-difficulty ()
  "`revlog.factor\=' holds the card\='s difficulty, rescaled as Anki rescales it.

Recorded as unmeasured when this file was written, so it was left at zero.
It is measurable: eight reviews across four ratings gave
round(100 * (10d - 1) / 9) every time, mapping difficulty 1 to 100 and 10 to
1100.  A zero there is a column Anki fills and this did not."
  (dolist (case '((1.0 . 100) (2.118 . 224) (5.112 . 557) (6.413 . 701)))
    (should (= (aref (emacs-anki-elisp-sched-revlog-row
                      :card-id 1 :rating :good :at-ms 0
                      :interval-seconds 600 :difficulty (car case))
                     6)
               (cdr case))))
  ;; A card with no difficulty to state leaves the column alone rather than
  ;; inventing the value difficulty 1 would have given.
  (should (= (aref (emacs-anki-elisp-sched-revlog-row
                    :card-id 1 :rating :good :at-ms 0 :interval-seconds 600)
                   6)
             0)))

(provide 'emacs-anki-elisp-sched-test)
;;; emacs-anki-elisp-sched-test.el ends here
