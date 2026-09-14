;;; emacs-anki-elisp-sched.el --- Scheduling with FSRS, stored Anki's way -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;; Spec:     docs/research/2026-09-14-fsrs-in-anki-schema.md
;;
;; Two halves, and only one of them is interesting.
;;
;; The scheduling is FSRS, and FSRS is `lisp/vendor/fsrs.el' -- the reference
;; implementation, MIT licensed, needing nothing but Emacs 25.  Nothing here
;; reimplements it.
;;
;; The other half is turning its answer into the columns an Anki collection
;; expects, and that is where a mistake costs somebody their study record.
;; The shapes below were measured from Anki 26.8.1 rather than inferred:
;;
;;   * memory state lives in `cards.data' as {pos,s,d,dr,decay,lrt}
;;   * `cards.due' is epoch seconds for a learning card and a day number for a
;;     review card -- one column, two units, decided by the queue
;;   * `revlog.ease' is 1 to 4 even though Anki's own Python enum is 0-based
;;   * `revlog.ivl' under a day is written as negative seconds
;;
;; This file writes no SQL.  It answers "what should the columns say", and
;; `emacs-anki-elisp-study.el' puts them there.

;;; Code:

(require 'cl-lib)
(require 'json)

;; FSRS ships in `lisp/vendor', and this file is loadable without the
;; frontend that puts that directory on the load path.  A backend that cannot
;; be required on its own is a backend nothing but the frontend can test.
(let* ((base (file-name-directory (or load-file-name buffer-file-name)))
       (vendor (and base (expand-file-name "vendor" base))))
  (when (and vendor (file-directory-p vendor))
    (add-to-list 'load-path vendor)))
(require 'fsrs)

(defconst emacs-anki-elisp-sched--ratings
  '((:again . 1) (:hard . 2) (:good . 3) (:easy . 4))
  "The button pressed, and the number Anki stores for it.

One-based, which Anki's Python enum is not: there `AGAIN' is 0.  What lands
in `revlog.ease' is the one-based number, and this project's own retention
figures already read that column expecting it.")

(defconst emacs-anki-elisp-sched--card-types
  '((:learning . 1) (:review . 2) (:relearning . 3))
  "FSRS's card state, and the number `cards.type' uses for it.
Anki's zero, new, has no FSRS state at all -- a card becomes one of these the
first time it is answered.")

(defun emacs-anki-elisp-sched-ease (rating)
  "Return the number Anki stores for RATING."
  (or (alist-get rating emacs-anki-elisp-sched--ratings)
      (error "Not a rating: %S" rating)))

(defun emacs-anki-elisp-sched-rating (ease)
  "Return the rating EASE stands for."
  (or (car (rassq ease emacs-anki-elisp-sched--ratings))
      (error "Not a button number: %S.  Anki stores 1 to 4" ease)))

;;; The memory state Anki keeps in cards.data

(defun emacs-anki-elisp-sched-memory-state (data)
  "Return the FSRS state stored in DATA, the text of a card's data column.

A card that has never been answered has `{}' there, and answers nil for
stability and difficulty rather than zero: zero is a card the scheduler knows
something about, and this is one it knows nothing about."
  (let ((parsed (and data (not (string-empty-p data))
                     (condition-case nil
                         (json-parse-string data :object-type 'alist)
                       (error nil)))))
    (list :stability (alist-get 's parsed)
          :difficulty (alist-get 'd parsed)
          :last-review (alist-get 'lrt parsed)
          :desired-retention (alist-get 'dr parsed)
          :decay (alist-get 'decay parsed))))

(defun emacs-anki-elisp-sched-store-memory-state (data state)
  "Return DATA with STATE's stability, difficulty and review time written into it.

Every other key is kept.  `pos' is the card's position from when it was new
and nothing here could recompute it; `dr' and `decay' are the collection's
choices, not this scheduler's to discard."
  (let* ((parsed (or (and data (not (string-empty-p data))
                          (condition-case nil
                              (json-parse-string data :object-type 'alist)
                            (error nil)))
                     nil))
         (updated (copy-sequence parsed)))
    (dolist (pair `((s . ,(plist-get state :stability))
                    (d . ,(plist-get state :difficulty))
                    (lrt . ,(plist-get state :last-review))))
      (when (cdr pair)
        (setq updated (assq-delete-all (car pair) updated))
        (setq updated (append updated (list pair)))))
    (json-serialize updated :null-object :null :false-object :false)))

;;; The card columns

(defun emacs-anki-elisp-sched--day-number (seconds crt)
  "Return the collection day number SECONDS falls on, counting from CRT."
  (floor (- seconds crt) 86400))

(defun emacs-anki-elisp-sched-card-columns (state &rest options)
  "Return the card columns STATE implies, as a plist.

STATE carries `:state', `:stability', `:difficulty' and `:due-seconds'.
OPTIONS carries `:crt', the collection's creation second.

The `:due' returned is in the unit its queue requires: seconds while the card
is still in learning or relearning, and a day number once it is in review.
The same column, two units.  Seconds written where a day number belongs puts
the card thousands of years out; a day number written where seconds belong
makes it due in 1970."
  (let* ((crt (or (plist-get options :crt) 0))
         (fsrs-state (plist-get state :state))
         (type (or (alist-get fsrs-state emacs-anki-elisp-sched--card-types)
                   (error "Not a card state: %S" fsrs-state)))
         (due-seconds (plist-get state :due-seconds))
         (reviewing (eq fsrs-state :review)))
    (list :type type
          ;; Learning and relearning share queue 1; only review has its own.
          :queue (if reviewing 2 1)
          :due (if reviewing
                   (emacs-anki-elisp-sched--day-number due-seconds crt)
                 due-seconds)
          ;; `ivl' is days, and a card not yet in review has no interval in
          ;; days to state.
          :ivl (if reviewing
                   (emacs-anki-elisp-sched--day-number due-seconds crt)
                 0))))

;;; The review log

(defun emacs-anki-elisp-sched-revlog-interval (seconds)
  "Return SECONDS as the review log records an interval.

Days when it is a day or more, and negative seconds when it is less.  Writing
0 for a ten-minute step instead would make every learning step look like a
same-day review with no gap, and the retention figures read this column."
  (if (>= seconds 86400)
      (floor seconds 86400)
    (- seconds)))

(defconst emacs-anki-elisp-sched--revlog-kinds
  '((:learn . 0) (:review . 1) (:relearn . 2) (:cram . 3) (:resched . 4))
  "What kind of review a row records, and Anki's number for it.")

(defun emacs-anki-elisp-sched-ease-factor (difficulty)
  "Return what `revlog.factor\=' holds for a card of DIFFICULTY.

Anki keeps an ease factor in that column for its own scheduler.  Under FSRS
it keeps the difficulty there instead, rescaled so that 1 reads as 100 and 10
as 1100 -- measured across eight reviews and four ratings, exact every time.

Nil when the card has no difficulty to state, and then the column is left at
zero rather than filled with what difficulty 1 would have given."
  (if (numberp difficulty)
      (round (/ (* 100.0 (- (* 10 difficulty) 1)) 9))
    0))

(defun emacs-anki-elisp-sched-revlog-row (&rest options)
  "Return a review-log row as the nine values the sync protocol carries.

OPTIONS: `:card-id', `:rating', `:taken-ms', `:interval-seconds',
`:last-interval-seconds', `:at-ms', `:kind' and `:difficulty'.

The row's own id is its time in milliseconds, which is what Anki uses and
what makes two reviews of the same card distinguishable.  Its update number
is -1: written here, not yet sent to any server."
  (let ((at (plist-get options :at-ms)))
    (vector at
            (plist-get options :card-id)
            -1
            (emacs-anki-elisp-sched-ease (plist-get options :rating))
            (emacs-anki-elisp-sched-revlog-interval
             (plist-get options :interval-seconds))
            (emacs-anki-elisp-sched-revlog-interval
             (or (plist-get options :last-interval-seconds) 0))
            (emacs-anki-elisp-sched-ease-factor (plist-get options :difficulty))
            (or (plist-get options :taken-ms) 0)
            (or (alist-get (plist-get options :kind)
                           emacs-anki-elisp-sched--revlog-kinds)
                0))))

;;; Applying FSRS

(defun emacs-anki-elisp-sched--timestamp (seconds)
  "Return SECONDS as the ISO 8601 UTC string FSRS works in."
  (format-time-string "%Y-%m-%dT%H:%M:%SZ" seconds t))

(defun emacs-anki-elisp-sched--seconds (timestamp)
  "Return TIMESTAMP, an ISO 8601 UTC string, as epoch seconds."
  (floor (float-time (date-to-time timestamp))))

(defun emacs-anki-elisp-sched-answer (&rest options)
  "Schedule a card that was just answered.  Return what the answer implies.

OPTIONS:
  `:memory-state'       what the card knew, as read from its data column
  `:rating'             the button pressed
  `:now'                the second the answer happened
  `:desired-retention'  the collection's setting, when it has one
  `:parameters'         the collection's FSRS parameters, when it has them

The answer is a plist carrying `:state', `:stability', `:difficulty',
`:due-seconds', `:last-review' and `:parameters-from'.

`:parameters-from' is `collection' or `defaults'.  A review scheduled under
the built-in parameters is not the same as one scheduled under the user's
own, and once the card is written nothing else records which was used."
  (let* ((memory (plist-get options :memory-state))
         (rating (plist-get options :rating))
         (now (or (plist-get options :now) (floor (float-time))))
         (parameters (plist-get options :parameters))
         (retention (or (plist-get options :desired-retention)
                        (plist-get memory :desired-retention)))
         (scheduler (apply #'fsrs-make-scheduler
                           (append (when parameters (list :parameters parameters))
                                   (when retention (list :desired-retention retention))
                                   ;; Fuzzing spreads reviews out by a random
                                   ;; few percent.  Off here: a scheduler
                                   ;; whose answer changes between identical
                                   ;; runs cannot be tested against Anki's,
                                   ;; and the spreading is a nicety.
                                   (list :enable-fuzzing-p nil))))
         (card (fsrs-make-card))
         (stability (plist-get memory :stability))
         (difficulty (plist-get memory :difficulty)))
    ;; A card that has been answered before starts from what it knew.  One
    ;; that has not keeps the fresh card FSRS just made, which is the whole
    ;; difference between a review and a first sight.
    (when (and stability difficulty)
      (setf (fsrs-card-stability card) (float stability)
            (fsrs-card-difficulty card) (float difficulty)
            (fsrs-card-state card) :review)
      (when (plist-get memory :last-review)
        (setf (fsrs-card-last-review card)
              (emacs-anki-elisp-sched--timestamp (plist-get memory :last-review)))))
    (let ((reviewed (car (fsrs-scheduler-review-card
                          scheduler card rating
                          (emacs-anki-elisp-sched--timestamp now)))))
      (list :state (fsrs-card-state reviewed)
            :stability (fsrs-card-stability reviewed)
            :difficulty (fsrs-card-difficulty reviewed)
            :due-seconds (emacs-anki-elisp-sched--seconds (fsrs-card-due reviewed))
            :last-review now
            :parameters-from (if parameters 'collection 'defaults)))))

(provide 'emacs-anki-elisp-sched)
;;; emacs-anki-elisp-sched.el ends here
