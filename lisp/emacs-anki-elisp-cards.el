;;; emacs-anki-elisp-cards.el --- Moving cards in time, written to the collection -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-25-elisp-ir-cards.allium
;;
;; Three changes to a card's schedule that have nothing to do with answering
;; it: give it a due date, suspend it, and unsuspend it.  Incremental reading
;; makes all three constantly -- grading an article is a due date, finishing
;; one is a suspension -- and the pure Emacs backend served none of them.
;;
;; The columns written are Anki 26.8.1's, measured by
;; scripts/measure-ir-card-columns.py and not inferred: which of a card's
;; columns a due date changes and which it leaves, the review-log row it
;; writes, and the queue a card returns to when it is unsuspended.  Each
;; writes the card and the collection's modification time together, or
;; neither.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'emacs-anki-elisp-db)

(defconst emacs-anki-elisp-cards--unsent -1
  "Update number marking a row as changed here and not yet sent to a server.
A card left carrying a server's number is one the next sync skips, so the
change would never leave this machine.")

(defconst emacs-anki-elisp-cards--default-ease 2500
  "The ease a card takes when its deck's options name none, in permille.")

(defconst emacs-anki-elisp-cards--learning-clock-floor 1000000000
  "A learning card's due above this is a time in seconds, below it a day number.
Anki tells the two apart by size, which is why a card relearning by the day
and one learning by the minute can share a type.")

(defconst emacs-anki-elisp-cards--queue-suspended -1
  "The queue of a suspended card.")

(defconst emacs-anki-elisp-cards--days-limit 4294967295
  "The most days a due date can name: Anki reads each number as 32 bits unsigned.")

(defconst emacs-anki-elisp-cards--i32-max 2147483647
  "The largest signed 32-bit number.
A card's due is stored as one and a review log's interval cannot exceed it.")

(defun emacs-anki-elisp-cards--wrap-i32 (number)
  "Return NUMBER wrapped to a signed 32-bit number, as Anki's own sum is."
  (let ((span (* 2 (1+ emacs-anki-elisp-cards--i32-max))))
    (- (mod (+ number (1+ emacs-anki-elisp-cards--i32-max)) span)
       (1+ emacs-anki-elisp-cards--i32-max))))

(defun emacs-anki-elisp-cards-parse-days (days)
  "Return DAYS, a due-date request, as (LOW HIGH RESET).

DAYS is `N', `N-M', or either followed by `!', as Anki's \"Set due date\"
takes it, in a string or a number.  LOW and HIGH are the earliest and latest
day from today, in either order as written; RESET is non-nil for `!', which
resets a review card's interval to the days chosen as well.

Anki's grammar is exact, measured: no white space anywhere, no sign, only the
digits 0-9, and each number at most 2^32-1.  Refused by name when it is
anything else: `user-error', carrying the text as given.  A due date read
loosely would put a card somewhere the user did not ask for.  (The bridge
strips the text before Anki sees it, and so does the `cards_set_due_date'
handler; this function takes the text as it is.)"
  (let ((text (format "%s" (or days ""))))
    (when (string-empty-p text)
      (user-error "days is required"))
    (unless (string-match "\\`\\([0-9]+\\)\\(?:-\\([0-9]+\\)\\)?\\(!\\)?\\'" text)
      (user-error "Not a due date: %S; expected N, N-M, or either followed by !" text))
    (let* ((first (string-to-number (match-string 1 text)))
           (second (if (match-string 2 text)
                       (string-to-number (match-string 2 text))
                     first)))
      (when (> (max first second) emacs-anki-elisp-cards--days-limit)
        (user-error "Not a due date: %S; a number may not pass %d"
                    text emacs-anki-elisp-cards--days-limit))
      (list (min first second) (max first second) (and (match-string 3 text) t)))))

(defun emacs-anki-elisp-cards--initial-ease (db deck-id)
  "Return the ease DECK-ID's options give a card that has none, in DB.
Schema 11 keeps the deck's options as JSON in the `col' row, keyed by the
group the deck names in its `conf' field."
  (let* ((deck (emacs-anki-elisp-db-deck db deck-id))
         (group (or (alist-get 'conf deck) 1))
         (config (emacs-anki-elisp-db--by-id
                  (emacs-anki-elisp-db--col-json db "dconf") group))
         (factor (alist-get 'initialFactor (alist-get 'new config))))
    (if (and (integerp factor) (> factor 0))
        factor
      emacs-anki-elisp-cards--default-ease)))

(defun emacs-anki-elisp-cards--remember-position (data position)
  "Return DATA, a card's data column, recording POSITION as its new-card position.

Anki remembers where a new card stood when it stops being new, so that
forgetting it can put it back.  Measured, it records the position again
whatever the card already recorded: the new one replaces the old.  Every other
key stays where it was and `pos' is written first, which is the order Anki
writes the column in.  DATA that is not a JSON object is replaced by one that
holds only the position, as Anki replaces it.  (Anki also drops a key it has no
use for; a key of that kind is kept here, since only a hand-written column has
one.)"
  (let ((parsed (unless (or (null data) (string-empty-p data))
                  (condition-case nil
                      (json-parse-string data :object-type 'alist)
                    (error nil)))))
    (json-serialize (cons (cons 'pos position)
                          (and (listp parsed) (assq-delete-all 'pos (copy-sequence parsed))))
                    :null-object :null :false-object :false)))

(defun emacs-anki-elisp-cards--set-due-date-of (db card-id low high reset today now next-id)
  "Give CARD-ID in DB a due date between LOW and HIGH days from TODAY.
RESET is as for `emacs-anki-elisp-cards-parse-days'; NOW is the second the
change happens; NEXT-ID answers the id of the review-log row, as
`emacs-anki-elisp-db-id-allocator' makes it.  A card DB does not hold is
skipped, as Anki skips it.

The card becomes a review card, whatever it was.  Its interval is the days
chosen, but only when RESET is set or it was not already a review card: a
review card keeps what it has learned and moves only its date.  An ease it
already has is kept; one it lacks comes from its deck."
  (when-let* ((row (car (sqlite-select
                         (emacs-anki-elisp-db-handle db)
                         "select did, type, due, ivl, factor, odid, odue, data \
from cards where id = ?"
                         (list card-id)))))
    (pcase-let* ((`(,did ,type ,due ,ivl ,factor ,odid ,odue ,data) row)
                 (days (+ low (random (1+ (- high low)))))
                 ;; A card in a filtered deck is taken out of it first.
                 (home (if (/= odid 0) odid did))
                 (kept-ivl (if (or reset (not (memq type '(2 3)))) days ivl))
                 (new-ivl (max kept-ivl 1))
                 (new-factor (if (> factor 0)
                                 factor
                               (emacs-anki-elisp-cards--initial-ease db home)))
                 (handle (emacs-anki-elisp-db-handle db)))
      (sqlite-execute
       handle
       "update cards set did = ?, type = 2, queue = 2, due = ?, ivl = ?, \
factor = ?, odue = ?, odid = 0, mod = ?, usn = ?, data = ? where id = ?"
       (list home (emacs-anki-elisp-cards--wrap-i32 (+ today days)) new-ivl new-factor
             (if (/= odid 0) 0 odue)
             now emacs-anki-elisp-cards--unsent
             ;; A card held in a filtered deck stood at its original due.
             (if (= type 0)
                 (emacs-anki-elisp-cards--remember-position
                  data (if (/= odid 0) odue due))
               data)
             card-id))
      ;; Anki logs a manual reschedule as a review with no answer: ease 0, no
      ;; time taken, and the interval before and after, each at most 2^31-1.
      (sqlite-execute
       handle
       "insert into revlog (id, cid, usn, ease, ivl, lastIvl, factor, time, type) \
values (?, ?, ?, 0, ?, ?, ?, 0, 4)"
       (list (funcall next-id)
             card-id emacs-anki-elisp-cards--unsent
             (min new-ivl emacs-anki-elisp-cards--i32-max)
             (min ivl emacs-anki-elisp-cards--i32-max)
             new-factor)))))

(defun emacs-anki-elisp-cards-set-due-date (db card-ids days &optional now)
  "Give each of CARD-IDS in DB a due date of DAYS, a request Anki's way.

See `emacs-anki-elisp-cards-parse-days' for what DAYS may be.  NOW is the
second the change happens, the current one by default.  The whole call is one
transaction: a request that fails part way leaves no card moved.  DAYS is
read before anything is written, so a request that cannot be understood
changes nothing."
  (pcase-let ((`(,low ,high ,reset) (emacs-anki-elisp-cards-parse-days days))
              (now (or now (floor (float-time))))
              (today (emacs-anki-elisp-db-today db)))
    (let ((next-id (emacs-anki-elisp-db-id-allocator db "revlog" (* 1000 now))))
      (emacs-anki-elisp-db-transaction
       db
       (lambda ()
         (dolist (card-id card-ids)
           (emacs-anki-elisp-cards--set-due-date-of
            db card-id low high reset today now next-id))
         (emacs-anki-elisp-db-touch db))))))

(defun emacs-anki-elisp-cards-suspend (db card-ids &optional now)
  "Suspend each of CARD-IDS in DB, and return how many that changed.

A card already suspended is left exactly as it is, modification time
included, and is not counted: Anki does not touch it either.  A buried card
is suspended like any other.  NOW is the second the change happens."
  (let ((now (or now (floor (float-time))))
        (changed 0))
    (emacs-anki-elisp-db-transaction
     db
     (lambda ()
       (dolist (card-id card-ids)
         ;; `sqlite-execute' answers how many rows the statement changed.
         (cl-incf changed
                  (sqlite-execute (emacs-anki-elisp-db-handle db)
                                  "update cards set queue = ?, mod = ?, usn = ? \
where id = ? and queue != ?"
                                  (list emacs-anki-elisp-cards--queue-suspended now
                                        emacs-anki-elisp-cards--unsent card-id
                                        emacs-anki-elisp-cards--queue-suspended))))
       (when (> changed 0)
         (emacs-anki-elisp-db-touch db))))
    changed))

(defun emacs-anki-elisp-cards--restored-queue (type due)
  "Return the queue a card of TYPE and DUE belongs in once it is unsuspended."
  (pcase type
    (0 0)
    (2 2)
    (_ (if (> due emacs-anki-elisp-cards--learning-clock-floor) 1 3))))

(defun emacs-anki-elisp-cards-unsuspend (db card-ids &optional now)
  "Unsuspend each of CARD-IDS in DB, returning each to the queue its type implies.

Anki's unsuspend puts back every card taken out of its queue, buried ones
(queues -2 and -3) as well as suspended ones (-1).  A card that is in none of
those is left exactly as it is.  NOW is the second the change happens."
  (let ((now (or now (floor (float-time))))
        (changed 0))
    (emacs-anki-elisp-db-transaction
     db
     (lambda ()
       (dolist (card-id card-ids)
         (when-let* ((row (car (sqlite-select
                                (emacs-anki-elisp-db-handle db)
                                "select type, due from cards \
where id = ? and queue < 0"
                                (list card-id)))))
           (sqlite-execute (emacs-anki-elisp-db-handle db)
                           "update cards set queue = ?, mod = ?, usn = ? where id = ?"
                           (list (emacs-anki-elisp-cards--restored-queue
                                  (nth 0 row) (nth 1 row))
                                 now emacs-anki-elisp-cards--unsent card-id))
           (cl-incf changed)))
       (when (> changed 0)
         (emacs-anki-elisp-db-touch db))))
    changed))

(provide 'emacs-anki-elisp-cards)
;;; emacs-anki-elisp-cards.el ends here
