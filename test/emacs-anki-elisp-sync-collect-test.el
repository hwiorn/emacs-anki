;;; emacs-anki-elisp-sync-collect-test.el --- What goes up -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-sync-upload.allium
;; Spec:     docs/research/2026-09-14-sync-upload.md
;;
;; Every payload shape asserted here was captured from Anki 26.8.1 uploading
;; to its own sync server.  The two that are easy to get wrong are the usn --
;; an uploaded row carries the server's number, not -1 and not the next one --
;; and `sfld'/`csum', which go out empty because the receiver recomputes them.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-sync-collect-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir
                                            emacs-anki-elisp-sync-collect-test--root)))
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-sync-collect)
(require 'emacs-anki-elisp-fixture)

(defmacro emacs-anki-elisp-sync-collect-test--with (db &rest body)
  "Bind DB to an empty schema-11 collection."
  (declare (indent 1))
  `(let* ((path (emacs-anki-elisp-fixture-make 11))
          (,db (emacs-anki-elisp-db-open path)))
     (unwind-protect (progn ,@body)
       (emacs-anki-elisp-db-close ,db)
       (when (file-exists-p path) (delete-file path)))))

(defun emacs-anki-elisp-sync-collect-test--grave (db usn oid type)
  "Record a deletion in DB.  Schema 11 stores graves as (usn, oid, type)."
  (sqlite-execute (emacs-anki-elisp-db-handle db)
                  "insert into graves (usn, oid, type) values (?,?,?)"
                  (list usn oid type)))

(defun emacs-anki-elisp-sync-collect-test--card (db id usn)
  "Insert card ID into DB carrying USN."
  (sqlite-execute
   (emacs-anki-elisp-db-handle db)
   "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,reps,\
lapses,left,odue,odid,flags,data) values (?,?,2,0,55,?,1,1,9,3,2500,4,1,0,0,0,0,'{\"s\":1}')"
   (list id (+ id 100) usn)))

(defun emacs-anki-elisp-sync-collect-test--note (db id usn)
  "Insert note ID into DB carrying USN."
  (sqlite-execute
   (emacs-anki-elisp-db-handle db)
   "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) \
values (?,?,7,55,?,' korean ',?,'front',12345,0,'')"
   (list id (format "g%d" id) usn (concat "front" (string 31) "back"))))

;;; Deletions

(ert-deftest emacs-anki-elisp-sync-collect-test-graves-group-by-kind ()
  "Pending deletions are grouped the way the protocol groups them.

Measured: {\"chunk\":{\"cards\":[id],\"decks\":[],\"notes\":[id]}}.  Type 0 is
a card, 1 a note, 2 a deck."
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--grave db -1 10 0)
    (emacs-anki-elisp-sync-collect-test--grave db -1 20 1)
    (emacs-anki-elisp-sync-collect-test--grave db -1 30 2)
    ;; Already sent, so not ours to send again.
    (emacs-anki-elisp-sync-collect-test--grave db 7 40 0)
    (let ((graves (emacs-anki-elisp-sync-collect-graves db)))
      (should (equal (append (alist-get 'cards graves) nil) '(10)))
      (should (equal (append (alist-get 'notes graves) nil) '(20)))
      (should (equal (append (alist-get 'decks graves) nil) '(30))))))

(ert-deftest emacs-anki-elisp-sync-collect-test-graves-are-arrays ()
  "Each kind is an array even when empty, because the protocol sends arrays.

A nil where an empty array belongs serialises as null, and the server reads
that as a different message."
  (emacs-anki-elisp-sync-collect-test--with db
    (let ((graves (emacs-anki-elisp-sync-collect-graves db)))
      (should (equal (json-serialize graves)
                     "{\"cards\":[],\"notes\":[],\"decks\":[]}")))))

(ert-deftest emacs-anki-elisp-sync-collect-test-no-deletions-is-nil ()
  "Nothing pending answers nil, so the caller can skip the step.

Measured: a client with nothing to delete does not call `applyGraves' at all."
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--grave db 7 40 0)
    (should (null (emacs-anki-elisp-sync-collect-pending-graves-p db)))
    (emacs-anki-elisp-sync-collect-test--grave db -1 10 0)
    (should (emacs-anki-elisp-sync-collect-pending-graves-p db))))

;;; Rows

