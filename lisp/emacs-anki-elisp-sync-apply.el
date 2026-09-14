;;; emacs-anki-elisp-sync-apply.el --- Write what a sync server sent -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-14-incremental-sync-plan.md
;;
;; The first code in this backend that writes to a collection, and it writes
;; on behalf of a server.  It knows nothing about HTTP: it takes the values a
;; sync step returned and puts them in the right columns.  The protocol lives
;; next door in `emacs-anki-elisp-sync.el', and the split is deliberate --
;; mixed together, a misread reply becomes a corrupt collection.
;;
;; Schema 11 is what makes this short.  Notetypes, decks, deck config and the
;; collection's settings are JSON text in the single `col' row, and the wire
;; carries the same Schema-11 JSON, so `applyChanges' is close to a
;; pass-through.  Under schema 18 each of those is a protobuf blob and every
;; one would need an encoder.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-note)

(defun emacs-anki-elisp-sync-apply-transaction (db thunk)
  "Run THUNK against DB, keeping its writes only if it returns.

A sync that wrote half a server's changes would leave a collection that is
neither what was here nor what is there, with nothing afterwards able to tell
which rows are which.  So either all of it lands or none of it does."
  (let ((handle (emacs-anki-elisp-db-handle db))
        (committed nil))
    ;; `sqlite-transaction\=' answers nil rather than signalling when one is
    ;; already open.  Ignoring that would let an inner commit end the outer
    ;; transaction and leave the outer rollback with nothing to undo -- the
    ;; single promise this file makes, broken without a sound.
    (unless (sqlite-transaction handle)
      (error "Cannot begin a collection transaction: one is already open"))
    (unwind-protect
        (prog1 (funcall thunk)
          (sqlite-commit handle)
          (setq committed t))
      (unless committed
        ;; A rollback that fails leaves the collection in a state nobody
        ;; knows, so it is reported rather than swallowed -- but it must not
        ;; replace the error that brought us here.
        (condition-case err (sqlite-rollback handle)
          (error (message "emacs-anki: rolling back the sync failed: %s"
                          (error-message-string err))))))))

(defun emacs-anki-elisp-sync-apply--check-width (row width what)
  "Signal unless ROW carries exactly WIDTH values.  WHAT names it.

`sqlite-execute\=' binds a missing parameter as NULL and says nothing, so a
truncated reply becomes a row whose columns are silently empty -- and the
sanity check compares counts, which such a row satisfies."
  (unless (= (length row) width)
    (error "A %s from the server carried %d values, not the %d its columns need"
           what (length row) width)))

;;; Rows

(defun emacs-anki-elisp-sync-apply-cards (db cards)
  "Write CARDS into DB, replacing any row already carrying the same id.

Each card is the eighteen values the protocol sends, in its order:
id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses,
left, odue, odid, flags, data."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (dolist (card cards)
      (emacs-anki-elisp-sync-apply--check-width card 18 "card")
      (sqlite-execute
       handle
       "insert or replace into cards (id, nid, did, ord, mod, usn, type, queue, \
due, ivl, factor, reps, lapses, left, odue, odid, flags, data) \
values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
       (append card nil)))))

(defun emacs-anki-elisp-sync-apply--sort-field (db model-id fields)
  "Return the sort text for FIELDS, a note of notetype MODEL-ID in DB.

The notetype is looked up rather than assumed: it names which field the note
sorts on, and it is in the collection even though the chunk does not carry
it.  This used to take the first field raw, so a note whose sort field held
markup sorted under its own HTML.
"
  (emacs-anki-elisp-note-sort-text
   (or (emacs-anki-elisp-db-model db model-id) nil)
   (split-string fields (string 31))))

(defun emacs-anki-elisp-sync-apply-notes (db notes)
  "Write NOTES into DB, replacing any row already carrying the same id.

Each note is the eleven values the protocol sends: id, guid, mid, mod, usn,
tags, fields, sfld, csum, flags, data.

`sfld' and `csum' arrive empty -- the protocol says the receiver works them
out -- so they are computed here, from the field the note's own notetype
sorts on and with its markup stripped, which is what Anki stores.  Storing
the empty strings would leave the browser sorting every note under the same
blank key and duplicate detection matching everything against everything."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (dolist (note notes)
      (emacs-anki-elisp-sync-apply--check-width note 11 "note")
      (let* ((values (append note nil))
             (fields (nth 6 values))
             (sort-field (emacs-anki-elisp-sync-apply--sort-field
                          db (nth 2 values) fields)))
        (sqlite-execute
         handle
         "insert or replace into notes (id, guid, mid, mod, usn, tags, flds, \
sfld, csum, flags, data) values (?,?,?,?,?,?,?,?,?,?,?)"
         (list (nth 0 values) (nth 1 values) (nth 2 values) (nth 3 values)
               (nth 4 values) (nth 5 values) fields
               sort-field
               (emacs-anki-elisp-note-checksum sort-field)
               (nth 9 values) (nth 10 values)))))))

