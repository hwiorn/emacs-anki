;;; emacs-anki-elisp-db.el --- Schema-11 collection access -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;;
;; SQLite access for the pure Emacs backend.  Two things here are easy to get
;; wrong and expensive to notice later.
;;
;; Schema.  This backend owns schema 11: five tables, no custom collation, and
;; notetypes, decks and deck config stored as JSON inside the single `col' row.
;; Schema 18, which desktop Anki creates, puts those in six further tables that
;; carry a `unicase' collation registered by Anki's Rust backend.  Emacs's
;; SQLite cannot resolve it and `sqlite-load-extension' is blocked, so a write
;; there fails partway rather than cleanly.  The version is checked on open and
;; anything else is refused by number.
;;
;; Binary values.  Ordinary parameter binding stores a unibyte string as TEXT,
;; which is decoded as multibyte on the way back and no longer equal to what
;; was written.  `emacs-anki-elisp-db-write-blob' casts instead, which is the
;; only way a byte survives the round trip.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'sqlite)

(defconst emacs-anki-elisp-db-schema-version 11
  "The collection schema version this backend owns.

Schema 11 is what the legacy AnkiWeb sync path hands back.  Its DDL declares
no collation, so every table is writable from Emacs.")

(defconst emacs-anki-elisp-db-default-collapse-time 1200
  "Seconds ahead of now within which a learning card already counts as due.
Anki's own default, from its collection configuration: a card coming up in
the next twenty minutes is shown rather than left waiting.  Overridden by the
collection's own `collapseTime' when it has one.")

(cl-defstruct (emacs-anki-elisp-db (:constructor emacs-anki-elisp-db--create)
                                    (:copier nil))
  "An open schema-11 collection."
  handle
  path
  (json-cache (make-hash-table :test 'equal)))

(defun emacs-anki-elisp-db-init-collection (path)
  "Create a fresh schema-11 SQLite Anki collection at PATH if it does not exist.
Creates parent directories and the sibling `collection.media' directory with
Default deck and Basic/Cloze note types.  Returns PATH."
  (let* ((expanded (expand-file-name path))
         (dir (file-name-directory expanded))
         (media-dir (expand-file-name
                     (concat (file-name-sans-extension (file-name-nondirectory expanded))
                             ".media")
                     dir)))
    (unless (file-directory-p dir)
      (make-directory dir t))
    (unless (file-directory-p media-dir)
      (make-directory media-dir t))
    (unless (file-exists-p expanded)
      (let* ((handle (sqlite-open expanded))
             (now (truncate (float-time)))
             (decks (json-encode
                     '(("1" . ((id . 1) (name . "Default")
                               (collapsed . :json-false) (dyn . 0) (conf . 1))))))
             (models
              (json-encode
               '(("100" . ((id . 100) (name . "Basic") (type . 0) (did . 1) (sortf . 0)
                           (flds . [((name . "Front") (ord . 0) (sticky . :json-false))
                                    ((name . "Back") (ord . 1) (sticky . :json-false))])
                           (tmpls . [((name . "Card 1") (ord . 0)
                                      (qfmt . "{{Front}}")
                                      (afmt . "{{FrontSide}}<hr id=answer>{{Back}}"))])
                           (req . [[0 "any" [0]]])))
                 ("200" . ((id . 200) (name . "Cloze") (type . 1) (did . 1) (sortf . 0)
                           (flds . [((name . "Text") (ord . 0) (sticky . :json-false))
                                    ((name . "Back Extra") (ord . 1) (sticky . :json-false))])
                           (tmpls . [((name . "Cloze") (ord . 0)
                                      (qfmt . "{{cloze:Text}}")
                                      (afmt . "{{cloze:Text}}<br>{{Back Extra}}"))])
                           (req . [[0 "any" [0]]]))))))
             (dconf (json-encode
                     '(("1" . ((id . 1) (name . "Default")
                               (new . ((perDay . 20) (delays . [1 10])))
                               (rev . ((perDay . 200)))
                               (lapse . ((delays . [10]))))))))
             (conf (json-encode
                    '((curDeck . 1) (curModel . 100) (nextPos . 1)
                      (estTimes . t) (activeDecks . [1])))))
        (unwind-protect
            (with-sqlite-transaction handle
              (sqlite-execute handle "CREATE TABLE col (id integer primary key, crt integer not null, mod integer not null, scm integer not null, ver integer not null, dty integer not null, usn integer not null, ls integer not null, conf text not null, models text not null, decks text not null, dconf text not null, tags text not null)")
              (sqlite-execute handle "CREATE TABLE notes (id integer primary key, guid text not null, mid integer not null, mod integer not null, usn integer not null, tags text not null, flds text not null, sfld integer not null, csum integer not null, flags integer not null, data text not null)")
              (sqlite-execute handle "CREATE TABLE cards (id integer primary key, nid integer not null, did integer not null, ord integer not null, mod integer not null, usn integer not null, type integer not null, queue integer not null, due integer not null, ivl integer not null, factor integer not null, reps integer not null, lapses integer not null, left integer not null, odue integer not null, odid integer not null, flags integer not null, data text not null)")
              (sqlite-execute handle "CREATE TABLE revlog (id integer primary key, cid integer not null, usn integer not null, ease integer not null, ivl integer not null, lastIvl integer not null, factor integer not null, time integer not null, type integer not null)")
              (sqlite-execute handle "CREATE TABLE graves (usn integer not null, oid integer not null, type integer not null)")
              (sqlite-execute handle "CREATE INDEX ix_notes_usn ON notes (usn)")
              (sqlite-execute handle "CREATE INDEX ix_cards_usn ON cards (usn)")
              (sqlite-execute handle "CREATE INDEX ix_revlog_usn ON revlog (usn)")
              (sqlite-execute handle "CREATE INDEX ix_cards_nid ON cards (nid)")
              (sqlite-execute handle "CREATE INDEX ix_cards_sched ON cards (did, queue, due)")
              (sqlite-execute handle "CREATE INDEX ix_revlog_cid ON revlog (cid)")
              (sqlite-execute handle "INSERT INTO col VALUES (1, ?, ?, ?, 11, 0, 0, 0, ?, ?, ?, ?, '{}')"
                              (list now now (* now 1000) conf models decks dconf)))
          (sqlite-close handle))))
    expanded))

(defun emacs-anki-elisp-db-open (path)
  "Open the collection at PATH and return an `emacs-anki-elisp-db'.

Refuses, without creating or modifying anything, when PATH holds no
collection or holds one whose schema this backend does not own."
  (unless (file-exists-p path)
    (user-error "No collection at %s" path))
  (let ((handle (condition-case err (sqlite-open path)
                  (error (user-error "Cannot open %s: %s"
                                     path (error-message-string err)))))
        ver)
    ;; `sqlite-open' answers nil for a path it cannot use, such as a directory.
    ;; Without this the next call fails on nil, and the handler below would
    ;; then fail again trying to close it, so the clear message never arrives.
    (unless (sqlitep handle)
      (user-error "Cannot open %s as a database" path))
    ;; Wait out a lock held for a moment -- a bridge just stopped, Anki
    ;; finishing a write.  Without it the first read fails at once and the
    ;; handler below reports a locked collection as not being one.
    (sqlite-pragma handle "busy_timeout = 2000")
    (condition-case err
        (setq ver (caar (sqlite-select handle "select ver from col")))
      (error
       (sqlite-close handle)
       ;; A `sqlite-error' carries (MESSAGE MESSAGE CODE EXTENDED-CODE): code 5
       ;; is SQLite's busy and 6 its locked.
       (if (and (eq (car err) 'sqlite-error)
                (consp (cadr err))
                (memql (nth 2 (cadr err)) '(5 6)))
           (user-error "Collection %s is locked by another process; close Anki or \
stop the bridge that has it open, then try again" path)
         (user-error "%s is not an Anki collection: %s"
                     path (error-message-string err)))))
    (unless (eql ver emacs-anki-elisp-db-schema-version)
      (sqlite-close handle)
      (user-error
       "Collection at %s is schema %s; the pure Emacs backend owns schema %d.  \
Use `anki-native' for this collection"
       path ver emacs-anki-elisp-db-schema-version))
    (emacs-anki-elisp-db--create :handle handle :path path)))

(defun emacs-anki-elisp-db-close (db)
  "Close DB and release the collection."
  (when (emacs-anki-elisp-db-handle db)
    (sqlite-close (emacs-anki-elisp-db-handle db))
    (setf (emacs-anki-elisp-db-handle db) nil)))

;;; The col row

(defun emacs-anki-elisp-db--col-json (db column &optional array-type)
  "Parse the JSON stored in COLUMN of DB's col row.

ARRAY-TYPE defaults to `list\=', which reads comfortably.  Pass `array\=' when
the value is going to be written back: `json-serialize\=' cannot tell a list of
objects from an object, so a list-based parse does not round-trip -- it
signals on the first nested array it meets on the way out."
  (let ((raw (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                  (format "select %s from col" column)))))
    (if (or (null raw) (string-empty-p raw))
        nil
      (let* ((cache (emacs-anki-elisp-db-json-cache db))
             (key (cons column (or array-type 'list)))
             (hit (and cache (gethash key cache))))
        (if (and hit (equal (car hit) raw))
            (copy-tree (cdr hit) t)
          (condition-case err
              (let ((parsed (json-parse-string raw :object-type 'alist
                                               :array-type (or array-type 'list))))
                (when cache
                  (puthash key (cons raw parsed) cache))
                (copy-tree parsed t))
            (error
             ;; Name the column and the collection: the bare parser error says only
             ;; that some JSON somewhere was malformed.
             (user-error "Collection %s has unreadable JSON in col.%s: %s"
                         (emacs-anki-elisp-db-path db) column
                         (error-message-string err)))))))))

(defun emacs-anki-elisp-db-decks (db)
  "Return DB's decks, keyed by deck id as a symbol."
  (emacs-anki-elisp-db--col-json db "decks"))

(defun emacs-anki-elisp-db-models (db)
  "Return DB's notetypes, keyed by notetype id as a symbol."
  (emacs-anki-elisp-db--col-json db "models"))

(defun emacs-anki-elisp-db-config (db)
  "Return DB's collection configuration."
  (emacs-anki-elisp-db--col-json db "conf"))

(defun emacs-anki-elisp-db--by-id (table id)
  "Look ID up in TABLE, an alist parsed from a JSON object keyed by id.
JSON object keys arrive interned, so the key for deck 2 is the symbol `\\2'
rather than the number 2.  ID may be a number, a string or that symbol."
  (alist-get (cond ((symbolp id) id)
                   ((numberp id) (intern (number-to-string id)))
                   (t (intern (format "%s" id))))
             table))

(defun emacs-anki-elisp-db-find-named (table name)
  "Return the (ID . ROW) of TABLE whose row is called NAME, ignoring case.
Anki keeps note type and deck names in a table that compares them ignoring
case, so `models.by_name' finds `Basic' from `basic'.

`downcase' folds per-character, not the full Unicode case fold Anki's own
UniCase-based comparison uses -- so this does not find e.g. `Straße' from
`STRASSE', a documented, accepted divergence rather than a bug to fix; see
docs/requirements/2026-09-15-native-note-type-ensure.allium."
  (seq-find (lambda (entry)
              (string= (downcase (alist-get 'name (cdr entry))) (downcase name)))
            table))

(defun emacs-anki-elisp-db-deck (db id)
  "Return the deck with ID from DB, or nil."
  (emacs-anki-elisp-db--by-id (emacs-anki-elisp-db-decks db) id))

(defun emacs-anki-elisp-db-model (db id)
  "Return the notetype with ID from DB, or nil."
  (emacs-anki-elisp-db--by-id (emacs-anki-elisp-db-models db) id))

(defun emacs-anki-elisp-db--sort-key (name)
  "Return the ordering key for deck NAME.

The same key the bridge uses: the `::' segments, lowercased.  Comparing the
raw name instead would put `JP Extra' between `JP' and `JP::Core' and split a
subtree apart, and comparing case-sensitively would order `Banana' before
`apple' where the bridge does not."
  (mapcar #'downcase (split-string name "::")))

(defun emacs-anki-elisp-db--name-lessp (a b)
  "Return non-nil when deck name A sorts before B in the deck tree."
  (let ((ka (emacs-anki-elisp-db--sort-key a))
        (kb (emacs-anki-elisp-db--sort-key b)))
    (catch 'done
      (while (and ka kb)
        (let ((x (pop ka)) (y (pop kb)))
          (unless (string= x y)
            (throw 'done (string< x y)))))
      ;; One name is a prefix of the other: the parent comes first.
      (and (null ka) (consp kb)))))

(defun emacs-anki-elisp-db-deck-names (db)
  "Return DB's deck names, ordered the way the deck table renders them."
  (sort (mapcar (lambda (entry) (alist-get 'name (cdr entry)))
                (emacs-anki-elisp-db-decks db))
        #'emacs-anki-elisp-db--name-lessp))

(defun emacs-anki-elisp-db-crt (db)
  "Return DB's creation second, the origin its day numbers count from."
  (or (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select crt from col"))
      0))

(defun emacs-anki-elisp-db-today (db)
  "Return the current day number for DB, counted from its creation day.
`col.crt' is the collection's creation time in seconds, and card due dates
for review and day-learning queues are day numbers relative to it."
  (let ((crt (or (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select crt from col"))
                 0)))
    (floor (- (float-time) crt) 86400)))

(defun emacs-anki-elisp-db-learn-cutoff (db)
  "Return the wall-clock second up to which a queue-1 card counts as due in DB.

Anki treats a learning card coming up within `collapseTime\=' as due now, so a
session is not left waiting on a card a few minutes out.  Defined once because
both the deck counts and `is:due\=' in search have to agree about it."
  (let ((conf (emacs-anki-elisp-db-config db)))
    (+ (truncate (float-time))
       (or (alist-get 'collapseTime conf)
           emacs-anki-elisp-db-default-collapse-time))))

(defun emacs-anki-elisp-db-day-cutoff (db)
  "Return the epoch second at which DB's current day ends.
Anki measures a statistics window back from this, not from the current
instant, so that everything reviewed today counts as today."
  (let ((crt (or (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select crt from col"))
                 0)))
    (+ crt (* 86400 (1+ (emacs-anki-elisp-db-today db))))))

(defun emacs-anki-elisp-db-due-counts (db)
  "Return due counts per deck id, as an alist of id to a plist.

The plist carries `:new', `:learn' and `:review'.  Counts are of the deck's
own cards; `emacs-anki-elisp-db-deck-due-counts' adds the descendants.

Queue semantics follow Anki's scheduler.  Suspended and buried cards sit in
negative queues and are excluded.  Review and day-learning cards are due by
day number.  Learning cards in queue 1 are due by wall clock, but against
`collapseTime' ahead of now rather than the exact second -- Anki treats a card
coming up within that window as due now so a session is not left waiting.
Queue 4 is the filtered-deck preview queue and uses the same window as queue
1 rather than counting unconditionally.  Measured 2026-09-13 by read parity
against the bundled Anki 26.8.1, on copies of one schema-11 collection: a
preview card due 10 minutes out is counted, one due 30 minutes out is not.

These are raw counts.  Anki's own deck tree additionally caps them at each
deck's configured daily limit, which this does not do, so a deck over its
limit reports more here than the bridge would."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (today (emacs-anki-elisp-db-today db))
         (cutoff (emacs-anki-elisp-db-learn-cutoff db))
         (counts (make-hash-table :test #'eql)))
    (cl-flet ((bump (rows key)
                (dolist (row rows)
                  (let* ((did (nth 0 row))
                         (plist (gethash did counts '(:new 0 :learn 0 :review 0))))
                    (puthash did
                             (plist-put (copy-sequence plist) key (nth 1 row))
                             counts)))))
      (bump (sqlite-select handle "select did, count(*) from cards \
where queue = 0 group by did")
            :new)
      (bump (sqlite-select handle "select did, count(*) from cards \
where (queue in (1, 4) and due < ?) or (queue = 3 and due <= ?) \
group by did"
                           (list cutoff today))
            :learn)
      (bump (sqlite-select handle "select did, count(*) from cards \
where queue = 2 and due <= ? group by did"
                           (list today))
            :review))
    (let (result)
      (maphash (lambda (did plist) (push (cons did plist) result)) counts)
      result)))

(defun emacs-anki-elisp-db-deck-due-counts (db)
  "Return due counts per deck full name, each including its descendants.

Anki reports a parent deck's counts with its children folded in -- its
scheduler takes `childDids' for the deck and sums each child into its parent
-- and the bridge copies those numbers straight out of the deck tree.  A
parent that held no cards of its own would otherwise read as nothing due
while a child beneath it had forty, which is the same misreport as showing
zero for the child."
  (let ((by-id (emacs-anki-elisp-db-due-counts db))
        (totals (make-hash-table :test #'equal)))
    ;; Each deck adds its own counts to itself and to every ancestor of it,
    ;; in one pass.  Asking each deck which others sit beneath it instead
    ;; would be quadratic, and a collection can hold thousands of decks.
    ;;
    ;; Keyed on the downcased name because Anki treats deck names
    ;; case-insensitively: `jp::lower' belongs under `JP', and comparing with
    ;; case would drop that subtree out of its parent silently.
    (dolist (entry (emacs-anki-elisp-db-decks db))
      (let* ((id (string-to-number (symbol-name (car entry))))
             (name (alist-get 'name (cdr entry)))
             (plist (or (cdr (assq id by-id)) '(:new 0 :learn 0 :review 0)))
             (prefix nil))
        (when name
          (dolist (segment (split-string (downcase name) "::"))
            (setq prefix (if prefix (concat prefix "::" segment) segment))
            (let ((acc (gethash prefix totals '(0 0 0))))
              (puthash prefix
                       (list (+ (nth 0 acc) (plist-get plist :new))
                             (+ (nth 1 acc) (plist-get plist :learn))
                             (+ (nth 2 acc) (plist-get plist :review)))
                       totals))))))
    (mapcar (lambda (name)
              (let ((acc (gethash (downcase name) totals '(0 0 0))))
                (cons name (list :new (nth 0 acc)
                                 :learn (nth 1 acc)
                                 :review (nth 2 acc)))))
            (emacs-anki-elisp-db-deck-names db))))

;;; Reading text exactly

(defun emacs-anki-elisp-db-text (bytes)
  "Return BYTES, a text column read through `cast(... as blob)', as a string.

`sqlite-select' decodes a text column with end-of-line detection: a stored
CRLF comes back as LF and a lone CR as LF.  Anything read in order to be
written back or sent to a server has to be read as bytes and decoded here
instead, or a note pasted from Windows or the web is rewritten without a
trace.  A NULL stays nil."
  (and bytes (decode-coding-string bytes 'utf-8-unix)))

;;; Writes

(defun emacs-anki-elisp-db-touch (db)
  "Advance DB's collection modification time.
Anki uses it to notice that the collection changed."
  (sqlite-execute (emacs-anki-elisp-db-handle db)
                  "update col set mod = ?"
                  (list (max (1+ (or (caar (sqlite-select
                                            (emacs-anki-elisp-db-handle db)
                                            "select mod from col"))
                                     0))
                             (truncate (* 1000 (float-time)))))))

(defun emacs-anki-elisp-db-write-blob (handle statement values)
  "Run STATEMENT on HANDLE binding VALUES, casting each parameter to a blob.

Binding a unibyte string directly stores it as TEXT, and reading it back
decodes it as multibyte, so the bytes no longer match.  STATEMENT must use
positional parameters, and every one of them must be a blob.

A non-blob parameter is refused rather than cast.  Casting an integer key
produces `CAST(1 AS BLOB)', which SQLite's type ordering never matches
against an integer column, so the statement would affect no rows and report
nothing wrong -- a write that silently does not happen."
  (unless (cl-every #'stringp values)
    (error "Every value must be a blob string; got %S.  Casting a non-blob \
parameter makes the statement match nothing without reporting it" values))
  (let ((cast (replace-regexp-in-string "?" "CAST(? AS BLOB)" statement t t)))
    (sqlite-execute handle cast values)))

(defun emacs-anki-elisp-db-transaction (db thunk)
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
          (error (message "emacs-anki: rolling back failed: %s"
                          (error-message-string err))))))))

(defun emacs-anki-elisp-db-set-col-json (db column value)
  "Store VALUE as the JSON of COLUMN in DB\='s `col\=' row.

VALUE is written as an object even when empty, because every one of these
columns is an object in a collection Anki will open and `[]\=' is not.

This lives here rather than beside the sync code because the write paths
need it too -- adding a tag to the collection\='s tag list and taking a
new-card position both read a `col\=' column and put it back."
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

(defun emacs-anki-elisp-db-free-id (db table at)
  "Return the first id at or after AT that TABLE in DB does not already hold.

Anki\='s own rule, measured: an id is a millisecond, nudged forward until it is
free.  Four cards answered inside one millisecond were logged as consecutive
ids a millisecond apart, and their cards were numbered the same way.

Without the nudge two rows written in one instant share a name, and one of
them is silently the other."
  (unless (member table '("cards" "notes" "revlog"))
    ;; TABLE is interpolated rather than bound, because SQLite will not take a
    ;; table name as a parameter.  Naming the ones that are allowed keeps that
    ;; from being a way in.
    (error "Not a table ids are allocated in: %s" table))
  (let ((handle (emacs-anki-elisp-db-handle db))
        (id at))
    (while (sqlite-select handle
                          (format "select 1 from %s where id = ?" table)
                          (list id))
      (setq id (1+ id)))
    id))

(defun emacs-anki-elisp-db-id-allocator (db table at)
  "Return a function that answers a fresh id of TABLE in DB each time it is called.

The first id is `emacs-anki-elisp-db-free-id' from AT and each next one is the
first free id after the last it gave.  A call that needs many ids takes them
from this one cursor: asking `db-free-id' for each from AT again made the
Nth id cost N lookups, which was quadratic over a call (4,000 ids took 15
seconds).  Rows added meanwhile are stepped over like any other."
  (let ((next at))
    (lambda ()
      (let ((id (emacs-anki-elisp-db-free-id db table next)))
        (setq next (1+ id))
        id))))

(provide 'emacs-anki-elisp-db)
;;; emacs-anki-elisp-db.el ends here
