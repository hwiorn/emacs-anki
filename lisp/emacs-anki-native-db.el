;;; emacs-anki-native-db.el --- Schema-11 collection access -*- lexical-binding: t; -*-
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
;; was written.  `emacs-anki-native-db-write-blob' casts instead, which is the
;; only way a byte survives the round trip.

;;; Code:

(require 'cl-lib)
(require 'json)

(defconst emacs-anki-native-db-schema-version 11
  "The collection schema version this backend owns.

Schema 11 is what the legacy AnkiWeb sync path hands back.  Its DDL declares
no collation, so every table is writable from Emacs.")

(defconst emacs-anki-native-db-default-collapse-time 1200
  "Seconds ahead of now within which a learning card already counts as due.
Anki's own default, from its collection configuration: a card coming up in
the next twenty minutes is shown rather than left waiting.  Overridden by the
collection's own `collapseTime' when it has one.")

(cl-defstruct (emacs-anki-native-db (:constructor emacs-anki-native-db--create)
                                    (:copier nil))
  "An open schema-11 collection."
  handle
  path)

(defun emacs-anki-native-db-open (path)
  "Open the collection at PATH and return an `emacs-anki-native-db'.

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
    (condition-case err
        (setq ver (caar (sqlite-select handle "select ver from col")))
      (error
       (sqlite-close handle)
       (user-error "%s is not an Anki collection: %s"
                   path (error-message-string err))))
    (unless (eql ver emacs-anki-native-db-schema-version)
      (sqlite-close handle)
      (user-error
       "Collection at %s is schema %s; the pure Emacs backend owns schema %d.  \
Use `anki-native' for this collection"
       path ver emacs-anki-native-db-schema-version))
    (emacs-anki-native-db--create :handle handle :path path)))

(defun emacs-anki-native-db-close (db)
  "Close DB and release the collection."
  (when (emacs-anki-native-db-handle db)
    (sqlite-close (emacs-anki-native-db-handle db))
    (setf (emacs-anki-native-db-handle db) nil)))

;;; The col row

(defun emacs-anki-native-db--col-json (db column)
  "Parse the JSON stored in COLUMN of DB's col row."
  (let ((raw (caar (sqlite-select (emacs-anki-native-db-handle db)
                                  (format "select %s from col" column)))))
    (if (or (null raw) (string-empty-p raw))
        nil
      (condition-case err
          (json-parse-string raw :object-type 'alist :array-type 'list)
        (error
         ;; Name the column and the collection: the bare parser error says only
         ;; that some JSON somewhere was malformed.
         (user-error "Collection %s has unreadable JSON in col.%s: %s"
                     (emacs-anki-native-db-path db) column
                     (error-message-string err)))))))

(defun emacs-anki-native-db-decks (db)
  "Return DB's decks, keyed by deck id as a symbol."
  (emacs-anki-native-db--col-json db "decks"))

(defun emacs-anki-native-db-models (db)
  "Return DB's notetypes, keyed by notetype id as a symbol."
  (emacs-anki-native-db--col-json db "models"))

(defun emacs-anki-native-db-config (db)
  "Return DB's collection configuration."
  (emacs-anki-native-db--col-json db "conf"))