(defun emacs-anki-elisp-sync-apply-revlog (db entries)
  "Write review-log ENTRIES into DB, keeping any entry already present.

Each entry is the nine values the protocol sends: id, cid, usn, ease, ivl,
lastIvl, factor, time, type.

An id already present is left alone.  How Anki resolves that collision was
not something the traffic capture showed -- no review arrived during it --
and inventing a merge rule would mean guessing with somebody's study record.
Review history is append-only in practice, so keeping what is there is the
answer that cannot destroy anything."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (dolist (entry entries)
      (emacs-anki-elisp-sync-apply--check-width entry 9 "review")
      (sqlite-execute
       handle
       "insert or ignore into revlog (id, cid, usn, ease, ivl, lastIvl, factor, \
time, type) values (?,?,?,?,?,?,?,?,?)"
       (append entry nil)))))

;;; Deletions

(defun emacs-anki-elisp-sync-apply-graves (db graves)
  "Remove from DB what GRAVES names.

GRAVES carries `cards', `notes' and `decks' as id lists.  Cards and notes are
rows; decks are keys in the JSON of the `col' row, which is where schema 11
keeps them."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (dolist (pair '((cards . "cards") (notes . "notes")))
      (dolist (id (append (alist-get (car pair) graves) nil))
        (sqlite-execute handle
                        (format "delete from %s where id = ?" (cdr pair))
                        (list id))))
    (let ((deck-ids (append (alist-get 'decks graves) nil)))
      (when deck-ids
        (let ((decks (emacs-anki-elisp-sync-apply--current db "decks")))
          (dolist (id deck-ids)
            (setq decks (assq-delete-all (intern (number-to-string id)) decks)))
          (emacs-anki-elisp-sync-apply--set-col-json db "decks" decks))))))

;;; Notetypes, decks, tags and settings

(defun emacs-anki-elisp-sync-apply--set-col-json (db column value)
  "Store VALUE as the JSON of COLUMN in DB's `col' row.

VALUE is written as an object even when empty, because every one of these
columns is an object in a collection Anki will open and `[]' is not."
  (sqlite-execute (emacs-anki-elisp-db-handle db)
                  (format "update col set %s = ?" column)
                  (list (json-serialize (or value #s(hash-table test equal))
                                        ;; The same markers the reader uses.
                                        ;; They disagreed: reading produced
                                        ;; `:null\=' and writing accepted only
                                        ;; `nil\=', so a collection carrying any
                                        ;; JSON null -- every deck Anki writes
                                        ;; has five -- could not be written
                                        ;; back at all.
                                        :null-object :null
                                        :false-object :false))))

(defun emacs-anki-elisp-sync-apply--merge-by-id (existing entries)
  "Return EXISTING with ENTRIES merged in, each keyed by its own id.

Schema 11 stores notetypes and decks as a map from the id, written as a
string, to the object.  `applyChanges\=' carries only what changed, so this
merges: an id the server sent replaces the entry here, and every id it did
not mention is left where it was.

Replacing the whole map with what arrived deletes every deck and notetype the
server had no reason to send -- which a live sync caught as seven decks on
the server against one here."
  (let ((merged (copy-sequence existing)))
    (dolist (entry (append entries nil))
      (let ((id (alist-get 'id entry)))
        (when id
          (let ((key (intern (format "%s" id))))
            (setq merged (assq-delete-all key merged))
            (setq merged (append merged (list (cons key entry))))))))
    merged))

(defun emacs-anki-elisp-sync-apply--current (db column)
  "Return DB's COLUMN JSON in a form that can be written back unchanged.
Arrays stay vectors: `json-serialize\=' reads a list of objects as an object
and refuses it, so a value parsed into lists cannot be re-serialised."
  (emacs-anki-elisp-db--col-json db column 'array))

(defun emacs-anki-elisp-sync-apply-changes (db changes)
  "Apply CHANGES, the notetypes, decks, tags and settings a server sent.

`conf' and `crt' travel only from whichever side declared itself newer, so
their absence means the server had nothing to say about them -- not that they
should be emptied.  Treating absence as an instruction would wipe the user's
settings on every sync where the server was not the newer side."
  (let ((models (alist-get 'models changes))
        (decks (alist-get 'decks changes))
        (tags (alist-get 'tags changes)))
    (when (and models (> (length models) 0))
      (emacs-anki-elisp-sync-apply--set-col-json
       db "models" (emacs-anki-elisp-sync-apply--merge-by-id
                    (emacs-anki-elisp-sync-apply--current db "models") models)))
    (when (and decks (> (length decks) 0))
      (let ((deck-list (aref decks 0))
            (config-list (and (> (length decks) 1) (aref decks 1))))
        (when (and deck-list (> (length deck-list) 0))
          (emacs-anki-elisp-sync-apply--set-col-json
           db "decks" (emacs-anki-elisp-sync-apply--merge-by-id
                       (emacs-anki-elisp-sync-apply--current db "decks") deck-list)))
        (when (and config-list (> (length config-list) 0))
          (emacs-anki-elisp-sync-apply--set-col-json
           db "dconf" (emacs-anki-elisp-sync-apply--merge-by-id
                       (emacs-anki-elisp-sync-apply--current db "dconf") config-list)))))
    (when (and tags (> (length tags) 0))
      ;; Tags merge too: the server sends the ones that changed, and a tag it
      ;; did not mention is still in use here.
      (let ((merged (copy-sequence (emacs-anki-elisp-sync-apply--current db "tags"))))
        (dolist (tag (append tags nil))
          (unless (assq (intern tag) merged)
            (setq merged (append merged (list (cons (intern tag) 0))))))
        (emacs-anki-elisp-sync-apply--set-col-json db "tags" merged)))
    (when (assq 'conf changes)
      (emacs-anki-elisp-sync-apply--set-col-json db "conf" (alist-get 'conf changes)))
    (when (assq 'crt changes)
      (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set crt = ?"
                      (list (alist-get 'crt changes))))))

;;; What the sanity check compares

(defun emacs-anki-elisp-sync-apply-counts (db)
  "Return DB's row counts in the order the sanity check sends them.

\(CARDS NOTES REVLOG GRAVES MODELS DECKS DECK-CONFIG).  The server compares
them position by position, so an order that reads plausibly but is wrong
reports a healthy collection as diverged, or a diverged one as healthy."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (cl-flet ((rows (table)
                (or (caar (sqlite-select handle (format "select count(*) from %s" table)))
                    0)))
      (list (rows "cards") (rows "notes") (rows "revlog") (rows "graves")
            (length (emacs-anki-elisp-db-models db))
            (length (emacs-anki-elisp-db-decks db))
            (length (emacs-anki-elisp-db--col-json db "dconf"))))))

;;; Closing the sync

(defun emacs-anki-elisp-sync-apply-finish (db server-mtime server-usn)
  "Record in DB that a sync completed at SERVER-MTIME with SERVER-USN.

`ls' marks where the next sync should ask from, `mod' matches the server so
the next comparison does not read as a local change, and the collection's own
update number goes one past the server's -- which is what Anki does, so that
anything written here afterwards sorts after everything the server sent."
  (sqlite-execute (emacs-anki-elisp-db-handle db)
                  "update col set ls = ?, mod = ?, usn = ?"
                  (list server-mtime server-mtime (1+ server-usn))))

(defconst emacs-anki-elisp-sync-apply--unsent -1
  "The update number marking a row as changed here and not yet sent.")

(defun emacs-anki-elisp-sync-apply--stamp-col-json (db column usn)
  "Stamp the unsent objects in DB's COLUMN with USN.

Arrays are read as vectors so the JSON round-trips: a list of objects and a
list of pairs are the same thing to `json-serialize', and it signals on the
first nested array it cannot tell apart.  Everything but the update number is
written back as it was read, because a sync that only meant to mark a deck as
sent must not hand the user back a different deck."
  (let ((objects (emacs-anki-elisp-db--col-json db column 'array))
        (touched nil))
    (dolist (entry objects)
      (when (eql (alist-get 'usn (cdr entry)) emacs-anki-elisp-sync-apply--unsent)
        (setq touched t)
        (setcdr entry (mapcar (lambda (pair)
                                (if (eq (car pair) 'usn) (cons 'usn usn) pair))
                              (cdr entry)))))
    (when touched
      (emacs-anki-elisp-sync-apply--set-col-json db column objects))))

(defun emacs-anki-elisp-sync-apply--stamp-tags (db usn)
  "Stamp the unsent tags in DB with USN.
Schema 11 stores tags as a map of name to update number rather than as
objects, so they cannot go through the same path as decks and notetypes."
  (let ((tags (emacs-anki-elisp-db--col-json db "tags" 'array))
        (touched nil))
    (dolist (entry tags)
      (when (eql (cdr entry) emacs-anki-elisp-sync-apply--unsent)
        (setq touched t)
        (setcdr entry usn)))
    (when touched
      (emacs-anki-elisp-sync-apply--set-col-json db "tags" tags))))

(defun emacs-anki-elisp-sync-apply-stamp-uploaded (db usn)
  "Mark everything DB has just sent as carrying USN.

USN is the server's own number, measured: an uploaded row carries it, not -1
and not the next one.  A row left at -1 is sent again on the next sync, which
is harmless but endless; a row given the wrong number is skipped by a sync
that should have carried it, which is not.

Deletions are stamped and kept rather than removed.  Anki keeps them too, and
the server normalises their count away before the sanity check compares."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (dolist (table '("cards" "notes" "revlog" "graves"))
      (sqlite-execute handle
                      (format "update %s set usn = ? where usn = ?" table)
                      (list usn emacs-anki-elisp-sync-apply--unsent))))
  (dolist (column '("models" "decks" "dconf"))
    (emacs-anki-elisp-sync-apply--stamp-col-json db column usn))
  (emacs-anki-elisp-sync-apply--stamp-tags db usn))

(provide 'emacs-anki-elisp-sync-apply)
;;; emacs-anki-elisp-sync-apply.el ends here
