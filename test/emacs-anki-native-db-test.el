;;; emacs-anki-native-db-test.el --- Native collection access -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;; Plan:     docs/plans/2026-09-13-native-backend-plan.md (Phase 2)
;;
;; The native backend owns schema 11, which has five tables and no custom
;; collation, and keeps notetypes, decks and deck config as JSON inside the
;; single `col' row.  Schema 18, which desktop Anki creates, carries a
;; collation Emacs's SQLite cannot resolve; the backend refuses it by version
;; number rather than opening it and failing somewhere later.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-native-db)

(defconst emacs-anki-native-db-test--decks
  "{\"1\":{\"id\":1,\"name\":\"Default\"},\"2\":{\"id\":2,\"name\":\"JP::Core\"}}")

(defconst emacs-anki-native-db-test--models
  "{\"7\":{\"id\":7,\"name\":\"Basic\",\"flds\":[{\"name\":\"Front\"},{\"name\":\"Back\"}]}}")

(defun emacs-anki-native-db-test--make (ver)
  "Write a collection file at schema VER and return its path."
  (let* ((path (make-temp-file "emacs-anki-native-db" nil ".anki2"))
         (db (sqlite-open path)))
    (sqlite-execute db "create table col (id integer primary key, crt integer, mod integer, \
scm integer, ver integer, dty integer, usn integer, ls integer, conf text, models text, \
decks text, dconf text, tags text)")
    (sqlite-execute db "create table notes (id integer primary key, guid text, mid integer, \
mod integer, usn integer, tags text, flds text, sfld integer, csum integer, flags integer, data text)")
    (sqlite-execute db "create table cards (id integer primary key, nid integer, did integer, \
ord integer, mod integer, usn integer, type integer, queue integer, due integer, ivl integer, \
factor integer, reps integer, lapses integer, left integer, odue integer, odid integer, \
flags integer, data text)")
    (sqlite-execute db "create table revlog (id integer primary key, cid integer, usn integer, \
ease integer, ivl integer, lastIvl integer, factor integer, time integer, type integer)")
    (sqlite-execute db "create table graves (usn integer, oid integer, type integer)")
    (sqlite-execute
     db "insert into col (id,crt,mod,scm,ver,dty,usn,ls,conf,models,decks,dconf,tags) \
values (1,0,0,0,?,0,0,0,'{\"curDeck\":2}',?,?,'{}','{}')"
     (list ver emacs-anki-native-db-test--models emacs-anki-native-db-test--decks))
    (sqlite-close db)
    path))

(defmacro emacs-anki-native-db-test--with (ver var &rest body)
  "Bind VAR to a collection path at schema VER for BODY, then delete it."
  (declare (indent 2))
  `(let ((,var (emacs-anki-native-db-test--make ,ver)))
     (unwind-protect (progn ,@body)
       (when (file-exists-p ,var) (delete-file ,var)))))

;;; Schema ownership

(ert-deftest emacs-anki-native-db-test-opens-owned-schema ()
  "A schema-11 collection opens."
  (emacs-anki-native-db-test--with 11 path
    (let ((db (emacs-anki-native-db-open path)))
      (should db)
      (should (equal (emacs-anki-native-db-path db) path))
      (emacs-anki-native-db-close db))))

(ert-deftest emacs-anki-native-db-test-refuses-foreign-schema ()
  "Schema 18 is refused by number, naming the backend that can serve it."
  (emacs-anki-native-db-test--with 18 path
    (let ((msg (cadr (should-error (emacs-anki-native-db-open path)
                                   :type 'user-error))))
      (should (string-match-p "18" msg))
      (should (string-match-p "anki-native" msg)))))

(ert-deftest emacs-anki-native-db-test-refuses-missing-file ()
  "A path with no collection at it is refused, not created."
  (let ((missing (expand-file-name "definitely-absent.anki2"
                                   (temporary-file-directory))))
    (when (file-exists-p missing) (delete-file missing))
    (should-error (emacs-anki-native-db-open missing) :type 'user-error)
    (should-not (file-exists-p missing))))

;;; The col row

(ert-deftest emacs-anki-native-db-test-reads-col-json ()
  "Decks, notetypes and config come back parsed from the col row."
  (emacs-anki-native-db-test--with 11 path
    (let ((db (emacs-anki-native-db-open path)))
      (unwind-protect
          (let ((conf (emacs-anki-native-db-config db)))
            ;; Ids are looked up through the accessors: JSON object keys arrive
            ;; interned, so the key for deck 2 is the symbol `\2', and a bare 2
            ;; would silently find nothing.
            (should (equal (alist-get 'name (emacs-anki-native-db-deck db 2)) "JP::Core"))
            (should (equal (alist-get 'name (emacs-anki-native-db-deck db "1")) "Default"))
            (should (null (emacs-anki-native-db-deck db 99)))
            (should (equal (alist-get 'curDeck conf) 2))
            (should (equal (alist-get 'name (emacs-anki-native-db-model db 7)) "Basic")))
        (emacs-anki-native-db-close db)))))

(ert-deftest emacs-anki-native-db-test-deck-names-are-sorted-hierarchically ()
  "Deck names come back in the order the deck table renders them."
  (emacs-anki-native-db-test--with 11 path
    (let ((db (emacs-anki-native-db-open path)))
      (unwind-protect
          (should (equal (emacs-anki-native-db-deck-names db)
                         '("Default" "JP::Core")))
        (emacs-anki-native-db-close db)))))

;;; Write bookkeeping

(ert-deftest emacs-anki-native-db-test-marks-local-changes ()
  "A row written by this backend is marked as a local change awaiting sync."
  (should (= (emacs-anki-native-db-local-usn) -1)))

(ert-deftest emacs-anki-native-db-test-stamps-collection-modified ()
  "Touching the collection advances its modification time."
  (emacs-anki-native-db-test--with 11 path
    (let ((db (emacs-anki-native-db-open path)))
      (unwind-protect
          (let ((before (caar (sqlite-select (emacs-anki-native-db-handle db)
                                             "select mod from col"))))
            (emacs-anki-native-db-touch db)
            (should (> (caar (sqlite-select (emacs-anki-native-db-handle db)
                                            "select mod from col"))
                       before)))
        (emacs-anki-native-db-close db)))))

(ert-deftest emacs-anki-native-db-test-blob-round-trips ()
  "Binary values survive a write and read unchanged.
Plain parameter binding stores a unibyte string as TEXT and decodes it on the
way back, which corrupts it; the write path must cast to BLOB."
  (emacs-anki-native-db-test--with 11 path
    (let ((db (emacs-anki-native-db-open path)))
      (unwind-protect
          (let* ((bytes (apply #'unibyte-string (number-sequence 0 255)))
                 (h (emacs-anki-native-db-handle db)))
            (sqlite-execute h "create table blobtest (id integer primary key, v blob)")
            (emacs-anki-native-db-write-blob h "insert into blobtest (id,v) values (1,?)"
                                             (list bytes))
            (should (equal (caar (sqlite-select h "select v from blobtest where id=1"))
                           bytes)))
        (emacs-anki-native-db-close db)))))

(provide 'emacs-anki-native-db-test)
;;; emacs-anki-native-db-test.el ends here
