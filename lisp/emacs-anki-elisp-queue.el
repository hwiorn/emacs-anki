;;; emacs-anki-elisp-queue.el --- Which card comes next -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;; Spec:     docs/research/2026-09-14-study-queue-order.md
;;
;; Measured from Anki 26.8.1 on seeded collections:
;;
;;   * a learning card that is due is offered before anything else;
;;   * a learning card further out than the collapse window is not offered at
;;     all, not even when nothing else is left;
;;   * reviews go oldest due date first, new cards go in position order;
;;   * new cards are spread through the reviews rather than queued behind
;;     them, so a user with a backlog still sees new material.
;;
;; The one thing deliberately not reproduced is Anki's exact interleaving.
;; Anki builds its whole queue when the session opens, and its stride cannot
;; be recovered from the cards that remain -- measured sequences for the same
;; remaining counts differ depending on what the session started with.  This
;; spreads them evenly over what is left instead.  Which cards are studied,
;; and how they are scheduled, are the same; the order within a session is
;; not always identical.
;;
;; Daily limits are honoured, and that is not cosmetic: studying past the
;; limit schedules cards the user asked not to see today.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'emacs-anki-elisp-db)

(defun emacs-anki-elisp-queue--deck-ids (db deck-id)
  "Return DECK-ID and every deck beneath it in DB, or all decks when nil.

Anki studies a deck together with its children -- `JP' includes `JP::Core' --
and a queue that took the named deck alone would report nothing due for a
parent whose children were full."
  (let ((decks (emacs-anki-elisp-db-decks db)))
    (if (null deck-id)
        (mapcar (lambda (entry) (string-to-number (symbol-name (car entry)))) decks)
      (let* ((deck (emacs-anki-elisp-db--by-id decks deck-id))
             (name (alist-get 'name deck))
             (prefix (and name (concat name "::"))))
        (if (null name)
            (list deck-id)
          (let (ids)
            (dolist (entry decks (nreverse ids))
              (let ((other (alist-get 'name (cdr entry))))
                (when (and other
                           (or (string= other name)
                               (string-prefix-p prefix other)))
                  (push (string-to-number (symbol-name (car entry))) ids))))))))))

(defun emacs-anki-elisp-queue--placeholders (ids)
  "Return a SQL placeholder list as long as IDS."
  (mapconcat (lambda (_) "?") ids ","))

(defun emacs-anki-elisp-queue--config (db deck-id)
  "Return the deck configuration DECK-ID uses in DB."
  (let* ((deck (emacs-anki-elisp-db-deck db deck-id))
         (group (or (alist-get 'conf deck) 1)))
    (emacs-anki-elisp-db--by-id (emacs-anki-elisp-db--col-json db "dconf") group)))

(defun emacs-anki-elisp-queue--done-today (db deck-id key today)
  "Return how many cards DECK-ID has already done today in DB under KEY.

Schema 11 keeps this in the deck as a day and a count.  A count recorded on
an earlier day is spent: it says nothing about today's allowance."
  (let* ((deck (emacs-anki-elisp-db-deck db deck-id))
         (entry (alist-get key deck)))
    (if (and (consp entry) (= (length entry) 2) (equal (nth 0 entry) today))
        (nth 1 entry)
      0)))

(defun emacs-anki-elisp-queue--allowance (db deck-id today kind)
  "Return how many more KIND cards DB allows DECK-ID today.

KIND is `new' or `review'.  The allowance is the deck's configured limit less
what that deck has already done, and a deck whose configuration names no
limit is not limited.

Per deck, not summed across the tree: a limit of twenty spread over five
decks is a hundred cards if the totals are added, which is not what anybody
who set twenty asked for."
  (let* ((config (emacs-anki-elisp-queue--config db deck-id))
         (section (alist-get (if (eq kind 'new) 'new 'rev) config))
         (limit (and section (alist-get 'perDay section)))
         (done (emacs-anki-elisp-queue--done-today
                db deck-id (if (eq kind 'new) 'newToday 'revToday) today)))
    (if (numberp limit) (max 0 (- limit done)) most-positive-fixnum)))

(defun emacs-anki-elisp-queue--allowed-ids (db deck-ids today kind)
  "Return the DECK-IDS in DB that may still show a KIND card today."
  (let (allowed)
    (dolist (deck-id deck-ids (nreverse allowed))
      (when (> (emacs-anki-elisp-queue--allowance db deck-id today kind) 0)
        (push deck-id allowed)))))

(defun emacs-anki-elisp-queue-record-studied (db deck-id kind)
  "Record in DB that DECK-ID studied one KIND card today.

KIND is `new', `review' or `learning'.  Schema 11 keeps the tally in the deck
itself, and it is what makes a daily limit a limit: without it the allowance
is recomputed from the same stale count on every call and the deck goes on
offering new cards until it runs out of them.

It is also what Anki reads, so a day studied in Emacs is a day Anki agrees
has been studied."
  (let* ((today (emacs-anki-elisp-db-today db))
         (key (cond ((eq kind 'new) 'newToday)
                    ((eq kind 'review) 'revToday)
                    (t 'lrnToday)))
         (decks (emacs-anki-elisp-db--col-json db "decks" 'array))
         (deck (emacs-anki-elisp-db--by-id decks deck-id)))
    (when deck
      (let* ((entry (alist-get key deck))
             (done (if (and (vectorp entry) (= (length entry) 2)
                            (equal (aref entry 0) today))
                       (aref entry 1)
                     0))
             (updated (cons (cons key (vector today (1+ done)))
                            (assq-delete-all key (copy-sequence deck))))
             (key-symbol (intern (number-to-string deck-id)))
             (rest (assq-delete-all key-symbol (copy-sequence decks))))
        (sqlite-execute
         (emacs-anki-elisp-db-handle db)
         "update col set decks = ?"
         (list (json-serialize (cons (cons key-symbol updated) rest)
                               :null-object :null :false-object :false)))))))

(defun emacs-anki-elisp-queue--select (db sql ids extra limit)
  "Run SQL over IDS with EXTRA bound after them, returning at most LIMIT rows."
  (when (and ids (> limit 0))
    (sqlite-select (emacs-anki-elisp-db-handle db)
                   (format sql (emacs-anki-elisp-queue--placeholders ids))
                   (append ids extra (list (min limit 1000))))))

(defun emacs-anki-elisp-queue--learning (db ids cutoff today)
  "Return the learning cards in DB among IDS that are due, soonest first."
  (emacs-anki-elisp-queue--select
   db "select id from cards where did in (%s) \
and ((queue in (1, 4) and due < ?) or (queue = 3 and due <= ?)) \
order by due, id limit ?"
   ids (list cutoff today) 1))

(defun emacs-anki-elisp-queue--reviews (db ids today limit)
  "Return up to LIMIT review cards in DB among IDS that are due, oldest first."
  (emacs-anki-elisp-queue--select
   db "select id from cards where did in (%s) and queue = 2 and due <= ? \
order by due, id limit ?"
   ids (list today) limit))

(defun emacs-anki-elisp-queue--new (db ids limit)
  "Return up to LIMIT new cards in DB among IDS, in position order."
  (emacs-anki-elisp-queue--select
   db "select id from cards where did in (%s) and queue = 0 \
order by due, id limit ?"
   ids nil limit))

(defun emacs-anki-elisp-queue--count (db sql ids extra)
  "Return the count SQL reports over IDS in DB, with EXTRA bound after them."
  (if (null ids)
      0
    (or (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                             (format sql (emacs-anki-elisp-queue--placeholders ids))
                             (append ids extra)))
        0)))

(defun emacs-anki-elisp-queue-remaining (db &rest options)
  "Return what is left to study in DB today, as a plist.

OPTIONS carries `:deck-id'.  The plist has `:new', `:learning' and `:review',
each already capped by the daily limits, which is what makes them the numbers
worth showing: an uncapped count promises a session the limits will not
allow."
  (let* ((deck-id (plist-get options :deck-id))
         (ids (emacs-anki-elisp-queue--deck-ids db deck-id))
         (today (emacs-anki-elisp-db-today db))
         (cutoff (emacs-anki-elisp-db-learn-cutoff db)))
    ;; Counted deck by deck and then added, because the cap belongs to each
    ;; deck: a tree holding four new cards in a deck allowed two contributes
    ;; two, not four and not the whole tree's allowance.
    (let ((new 0) (review 0))
      (dolist (deck-id ids)
        (setq new (+ new (min (emacs-anki-elisp-queue--count
                               db "select count(*) from cards \
where did in (%s) and queue = 0"
                               (list deck-id) nil)
                              (emacs-anki-elisp-queue--allowance
                               db deck-id today 'new))))
        (setq review (+ review (min (emacs-anki-elisp-queue--count
                                     db "select count(*) from cards \
where did in (%s) and queue = 2 and due <= ?"
                                     (list deck-id) (list today))
                                    (emacs-anki-elisp-queue--allowance
                                     db deck-id today 'review)))))
      (list :new new
            :learning (emacs-anki-elisp-queue--count
                       db "select count(*) from cards where did in (%s) \
and ((queue in (1, 4) and due < ?) or (queue = 3 and due <= ?))"
                       ids (list cutoff today))
            :review review))))

(defun emacs-anki-elisp-queue-next (db &rest options)
  "Return the card DB offers next, or nil when nothing is due.

OPTIONS carries `:deck-id'.  The answer is a plist of `:card-id', `:kind' --
`learning', `review' or `new' -- and `:remaining', the counts a session
display needs, so that choosing a card and reporting the state of the queue
are one query pass rather than two that can disagree."
  (let* ((deck-id (plist-get options :deck-id))
         (ids (emacs-anki-elisp-queue--deck-ids db deck-id))
         (today (emacs-anki-elisp-db-today db))
         (cutoff (emacs-anki-elisp-db-learn-cutoff db))
         (remaining (apply #'emacs-anki-elisp-queue-remaining db options))
         (learning (emacs-anki-elisp-queue--learning db ids cutoff today)))
    (cond
     (learning (list :card-id (caar learning) :kind 'learning :remaining remaining))
     (t
      (let* ((reviews-left (plist-get remaining :review))
             (new-left (plist-get remaining :new))
             ;; Spread the new cards through the reviews.  With more reviews
             ;; than new cards a new one comes after every `stride' reviews;
             ;; with more new than reviews the reviews are the ones spread.
             ;; New when new cards outnumber the reviews left, review
             ;; otherwise.  Measured: Anki opened with a review in every
             ;; seeded collection except the one holding more new cards than
             ;; reviews, where it opened with a new card.
             (take-new
              (cond
               ((zerop new-left) nil)
               ((zerop reviews-left) t)
               (t (> new-left reviews-left))))
             (new-ids (emacs-anki-elisp-queue--allowed-ids db ids today 'new))
             (review-ids (emacs-anki-elisp-queue--allowed-ids db ids today 'review)))
        (let ((row (if take-new
                       (emacs-anki-elisp-queue--new db new-ids 1)
                     (emacs-anki-elisp-queue--reviews db review-ids today 1))))
          ;; A limit can leave one kind countable but not drawable; fall back
          ;; rather than report nothing due while cards are waiting.
          (unless row
            (setq take-new (not take-new))
            (setq row (if take-new
                          (emacs-anki-elisp-queue--new db new-ids 1)
                        (emacs-anki-elisp-queue--reviews db review-ids today 1))))
          (when row
            (list :card-id (caar row)
                  :kind (if take-new 'new 'review)
                  :remaining remaining))))))))

(provide 'emacs-anki-elisp-queue)
;;; emacs-anki-elisp-queue.el ends here
