;;; emacs-anki-elisp-sync-collect.el --- What this collection owes a server -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-sync-upload.allium
;; Spec:     docs/research/2026-09-14-sync-upload.md
;;
;; Reading the collection to decide what to send.  No requests and no writes:
;; `emacs-anki-elisp-sync.el' speaks the protocol and touches no database,
;; `emacs-anki-elisp-sync-apply.el' writes and makes no requests, and this
;; answers "what goes up".  Folding it into the writer would give one file
;; both halves of the collection's state and make an upload bug
;; indistinguishable from a download one.
;;
;; The one rule that is not guessable, and that the whole thing rests on: an
;; uploaded row carries the **server's current update number**, not -1 and not
;; the next one.  Measured across two consecutive syncs.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'emacs-anki-elisp-db)

(defconst emacs-anki-elisp-sync-collect--unsent -1
  "The update number marking a row as changed here and not yet sent.")

(defconst emacs-anki-elisp-sync-collect-batch-size 250
  "How many rows one `applyChunk' carries.

A whole collection in one request is a request a server may refuse by size
and a client may fail to hold in memory, and neither failure says which row
was the problem.")

;;; Deletions

(defconst emacs-anki-elisp-sync-collect--grave-kinds
  '((cards . 0) (notes . 1) (decks . 2))
  "How the protocol groups a deletion, and the `type' schema 11 stores for it.")

(defun emacs-anki-elisp-sync-collect-pending-graves-p (db)
  "Return non-nil when DB holds deletions no server has been told about.

Asked separately because a client with nothing to delete does not call
`applyGraves' at all -- measured, and skipping a step the other end is not
waiting for is the same kind of mistake as skipping one it is."
  (> (or (caar (sqlite-select
                (emacs-anki-elisp-db-handle db)
                "select count(*) from graves where usn = ?"
                (list emacs-anki-elisp-sync-collect--unsent)))
         0)
     0))

(defun emacs-anki-elisp-sync-collect-graves (db)
  "Return the deletions DB owes a server, grouped as the protocol groups them.

Each kind is a vector even when it holds nothing: nil would serialise as null,
and null is a different message from an empty list."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (mapcar
     (lambda (pair)
       (cons (car pair)
             (vconcat
              (mapcar #'car
                      (sqlite-select
                       handle
                       "select oid from graves where usn = ? and type = ? \
order by oid"
                       (list emacs-anki-elisp-sync-collect--unsent (cdr pair)))))))
     emacs-anki-elisp-sync-collect--grave-kinds)))

;;; Rows

(defconst emacs-anki-elisp-sync-collect--row-queries
  '((cards . "select id, nid, did, ord, mod, usn, type, queue, due, ivl, \
factor, reps, lapses, left, odue, odid, flags, cast(data as blob) from cards \
where usn = ? order by id")
    (notes . "select id, cast(guid as blob), mid, mod, usn, cast(tags as blob), \
cast(flds as blob), sfld, csum, flags, cast(data as blob) from notes \
where usn = ? order by id")
    (revlog . "select id, cid, usn, ease, ivl, lastIvl, factor, time, type \
from revlog where usn = ? order by id"))
  "The columns each kind of row travels as, in the order the protocol uses.
Text columns are read as bytes; see
`emacs-anki-elisp-sync-collect--text-columns'.")

(defconst emacs-anki-elisp-sync-collect--text-columns
  '((cards . (17)) (notes . (1 5 6 10)) (revlog . nil))
  "Where each kind of row holds text read through `cast(... as blob)'.
Decoded exactly, because `sqlite-select' rewrites carriage returns and a row
sent with its text changed is a change the user never made.")

(defconst emacs-anki-elisp-sync-collect--usn-column
  '((cards . 5) (notes . 4) (revlog . 2))
  "Where the update number sits in each kind of row.")

(defun emacs-anki-elisp-sync-collect--row (kind values usn)
  "Return VALUES of KIND as the vector the protocol carries, stamped with USN.

A note's sort field and checksum go out empty.  That is what Anki sends and
what this backend already expects to receive: the side that stores the note
derives both, and sending local ones would ask the server to trust a sort key
it is about to compute anyway."
  (let ((row (vconcat values)))
    (dolist (column (alist-get kind emacs-anki-elisp-sync-collect--text-columns))
      (aset row column (emacs-anki-elisp-db-text (aref row column))))
    (aset row (alist-get kind emacs-anki-elisp-sync-collect--usn-column) usn)
    (when (eq kind 'notes)
      (aset row 7 "")
      (aset row 8 ""))
    row))

(defun emacs-anki-elisp-sync-collect--pending (db usn excluding)
  "Return DB's unsent rows stamped with USN, as a list of (KIND . ROW).

EXCLUDING names ids the server has just deleted, grouped by kind.  Uploading
one of those would put back something the server says is gone, and the two
sides would then disagree about a row that does not exist."
  (let ((handle (emacs-anki-elisp-db-handle db))
        (collected nil))
    (dolist (entry emacs-anki-elisp-sync-collect--row-queries (nreverse collected))
      (let* ((kind (car entry))
             (gone (append (alist-get kind excluding) nil)))
        (dolist (values (sqlite-select
                         handle (cdr entry)
                         (list emacs-anki-elisp-sync-collect--unsent)))
          (unless (memql (car values) gone)
            (push (cons kind (emacs-anki-elisp-sync-collect--row kind values usn))
                  collected)))))))

(defun emacs-anki-elisp-sync-collect--chunk (rows done)
  "Return ROWS, a list of (KIND . ROW), as one chunk saying DONE.

A kind with nothing in it is left out rather than sent empty, which is what
the captured traffic does in both directions."
  (let ((chunk (list (cons 'done (if done t :false)))))
    (dolist (kind '(revlog cards notes) (nreverse chunk))
      (let ((of-kind (mapcar #'cdr (cl-remove-if-not
                                    (lambda (row) (eq (car row) kind))
                                    rows))))
        (when of-kind
          (push (cons kind (vconcat of-kind)) chunk))))))

(defun emacs-anki-elisp-sync-collect-chunks (db usn &rest options)
  "Return the chunks DB should send, stamped with USN.

OPTIONS carries `:batch-size', `:excluding' -- ids the server has just
deleted -- and `:always', which asks for a final empty chunk even when there
is nothing to send, because the server is still waiting to be told.

Only the last chunk says it is done.  One that said so early would have the
server stop listening with rows still here."
  (let* ((size (or (plist-get options :batch-size)
                   emacs-anki-elisp-sync-collect-batch-size))
         (pending (emacs-anki-elisp-sync-collect--pending
                   db usn (plist-get options :excluding)))
         (chunks nil))
    (if (null pending)
        (when (plist-get options :always)
          (list (emacs-anki-elisp-sync-collect--chunk nil t)))
      (while pending
        (let ((batch (seq-take pending size)))
          (setq pending (seq-drop pending size))
          (push (emacs-anki-elisp-sync-collect--chunk batch (null pending))
                chunks)))
      (nreverse chunks))))

;;; Notetypes, decks, deck configurations and tags

(defun emacs-anki-elisp-sync-collect--stamp (object usn)
  "Return OBJECT with its update number replaced by USN, key order kept."
  (mapcar (lambda (pair) (if (eq (car pair) 'usn) (cons 'usn usn) pair)) object))

(defun emacs-anki-elisp-sync-collect--changed (db column usn)
  "Return the objects in DB's COLUMN that are unsent, stamped with USN.

Schema 11 keeps notetypes, decks and deck configurations as JSON in the `col'
row, each carrying its own update number.  An object with no update number at
all has never been part of a sync and is left where it is rather than being
given one here."
  (vconcat
   (delq nil
         (mapcar
          (lambda (entry)
            (let ((object (cdr entry)))
              (when (eql (alist-get 'usn object)
                         emacs-anki-elisp-sync-collect--unsent)
                (emacs-anki-elisp-sync-collect--stamp object usn))))
          (emacs-anki-elisp-db--col-json db column 'array)))))

(defun emacs-anki-elisp-sync-collect--changed-tags (db)
  "Return the tag names in DB that no server has been told about.

Schema 11 stores tags as a map of name to update number.  The wire carries
the names alone."
  (vconcat
   (delq nil
         (mapcar (lambda (entry)
                   (when (eql (cdr entry) emacs-anki-elisp-sync-collect--unsent)
                     (symbol-name (car entry))))
                 (emacs-anki-elisp-db--col-json db "tags" 'array)))))

(defun emacs-anki-elisp-sync-collect-changes (db usn &rest options)
  "Return the notetypes, decks and tags DB owes a server, stamped with USN.

OPTIONS carries `:newer', meaning this collection is newer than the server's.
Only then do its configuration and creation time travel: `lnewer' decides
whose configuration wins, and sending ours while the server is the newer side
would push an older one over a newer one.

Key order follows the captured traffic, and decks travel with their
configurations as one two-element array."
  (let ((changes
         (list (cons 'models (emacs-anki-elisp-sync-collect--changed db "models" usn))
               (cons 'decks (vector (emacs-anki-elisp-sync-collect--changed
                                     db "decks" usn)
                                    (emacs-anki-elisp-sync-collect--changed
                                     db "dconf" usn)))
               (cons 'tags (emacs-anki-elisp-sync-collect--changed-tags db)))))
    (if (plist-get options :newer)
        (append changes
                (list (cons 'conf (emacs-anki-elisp-db--col-json db "conf" 'array))
                      (cons 'crt (or (caar (sqlite-select
                                            (emacs-anki-elisp-db-handle db)
                                            "select crt from col"))
                                     0))))
      changes)))

(provide 'emacs-anki-elisp-sync-collect)
;;; emacs-anki-elisp-sync-collect.el ends here
