;;; emacs-anki-elisp-sync-apply-test.el --- Writing what a server sent -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-14-incremental-sync-plan.md
;;
;; This is the first code in the backend that writes to a collection, and it
;; writes on behalf of a server.  The tests that matter most here are not the
;; ones checking a row arrived: they are the ones checking that a failure
;; partway leaves the collection exactly as it was.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-sync-apply-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(add-to-list 'load-path (expand-file-name "lisp" emacs-anki-elisp-sync-apply-test--root))
(add-to-list 'load-path (expand-file-name "test" emacs-anki-elisp-sync-apply-test--root))
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-sync-apply)
(require 'emacs-anki-elisp-note)
(require 'emacs-anki-elisp-fixture)

(defmacro emacs-anki-elisp-sync-apply-test--with (var &rest body)
  "Bind VAR to an open schema-11 collection for BODY."
  (declare (indent 1))
  `(let* ((path (emacs-anki-elisp-fixture-make 11))
          (,var (emacs-anki-elisp-db-open path)))
     (unwind-protect (progn ,@body)
       (emacs-anki-elisp-db-close ,var)
       (when (file-exists-p path) (delete-file path)))))

;;; Rows the server sent

(ert-deftest emacs-anki-elisp-sync-apply-test-card-columns-land-in-order ()
  "Every one of a card's eighteen values is written to the column it names.

Checked by column name rather than by position.  A row written one column out
is still a row: the collection opens, the counts are right, and the due dates
are somebody else's."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-cards
     db (list [111 222 2 3 1789313227 5 1 2 6 7 2500 8 9 10 11 12 13 "{\"k\":1}"]))
    (let ((row (car (sqlite-select
                     (emacs-anki-elisp-db-handle db)
                     "select id, nid, did, ord, mod, usn, type, queue, due, ivl, \
factor, reps, lapses, left, odue, odid, flags, data from cards where id = 111"))))
      (should (equal row '(111 222 2 3 1789313227 5 1 2 6 7 2500 8 9 10 11 12 13
                               "{\"k\":1}"))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-note-fields-and-tags-survive ()
  "A note's fields keep their separator and its tags keep their spaces.

Anki joins fields with U+001F and stores tags padded with a space at each
end, which is what makes `tag:kan' fail to match `kanji'.  Losing either is
silent: the note is there and its search behaviour is wrong."
  (emacs-anki-elisp-sync-apply-test--with db
    (let ((flds (concat "front text" (string 31) "back text")))
      (emacs-anki-elisp-sync-apply-notes
       db (list (vector 333 "guid1" 7 1789313227 5 " mytag other::nested "
                        flds "" "" 0 "")))
      (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                     "select tags, flds from notes where id = 333"))))
        (should (equal (nth 0 row) " mytag other::nested "))
        (should (equal (nth 1 row) flds))
        (should (equal (split-string (nth 1 row) (string 31))
                       '("front text" "back text")))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-sort-field-and-checksum-are-computed ()
  "The sort field and checksum arrive empty and are worked out here.

The protocol sends them as empty strings and expects the receiver to fill
them in.  Storing the empty strings would leave the browser sorting every
note under the same blank key and duplicate detection matching everything."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-notes
     db (list (vector 444 "guid2" 7 0 5 "" (concat "Hello" (string 31) "World")
                      "" "" 0 "")))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select sfld, csum from notes where id = 444"))))
      (should (equal (format "%s" (nth 0 row)) "Hello"))
      ;; Anki's checksum is the first eight hex digits of the SHA-1 of the
      ;; sort field, read as a number.
      (should (= (nth 1 row)
                 (string-to-number (substring (secure-hash 'sha1 "Hello") 0 8) 16))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-rows-are-replaced-not-duplicated ()
  "A row the collection already has is replaced by the server's version."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-cards
     db (list [111 222 2 0 1 5 0 0 0 0 2500 0 0 0 0 0 0 ""]))
    (emacs-anki-elisp-sync-apply-cards
     db (list [111 222 2 0 2 6 0 0 99 0 2500 0 0 0 0 0 0 ""]))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from cards")) 1))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select due from cards where id = 111")) 99))))

(ert-deftest emacs-anki-elisp-sync-apply-test-existing-review-history-is-kept ()
  "A review already recorded is not overwritten by one arriving with its id.

How Anki resolves this is not something the capture showed, so the choice
here is the conservative one: an id already present is left alone.  Review
history is append-only in practice, and inventing a merge rule would be
guessing with somebody's study record."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-revlog db (list [555 1 5 3 10 10 2500 1000 1]))
    (emacs-anki-elisp-sync-apply-revlog db (list [555 1 5 1 99 99 1300 9999 1]))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select ease, ivl from revlog where id = 555"))))
      (should (equal row '(3 10))))))

;;; Deletions

(ert-deftest emacs-anki-elisp-sync-apply-test-graves-remove-what-they-name ()
  "A deletion removes the row it names and leaves its neighbours alone."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-cards
     db (list [1 10 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]
              [2 20 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]))
    (emacs-anki-elisp-sync-apply-notes
     db (list (vector 10 "g10" 7 0 5 "" "a" "" "" 0 "")
              (vector 20 "g20" 7 0 5 "" "b" "" "" 0 "")))
    (emacs-anki-elisp-sync-apply-graves db '((cards . [1]) (notes . [10]) (decks . [])))
    (should (equal (mapcar #'car (sqlite-select (emacs-anki-elisp-db-handle db)
                                                "select id from cards")) '(2)))
    (should (equal (mapcar #'car (sqlite-select (emacs-anki-elisp-db-handle db)
                                                "select id from notes")) '(20)))))

(ert-deftest emacs-anki-elisp-sync-apply-test-deck-graves-edit-the-col-row ()
  "A deleted deck leaves the JSON in the `col' row, where schema 11 keeps decks."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-graves db '((cards . []) (notes . []) (decks . [2])))
    (let ((decks (emacs-anki-elisp-db-decks db)))
      (should-not (assq (intern "2") decks))
      ;; And the others are still there.
      (should (assq (intern "1") decks)))))

;;; Configuration the server sent

(ert-deftest emacs-anki-elisp-sync-apply-test-changes-replace-the-col-json ()
  "Notetypes, decks, deck config and tags replace what the collection had."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-changes
     db `((models . [((id . 9) (name . "Server Model"))])
          (decks . [[((id . 42) (name . "ServerDeck"))] [((id . 1) (name . "Default"))]])
          (tags . ["alpha" "beta"])))
    (should (equal (alist-get 'name (emacs-anki-elisp-db-deck db 42)) "ServerDeck"))
    (should (equal (alist-get 'name (emacs-anki-elisp-db-model db 9)) "Server Model"))))

(ert-deftest emacs-anki-elisp-sync-apply-test-absent-config-is-left-alone ()
  "A server that sends no `conf' does not clear the collection's own.

`conf' and `crt' travel only from the newer side.  Treating their absence as
an instruction to empty them would wipe the user's settings on every sync
where the server had nothing to say about them."
  (emacs-anki-elisp-sync-apply-test--with db
    (let ((before (emacs-anki-elisp-db-config db)))
      (emacs-anki-elisp-sync-apply-changes db '((models . []) (decks . [[] []]) (tags . [])))
      (should (equal (emacs-anki-elisp-db-config db) before)))))

(ert-deftest emacs-anki-elisp-sync-apply-test-config-is-taken-when-offered ()
  "When the server does send `conf' and `crt', both are stored."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-changes
     db '((models . []) (decks . [[] []]) (tags . [])
          (conf . ((curDeck . 5) (collapseTime . 600)))
          (crt . 1789239600)))
    (should (= (alist-get 'curDeck (emacs-anki-elisp-db-config db)) 5))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select crt from col"))
               1789239600))))

;;; All of it, or none of it

(ert-deftest emacs-anki-elisp-sync-apply-test-a-failure-leaves-nothing-behind ()
  "An error partway through leaves the collection exactly as it was.

This is the rule the whole file exists to keep.  A sync that writes half a
server's changes produces a collection that is neither what was here nor what
is there, and nothing afterwards can tell which rows are which."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (let ((db (emacs-anki-elisp-db-open path)))
          (unwind-protect
              (progn
                (emacs-anki-elisp-sync-apply-cards
                 db (list [1 10 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]))
                (should-error
                 (emacs-anki-elisp-db-transaction db
                   (lambda ()
                     (emacs-anki-elisp-sync-apply-cards
                      db (list [2 20 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]))
                     (error "something went wrong mid-sync"))))
                ;; The card written inside the failed transaction is gone; the
                ;; one written before it is untouched.
                (should (equal (mapcar #'car
                                       (sqlite-select (emacs-anki-elisp-db-handle db)
                                                      "select id from cards"))
                               '(1))))
            (emacs-anki-elisp-db-close db)))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-sync-apply-test-a-success-is-kept ()
  "What a completed transaction wrote is still there afterwards."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-db-transaction db
      (lambda ()
        (emacs-anki-elisp-sync-apply-cards
         db (list [7 70 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]))))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from cards")) 1))))

;;; What the sanity check counts

(ert-deftest emacs-anki-elisp-sync-apply-test-counts-are-in-the-protocol-order ()
  "The counts are (cards notes revlog graves models decks deck-config).

The server compares them position by position, so an order that looks
plausible but is wrong reports a healthy collection as diverged -- or worse,
a diverged one as healthy."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-cards
     db (list [1 10 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]
              [2 20 2 0 0 5 0 0 0 0 2500 0 0 0 0 0 0 ""]))
    (emacs-anki-elisp-sync-apply-notes
     db (list (vector 10 "g" 7 0 5 "" "a" "" "" 0 "")))
    (emacs-anki-elisp-sync-apply-revlog db (list [1 1 5 3 10 10 2500 100 1]))
    (let ((counts (emacs-anki-elisp-sync-apply-counts db)))
      (should (= (nth 0 counts) 2))     ; cards
      (should (= (nth 1 counts) 1))     ; notes
      (should (= (nth 2 counts) 1))     ; revlog
      (should (= (nth 3 counts) 0))     ; graves
      (should (= (nth 5 counts) (length (emacs-anki-elisp-db-decks db)))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-changes-merge-rather-than-replace ()
  "What the server sends is merged into what is here, not put in its place.

`applyChanges' carries only what *changed*.  Treating it as the full set
deletes every deck and notetype the server had no reason to mention -- caught
by a live sync reporting seven decks on the server against one here, after a
sync that was supposed to add one."
  (emacs-anki-elisp-sync-apply-test--with db
    (let ((before (length (emacs-anki-elisp-db-decks db))))
      (should (> before 1))
      (emacs-anki-elisp-sync-apply-changes
       db '((models . [((id . 9) (name . "New Model"))])
            (decks . [[((id . 42) (name . "NewDeck"))] []])
            (tags . ["fresh"])))
      ;; The new one arrived.
      (should (equal (alist-get 'name (emacs-anki-elisp-db-deck db 42)) "NewDeck"))
      ;; And the ones already here are still here.
      (should (= (length (emacs-anki-elisp-db-decks db)) (1+ before)))
      (should (emacs-anki-elisp-db-deck db 1)))))

(ert-deftest emacs-anki-elisp-sync-apply-test-changed-entries-win ()
  "An entry the server sends replaces the one here that shares its id."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-changes
     db '((models . []) (decks . [[((id . 1) (name . "Renamed"))] []]) (tags . [])))
    (should (equal (alist-get 'name (emacs-anki-elisp-db-deck db 1)) "Renamed"))))

(ert-deftest emacs-anki-elisp-sync-apply-test-null-and-false-round-trip ()
  "A value the server sent as false stays false, and null stays null.

Reading and writing have to agree on what marks each of them.  They did not:
reading produced `:null' and writing accepted only `nil', so any real
collection -- every deck Anki writes has five null fields -- crashed the
moment a change arrived.  And where writing did succeed it turned `false'
into `null', which is a different value with different behaviour, on the
server's entries only."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-changes
     db `((models . [])
          (decks . [[((id . 42) (name . "Srv") (collapsed . :false)
                      (reviewLimit . :null) (dyn . 0))]
                    []])
          (tags . [])))
    (let ((stored (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                       "select decks from col"))))
      (should (string-match-p "\"collapsed\":false" stored))
      (should (string-match-p "\"reviewLimit\":null" stored))
      (should-not (string-match-p "\"collapsed\":null" stored)))))

(ert-deftest emacs-anki-elisp-sync-apply-test-untouched-entries-keep-their-values ()
  "Entries the server did not mention keep their own nulls and falses.

The merge rewrites the whole JSON object, so every entry in it passes through
serialisation -- including the ones nobody asked to change."
  (emacs-anki-elisp-sync-apply-test--with db
    (let ((before (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                       "select decks from col"))))
      (should (string-match-p "\"collapsed\":false" before))
      (should (string-match-p "\"reviewLimit\":null" before))
      (emacs-anki-elisp-sync-apply-changes
       db '((models . []) (decks . [[((id . 99) (name . "Other"))] []]) (tags . [])))
      (let ((after (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select decks from col"))))
        (should (string-match-p "\"collapsed\":false" after))
        (should (string-match-p "\"reviewLimit\":null" after))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-short-rows-are-refused ()
  "A row with fewer values than columns is refused, not padded with nulls.

`sqlite-execute' binds a missing parameter as NULL without complaining, so a
truncated reply became a card whose note and deck were NULL -- and the sanity
check compares counts, so it passed, and it was committed."
  (emacs-anki-elisp-sync-apply-test--with db
    (let ((err (should-error (emacs-anki-elisp-sync-apply-cards db (list [201 1 1])))))
      (should (string-match-p "18" (format "%s" err))))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from cards")) 0))
    (should-error (emacs-anki-elisp-sync-apply-notes db (list (vector 1 "g" 7))))
    (should-error (emacs-anki-elisp-sync-apply-revlog db (list [1 1 5])))))

(ert-deftest emacs-anki-elisp-sync-apply-test-a-nested-transaction-is-refused ()
  "A transaction inside a transaction is refused rather than quietly flattened.

`sqlite-transaction' answers nil instead of signalling when one is already
open, so the inner commit would end the outer one and the outer rollback
would undo nothing -- the single promise this file makes, broken silently."
  (emacs-anki-elisp-sync-apply-test--with db
    (should-error
     (emacs-anki-elisp-db-transaction
      db (lambda ()
           (emacs-anki-elisp-db-transaction db (lambda () t)))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-stamping-marks-what-was-sent ()
  "Rows that were unsent carry the server's number afterwards.

Measured: an uploaded row is stamped with the server's current number, not
with the next one.  A row left at -1 would be sent again next time; a row
given the wrong number would be skipped by a sync that should carry it."
  (emacs-anki-elisp-sync-apply-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,reps,lapses,left,odue,odid,flags,data) values (1,1,1,0,0,-1,0,0,0,0,2500,0,0,0,0,0,0,'')")
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,reps,lapses,left,odue,odid,flags,data) values (2,2,1,0,0,6,0,0,0,0,2500,0,0,0,0,0,0,'')")
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) values (1,'g',7,0,-1,'','f','f',0,0,'')")
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) values (1,1,-1,3,1,1,0,0,0)")
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into graves (usn, oid, type) values (-1, 5, 0)")
    (emacs-anki-elisp-sync-apply-stamp-uploaded db 4)
    (let ((handle (emacs-anki-elisp-db-handle db)))
      (should (= (caar (sqlite-select handle "select usn from cards where id = 1")) 4))
      ;; Already carried a number, so it was not this sync's to change.
      (should (= (caar (sqlite-select handle "select usn from cards where id = 2")) 6))
      (should (= (caar (sqlite-select handle "select usn from notes")) 4))
      (should (= (caar (sqlite-select handle "select usn from revlog")) 4))
      ;; Deletions are stamped and kept, not removed.
      (should (= (caar (sqlite-select handle "select usn from graves")) 4))
      (should (= (caar (sqlite-select handle "select count(*) from graves")) 1)))))

(ert-deftest emacs-anki-elisp-sync-apply-test-stamping-reaches-the-col-row ()
  "Decks, notetypes, deck configurations and tags are stamped too.

They live in the `col' row rather than in tables of their own, and one left
at -1 would be offered to the server again on every later sync."
  (emacs-anki-elisp-sync-apply-test--with db
    (let ((handle (emacs-anki-elisp-db-handle db)))
      (sqlite-execute handle "update col set decks = ?"
                      (list "{\"2\":{\"id\":2,\"name\":\"JP\",\"usn\":-1},\"3\":{\"id\":3,\"name\":\"EN\",\"usn\":5}}"))
      (sqlite-execute handle "update col set models = ?"
                      (list "{\"7\":{\"id\":7,\"name\":\"Basic\",\"usn\":-1}}"))
      (sqlite-execute handle "update col set dconf = ?"
                      (list "{\"1\":{\"id\":1,\"usn\":-1}}"))
      (sqlite-execute handle "update col set tags = ?"
                      (list "{\"korean\":-1,\"sent\":3}"))
      (emacs-anki-elisp-sync-apply-stamp-uploaded db 4)
      (let ((decks (emacs-anki-elisp-db--col-json db "decks")))
        (should (= (alist-get 'usn (emacs-anki-elisp-db--by-id decks 2)) 4))
        (should (= (alist-get 'usn (emacs-anki-elisp-db--by-id decks 3)) 5)))
      (should (= (alist-get 'usn (emacs-anki-elisp-db--by-id
                                  (emacs-anki-elisp-db--col-json db "models") 7))
                 4))
      (should (= (alist-get 'usn (emacs-anki-elisp-db--by-id
                                  (emacs-anki-elisp-db--col-json db "dconf") 1))
                 4))
      (let ((tags (emacs-anki-elisp-db--col-json db "tags")))
        (should (= (alist-get 'korean tags) 4))
        (should (= (alist-get 'sent tags) 3))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-stamping-keeps-what-it-does-not-touch ()
  "Stamping rewrites the update number and nothing else in the object.

A deck round-tripped through a JSON reader that loses a null, or that
reorders an object into something Anki reads differently, is a deck the user
gets back changed by a sync that only meant to mark it sent."
  (emacs-anki-elisp-sync-apply-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set decks = ?"
                    (list "{\"2\":{\"id\":2,\"name\":\"JP\",\"usn\":-1,\"collapsed\":false,\"reviewLimit\":null,\"newToday\":[0,3]}}"))
    (emacs-anki-elisp-sync-apply-stamp-uploaded db 4)
    (let ((deck (emacs-anki-elisp-db--by-id
                 (emacs-anki-elisp-db--col-json db "decks") 2)))
      (should (equal (alist-get 'name deck) "JP"))
      (should (eq (alist-get 'collapsed deck) :false))
      (should (eq (alist-get 'reviewLimit deck) :null))
      (should (equal (append (alist-get 'newToday deck) nil) '(0 3))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-a-note-sorts-where-anki-sorts-it ()
  "A note arriving over sync is filed under the text Anki would file it under.

`sfld' and `csum' come over empty -- the protocol says the receiver derives
them -- and this derived them from the raw first field.  A note whose sort
field holds markup then sorted under its own HTML, and duplicate detection
compared checksums of different things.  Anki's database check silently
repairs both, so nothing was lost; the browser was simply wrong until
something ran a check."
  (emacs-anki-elisp-sync-apply-test--with db
    (emacs-anki-elisp-sync-apply-notes
     db (list (vector 700 "g700" 7 0 4 ""
                      (concat "<b>bold</b> <img src=\"x.png\">" (string 31) "back")
                      "" "" 0 "")))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select sfld, csum from notes where id = 700"))))
      (should (equal (nth 0 row) "bold  x.png "))
      (should (= (nth 1 row) (emacs-anki-elisp-note-checksum "bold  x.png "))))))

(ert-deftest emacs-anki-elisp-sync-apply-test-a-note-sorts-on-its-notetypes-field ()
  "A notetype that sorts on its second field files the note by that one."
  (emacs-anki-elisp-sync-apply-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set models = ?"
                    (list "{\"7\":{\"id\":7,\"name\":\"Basic\",\"sortf\":1,\
\"flds\":[{\"name\":\"Front\",\"ord\":0},{\"name\":\"Back\",\"ord\":1}]}}"))
    (emacs-anki-elisp-sync-apply-notes
     db (list (vector 701 "g701" 7 0 4 ""
                      (concat "the front" (string 31) "the back")
                      "" "" 0 "")))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select sfld, csum from notes where id = 701"))))
      (should (equal (nth 0 row) "the back"))
      ;; And the checksum still comes off the *first* field.  Anki reads the
      ;; two values from two different fields, so a notetype that sorts on its
      ;; second is the only kind that can tell them apart -- which is why
      ;; taking both from the sort field went unreported.
      (should (= (nth 1 row) (emacs-anki-elisp-note-checksum "the front"))))))

(provide 'emacs-anki-elisp-sync-apply-test)
;;; emacs-anki-elisp-sync-apply-test.el ends here
