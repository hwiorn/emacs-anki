;;; emacs-anki-elisp-cards-test.el --- Incremental reading on the pure Emacs backend -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-25-elisp-ir-cards.allium
;;
;; Incremental reading asks the collection for five things beyond ordinary
;; notes: the cards of its deck (`ir_due_cards', `ir_all_cards') and three
;; changes to a card's schedule (`cards_set_due_date', `cards_suspend',
;; `cards_unsuspend').  The expected columns come from Anki 26.8.1, measured
;; with scripts/measure-ir-card-columns.py rather than inferred, and the
;; interop tests at the end hand the same collections to Anki itself.
;;
;; Nothing here stubs the backend: every call goes through
;; `emacs-anki--rpc' to a real collection file.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-cards-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-cards-test--root)))
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)
(require 'emacs-anki-ir-dashboard)

(defmacro emacs-anki-elisp-cards-test--with (&rest body)
  "Run BODY against an empty collection served by the pure Emacs backend.
The collection was created 30 days ago, so day numbers are positive and
distinguishable from the days-from-today a due date is asked in."
  (declare (indent 0))
  `(let ((path (emacs-anki-elisp-fixture-make 11)))
     (unwind-protect
         (let ((emacs-anki-backend 'emacs-anki)
               (emacs-anki-elisp--db nil)
               (emacs-anki-collection-path path)
               (emacs-anki-ir--meta-model-ensured nil))
           (unwind-protect
               (progn
                 (sqlite-execute (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                 "update col set crt = ?"
                                 (list (- (truncate (float-time)) (* 30 86400))))
                 ,@body)
             (emacs-anki-elisp-close)))
       (when (file-exists-p path) (delete-file path)))))

(ert-deftest emacs-anki-elisp-cards-test-the-ir-meta-note-type-can-be-ensured ()
  "The IR Meta note type spec is accepted by the pure backend.
The backend reads a spec the way it reads decoded JSON, where an array is a
vector.  A spec built with lists puts the template list where a template is
expected, and is refused as using a field the note type does not have.  The
request goes straight to `emacs-anki--rpc': the IR module's own wrapper turns
a refusal into nil, which would let this pass on a note type never made."
  (emacs-anki-elisp-cards-test--with
    (let ((result (emacs-anki--rpc
                   "note_type_ensure"
                   `((spec . ,(emacs-anki-ir--meta-model-spec))))))
      (should (equal (alist-get 'name result) "IR Meta"))
      (should (eq (alist-get 'created result) t))
      (should (= (alist-get 'fieldCount result) 17))
      (should (= (alist-get 'templateCount result) 1)))))

;;; Helpers

(defconst emacs-anki-elisp-cards-test--columns
  '(did type queue due ivl factor reps lapses left odue odid mod usn data)
  "The card columns a schedule change can touch, in the order they are read.")

(defun emacs-anki-elisp-cards-test--handle ()
  "Return the SQLite handle of the collection under test."
  (emacs-anki-elisp-db-handle (emacs-anki-elisp--db)))

(defun emacs-anki-elisp-cards-test--today ()
  "Return the collection's current day number."
  (emacs-anki-elisp-db-today (emacs-anki-elisp--db)))

(defun emacs-anki-elisp-cards-test--col (card-id column)
  "Return COLUMN, a symbol, of CARD-ID."
  (caar (sqlite-select (emacs-anki-elisp-cards-test--handle)
                       (format "select %s from cards where id = ?" column)
                       (list card-id))))

(defun emacs-anki-elisp-cards-test--cols (card-id &rest columns)
  "Return the values of COLUMNS of CARD-ID, in order."
  (mapcar (lambda (column) (emacs-anki-elisp-cards-test--col card-id column))
          columns))

(defun emacs-anki-elisp-cards-test--set (card-id &rest columns)
  "Set COLUMNS, a plist of column symbol and value, on CARD-ID."
  (let ((names (cl-loop for (name _) on columns by #'cddr collect name))
        (values (cl-loop for (_ value) on columns by #'cddr collect value)))
    (sqlite-execute (emacs-anki-elisp-cards-test--handle)
                    (format "update cards set %s where id = ?"
                            (mapconcat (lambda (name) (format "%s = ?" name))
                                       names ", "))
                    (append values (list card-id)))))

(defun emacs-anki-elisp-cards-test--revlog (&optional card-id)
  "Return the review log rows, for CARD-ID when given, oldest first.
Each row is (ID CID USN EASE IVL LASTIVL FACTOR TIME TYPE)."
  (sqlite-select (emacs-anki-elisp-cards-test--handle)
                 (concat "select id, cid, usn, ease, ivl, lastIvl, factor, time, type \
from revlog"
                         (when card-id " where cid = ?")
                         " order by id")
                 (when card-id (list card-id))))

(defun emacs-anki-elisp-cards-test--make-cards (count &optional deck)
  "Create COUNT IR Meta cards the way the IR module does, and return their ids.
The notes are made through `emacs-anki-ir--create-meta-card' and so through the
backend under test.  They are new cards, in DECK when given and the IR deck
otherwise."
  (let ((emacs-anki-ir-deck (or deck emacs-anki-ir-deck)))
    (cl-loop for n from 1 to count
             collect (or (emacs-anki-ir--create-meta-card
                          (format "org-%s-%d" emacs-anki-ir-deck n) "article"
                          (format "Title %d" n))
                         (error "The backend did not create card %d" n)))))

(defun emacs-anki-elisp-cards-test--rpc (api &rest args)
  "Call API through the backend with ARGS, a plist of keyword and value."
  (emacs-anki--rpc api (cl-loop for (name value) on args by #'cddr
                                collect (cons (intern (substring (symbol-name name) 1))
                                              value))))

;;; The IR card listings

(ert-deftest emacs-anki-elisp-cards-test-ir-due-cards-lists-the-due-cards-of-the-deck ()
  "`ir_due_cards' answers the due, unsuspended cards of the deck, as the bridge does.
One card is due, one is due later, one is suspended, and one is in another
deck: only the first is a due IR card."
  (emacs-anki-elisp-cards-test--with
    (let* ((today (emacs-anki-elisp-cards-test--today))
           (cards (emacs-anki-elisp-cards-test--make-cards 3))
           (other (car (emacs-anki-elisp-cards-test--make-cards 1 "Other"))))
      (emacs-anki-elisp-cards-test--set (nth 0 cards) 'type 2 'queue 2 'due today)
      (emacs-anki-elisp-cards-test--set (nth 1 cards) 'type 2 'queue 2 'due (+ today 5))
      (emacs-anki-elisp-cards-test--set (nth 2 cards) 'type 2 'queue -1 'due today)
      (emacs-anki-elisp-cards-test--set other 'type 2 'queue 2 'due today)
      (let ((rows (emacs-anki-elisp-cards-test--rpc "ir_due_cards" :deck "IR")))
        (should (equal (mapcar (lambda (row) (alist-get 'cardId row)) rows)
                       (list (nth 0 cards))))
        (let ((row (car rows))
              (note-id (car (emacs-anki-elisp-cards-test--cols (nth 0 cards) 'nid))))
          (should (equal (alist-get 'noteId row) note-id))
          (should (equal (alist-get 'modelName row) "IR Meta"))
          (should (equal (alist-get 'due row) today))
          (should (equal (alist-get 'queue row) 2))
          (should (equal (alist-get 'type row) 2))
          (should (equal (alist-get 'tags row) '("ir")))
          ;; Fields are name to plain string, in the note type's order: the
          ;; IR module reads `(alist-get 'OrgID fields)' and nothing else.
          (let ((fields (alist-get 'fields row)))
            (should (equal (mapcar #'car fields)
                           (mapcar #'intern
                                   (append (alist-get 'fields (emacs-anki-ir--meta-model-spec))
                                           nil))))
            (should (equal (alist-get 'OrgID fields) "org-IR-1"))
            (should (equal (alist-get 'IRType fields) "article"))
            (should (equal (alist-get 'Title fields) "Title 1"))
            (should (equal (alist-get 'IRStatus fields) "active"))))))))

(ert-deftest emacs-anki-elisp-cards-test-ir-all-cards-includes-what-is-not-due ()
  "`ir_all_cards' answers every card of the deck, suspended and not yet due.
`ir_due_cards' asked to include suspended ones answers the same."
  (emacs-anki-elisp-cards-test--with
    (let* ((today (emacs-anki-elisp-cards-test--today))
           (cards (emacs-anki-elisp-cards-test--make-cards 3)))
      (emacs-anki-elisp-cards-test--make-cards 1 "Other")
      (emacs-anki-elisp-cards-test--set (nth 0 cards) 'type 2 'queue 2 'due today)
      (emacs-anki-elisp-cards-test--set (nth 1 cards) 'type 2 'queue 2 'due (+ today 5))
      (emacs-anki-elisp-cards-test--set (nth 2 cards) 'type 2 'queue -1 'due today)
      (should (equal (mapcar (lambda (row) (alist-get 'cardId row))
                             (emacs-anki-elisp-cards-test--rpc "ir_all_cards" :deck "IR"))
                     cards))
      (should (equal (mapcar (lambda (row) (alist-get 'cardId row))
                             (emacs-anki-elisp-cards-test--rpc
                              "ir_due_cards" :deck "IR" :include_suspended t))
                     cards)))))

(defun emacs-anki-elisp-cards-test--schedule-isdue-fixture (cards)
  "Give CARDS, nine IR cards, the schedules the `isDue' tests read.
Return the ids that are due, which are the ones `is:due' matches in Anki: a
review card due in the past or today, and a learning card due now.  Not due
are a review card due later, a suspended and a buried one, a learning card
due in two hours (past the learn-ahead limit) and a new card."
  (let ((today (emacs-anki-elisp-cards-test--today))
        (now (truncate (float-time))))
    (emacs-anki-elisp-cards-test--set (nth 0 cards) 'type 2 'queue 2 'due (- today 3))
    (emacs-anki-elisp-cards-test--set (nth 1 cards) 'type 2 'queue 2 'due today)
    (emacs-anki-elisp-cards-test--set (nth 2 cards) 'type 2 'queue 2 'due (+ today 5))
    (emacs-anki-elisp-cards-test--set (nth 3 cards) 'type 2 'queue -1 'due today)
    (emacs-anki-elisp-cards-test--set (nth 4 cards) 'type 1 'queue 1 'due (- now 60))
    (emacs-anki-elisp-cards-test--set (nth 5 cards) 'type 1 'queue 1 'due (+ now 7200))
    (emacs-anki-elisp-cards-test--set (nth 6 cards) 'type 2 'queue -2 'due today)
    (emacs-anki-elisp-cards-test--set (nth 7 cards) 'type 0 'queue 0 'due 1)
    (emacs-anki-elisp-cards-test--set (nth 8 cards) 'type 2 'queue 2 'due (- today 1))
    (list (nth 0 cards) (nth 1 cards) (nth 4 cards) (nth 8 cards))))

(ert-deftest emacs-anki-elisp-cards-test-ir-rows-say-whether-the-card-is-due ()
  "Each IR row carries `isDue', true exactly for the cards `is:due' matches.
The bridge sets it from the same `is:due' search the session queue uses, so a
suspended or buried card, a review card due later and a learning card still
beyond the learn-ahead limit are not due, and a card due in the past is."
  (emacs-anki-elisp-cards-test--with
    (let* ((cards (emacs-anki-elisp-cards-test--make-cards 9))
           (due (emacs-anki-elisp-cards-test--schedule-isdue-fixture cards)))
      (emacs-anki-elisp-cards-test--make-cards 1 "Other")
      (let ((rows (emacs-anki-elisp-cards-test--rpc "ir_all_cards" :deck "IR")))
        (should (equal (mapcar (lambda (row) (alist-get 'cardId row)) rows) cards))
        (should (equal (mapcar (lambda (row) (and (alist-get 'isDue row) (alist-get 'cardId row)))
                               rows)
                       (mapcar (lambda (card) (and (memq card due) card)) cards))))
      (let ((rows (emacs-anki-elisp-cards-test--rpc "ir_due_cards" :deck "IR")))
        (should (equal (mapcar (lambda (row) (alist-get 'cardId row)) rows) (sort (copy-sequence due) #'<)))
        (should (cl-every (lambda (row) (eq (alist-get 'isDue row) t)) rows)))
      (let ((rows (emacs-anki-elisp-cards-test--rpc
                   "ir_due_cards" :deck "IR" :include_suspended t)))
        (should (= 4 (cl-count-if (lambda (row) (alist-get 'isDue row)) rows)))))))

(ert-deftest emacs-anki-elisp-cards-test-the-dashboard-counts-due-today-on-this-backend ()
  "The dashboard's Due today reads `isDue', so the pure rows must carry it.
It read 0 on this backend while four of the nine cards were due."
  (emacs-anki-elisp-cards-test--with
    (let ((cards (emacs-anki-elisp-cards-test--make-cards 9)))
      (emacs-anki-elisp-cards-test--schedule-isdue-fixture cards)
      (emacs-anki-ir-dashboard--invalidate-cache)
      (unwind-protect
          (let* ((roots (emacs-anki-ir-dashboard--fetch))
                 (stats (emacs-anki-ir-dashboard--stats-string roots)))
            (should (= 9 (length (emacs-anki-ir-dashboard--flatten-all roots))))
            (should (string-match "Due today: +\\([0-9]+\\)" stats))
            (should (equal (match-string 1 stats) "4")))
        (emacs-anki-ir-dashboard--invalidate-cache)))))

(ert-deftest emacs-anki-elisp-cards-test-ir-listings-cover-subdecks-and-default-the-deck ()
  "A deck's cards include its subdecks', and the deck defaults to `IR'.
A deck no card is in is an empty answer, not an error."
  (emacs-anki-elisp-cards-test--with
    (let ((direct (emacs-anki-elisp-cards-test--make-cards 1))
          (nested (emacs-anki-elisp-cards-test--make-cards 1 "IR::Papers")))
      (emacs-anki-elisp-cards-test--make-cards 1 "Elsewhere")
      (should (equal (sort (mapcar (lambda (row) (alist-get 'cardId row))
                                   (emacs-anki-elisp-cards-test--rpc "ir_all_cards" :deck "IR"))
                           #'<)
                     (sort (append direct nested nil) #'<)))
      (should (equal (emacs-anki-elisp-cards-test--rpc "ir_all_cards")
                     (emacs-anki-elisp-cards-test--rpc "ir_all_cards" :deck "IR")))
      (should (null (emacs-anki-elisp-cards-test--rpc "ir_all_cards" :deck "Nothing here"))))))

;;; Cards held in a filtered deck

(defun emacs-anki-elisp-cards-test--hold-in-filtered-deck (card-id)
  "Put CARD-ID in a filtered deck, as Anki does when it builds one.
The card keeps the deck it came from as its original deck and its due as its
original due, and takes the filtered deck's place in the queue.  Return the
filtered deck's id."
  (let ((handle (emacs-anki-elisp-cards-test--handle))
        (filtered 99))
    (sqlite-execute handle "update col set decks = json_set(decks, '$.\"99\"', \
json('{\"id\":99,\"name\":\"Filt\",\"dyn\":1}'))")
    (emacs-anki-elisp-cards-test--set
     card-id 'odid (car (emacs-anki-elisp-cards-test--cols card-id 'did))
     'odue (car (emacs-anki-elisp-cards-test--cols card-id 'due))
     'did filtered 'due -100000)
    filtered))

(ert-deftest emacs-anki-elisp-cards-test-ir-listings-include-a-card-held-in-a-filtered-deck ()
  "A card of the deck in a filtered deck is still a card of the deck.
Anki's `deck:IR' finds it by the deck it came from, so the bridge lists it, and
a due card held away by a filtered deck is not lost from the IR queue."
  (emacs-anki-elisp-cards-test--with
    (let* ((today (emacs-anki-elisp-cards-test--today))
           (cards (emacs-anki-elisp-cards-test--make-cards 3)))
      (dolist (card cards)
        (emacs-anki-elisp-cards-test--set card 'type 2 'queue 2 'due today 'ivl 3))
      (emacs-anki-elisp-cards-test--hold-in-filtered-deck (nth 1 cards))
      (dolist (api '("ir_due_cards" "ir_all_cards"))
        (let ((rows (emacs-anki-elisp-cards-test--rpc api :deck "IR")))
          (should (equal (mapcar (lambda (row) (alist-get 'cardId row)) rows) cards))
          (should (cl-every (lambda (row) (eq (alist-get 'isDue row) t)) rows)))))))

(ert-deftest emacs-anki-elisp-cards-test-repair-finds-the-meta-card-held-in-a-filtered-deck ()
  "Repair does not make a second meta note for an extract whose card is held away.
It looks for the extract's meta card with a `deck:IR' search, which must find a
card a filtered deck holds; a card it could not find was a card it created again."
  (emacs-anki-elisp-cards-test--with
    (let* ((dir (make-temp-file "emacs-anki-ir" t))
           (emacs-anki-ir-directory dir)
           (card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (unwind-protect
          (progn
            (with-temp-file (expand-file-name "article.org" dir)
              (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:END:\n"
                      "** Extract\n:PROPERTIES:\n:ID: org-IR-1\n:ANKI_DECK: IR\n"
                      ":ANKI_NOTE_TYPE: Basic\n:ANKI_TAGS: ir ir-extract\n:END:\nbody\n"))
            (emacs-anki-elisp-cards-test--hold-in-filtered-deck card)
            (let ((notes-before (caar (sqlite-select (emacs-anki-elisp-cards-test--handle)
                                                     "select count(*) from notes"))))
              (emacs-anki-ir-repair)
              (should (= (caar (sqlite-select (emacs-anki-elisp-cards-test--handle)
                                              "select count(*) from notes"))
                         notes-before))))
        (dolist (buf (buffer-list))
          (when (and (buffer-file-name buf) (string-prefix-p dir (buffer-file-name buf)))
            (with-current-buffer buf (set-buffer-modified-p nil))
            (kill-buffer buf)))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-cards-test-repair-writes-the-interval-it-schedules ()
  "A repaired extract's IRInterval is the interval its card is scheduled by.
`emacs-anki-ir-extract' writes the extract interval to IRInterval and schedules
the card its ceiling in days out; repair wrote the article interval, 1.0, and
scheduled two days out, so the field and the due date disagreed from the start."
  (emacs-anki-elisp-cards-test--with
    (let* ((dir (make-temp-file "emacs-anki-ir" t))
           (emacs-anki-ir-directory dir)
           (emacs-anki-ir-extract-initial-interval 2.5)
           (today (emacs-anki-elisp-cards-test--today)))
      (unwind-protect
          (progn
            (with-temp-file (expand-file-name "article.org" dir)
              (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:END:\n"
                      "** Extract\n:PROPERTIES:\n:ID: ex-1\n:ANKI_DECK: IR\n"
                      ":ANKI_NOTE_TYPE: Basic\n:ANKI_TAGS: ir ir-extract\n:END:\nbody\n"))
            (emacs-anki-ir-repair)
            (let* ((row (car (emacs-anki-elisp-cards-test--rpc "ir_all_cards" :deck "IR")))
                   (card (alist-get 'cardId row)))
              (should (equal (alist-get 'OrgID (alist-get 'fields row)) "ex-1"))
              (should (equal (alist-get 'IRInterval (alist-get 'fields row)) "2.5"))
              (should (equal (emacs-anki-elisp-cards-test--cols card 'due 'ivl)
                             (list (+ today 3) 3)))))
        (dolist (buf (buffer-list))
          (when (and (buffer-file-name buf) (string-prefix-p dir (buffer-file-name buf)))
            (with-current-buffer buf (set-buffer-modified-p nil))
            (kill-buffer buf)))
        (delete-directory dir t)))))

;;; Setting a due date

(ert-deftest emacs-anki-elisp-cards-test-a-new-card-given-a-due-date-becomes-a-review-card ()
  "A new card set due in three days is what Anki makes of it.
Measured against Anki 26.8.1: a review card, due three days on, with an
interval of three days and the initial ease, remembering where it stood as a
new card, and a manual-reschedule entry in the review log."
  (emacs-anki-elisp-cards-test--with
    (let* ((card (car (emacs-anki-elisp-cards-test--make-cards 1)))
           (today (emacs-anki-elisp-cards-test--today))
           (position (car (emacs-anki-elisp-cards-test--cols card 'due)))
           (before (floor (float-time))))
      (emacs-anki-elisp-cards-test--set card 'mod 1 'usn 7)
      (should (equal (emacs-anki-elisp-cards-test--rpc
                      "cards_set_due_date" :cardIds (list card) :days "3")
                     '((count . 1) (days . "3"))))
      (should (equal (emacs-anki-elisp-cards-test--cols
                      card 'type 'queue 'due 'ivl 'factor 'reps 'lapses 'left
                      'odue 'odid 'usn 'data)
                     (list 2 2 (+ today 3) 3 2500 0 0 0 0 0 -1
                           (format "{\"pos\":%d}" position))))
      (should (>= (car (emacs-anki-elisp-cards-test--cols card 'mod)) before))
      (pcase (emacs-anki-elisp-cards-test--revlog card)
        (`((,id ,cid ,usn ,ease ,ivl ,last-ivl ,factor ,time ,type))
         (should (= cid card))
         (should (>= id (* 1000 before)))
         (should (equal (list usn ease ivl last-ivl factor time type)
                        '(-1 0 3 0 2500 0 4))))
        (rows (ert-fail (format "expected one review log row, got %S" rows)))))))

(ert-deftest emacs-anki-elisp-cards-test-a-new-card-records-the-position-anki-records ()
  "The position a new card remembers is the one it stood at, measured on Anki.
A card held in a filtered deck stood at its original due, not at the filtered
deck's place; a position already recorded is replaced, other keys are kept
after it, and data that is not a JSON object is replaced by the position."
  (emacs-anki-elisp-cards-test--with
    (let ((cards (emacs-anki-elisp-cards-test--make-cards 4)))
      (emacs-anki-elisp-cards-test--set (nth 0 cards) 'due -99999 'odue 3 'odid 1 'did 99)
      (emacs-anki-elisp-cards-test--set (nth 1 cards) 'due 12 'data "{\"pos\":7}")
      (emacs-anki-elisp-cards-test--set (nth 2 cards) 'due 13 'data "{\"pos\":7,\"cd\":\"x\"}")
      (emacs-anki-elisp-cards-test--set (nth 3 cards) 'due 14 'data "not json")
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds cards :days "1")
      (should (equal (mapcar (lambda (card) (car (emacs-anki-elisp-cards-test--cols card 'data)))
                             cards)
                     '("{\"pos\":3}" "{\"pos\":12}" "{\"pos\":13,\"cd\":\"x\"}" "{\"pos\":14}"))))))

(ert-deftest emacs-anki-elisp-cards-test-today-is-an-interval-of-one-day ()
  "Due today still means an interval of at least one day, as in Anki."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds (list card) :days "0")
      (should (equal (emacs-anki-elisp-cards-test--cols card 'due 'ivl)
                     (list (emacs-anki-elisp-cards-test--today) 1))))))

(ert-deftest emacs-anki-elisp-cards-test-a-review-card-keeps-its-interval-and-ease ()
  "Moving a review card's due date changes the date and not what it has learned.
Without `!' the interval and an ease already set are kept; with it the
interval is reset to the days asked for, and the ease is still kept."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1)))
          (today (emacs-anki-elisp-cards-test--today)))
      (emacs-anki-elisp-cards-test--set card 'type 2 'queue 2 'due (+ today 10)
                                        'ivl 10 'factor 2100 'reps 5 'lapses 2
                                        'data "{}")
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds (list card) :days "2")
      (should (equal (emacs-anki-elisp-cards-test--cols card 'due 'ivl 'factor 'reps 'lapses 'data)
                     (list (+ today 2) 10 2100 5 2 "{}")))
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds (list card) :days "4!")
      (should (equal (emacs-anki-elisp-cards-test--cols card 'due 'ivl 'factor)
                     (list (+ today 4) 4 2100)))
      ;; One log row per call, each recording the interval it ended with and
      ;; the one it started from.
      (should (equal (mapcar (lambda (row) (list (nth 4 row) (nth 5 row) (nth 6 row)))
                             (emacs-anki-elisp-cards-test--revlog card))
                     '((10 10 2100) (4 10 2100)))))))

(ert-deftest emacs-anki-elisp-cards-test-a-learning-card-leaves-learning ()
  "A learning card given a due date is a review card with the initial ease.
Anki leaves the remaining learning steps as they were."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1)))
          (today (emacs-anki-elisp-cards-test--today)))
      (emacs-anki-elisp-cards-test--set card 'type 1 'queue 1 'due (+ (truncate (float-time)) 600)
                                        'left 1001 'factor 0 'ivl 0 'reps 1 'data "{}")
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds (list card) :days "3")
      (should (equal (emacs-anki-elisp-cards-test--cols
                      card 'type 'queue 'due 'ivl 'factor 'left 'reps 'data)
                     (list 2 2 (+ today 3) 3 2500 1001 1 "{}"))))))

(ert-deftest emacs-anki-elisp-cards-test-a-due-date-unsuspends-and-leaves-filtered-decks ()
  "A suspended card given a due date is active again, and a card in a filtered
deck goes back to the deck it came from, as Anki does."
  (emacs-anki-elisp-cards-test--with
    (let* ((cards (emacs-anki-elisp-cards-test--make-cards 2))
           (suspended (nth 0 cards))
           (filtered (nth 1 cards))
           (home (car (emacs-anki-elisp-cards-test--cols filtered 'did)))
           (today (emacs-anki-elisp-cards-test--today)))
      (emacs-anki-elisp-cards-test--set suspended 'type 2 'queue -1 'due (+ today 10) 'ivl 10)
      (emacs-anki-elisp-cards-test--set filtered 'type 2 'queue 2 'due -5 'ivl 10
                                        'did 3 'odid home 'odue (+ today 10))
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds cards :days "2")
      (should (equal (emacs-anki-elisp-cards-test--cols suspended 'queue 'due 'ivl)
                     (list 2 (+ today 2) 10)))
      (should (equal (emacs-anki-elisp-cards-test--cols filtered 'did 'odid 'odue 'queue 'due)
                     (list home 0 0 2 (+ today 2)))))))

(ert-deftest emacs-anki-elisp-cards-test-the-initial-ease-is-the-decks ()
  "A card with no ease takes the initial ease its deck's options name."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (sqlite-execute (emacs-anki-elisp-cards-test--handle)
                      "update col set dconf = ?"
                      (list "{\"1\":{\"id\":1,\"new\":{\"initialFactor\":2300}}}"))
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds (list card) :days "1")
      (should (equal (emacs-anki-elisp-cards-test--cols card 'factor) '(2300))))))

(ert-deftest emacs-anki-elisp-cards-test-a-range-is-drawn-from-within ()
  "`N-M' puts each card somewhere in the range, and the order does not matter.
The `!' resets the interval each time: the second round is review cards."
  (emacs-anki-elisp-cards-test--with
    (let ((cards (emacs-anki-elisp-cards-test--make-cards 40))
          (today (emacs-anki-elisp-cards-test--today)))
      (dolist (days '("3-5!" "5-3!"))
        (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds cards :days days)
        (let ((dues (mapcar (lambda (card) (car (emacs-anki-elisp-cards-test--cols card 'due)))
                            cards)))
          (should (cl-every (lambda (due) (<= (+ today 3) due (+ today 5))) dues))
          ;; Forty draws from three values: all equal is a certainty of a
          ;; fixed pick, not luck (about 3e-19).
          (should (> (length (delete-dups (copy-sequence dues))) 1))
          (dolist (card cards)
            (should (= (car (emacs-anki-elisp-cards-test--cols card 'ivl))
                       (- (car (emacs-anki-elisp-cards-test--cols card 'due)) today)))))))))

(ert-deftest emacs-anki-elisp-cards-test-a-due-date-that-is-not-one-is-refused-by-name ()
  "Anki's accepted forms are N, N-M and either with a trailing `!'.
Anything else is refused naming it, and nothing is written."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (dolist (days '("-3" "3.5" "abc" "3!!" "!" "3-" "3 - 5" "3-5-7"))
        (let ((err (should-error (emacs-anki-elisp-cards-test--rpc
                                  "cards_set_due_date" :cardIds (list card) :days days)
                                 :type 'user-error)))
          (should (string-match-p (regexp-quote days) (cadr err)))))
      (dolist (days '("" nil))
        (should-error (emacs-anki-elisp-cards-test--rpc
                       "cards_set_due_date" :cardIds (list card) :days days)
                      :type 'user-error))
      (should (equal (emacs-anki-elisp-cards-test--cols card 'type 'queue) '(0 0)))
      (should-not (emacs-anki-elisp-cards-test--revlog)))))

;; Measured against Anki 26.8.1 with `col.sched.set_due_date': every string below
;; raised InvalidInput, and every one under `accepted' was taken.
(defconst emacs-anki-elisp-cards-test--refused-due-dates
  (list " 2 " "2 " " 2" "\t2" "2\n" "2 !" " 2!" "2! " "2 -3" "2- 3" "2 - 3" "2-3 "
        "2-3 !" "+2" "2+" "-2" "2-3-4" "2--3" "--" "-" "2!!" "!2" "!" " " "2.0" "2,3"
        "\u0662" "\uff12" "\u0662-\u0663" "2\u00a0" "2\u3000" "1e3" "0x10"
        "4294967296" "4294967297" "99999999999" "18446744073709551616"
        "1-4294967296" "4294967296-1" "4294967296!" "4294967296-4294967296")
  "Strings Anki refuses as a due date.")

(ert-deftest emacs-anki-elisp-cards-test-due-date-grammar-is-ankis-own ()
  "A due date is N, N-M, or either with a trailing `!', each number at most 2^32-1.
Anki reads it with no leniency: white space anywhere, a sign, a fraction, a
digit of another script and a number past 32 bits are all refused, so a card is
never given a date the user did not write.  Leading zeros are fine, and the
numbers of a range may come in either order."
  (dolist (days emacs-anki-elisp-cards-test--refused-due-dates)
    (let ((err (should-error (emacs-anki-elisp-cards-parse-days days)
                             :type 'user-error)))
      (should (string-match-p (regexp-quote days) (cadr err)))))
  (pcase-dolist (`(,days . ,expected)
                 '(("2" . (2 2 nil)) ("00" . (0 0 nil)) ("007" . (7 7 nil))
                   ("0-0" . (0 0 nil)) ("3-2" . (2 3 nil)) ("2-3!" . (2 3 t))
                   ("0!" . (0 0 t)) ("4294967295" . (4294967295 4294967295 nil))
                   ("1-4294967295!" . (1 4294967295 t))))
    (should (equal (emacs-anki-elisp-cards-parse-days days) expected)))
  (dolist (days '("" nil))
    (should-error (emacs-anki-elisp-cards-parse-days days) :type 'user-error)))

(ert-deftest emacs-anki-elisp-cards-test-a-due-date-past-32-bits-writes-nothing ()
  "Through the backend, a number Anki refuses as out of range moves no card."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (dolist (days '("4294967296" "1-4294967296"))
        (should-error (emacs-anki-elisp-cards-test--rpc
                       "cards_set_due_date" :cardIds (list card) :days days)
                      :type 'user-error))
      (should (equal (emacs-anki-elisp-cards-test--cols card 'type 'queue) '(0 0)))
      (should-not (emacs-anki-elisp-cards-test--revlog)))))

(ert-deftest emacs-anki-elisp-cards-test-many-cards-get-review-log-ids-in-linear-time ()
  "Four thousand cards in one call take their review-log ids in well under two seconds.
Each id is the first millisecond at or after the second the call began that no
review-log row holds.  Looking for it from that second again for every card
meant a card paid for all the ids before it, which took 15 seconds for 4,000.
The ids must still be distinct, and must go around rows that are already there."
  (emacs-anki-elisp-cards-test--with
    (let* ((handle (emacs-anki-elisp-cards-test--handle))
           (now (floor (float-time)))
           (count 4000)
           (ids (cl-loop for n from 1 to count collect (+ 5000 n)))
           (taken '(0 1 2 5)))
      (sqlite-execute handle "begin")
      (dolist (id ids)
        (sqlite-execute handle "insert into cards (id, nid, did, ord, mod, usn, type, \
queue, due, ivl, factor, reps, lapses, left, odue, odid, flags, data) \
values (?, ?, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, '')"
                        (list id id)))
      (dolist (offset taken)
        (sqlite-execute handle "insert into revlog (id, cid, usn, ease, ivl, lastIvl, \
factor, time, type) values (?, 1, 0, 0, 0, 0, 0, 0, 4)"
                        (list (+ (* 1000 now) offset))))
      (sqlite-execute handle "commit")
      (let ((started (float-time)))
        (emacs-anki-elisp-cards-set-due-date (emacs-anki-elisp--db) ids "1" now)
        (should (< (- (float-time) started) 2.0)))
      (let ((logged (mapcar #'car (sqlite-select handle "select id from revlog order by id"))))
        (should (= (length logged) (+ count (length taken))))
        (should (= (length (delete-dups (copy-sequence logged))) (length logged)))
        ;; The new ids start at the first millisecond left free.
        (should (equal (seq-take (seq-remove (lambda (id) (member (- id (* 1000 now)) taken))
                                             logged)
                                 3)
                       (mapcar (lambda (offset) (+ (* 1000 now) offset)) '(3 4 6))))))))

(ert-deftest emacs-anki-elisp-cards-test-card-ids-are-read-as-the-bridge-reads-them ()
  "Ids may arrive as a list, an array or a single `cardId', as decoded JSON gives.
An id no card has is skipped silently, as in Anki, and the count is of the ids
asked for.  Missing, empty and non-positive ids are refused."
  (emacs-anki-elisp-cards-test--with
    (let ((cards (emacs-anki-elisp-cards-test--make-cards 3)))
      (should (equal (emacs-anki-elisp-cards-test--rpc
                      "cards_set_due_date" :cardIds (vector (nth 0 cards) 999999) :days "1")
                     '((count . 2) (days . "1"))))
      (should (equal (emacs-anki-elisp-cards-test--rpc
                      "cards_set_due_date" :cardId (nth 1 cards) :days " 2 ")
                     '((count . 1) (days . "2"))))
      (dolist (card (list (nth 0 cards) (nth 1 cards)))
        (should (= (car (emacs-anki-elisp-cards-test--cols card 'type)) 2)))
      (should (= (car (emacs-anki-elisp-cards-test--cols (nth 2 cards) 'type)) 0))
      (should (= (length (emacs-anki-elisp-cards-test--revlog)) 2))
      (dolist (ids (list nil '() (vector) (list 0) (list -4) (list (nth 2 cards) 0) (list "twelve") (list "") (list "-3") (list 1.5)))
        (should-error (emacs-anki-elisp-cards-test--rpc
                       "cards_set_due_date" :cardIds ids :days "1")
                      :type 'user-error))
      (should-error (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :days "1")
                    :type 'user-error)
      (should (= (car (emacs-anki-elisp-cards-test--cols (nth 2 cards) 'type)) 0)))))

(ert-deftest emacs-anki-elisp-cards-test-numeric-string-ids-act-like-integers ()
  "The bridge reads each id with `int()', so \"123\" and \" 123 \" are card ids.
Every pure `cards_*' API reads them the same way, and still refuses a string
that is no integer, or a non-positive one, before writing anything."
  (emacs-anki-elisp-cards-test--with
    (let ((cards (emacs-anki-elisp-cards-test--make-cards 3)))
      (let ((as-strings (list (format "%d" (nth 0 cards)) (format " %d " (nth 1 cards)))))
        (should (equal (emacs-anki-elisp-cards-test--rpc "cards_suspend" :cardIds as-strings)
                       '((count . 2))))
        (dolist (card (list (nth 0 cards) (nth 1 cards)))
          (should (equal (emacs-anki-elisp-cards-test--cols card 'queue) '(-1))))
        (should (equal (emacs-anki-elisp-cards-test--rpc "cards_unsuspend" :cardIds as-strings)
                       '((count . 2))))
        (dolist (card (list (nth 0 cards) (nth 1 cards)))
          (should (equal (emacs-anki-elisp-cards-test--cols card 'queue) '(0))))
        (should (equal (emacs-anki-elisp-cards-test--rpc
                        "cards_set_due_date" :cardIds (vconcat as-strings) :days "2")
                       '((count . 2) (days . "2"))))
        (dolist (card (list (nth 0 cards) (nth 1 cards)))
          (should (= (car (emacs-anki-elisp-cards-test--cols card 'type)) 2))))
      (should (equal (emacs-anki-elisp-cards-test--rpc
                      "cards_suspend" :cardId (format "%d" (nth 2 cards)))
                     '((count . 1))))
      (should (equal (emacs-anki-elisp-cards-test--cols (nth 2 cards) 'queue) '(-1)))
      (dolist (ids (list (list "1.5") (list "0x10") (list "0") (list "-7")
                         (list (format "%d" (nth 2 cards)) "nope")))
        (should-error (emacs-anki-elisp-cards-test--rpc "cards_unsuspend" :cardIds ids)
                      :type 'user-error))
      (should (equal (emacs-anki-elisp-cards-test--cols (nth 2 cards) 'queue) '(-1))))))

(ert-deftest emacs-anki-elisp-cards-test-several-cards-get-distinct-review-log-rows ()
  "Cards moved in one call each get their own row, with ids that differ.
Anki nudges a review id forward until it is free; two cards moved in the same
millisecond must not share one."
  (emacs-anki-elisp-cards-test--with
    (let ((cards (emacs-anki-elisp-cards-test--make-cards 5)))
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds cards :days "1")
      (let ((rows (emacs-anki-elisp-cards-test--revlog)))
        (should (= (length rows) 5))
        (should (equal (sort (mapcar #'cadr rows) #'<) (sort (copy-sequence cards) #'<)))
        (should (= (length (delete-dups (mapcar #'car rows))) 5))))))

(ert-deftest emacs-anki-elisp-cards-test-a-due-date-marks-the-collection-changed ()
  "Changing a schedule advances the collection's modification time."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (sqlite-execute (emacs-anki-elisp-cards-test--handle) "update col set mod = 5")
      (emacs-anki-elisp-cards-test--rpc "cards_set_due_date" :cardIds (list card) :days "1")
      (should (> (caar (sqlite-select (emacs-anki-elisp-cards-test--handle)
                                      "select mod from col"))
                 5)))))

;;; Suspending and unsuspending

(ert-deftest emacs-anki-elisp-cards-test-suspend-moves-a-card-to-the-suspended-queue ()
  "Suspending sets queue -1 and leaves the card's type and due alone.
The count is of the cards that changed: one already suspended is not counted
and is not touched, so its modification time stays where it was."
  (emacs-anki-elisp-cards-test--with
    (let* ((today (emacs-anki-elisp-cards-test--today))
           (cards (emacs-anki-elisp-cards-test--make-cards 5))
           (before (floor (float-time))))
      (emacs-anki-elisp-cards-test--set (nth 1 cards) 'type 2 'queue 2 'due (+ today 4) 'ivl 4)
      (emacs-anki-elisp-cards-test--set (nth 2 cards) 'type 1 'queue 1 'due (+ before 600))
      (emacs-anki-elisp-cards-test--set (nth 3 cards) 'type 2 'queue -3 'due (+ today 4) 'ivl 4)
      (emacs-anki-elisp-cards-test--set (nth 4 cards) 'type 2 'queue -1 'due (+ today 4) 'ivl 4)
      (dolist (card cards)
        (emacs-anki-elisp-cards-test--set card 'mod 1 'usn 7))
      (sqlite-execute (emacs-anki-elisp-cards-test--handle) "update col set mod = 5")
      (let ((expected (mapcar (lambda (card) (emacs-anki-elisp-cards-test--cols card 'type 'due))
                              cards)))
        (should (equal (emacs-anki-elisp-cards-test--rpc "cards_suspend" :cardIds cards)
                       '((count . 4))))
        (should (equal (mapcar (lambda (card) (emacs-anki-elisp-cards-test--cols card 'type 'due))
                               cards)
                       expected)))
      (dolist (card cards)
        (should (equal (emacs-anki-elisp-cards-test--cols card 'queue) '(-1))))
      (dolist (card (butlast cards))
        (should (equal (emacs-anki-elisp-cards-test--cols card 'usn) '(-1)))
        (should (>= (car (emacs-anki-elisp-cards-test--cols card 'mod)) before)))
      (should (equal (emacs-anki-elisp-cards-test--cols (car (last cards)) 'mod 'usn)
                     '(1 7)))
      (should (> (caar (sqlite-select (emacs-anki-elisp-cards-test--handle)
                                      "select mod from col"))
                 5))
      (should-not (emacs-anki-elisp-cards-test--revlog)))))

(ert-deftest emacs-anki-elisp-cards-test-unsuspend-restores-the-queue-the-type-implies ()
  "Unsuspending puts a card back in the queue its type belongs to.
New goes to 0 and review to 2.  Learning goes to 1 when its due is a time, and
a card relearning by the day goes to 3.  A card that was not suspended is not
touched, and the count is of the ids asked for."
  (emacs-anki-elisp-cards-test--with
    (let* ((today (emacs-anki-elisp-cards-test--today))
           (now (truncate (float-time)))
           (cards (emacs-anki-elisp-cards-test--make-cards 5)))
      (emacs-anki-elisp-cards-test--set (nth 0 cards) 'type 0 'queue -1)
      (emacs-anki-elisp-cards-test--set (nth 1 cards) 'type 2 'queue -1 'due (+ today 4) 'ivl 4)
      (emacs-anki-elisp-cards-test--set (nth 2 cards) 'type 1 'queue -1 'due (+ now 600))
      (emacs-anki-elisp-cards-test--set (nth 3 cards) 'type 3 'queue -1 'due (+ today 4) 'ivl 3)
      (emacs-anki-elisp-cards-test--set (nth 4 cards) 'type 2 'queue 2 'due (+ today 4) 'ivl 4)
      (dolist (card cards)
        (emacs-anki-elisp-cards-test--set card 'mod 1 'usn 7))
      (should (equal (emacs-anki-elisp-cards-test--rpc "cards_unsuspend" :cardIds cards)
                     '((count . 5))))
      (should (equal (mapcar (lambda (card) (car (emacs-anki-elisp-cards-test--cols card 'queue)))
                             cards)
                     '(0 2 1 3 2)))
      (dolist (card (butlast cards))
        (should (equal (emacs-anki-elisp-cards-test--cols card 'usn) '(-1))))
      (should (equal (emacs-anki-elisp-cards-test--cols (car (last cards)) 'mod 'usn)
                     '(1 7))))))

(ert-deftest emacs-anki-elisp-cards-test-unsuspend-also-unburies ()
  "Unsuspending puts a buried card back in its queue, as Anki's unsuspend does.
Measured on Anki 26.8.1: queues -2 and -3 go to the queue the type implies, with
the change marked unsent, and a card in a live queue is not touched."
  (emacs-anki-elisp-cards-test--with
    (let* ((today (emacs-anki-elisp-cards-test--today))
           (cards (emacs-anki-elisp-cards-test--make-cards 4)))
      (emacs-anki-elisp-cards-test--set (nth 0 cards) 'type 2 'queue -3 'due (+ today 4) 'ivl 4)
      (emacs-anki-elisp-cards-test--set (nth 1 cards) 'type 2 'queue -2 'due (+ today 4) 'ivl 4)
      (emacs-anki-elisp-cards-test--set (nth 2 cards) 'type 0 'queue -2)
      (emacs-anki-elisp-cards-test--set (nth 3 cards) 'type 2 'queue 2 'due (+ today 4) 'ivl 4)
      (dolist (card cards)
        (emacs-anki-elisp-cards-test--set card 'mod 1 'usn 7))
      (should (equal (emacs-anki-elisp-cards-test--rpc "cards_unsuspend" :cardIds cards)
                     '((count . 4))))
      (should (equal (mapcar (lambda (card) (car (emacs-anki-elisp-cards-test--cols card 'queue)))
                             cards)
                     '(2 2 0 2)))
      (dolist (card (butlast cards))
        (should (equal (emacs-anki-elisp-cards-test--cols card 'usn) '(-1))))
      (should (equal (emacs-anki-elisp-cards-test--cols (car (last cards)) 'mod 'usn)
                     '(1 7))))))

(ert-deftest emacs-anki-elisp-cards-test-suspend-and-unsuspend-refuse-missing-ids ()
  "The ids are validated as for a due date, and nothing is written when they fail."
  (emacs-anki-elisp-cards-test--with
    (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
      (dolist (api '("cards_suspend" "cards_unsuspend"))
        (dolist (ids (list nil (list 0) (list card -1)))
          (should-error (emacs-anki-elisp-cards-test--rpc api :cardIds ids)
                        :type 'user-error))
        (should-error (emacs-anki-elisp-cards-test--rpc api) :type 'user-error))
      (should (equal (emacs-anki-elisp-cards-test--cols card 'queue) '(0)))
      (should (equal (emacs-anki-elisp-cards-test--rpc "cards_suspend" :cardId card)
                     '((count . 1))))
      (should (equal (emacs-anki-elisp-cards-test--cols card 'queue) '(-1))))))

;;; Incremental reading end to end on this backend

(ert-deftest emacs-anki-elisp-cards-test-an-article-is-imported-queued-and-graded ()
  "Import, queue and grade an article with the pure backend and nothing else.
The article is imported, which provisions the IR Meta note type, makes the
deck and creates the card; it is made due; the queue finds it from the fields
the backend answers with; and a priority change and a Good grade reach the
collection as the new interval and due date.  The only thing replaced is the
session's own `--advance', which would end a one-card session and show a
buffer."
  (emacs-anki-elisp-cards-test--with
    (let* ((dir (make-temp-file "emacs-anki-ir" t))
           (emacs-anki-ir-directory dir)
           (org-id-track-globally nil)
           (today (emacs-anki-elisp-cards-test--today)))
      (unwind-protect
          (progn
            (emacs-anki-ir--import-create-article "On Reading" 50 "Some text.")
            (let ((card (caar (sqlite-select (emacs-anki-elisp-cards-test--handle)
                                             "select id from cards"))))
              (should (equal (emacs-anki-elisp-cards-test--cols card 'type 'queue 'due)
                             (list 2 2 (+ today 1))))
              ;; Tomorrow has come.
              (emacs-anki-elisp-cards-test--set card 'due today)
              (let ((queue (emacs-anki-ir--build-queue)))
                (should (= (length queue) 1))
                (should (equal (alist-get 'irType (car queue)) "article"))
                (should (= (alist-get 'irPriority (car queue)) 50))
                (let ((emacs-anki-ir--session
                       (make-emacs-anki-ir-session :queue queue
                                                   :current-card (car queue)))
                      (emacs-anki-ir-priority-step 10))
                  (cl-letf (((symbol-function 'emacs-anki-ir--advance) #'ignore))
                    (emacs-anki-ir-priority-up)
                    (emacs-anki-ir-good))))
              ;; Priority 40 grows a one-day interval by 1.2 + 5.7 * 0.4 = 3.48,
              ;; and the card comes back in ceil(3.48) = 4 days.
              (should (= (car (emacs-anki-elisp-cards-test--cols card 'due))
                         (+ today 4)))
              (let ((fields (alist-get 'fields
                                       (car (emacs-anki-elisp-cards-test--rpc
                                             "ir_all_cards")))))
                (should (equal (alist-get 'IRPriority fields) "40"))
                (should (< (abs (- (string-to-number (alist-get 'IRInterval fields)) 3.48))
                           1e-9))
                (should (equal (alist-get 'IRReviewCount fields) "1")))))
        (delete-directory dir t)))))

;;; Refusing what the backend cannot serve

(ert-deftest emacs-anki-elisp-cards-test-a-command-names-the-api-its-backend-lacks ()
  "An IR command that needs an API the backend does not serve says which.
It names the backend and the API, and does not tell the user to start a
bridge that is not in use.  The backend's own table of what it serves is
narrowed, as it was before the card APIs were added; the capability check
itself is the real one."
  (emacs-anki-elisp-cards-test--with
    (let ((emacs-anki-elisp--implemented
           (cl-remove-if (lambda (entry)
                           (member (car entry) '("ir_due_cards" "cards_suspend")))
                         emacs-anki-elisp--implemented)))
      (let ((err (should-error (emacs-anki-ir-read) :type 'user-error)))
        (should (string-match-p "emacs-anki" (cadr err)))
        (should (string-match-p "ir_due_cards" (cadr err)))
        (should (string-match-p "cards_suspend" (cadr err)))
        (should-not (string-match-p "bridge" (cadr err))))
      ;; Each command asks for what it uses.  Reactivating needs neither of
      ;; the two missing above, so it is refused for the one it does need.
      (let ((emacs-anki-elisp--implemented
             (cl-remove-if (lambda (entry) (equal (car entry) "cards_unsuspend"))
                           emacs-anki-elisp--implemented)))
        (let ((err (should-error (emacs-anki-ir-reactivate) :type 'user-error)))
          (should (string-match-p "cards_unsuspend" (cadr err)))
          (should-not (string-match-p "ir_due_cards\\|cards_suspend" (cadr err))))))))

(ert-deftest emacs-anki-elisp-cards-test-an-unreachable-collection-is-not-a-bridge-problem ()
  "Starting a session against a collection that cannot be opened blames neither
the bridge nor the user's wish to start one: it says what the backend said."
  (emacs-anki-elisp-cards-test--with
    (let ((emacs-anki-collection-path ""))
      (let ((err (should-error (emacs-anki-ir-read) :type 'user-error)))
        (should (string-match-p "emacs-anki-collection-path" (cadr err)))
        (should-not (string-match-p "Start bridge\\|emacs-anki-start" (cadr err)))))))

;;; Letting Anki judge
;;
;; Needs the bundled Anki.  Set EMACS_ANKI_REQUIRE_INTEROP to make a missing
;; one fail rather than skip, so the review gate cannot pass by skipping.

(defun emacs-anki-elisp-cards-test--python ()
  "Return the bundled interpreter, or nil."
  (let ((path (expand-file-name "refs/anki-linux/python/bin/python3"
                                emacs-anki-elisp-cards-test--root)))
    (and (file-executable-p path) path)))

(defmacro emacs-anki-elisp-cards-test--with-anki (&rest body)
  "Run BODY with the bundled Anki, or skip."
  (declare (indent 0))
  `(progn
     (if (getenv "EMACS_ANKI_REQUIRE_INTEROP")
         (should (emacs-anki-elisp-cards-test--python))
       (skip-unless (emacs-anki-elisp-cards-test--python)))
     ,@body))

(defun emacs-anki-elisp-cards-test--anki (script)
  "Run SCRIPT with the bundled Anki and return its output."
  (let ((file (make-temp-file "emacs-anki-cards" nil ".py" script))
        (process-environment
         (cons (concat "PYTHONPATH="
                       (expand-file-name "refs/anki-linux/app_packages"
                                         emacs-anki-elisp-cards-test--root))
               process-environment)))
    (unwind-protect
        (with-temp-buffer
          (call-process (emacs-anki-elisp-cards-test--python) nil t nil file)
          (buffer-string))
      (delete-file file))))

(defconst emacs-anki-elisp-cards-test--interop-cards
  "from anki.collection import Collection
def open_cards(path):
    col = Collection(path)
    return col, col.db.list('select id from cards order by id')
"
  "Python shared by the scripts below: open a collection, list its card ids.")

(defun emacs-anki-elisp-cards-test--interop-rows (path)
  "Return the card and review-log rows of the collection at PATH, without times.
The card's own modification time is left out: it is the second the change
happened, and the two collections were changed seconds apart."
  (let ((handle (sqlite-open path)))
    (unwind-protect
        (list (sqlite-select handle
                             "select id, did, type, queue, due, ivl, factor, reps, \
lapses, left, odue, odid, usn, data from cards order by id")
              (sqlite-select handle
                             "select cid, usn, ease, ivl, lastIvl, factor, time, type \
from revlog order by cid, id"))
      (sqlite-close handle))))

(ert-deftest emacs-anki-elisp-cards-test-anki-writes-the-same-columns ()
  "Anki and this backend leave the same schedule in two copies of one collection.
Twenty cards, one in each state a due date, a suspension or an unsuspension
treats differently -- among them a new card held in a filtered deck, one that
already records a position, relearning cards, and buried ones -- are changed in one copy by Anki and in the other here, and
the cards and review logs are compared.  Then Anki opens the copy made here and
checks it: what it reads before the check is what it reads after, so there was
nothing to repair."
  (emacs-anki-elisp-cards-test--with-anki
    (let* ((dir (make-temp-file "emacs-anki-cards" t))
           (anki-copy (expand-file-name "anki.anki2" dir))
           (here-copy (expand-file-name "here.anki2" dir)))
      (unwind-protect
          (progn
            (emacs-anki-elisp-cards-test--anki
             (concat emacs-anki-elisp-cards-test--interop-cards
                     (format "
col = Collection(%S)
ir = col.decks.id('IR')
other = col.decks.id('Other')
basic = col.models.by_name('Basic')
for i in range(20):
    n = col.new_note(basic); n['Front'] = f'f{i}'; col.add_note(n, ir)
ids = col.db.list('select id from cards order by id')
def setup(i, sql):
    col.db.execute('update cards set ' + sql + ' where id = ?', ids[i])
review = 'type=2, queue=2, due=10, ivl=10, factor=2100, reps=5, lapses=2'
setup(2, review)
setup(3, review)
setup(4, 'type=1, queue=1, due=1792891999, left=1001, reps=1')
setup(5, 'type=2, queue=-1, due=10, ivl=10, factor=2500, reps=3')
setup(6, f'type=2, queue=2, due=-5, ivl=10, odue=10, odid={ir}, did={other}')
setup(8, 'type=2, queue=2, due=10, ivl=10, factor=2300')
setup(9, 'type=1, queue=1, due=1792891999, left=1001')
setup(10, 'type=3, queue=3, due=4, ivl=3')
setup(11, 'type=2, queue=-3, due=10, ivl=10')
setup(12, 'type=2, queue=-1, due=10, ivl=10, factor=2300')
setup(13, f'type=0, queue=0, due=-99999, odue=3, odid={ir}, did={other}')
setup(14, 'data=\\'{\"pos\":7}\\'')
setup(15, 'type=3, queue=3, due=4, ivl=3, factor=2100, left=1001')
setup(16, 'type=3, queue=3, due=4, ivl=3, factor=2100')
setup(17, 'type=2, queue=-3, due=10, ivl=10, usn=7')
setup(18, 'type=0, queue=-2, usn=7')
setup(19, 'type=2, queue=2, due=10, ivl=10, usn=7')
col.close(downgrade=True)
" anki-copy)))
            (copy-file anki-copy here-copy)
            ;; Anki makes the changes in one copy.
            (emacs-anki-elisp-cards-test--anki
             (concat emacs-anki-elisp-cards-test--interop-cards
                     (format "
col, ids = open_cards(%S)
due = col.sched.set_due_date
due([ids[0]], '3'); due([ids[1]], '0'); due([ids[2]], '2'); due([ids[3]], '4!')
due([ids[4]], '3'); due([ids[5]], '2'); due([ids[6]], '2')
col.sched.suspend_cards([ids[7]])
for i in (8, 9, 10, 11):
    col.sched.suspend_cards([ids[i]])
    col.sched.unsuspend_cards([ids[i]])
col.sched.suspend_cards([ids[12]])
due([ids[13]], '3'); due([ids[14]], '2'); due([ids[15]], '5'); due([ids[16]], '5!')
col.sched.unsuspend_cards([ids[17], ids[18], ids[19]])
col.close(downgrade=True)
" anki-copy)))
            ;; This backend makes the same changes in the other.
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path here-copy)
                   (emacs-anki-elisp--db nil)
                   (ids (mapcar #'car (sqlite-select
                                       (emacs-anki-elisp-cards-test--handle)
                                       "select id from cards order by id"))))
              (cl-flet ((nth-card (n) (list (nth n ids))))
                (dolist (change '((0 . "3") (1 . "0") (2 . "2") (3 . "4!")
                                  (4 . "3") (5 . "2") (6 . "2")))
                  (emacs-anki-elisp-cards-test--rpc
                   "cards_set_due_date" :cardIds (nth-card (car change))
                   :days (cdr change)))
                (emacs-anki-elisp-cards-test--rpc "cards_suspend" :cardIds (nth-card 7))
                (dolist (n '(8 9 10 11))
                  (emacs-anki-elisp-cards-test--rpc "cards_suspend" :cardIds (nth-card n))
                  (emacs-anki-elisp-cards-test--rpc "cards_unsuspend" :cardIds (nth-card n)))
                (emacs-anki-elisp-cards-test--rpc "cards_suspend" :cardIds (nth-card 12))
                (dolist (change '((13 . "3") (14 . "2") (15 . "5") (16 . "5!")))
                  (emacs-anki-elisp-cards-test--rpc
                   "cards_set_due_date" :cardIds (nth-card (car change))
                   :days (cdr change)))
                (emacs-anki-elisp-cards-test--rpc
                 "cards_unsuspend" :cardIds (list (nth 17 ids) (nth 18 ids) (nth 19 ids))))
              (emacs-anki-elisp-close))
            (let ((anki-rows (emacs-anki-elisp-cards-test--interop-rows anki-copy))
                  (here-rows (emacs-anki-elisp-cards-test--interop-rows here-copy)))
              (should (equal (car here-rows) (car anki-rows)))
              (should (equal (cadr here-rows) (cadr anki-rows)))
              ;; Not vacuous: the rows really changed.
              (should (= (length (cadr anki-rows)) 11)))
            (let ((output (emacs-anki-elisp-cards-test--anki
                           (concat emacs-anki-elisp-cards-test--interop-cards
                                   (format "
col, ids = open_cards(%S)
cols = 'id, did, type, queue, due, ivl, factor, reps, lapses, left, odue, odid, usn, data'
def state():
    return (col.db.all(f'select {cols} from cards order by id'),
            col.db.all('select cid, ease, ivl, lastIvl, factor, type from revlog order by cid, id'))
before = state()
col.fix_integrity()
print('SAME', before == state())
" here-copy)))))
              (should (string-match-p "^SAME True$" output))))
        (delete-directory dir t)))))

(defconst emacs-anki-elisp-cards-test--huge-due-dates
  '("0" "2147483647" "2147483648" "2147483649" "4294967295" "4294967295!"
    "2147483648!" "3000000000" "2147483618" "2147483617" "2147483619")
  "Due dates at and past 2^31, which Anki accepts up to 2^32-1.
The collection is 30 days old, so 2147483618 is the one whose day sum is
exactly 2^31, and the ones either side of it are the last below and the first
above where the sum wraps.")

(ert-deftest emacs-anki-elisp-cards-test-a-huge-due-date-is-written-as-anki-writes-it ()
  "A due date past 2^31 gives the card what Anki gives it.
Anki takes each number as 32 bits unsigned, keeps the interval as given, wraps
the day it lands on to a signed 32-bit number (the collection is 30 days old
here, so 4294967295 lands on day 29) and logs the interval, before and after,
clamped to 2^31-1.  Two more cards get 4294967295 and then a due date of 2, with
and without `!', so a card's old interval is clamped too.  The same collection is changed by Anki
and by this backend, and the card and review-log rows compared."
  (emacs-anki-elisp-cards-test--with-anki
    (let* ((dir (make-temp-file "emacs-anki-cards" t))
           (anki-copy (expand-file-name "anki.anki2" dir))
           (here-copy (expand-file-name "here.anki2" dir))
           (count (+ 2 (length emacs-anki-elisp-cards-test--huge-due-dates))))
      (unwind-protect
          (progn
            (emacs-anki-elisp-cards-test--anki
             (format "from anki.collection import Collection
col = Collection(%S)
basic = col.models.by_name('Basic')
for i in range(%d):
    n = col.new_note(basic); n['Front'] = f'f{i}'; col.add_note(n, col.decks.id('IR'))
col.db.execute('update col set crt = crt - ?', 30 * 86400)
col.close(downgrade=True)
" anki-copy count))
            (copy-file anki-copy here-copy)
            (emacs-anki-elisp-cards-test--anki
             (concat emacs-anki-elisp-cards-test--interop-cards
                     (format "
col, ids = open_cards(%S)
for card, days in zip(ids, %s):
    col.sched.set_due_date([card], days)
for card, days in zip(ids[%d:], ['2', '2!']):
    col.sched.set_due_date([card], '4294967295')
    col.sched.set_due_date([card], days)
col.close(downgrade=True)
" anki-copy
(format "[%s]" (mapconcat (lambda (days) (format "%S" days))
                          emacs-anki-elisp-cards-test--huge-due-dates ", "))
(length emacs-anki-elisp-cards-test--huge-due-dates))))
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path here-copy)
                   (emacs-anki-elisp--db nil)
                   (ids (mapcar #'car (sqlite-select
                                       (emacs-anki-elisp-cards-test--handle)
                                       "select id from cards order by id"))))
              (cl-mapc (lambda (card days)
                         (emacs-anki-elisp-cards-test--rpc
                          "cards_set_due_date" :cardIds (list card) :days days))
                       ids emacs-anki-elisp-cards-test--huge-due-dates)
              (cl-mapc (lambda (card days)
                         (dolist (request (list "4294967295" days))
                           (emacs-anki-elisp-cards-test--rpc
                            "cards_set_due_date" :cardIds (list card) :days request)))
                       (nthcdr (length emacs-anki-elisp-cards-test--huge-due-dates) ids)
                       '("2" "2!"))
              (emacs-anki-elisp-close))
            (let ((anki-rows (emacs-anki-elisp-cards-test--interop-rows anki-copy))
                  (here-rows (emacs-anki-elisp-cards-test--interop-rows here-copy)))
              (should (equal (car here-rows) (car anki-rows)))
              (should (equal (cadr here-rows) (cadr anki-rows)))
              ;; Not vacuous: a due date really wrapped, and an interval clamped.
              (should (cl-some (lambda (row) (< (nth 4 row) 0)) (car anki-rows)))
              (should (cl-some (lambda (row) (= (nth 3 row) 2147483647)) (cadr anki-rows)))
              (should (cl-some (lambda (row) (= (nth 4 row) 2147483647)) (cadr anki-rows)))))
        (delete-directory dir t)))))

(defun emacs-anki-elisp-cards-test--python-stripped ()
  "Return the code points Python's `str.strip()' removes from either end of a string.
Asked of the bundled Python, which is the one the bridge runs on: the ones it
removes from both ends of \"2\", across the first three planes."
  (let ((output (emacs-anki-elisp-cards-test--anki
                 "import json
print('STRIPPED ' + json.dumps([c for c in range(0x30000)
                                if not 0xD800 <= c <= 0xDFFF
                                and ('2' + chr(c)).strip() == '2'
                                and (chr(c) + '2').strip() == '2']))
")))
    (unless (string-match "^STRIPPED \\(.*\\)$" output)
      (error "Python did not answer: %s" output))
    (append (json-parse-string (match-string 1 output) :array-type 'list) nil)))

(ert-deftest emacs-anki-elisp-cards-test-a-due-date-is-stripped-as-the-bridge-strips-it ()
  "The bridge strips `days' with Python's `str.strip()' before Anki reads it, so
every character that removes is accepted around a due date -- U+000B, U+001F,
U+0085, a no-break space, an ideographic space -- and no other is: `string-trim'
removes only space, tab, newline and carriage return."
  (emacs-anki-elisp-cards-test--with-anki
    (let ((stripped (emacs-anki-elisp-cards-test--python-stripped)))
      ;; Not vacuous: the set is the known one, and holds what `string-trim' misses.
      (should (equal stripped '(9 10 11 12 13 28 29 30 31 32 133 160 5760
                                8192 8193 8194 8195 8196 8197 8198 8199 8200 8201 8202
                                8232 8233 8239 8287 12288)))
      (emacs-anki-elisp-cards-test--with
        (let ((card (car (emacs-anki-elisp-cards-test--make-cards 1))))
          (dolist (char stripped)
            (dolist (days (list (concat "2" (string char)) (concat (string char) "2")
                                (concat (string char) "2" (string char))))
              (should (equal (list char (emacs-anki-elisp-cards-test--rpc
                                         "cards_set_due_date" :cardIds (list card) :days days))
                             (list char '((count . 1) (days . "2")))))))
          ;; Characters that look like white space and are not stripped.
          (dolist (char '(#x200b #xfeff #x180e #x2060 #xad #x1b #x0))
            (should-not (memq char stripped))
            (should-error (emacs-anki-elisp-cards-test--rpc
                           "cards_set_due_date" :cardIds (list card)
                           :days (concat "2" (string char)))
                          :type 'user-error)))))))

;;; Decks, filtered decks and the search that names them

(defconst emacs-anki-elisp-cards-test--filtered-deck-script
  "from anki.collection import Collection
col = Collection(%S)
basic = col.models.by_name('Basic')
def add(front, did):
    n = col.new_note(basic); n['Front'] = front; col.add_note(n, did)
ir = col.decks.id('IR'); other = col.decks.id('Other')
add('ir1', ir); add('ir2', ir); add('sub1', col.decks.id('IR::Sub'))
add('oth1', other); add('oth2', other); add('oth3', other)
for name in ['A.B', 'AxB', 'a+b', 'x_y', 'xzy', 'My Deck', '\\u00dcn\\u00ef', '\\u00dcn\\u00ef::Sub',
             'A', 'A::B', 'A::B::C', 'A::B:C', 'A::BxC', 'A::blank', 'A_B', 'A:B', 'AzB::C',
             'Sp ace', 'Sp ace::Kid', 'x\\\\y', 'x\\\\y::Kid', 'x*y', 'x*y::Kid',
             'Space', 'N\\u00a0b', 'N b']:
    add('d:' + name, col.decks.id(name))
def filtered(name, search):
    deck = col.sched.get_or_create_filtered_deck(0)
    deck.name = name
    del deck.config.search_terms[:]
    term = deck.config.search_terms.add()
    term.search = search; term.limit = 100; term.order = 0
    col.sched.add_or_update_filtered_deck(deck)
filtered('Filt', 'front:ir1 or front:sub1 or front:oth1')
filtered('IR::FiltChild', 'front:oth2')
col.close(downgrade=True)
"
  "Anki builds the collection the deck searches are judged on.
IR, IR::Sub and Other hold cards, and two filtered decks hold others away from
their homes: `Filt' takes one card each from IR, IR::Sub and Other, and
`IR::FiltChild', which is the current deck, takes one from Other.  A third of
the decks have names a search reads as a pattern.")

(defconst emacs-anki-elisp-cards-test--deck-queries
  '("deck:IR" "deck:ir" "deck:IR::Sub" "deck:Other" "deck:Filt" "deck:IR::FiltChild"
    "deck:Default" "deck:nothing" "deck:filtered" "deck:FILTERED" "deck:current"
    "deck:*" "deck:IR*" "deck:I*" "deck:Fil*" "deck:*::Sub" "deck:IR::" "deck:IR::*"
    "deck:*::*" "deck:*b" "deck:*ir" "deck:A*" "deck:ir*b" "deck:i_" "deck:x_y"
    "deck:x\\_y" "deck:\\*" "deck:IR\\*" "deck:IR\\:\\:Sub" "deck:A.B" "deck:a.b" "deck:a+b"
    "deck:\"My Deck\"" "deck:\"IR::Sub\"" "deck:\"IR\\:\\:Sub\"" "deck:\"IR\""
    "deck:\"Ünï::*\"" "deck:ünï" "deck:ÜNÏ" "deck:ünï::sub" "deck:Ünï*"
    "-deck:IR" "-deck:Other" "-deck:Filt" "-deck:filtered" "-deck:*" "-deck:x_y"
    "deck:IR deck:Filt" "deck:IR -deck:Filt" "deck:IR -deck:IR::Sub"
    "deck:IR OR deck:Other" "deck:current deck:IR" "deck:\"IR::Sub\" OR deck:Filt"
    ;; Anki matches a name in its native form, where `::' is one character
    ;; that `_' and `*' match like any other, and each component of the
    ;; pattern is trimmed of white space and colons and blanked when empty.
    "deck:A_B" "deck:A__" "deck:A_" "deck:A_*" "deck:*_B" "deck:A_B::C" "deck:A_B_C"
    "deck:A::B_C" "deck:A*B" "deck:A:" "deck::A" "deck:A::" "deck:*::" "deck:A:::"
    "deck:A:::B" "deck:A::::B" "deck:A:B" "deck:A\\:B" "deck:A\\::B" "deck:A:\\:B"
    "deck:A::B:C" "deck:A:*" "deck:\"A :: B\"" "deck:\"A:: B\"" "deck:\" A\""
    "deck:\"A \"" "deck:\" : A : \"" "deck:\"A\\: \"" "deck:Sp_ace" "deck:\"Sp ace \""
    "deck:\"Sp ace :: Kid\"" "deck:\"Sp ace::\"" "deck:x\\\\y" "deck:x\\\\\\\\y"
    "deck:Current" "deck:CURRENT" "deck:current::Kid"
    ;; Control characters are dropped from a component, white space of any
    ;; script is trimmed, and a zero-width space is neither.
    "deck:\"A\^A\"" "deck:\"A\^?\"" "deck:\"A\^_B\"" "deck:\"A\t\"" "deck:\"A\u3000\""
    "deck:\"A\u00a0\"" "deck:\"\u2003A\"" "deck:\"A\u0085\"" "deck:\"A\u200b\""
    ;; Inside a component a control character is dropped, except the five that
    ;; are white space (tab to carriage return), and any white space of any
    ;; script reads as one ordinary space: `Sp<tab>ace' finds `Sp ace', not
    ;; `Space', and `N<nbsp>b' finds `N b', not the deck that holds the nbsp.
    "deck:\"Sp\tace\"" "deck:\"Sp\nace\"" "deck:\"Sp\^Kace\"" "deck:\"Sp\face\""
    "deck:\"Sp\race\"" "deck:\"Sp\^Aace\"" "deck:\"Sp\^Nace\"" "deck:\"Sp\^_ace\""
    "deck:\"Sp\^?ace\"" "deck:\"Sp\u0085ace\"" "deck:\"Sp\u00a0ace\""
    "deck:\"Sp\u1680ace\"" "deck:\"Sp\u2000ace\"" "deck:\"Sp\u200aace\""
    "deck:\"Sp\u2028ace\"" "deck:\"Sp\u2029ace\"" "deck:\"Sp\u202face\""
    "deck:\"Sp\u205face\"" "deck:\"Sp\u3000ace\"" "deck:\"Sp\u200bace\""
    "deck:\"Sp\t\tace\"" "deck:\"Sp \tace\"" "deck:\"Sp\u00a0\u00a0ace\""
    "deck:\"N\u00a0b\"" "deck:\"N b\"" "deck:\"N\tb\"" "deck:\"N\u2003b\""
    "deck:\"Sp\tace :: Kid\"" "deck:\"Sp\tace::Kid\"" "deck:\"Sp\tace\t::\tKid\""
    "deck:Sp\\\tace"
    ;; Anki refuses these escapes, and so must this backend.
    "deck:A\\.B" "deck:IR\\" "deck:\\i" "deck:i\\r")
  "The deck terms judged against Anki: subtrees, negation, filtered decks, patterns.")

(defun emacs-anki-elisp-cards-test--anki-search (path queries)
  "Return what Anki finds for each of QUERIES in the collection at PATH.
The answer is a list of (QUERY . SORTED-CARD-IDS), the ids being nil when Anki
refuses the query as invalid, which is told apart by the symbol `refused'."
  (let ((queries-file (make-temp-file "emacs-anki-queries" nil ".json")))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'utf-8))
            (write-region (json-serialize (vconcat queries)) nil queries-file nil 'silent))
          (let ((output (emacs-anki-elisp-cards-test--anki
                         (format "import json
from anki.collection import Collection
col = Collection(%S)
out = []
for query in json.load(open(%S, encoding='utf-8')):
    try:
        out.append(sorted(col.find_cards(query)))
    except Exception:
        out.append(None)
col.close(downgrade=False)
print('RESULT ' + json.dumps(out))
" path queries-file))))
            (unless (string-match "^RESULT \\(.*\\)$" output)
              (error "Anki did not answer: %s" output))
            (cl-mapcar (lambda (query ids) (cons query (if (eq ids :null) 'refused ids)))
                       queries
                       (append (json-parse-string (match-string 1 output)
                                                  :array-type 'list :null-object :null)
                               nil))))
      (delete-file queries-file))))

(defun emacs-anki-elisp-cards-test--here-search (query)
  "Return the sorted card ids this backend finds for QUERY, or `refused'."
  (condition-case nil
      (sort (mapcar (lambda (row) (alist-get 'cardId row))
                    (alist-get 'rows (emacs-anki-elisp-cards-test--rpc
                                      "browser_search" :query query :limit 5000)))
            #'<)
    (emacs-anki-unsupported 'refused)))

(ert-deftest emacs-anki-elisp-cards-test-deck-searches-agree-with-anki-over-filtered-decks ()
  "A `deck:' term finds what Anki finds, filtered decks and patterns included.
Anki matches a card by the deck it is in and by the deck it came from, so a
card held in a filtered deck is found under both; `deck:filtered' is every
card held in one; `deck:current' is the current deck; and `*' and `_' in a name
are a pattern, as in a field search.  Negation selects the rest.  A refusal
by Anki is a refusal here."
  (emacs-anki-elisp-cards-test--with-anki
    (let* ((dir (make-temp-file "emacs-anki-cards" t))
           (path (expand-file-name "decks.anki2" dir)))
      (unwind-protect
          (progn
            (emacs-anki-elisp-cards-test--anki
             (format emacs-anki-elisp-cards-test--filtered-deck-script path))
            (copy-file path (expand-file-name "here.anki2" dir))
            (let ((anki (emacs-anki-elisp-cards-test--anki-search
                         path emacs-anki-elisp-cards-test--deck-queries))
                  (here-copy (expand-file-name "here.anki2" dir)))
              (let ((emacs-anki-backend 'emacs-anki)
                    (emacs-anki-collection-path here-copy)
                    (emacs-anki-elisp--db nil))
                (unwind-protect
                    (progn
                      (pcase-dolist (`(,query . ,expected) anki)
                        (should (equal (list query (emacs-anki-elisp-cards-test--here-search query))
                                       (list query expected))))
                      ;; Not vacuous: the filtered decks really hold cards away from home.
                      (should (= 4 (length (cdr (assoc "deck:filtered" anki)))))
                      (should (cdr (assoc "deck:IR" anki)))
                      (should (cl-find 'refused anki :key #'cdr)))
                  (emacs-anki-elisp-close)))))
        (delete-directory dir t)))))

(defconst emacs-anki-elisp-cards-test--current-decks
  '("A_B" "x\\y" "x*y" "x*y::Kid" "A::B" "A::B::C" "Sp ace" "IR")
  "The decks made current in turn, judged on what `deck:current' then finds.
Several have a name a search would read as a pattern: with `A_B' current, a
pattern reading would find the decks `A::B' and `AxB' too.")

(defun emacs-anki-elisp-cards-test--anki-current-search (path names queries)
  "Return what Anki finds for QUERIES with each of NAMES the current deck.
The answer is a list of (NAME DECK-ID . RESULTS), RESULTS being one sorted list
of card ids for each of QUERIES."
  (let ((output (emacs-anki-elisp-cards-test--anki
                 (format "import json
from anki.collection import Collection
col = Collection(%S)
out = []
for name in json.loads(%S):
    did = col.decks.id_for_name(name)
    col.decks.set_current(did)
    out.append([name, did] + [sorted(col.find_cards(q)) for q in json.loads(%S)])
col.close(downgrade=False)
print('RESULT ' + json.dumps(out))
"
                         path
                         (json-serialize (vconcat names))
                         (json-serialize (vconcat queries))))))
    (unless (string-match "^RESULT \\(.*\\)$" output)
      (error "Anki did not answer: %s" output))
    (json-parse-string (match-string 1 output) :array-type 'list)))

(ert-deftest emacs-anki-elisp-cards-test-current-deck-is-a-name-not-a-pattern ()
  "`deck:current' finds the current deck and its children, whatever it is called.
The current deck's name is taken literally, as Anki takes it: with the deck
`A_B' or `x*y' current, the characters a search reads as a pattern find
that deck and nothing else, and a name with a backslash is found, not refused."
  (emacs-anki-elisp-cards-test--with-anki
    (let* ((dir (make-temp-file "emacs-anki-cards" t))
           (path (expand-file-name "decks.anki2" dir))
           (queries '("deck:current" "-deck:current")))
      (unwind-protect
          (progn
            (emacs-anki-elisp-cards-test--anki
             (format emacs-anki-elisp-cards-test--filtered-deck-script path))
            (copy-file path (expand-file-name "here.anki2" dir))
            (let ((anki (emacs-anki-elisp-cards-test--anki-current-search
                         path emacs-anki-elisp-cards-test--current-decks queries))
                  (here-copy (expand-file-name "here.anki2" dir)))
              (let ((emacs-anki-backend 'emacs-anki)
                    (emacs-anki-collection-path here-copy)
                    (emacs-anki-elisp--db nil))
                (unwind-protect
                    (pcase-dolist (`(,name ,deck-id . ,expected) anki)
                      (sqlite-execute
                       (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                       "update col set conf = json_set(conf, '$.curDeck', ?)"
                       (list deck-id))
                      (should (equal (list name (mapcar #'emacs-anki-elisp-cards-test--here-search queries))
                                     (list name expected)))
                      ;; Not vacuous: the current deck's own cards are found.
                      (should (car expected)))
                  (emacs-anki-elisp-close)))))
        (delete-directory dir t)))))

(defconst emacs-anki-elisp-cards-test--deleted-current-script
  "import json
from anki.collection import Collection
col = Collection(%S)
basic = col.models.by_name('Basic')
def add(front, did):
    n = col.new_note(basic); n['Front'] = front; col.add_note(n, did)
gone = col.decks.id('Gone'); kid = col.decks.id('Gone::Kid'); other = col.decks.id('Other')
add('d1', 1); add('g1', gone); add('gk1', kid); add('o1', other); add('o2', other)
col.decks.set_current(gone)
col.decks.remove([gone])
queries = json.loads(%S)
def judged():
    return [col.decks.current()['name'], [sorted(col.find_cards(q)) for q in queries]]
out = {'deleted': gone, 'after-delete': judged()}
col.set_config('curDeck', 99999999)
out['never-existed'] = judged()
col.close(downgrade=True)
print('RESULT ' + json.dumps(out))
"
  "Anki deletes the current deck and then judges what the current deck is.
The stored id is left naming a deck that is gone, and then one that never was;
both times Anki falls back to deck 1.")

(ert-deftest emacs-anki-elisp-cards-test-a-deleted-current-deck-falls-back-to-the-default-deck ()
  "`deck:current' and `config_get' follow Anki when `curDeck' names no deck.
Anki leaves the stored id dangling and reads it as deck 1.  The missing name
used to become the component `blank', so `deck:current' found `blank' and
`-deck:current' found the default deck's cards."
  (emacs-anki-elisp-cards-test--with-anki
    (let* ((dir (make-temp-file "emacs-anki-cards" t))
           (path (expand-file-name "deleted.anki2" dir))
           (queries '("deck:current" "-deck:current" "deck:current::Kid" "-deck:current::Kid"
                      "deck:Default" "deck:Gone"))
           (output (emacs-anki-elisp-cards-test--anki
                    (format emacs-anki-elisp-cards-test--deleted-current-script
                            path (json-serialize (vconcat queries))))))
      (unwind-protect
          (progn
            (unless (string-match "^RESULT \\(.*\\)$" output)
              (error "Anki did not answer: %s" output))
            (let ((anki (json-parse-string (match-string 1 output)
                                           :object-type 'alist :array-type 'list))
                  (emacs-anki-backend 'emacs-anki)
                  (emacs-anki-collection-path path)
                  (emacs-anki-elisp--db nil))
              (unwind-protect
                  (dolist (scenario `(("after-delete" . ,(alist-get 'deleted anki))
                                      ("never-existed" . 99999999)))
                    (sqlite-execute
                     (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                     "update col set conf = json_set(conf, '$.curDeck', ?)"
                     (list (cdr scenario)))
                    (let ((expected (alist-get (intern (car scenario)) anki)))
                      (should (equal (list (car scenario)
                                           (alist-get 'currentDeck
                                                      (emacs-anki-elisp-cards-test--rpc "config_get"))
                                           (mapcar #'emacs-anki-elisp-cards-test--here-search queries))
                                     (list (car scenario) (car expected) (cadr expected))))
                      ;; Not vacuous: the default deck's own card is what `current' finds.
                      (should (= 1 (length (car (cadr expected)))))))
                (emacs-anki-elisp-close))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-cards-test-without-a-default-deck-the-current-deck-matches-nothing ()
  "With `curDeck' naming no deck and no deck 1 to fall back to, nothing is current.
`deck:current' finds nothing and `-deck:current' finds every card, and
`config_get' names no deck.  Anki does not give this collection (it always has
deck 1); the rule is the one the fallback implies."
  (emacs-anki-elisp-cards-test--with-anki
    (let* ((dir (make-temp-file "emacs-anki-cards" t))
           (path (expand-file-name "nodefault.anki2" dir)))
      (unwind-protect
          (progn
            (emacs-anki-elisp-cards-test--anki
             (format emacs-anki-elisp-cards-test--filtered-deck-script path))
            ;; A deck called `blank' is what an empty name would be read as.
            (emacs-anki-elisp-cards-test--anki
             (format "from anki.collection import Collection
col = Collection(%S)
note = col.new_note(col.models.by_name('Basic')); note['Front'] = 'blank1'
col.add_note(note, col.decks.id('blank'))
col.close(downgrade=True)
" path))
            (let ((emacs-anki-backend 'emacs-anki)
                  (emacs-anki-collection-path path)
                  (emacs-anki-elisp--db nil))
              (unwind-protect
                  (let ((handle (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))))
                    (sqlite-execute
                     handle "update col set decks = json_remove(decks, '$.\"1\"'),
conf = json_set(conf, '$.curDeck', 99999999)")
                    (should-not (emacs-anki-elisp-cards-test--here-search "deck:current"))
                    (should (equal (emacs-anki-elisp-cards-test--here-search "-deck:current")
                                   (emacs-anki-elisp-cards-test--here-search "deck:*")))
                    (should (emacs-anki-elisp-cards-test--here-search "-deck:current"))
                    (should (equal (alist-get 'currentDeck
                                              (emacs-anki-elisp-cards-test--rpc "config_get"))
                                   "")))
                (emacs-anki-elisp-close))))
        (delete-directory dir t)))))

(provide 'emacs-anki-elisp-cards-test)
;;; emacs-anki-elisp-cards-test.el ends here