(ert-deftest emacs-anki-elisp-sync-collect-test-a-card-goes-out-whole ()
  "An unsent card is collected as its eighteen columns, in the wire order."
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--card db 500 -1)
    (let* ((chunks (emacs-anki-elisp-sync-collect-chunks db 4))
           (card (aref (alist-get 'cards (car chunks)) 0)))
      (should (= (length card) 18))
      ;; id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps,
      ;; lapses, left, odue, odid, flags, data
      (should (= (aref card 0) 500))
      (should (= (aref card 1) 600))
      (should (= (aref card 2) 2))
      (should (= (aref card 4) 55))
      ;; The server's number, not -1 and not the next one.
      (should (= (aref card 5) 4))
      (should (= (aref card 8) 9))
      (should (equal (aref card 17) "{\"s\":1}")))))

(ert-deftest emacs-anki-elisp-sync-collect-test-a-sent-card-stays-put ()
  "A card already carrying a server's number is not collected again."
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--card db 500 3)
    (should (null (emacs-anki-elisp-sync-collect-chunks db 4)))))

(ert-deftest emacs-anki-elisp-sync-collect-test-a-note-sends-no-sort-field ()
  "A note's fields survive, and `sfld' and `csum' go out empty.

Measured: [id, guid, mid, mod, usn, tags, flds, \"\", \"\", flags, data].  The
receiver recomputes both; sending the local ones would ask the server to
trust a sort key it is about to derive anyway."
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--note db 700 -1)
    (let* ((chunks (emacs-anki-elisp-sync-collect-chunks db 4))
           (note (aref (alist-get 'notes (car chunks)) 0)))
      (should (= (length note) 11))
      (should (= (aref note 0) 700))
      (should (equal (aref note 1) "g700"))
      (should (= (aref note 4) 4))
      (should (equal (aref note 5) " korean "))
      (should (equal (aref note 6) (concat "front" (string 31) "back")))
      (should (equal (aref note 7) ""))
      (should (equal (aref note 8) "")))))

(ert-deftest emacs-anki-elisp-sync-collect-test-carriage-returns-go-out-as-stored ()
  "A field's carriage returns reach the server byte for byte.

`sqlite-select' decodes text with end-of-line conversion: a stored CRLF came
back as LF and a lone CR as LF, so a note pasted from Windows or the web was
uploaded with its text rewritten."
  (emacs-anki-elisp-sync-collect-test--with db
    (let ((flds (concat "a" (string 13 10) "b" (string 31) "c" (string 13))))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,\
flags,data) values (701,?,7,55,-1,?,?,'a',1,0,?)"
                      (list (concat "g" (string 13)) (concat " t" (string 13) " ")
                            flds (string 13)))
      (let ((note (aref (alist-get 'notes (car (emacs-anki-elisp-sync-collect-chunks db 4))) 0)))
        (should (equal (aref note 1) (concat "g" (string 13))))
        (should (equal (aref note 5) (concat " t" (string 13) " ")))
        (should (equal (aref note 6) flds))
        (should (equal (aref note 10) (string 13)))))))

(ert-deftest emacs-anki-elisp-sync-collect-test-a-review-goes-out-whole ()
  "An unsent review is collected as its nine columns."
  (emacs-anki-elisp-sync-collect-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,\
time,type) values (900,500,-1,3,-600,0,224,2500,0)")
    (let* ((chunks (emacs-anki-elisp-sync-collect-chunks db 4))
           (review (aref (alist-get 'revlog (car chunks)) 0)))
      (should (= (length review) 9))
      (should (= (aref review 0) 900))
      (should (= (aref review 1) 500))
      (should (= (aref review 2) 4))
      (should (= (aref review 3) 3))
      (should (= (aref review 6) 224)))))

(ert-deftest emacs-anki-elisp-sync-collect-test-only-the-last-chunk-is-done ()
  "Rows are sent in bounded batches and only the last says it is finished.

A batch saying `done' before the rest have gone would have the server stop
listening with rows still here."
  (emacs-anki-elisp-sync-collect-test--with db
    (dotimes (i 5)
      (emacs-anki-elisp-sync-collect-test--card db (+ 500 i) -1))
    (let ((chunks (emacs-anki-elisp-sync-collect-chunks db 4 :batch-size 2)))
      (should (= (length chunks) 3))
      (should (equal (alist-get 'done (nth 0 chunks)) :false))
      (should (equal (alist-get 'done (nth 1 chunks)) :false))
      (should (equal (alist-get 'done (nth 2 chunks)) t))
      (should (= (length (alist-get 'cards (nth 0 chunks))) 2))
      (should (= (length (alist-get 'cards (nth 2 chunks))) 1)))))

(ert-deftest emacs-anki-elisp-sync-collect-test-nothing-to-send-is-one-done ()
  "A collection with nothing unsent still has to tell the server it is done."
  (emacs-anki-elisp-sync-collect-test--with db
    (let ((chunks (emacs-anki-elisp-sync-collect-chunks db 4 :always t)))
      (should (= (length chunks) 1))
      (should (equal (alist-get 'done (car chunks)) t))
      (should (null (alist-get 'cards (car chunks)))))))

(ert-deftest emacs-anki-elisp-sync-collect-test-the-servers-deletions-win ()
  "A row the server has just deleted is not uploaded back into existence."
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--card db 500 -1)
    (emacs-anki-elisp-sync-collect-test--card db 501 -1)
    (emacs-anki-elisp-sync-collect-test--note db 700 -1)
    (let* ((chunks (emacs-anki-elisp-sync-collect-chunks
                    db 4 :excluding '((cards . [500]) (notes . [700]))))
           (cards (alist-get 'cards (car chunks))))
      (should (= (length cards) 1))
      (should (= (aref (aref cards 0) 0) 501))
      (should (null (alist-get 'notes (car chunks)))))))

;;; Configuration

(ert-deftest emacs-anki-elisp-sync-collect-test-only-changed-decks-go-up ()
  "A deck changed here is collected; one the server already has is not."
  (emacs-anki-elisp-sync-collect-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set decks = ?"
                    (list "{\"2\":{\"id\":2,\"name\":\"JP\",\"usn\":-1},\
\"3\":{\"id\":3,\"name\":\"EN\",\"usn\":5}}"))
    (let* ((changes (emacs-anki-elisp-sync-collect-changes db 4))
           (decks (aref (alist-get 'decks changes) 0)))
      (should (= (length decks) 1))
      (should (equal (alist-get 'name (aref decks 0)) "JP"))
      ;; Stamped with the server's number on its way out.
      (should (= (alist-get 'usn (aref decks 0)) 4)))))

(ert-deftest emacs-anki-elisp-sync-collect-test-decks-carry-their-config ()
  "Decks and deck configurations travel as one two-element array.

Measured: \"decks\":[[decks...],[configurations...]]."
  (emacs-anki-elisp-sync-collect-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set dconf = ?"
                    (list "{\"1\":{\"id\":1,\"name\":\"Default\",\"usn\":-1}}"))
    (let ((decks (alist-get 'decks (emacs-anki-elisp-sync-collect-changes db 4))))
      (should (= (length decks) 2))
      (should (= (length (aref decks 0)) 0))
      (should (= (length (aref decks 1)) 1))
      (should (= (alist-get 'usn (aref (aref decks 1) 0)) 4)))))

(ert-deftest emacs-anki-elisp-sync-collect-test-tags-go-out-as-names ()
  "Changed tags are sent as bare names, not as the objects they are stored in.

Schema 11 keeps them as a map of name to update number; the wire carries
[\"korean\",\"vocab::core\"]."
  (emacs-anki-elisp-sync-collect-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set tags = ?"
                    (list "{\"korean\":-1,\"sent\":3,\"vocab::core\":-1}"))
    (let ((tags (append (alist-get 'tags
                                   (emacs-anki-elisp-sync-collect-changes db 4))
                        nil)))
      (should (equal (sort tags #'string<) '("korean" "vocab::core"))))))

(ert-deftest emacs-anki-elisp-sync-collect-test-configuration-travels-only-when-newer ()
  "This side's configuration and creation time go up only when it is newer.

`lnewer' decides whose configuration wins.  Sending ours while the server is
the newer side would push an older configuration over a newer one."
  (emacs-anki-elisp-sync-collect-test--with db
    (let ((newer (emacs-anki-elisp-sync-collect-changes db 4 :newer t))
          (older (emacs-anki-elisp-sync-collect-changes db 4 :newer nil)))
      (should (assq 'conf newer))
      (should (assq 'crt newer))
      (should-not (assq 'conf older))
      (should-not (assq 'crt older)))))

(ert-deftest emacs-anki-elisp-sync-collect-test-an-unchanged-collection-sends-empties ()
  "Nothing changed here still serialises as the arrays the protocol expects."
  (emacs-anki-elisp-sync-collect-test--with db
    (let ((changes (emacs-anki-elisp-sync-collect-changes db 4)))
      (should (equal (json-serialize changes)
                     "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}")))))

(provide 'emacs-anki-elisp-sync-collect-test)
;;; emacs-anki-elisp-sync-collect-test.el ends here