(defun emacs-anki-native-db--by-id (table id)
  "Look ID up in TABLE, an alist parsed from a JSON object keyed by id.
JSON object keys arrive interned, so the key for deck 2 is the symbol `\\2'
rather than the number 2.  ID may be a number, a string or that symbol."
  (alist-get (cond ((symbolp id) id)
                   ((numberp id) (intern (number-to-string id)))
                   (t (intern (format "%s" id))))
             table))

(defun emacs-anki-native-db-deck (db id)
  "Return the deck with ID from DB, or nil."
  (emacs-anki-native-db--by-id (emacs-anki-native-db-decks db) id))

(defun emacs-anki-native-db-model (db id)
  "Return the notetype with ID from DB, or nil."
  (emacs-anki-native-db--by-id (emacs-anki-native-db-models db) id))

(defun emacs-anki-native-db--sort-key (name)
  "Return the ordering key for deck NAME.

The same key the bridge uses: the `::' segments, lowercased.  Comparing the
raw name instead would put `JP Extra' between `JP' and `JP::Core' and split a
subtree apart, and comparing case-sensitively would order `Banana' before
`apple' where the bridge does not."
  (mapcar #'downcase (split-string name "::")))

(defun emacs-anki-native-db--name-lessp (a b)
  "Return non-nil when deck name A sorts before B in the deck tree."
  (let ((ka (emacs-anki-native-db--sort-key a))
        (kb (emacs-anki-native-db--sort-key b)))
    (catch 'done
      (while (and ka kb)
        (let ((x (pop ka)) (y (pop kb)))
          (unless (string= x y)
            (throw 'done (string< x y)))))
      ;; One name is a prefix of the other: the parent comes first.
      (and (null ka) (consp kb)))))

(defun emacs-anki-native-db-deck-names (db)
  "Return DB's deck names, ordered the way the deck table renders them."
  (sort (mapcar (lambda (entry) (alist-get 'name (cdr entry)))
                (emacs-anki-native-db-decks db))
        #'emacs-anki-native-db--name-lessp))

(defun emacs-anki-native-db-today (db)
  "Return the current day number for DB, counted from its creation day.
`col.crt' is the collection's creation time in seconds, and card due dates
for review and day-learning queues are day numbers relative to it."
  (let ((crt (or (caar (sqlite-select (emacs-anki-native-db-handle db)
                                      "select crt from col"))
                 0)))
    (floor (- (float-time) crt) 86400)))

(defun emacs-anki-native-db-learn-cutoff (db)
  "Return the wall-clock second up to which a queue-1 card counts as due in DB.

Anki treats a learning card coming up within `collapseTime\=' as due now, so a
session is not left waiting on a card a few minutes out.  Defined once because
both the deck counts and `is:due\=' in search have to agree about it."
  (let ((conf (emacs-anki-native-db-config db)))
    (+ (truncate (float-time))
       (or (alist-get 'collapseTime conf)
           emacs-anki-native-db-default-collapse-time))))

(defun emacs-anki-native-db-due-counts (db)
  "Return due counts per deck id, as an alist of id to a plist.

The plist carries `:new', `:learn' and `:review'.  Counts are of the deck's
own cards; `emacs-anki-native-db-deck-due-counts' adds the descendants.

Queue semantics follow Anki's scheduler.  Suspended and buried cards sit in
negative queues and are excluded.  Review and day-learning cards are due by
day number.  Learning cards in queue 1 are due by wall clock, but against
`collapseTime' ahead of now rather than the exact second -- Anki treats a card
coming up within that window as due now so a session is not left waiting.
Queue 4 is the filtered-deck preview queue and always counts.

These are raw counts.  Anki's own deck tree additionally caps them at each
deck's configured daily limit, which this does not do, so a deck over its
limit reports more here than the bridge would."
  (let* ((handle (emacs-anki-native-db-handle db))
         (today (emacs-anki-native-db-today db))
         (cutoff (emacs-anki-native-db-learn-cutoff db))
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
where (queue = 1 and due < ?) or (queue = 3 and due <= ?) or queue = 4 \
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

(defun emacs-anki-native-db--descendant-p (name ancestor)
  "Return non-nil when deck NAME sits under ANCESTOR."
  (string-prefix-p (concat ancestor "::") name))

(defun emacs-anki-native-db-deck-due-counts (db)
  "Return due counts per deck full name, each including its descendants.

Anki reports a parent deck's counts with its children folded in -- its
scheduler takes `childDids' for the deck and sums each child into its parent
-- and the bridge copies those numbers straight out of the deck tree.  A
parent that held no cards of its own would otherwise read as nothing due
while a child beneath it had forty, which is the same misreport as showing
zero for the child."
  (let* ((by-id (emacs-anki-native-db-due-counts db))
         (own (make-hash-table :test #'equal))
         (names (emacs-anki-native-db-deck-names db))
         (result nil))
    (dolist (entry (emacs-anki-native-db-decks db))
      (let ((id (string-to-number (symbol-name (car entry))))
            (name (alist-get 'name (cdr entry))))
        (when name
          (puthash name (or (cdr (assq id by-id)) '(:new 0 :learn 0 :review 0)) own))))
    (dolist (name names)
      (let ((new 0) (learn 0) (review 0))
        (maphash (lambda (other plist)
                   (when (or (equal other name)
                             (emacs-anki-native-db--descendant-p other name))
                     (cl-incf new (plist-get plist :new))
                     (cl-incf learn (plist-get plist :learn))
                     (cl-incf review (plist-get plist :review))))
                 own)
        (push (cons name (list :new new :learn learn :review review)) result)))
    (nreverse result)))

;;; Writes

(defun emacs-anki-native-db-touch (db)
  "Advance DB's collection modification time.
Anki uses it to notice that the collection changed."
  (sqlite-execute (emacs-anki-native-db-handle db)
                  "update col set mod = ?"
                  (list (max (1+ (or (caar (sqlite-select
                                            (emacs-anki-native-db-handle db)
                                            "select mod from col"))
                                     0))
                             (truncate (* 1000 (float-time)))))))

(defun emacs-anki-native-db-write-blob (handle statement values)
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

(provide 'emacs-anki-native-db)
;;; emacs-anki-native-db.el ends here
