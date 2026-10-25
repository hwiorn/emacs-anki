;;; emacs-anki-elisp-db-test.el --- Native collection access -*- lexical-binding: t; -*-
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
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-fixture)

;;; Schema ownership

(ert-deftest emacs-anki-elisp-db-test-opens-owned-schema ()
  "A schema-11 collection opens."
  (emacs-anki-elisp-fixture-with 11 path
    (let ((db (emacs-anki-elisp-db-open path)))
      (should db)
      (should (equal (emacs-anki-elisp-db-path db) path))
      (emacs-anki-elisp-db-close db))))

(ert-deftest emacs-anki-elisp-db-test-refuses-foreign-schema ()
  "Schema 18 is refused by number, naming the backend that can serve it."
  (emacs-anki-elisp-fixture-with 18 path
    (let ((msg (cadr (should-error (emacs-anki-elisp-db-open path)
                                   :type 'user-error))))
      (should (string-match-p "18" msg))
      (should (string-match-p "anki-native" msg)))))

(ert-deftest emacs-anki-elisp-db-test-refuses-missing-file ()
  "A path with no collection at it is refused, not created."
  (let ((missing (expand-file-name "definitely-absent.anki2"
                                   (temporary-file-directory))))
    (when (file-exists-p missing) (delete-file missing))
    (should-error (emacs-anki-elisp-db-open missing) :type 'user-error)
    (should-not (file-exists-p missing))))

(ert-deftest emacs-anki-elisp-db-test-waits-for-a-lock-that-is-about-to-clear ()
  "A collection another process holds locked for a moment still opens.

A bridge that has just been stopped, or Anki itself finishing a write, holds
the file locked for a few hundred milliseconds.  Without a busy timeout the
first read fails at once and `db-open' reports the file as `not an Anki
collection', which it is.  Here a second Emacs holds an exclusive lock for a
second; opening must wait it out."
  (emacs-anki-elisp-fixture-with 11 path
    (let* ((marker (make-temp-file "emacs-anki-locked"))
           (_ (delete-file marker))
           (process (start-process
                     "emacs-anki-locker" nil
                     (expand-file-name invocation-name invocation-directory)
                     "-Q" "--batch" "--eval"
                     (format "(let ((db (sqlite-open %S)))
                                (sqlite-execute db \"begin exclusive\")
                                (write-region \"\" nil %S)
                                (sleep-for 1)
                                (sqlite-execute db \"commit\"))"
                             path marker))))
      (unwind-protect
          (let ((deadline (+ (float-time) 10)))
            (while (and (not (file-exists-p marker)) (< (float-time) deadline))
              (accept-process-output process 0.05))
            (should (file-exists-p marker))
            (let ((db (emacs-anki-elisp-db-open path)))
              (should db)
              (emacs-anki-elisp-db-close db)))
        (when (process-live-p process) (delete-process process))
        (when (file-exists-p marker) (delete-file marker))))))

(ert-deftest emacs-anki-elisp-db-test-names-a-lock-that-outlasts-the-wait ()
  "A collection still locked after the busy timeout is reported as locked.
It is a collection, and a good one: calling it `not an Anki collection' sends
the user to look for a corrupt file when the cause is Anki, or a bridge, having
it open.  Here a second Emacs holds the lock for far longer than the wait."
  (emacs-anki-elisp-fixture-with 11 path
    (let* ((marker (make-temp-file "emacs-anki-locked"))
           (_ (delete-file marker))
           (process (start-process
                     "emacs-anki-locker" nil
                     (expand-file-name invocation-name invocation-directory)
                     "-Q" "--batch" "--eval"
                     (format "(let ((db (sqlite-open %S)))
                                (sqlite-execute db \"begin exclusive\")
                                (write-region \"\" nil %S)
                                (sleep-for 30))"
                             path marker))))
      (unwind-protect
          (let ((deadline (+ (float-time) 10)))
            (while (and (not (file-exists-p marker)) (< (float-time) deadline))
              (accept-process-output process 0.05))
            (should (file-exists-p marker))
            (let ((message (cadr (should-error (emacs-anki-elisp-db-open path)
                                               :type 'user-error))))
              (should (string-match-p "locked" message))
              (should (string-match-p (regexp-quote path) message))
              (should-not (string-match-p "not an Anki collection" message))))
        (when (process-live-p process) (delete-process process))
        (when (file-exists-p marker) (delete-file marker))))))

(ert-deftest emacs-anki-elisp-db-test-names-a-file-that-is-no-collection ()
  "A database with no `col' table is `not an Anki collection', not a lock."
  (let ((path (make-temp-file "emacs-anki-not-a-collection" nil ".anki2")))
    (unwind-protect
        (let ((handle (sqlite-open path)))
          (sqlite-execute handle "create table other (id integer)")
          (sqlite-close handle)
          (let ((message (cadr (should-error (emacs-anki-elisp-db-open path)
                                             :type 'user-error))))
            (should (string-match-p "not an Anki collection" message))
            (should-not (string-match-p "locked by another process" message))))
      (delete-file path))))

;;; The col row

(ert-deftest emacs-anki-elisp-db-test-reads-col-json ()
  "Decks, notetypes and config come back parsed from the col row."
  (emacs-anki-elisp-fixture-with 11 path
    (let ((db (emacs-anki-elisp-db-open path)))
      (unwind-protect
          (let ((conf (emacs-anki-elisp-db-config db)))
            ;; Ids are looked up through the accessors: JSON object keys arrive
            ;; interned, so the key for deck 2 is the symbol `\2', and a bare 2
            ;; would silently find nothing.
            (should (equal (alist-get 'name (emacs-anki-elisp-db-deck db 2)) "JP::Core"))
            (should (equal (alist-get 'name (emacs-anki-elisp-db-deck db "1")) "Default"))
            (should (null (emacs-anki-elisp-db-deck db 99)))
            (should (equal (alist-get 'curDeck conf) 2))
            (should (equal (alist-get 'name (emacs-anki-elisp-db-model db 7)) "Basic")))
        (emacs-anki-elisp-db-close db)))))

(ert-deftest emacs-anki-elisp-db-test-deck-names-are-sorted-hierarchically ()
  "A child follows its parent immediately, ahead of a sibling that sorts between.
`JP Extra' falls between `JP' and `JP::Core' alphabetically, so plain name
ordering would split the JP subtree.  Ordering on the segment sequence keeps
it together, which is what the deck table renders."
  (emacs-anki-elisp-fixture-with 11 path
    (let ((db (emacs-anki-elisp-db-open path)))
      (unwind-protect
          (should (equal (emacs-anki-elisp-db-deck-names db)
                         '("apple" "Banana" "Default" "JP" "JP::Core"
                           "jp::lower" "JP Extra")))
        (emacs-anki-elisp-db-close db)))))

;;; Write bookkeeping

(ert-deftest emacs-anki-elisp-db-test-stamps-collection-modified ()
  "Touching the collection advances its modification time."
  (emacs-anki-elisp-fixture-with 11 path
    (let ((db (emacs-anki-elisp-db-open path)))
      (unwind-protect
          (let ((before (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                             "select mod from col"))))
            (emacs-anki-elisp-db-touch db)
            (should (> (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                            "select mod from col"))
                       before)))
        (emacs-anki-elisp-db-close db)))))

(ert-deftest emacs-anki-elisp-db-test-touch-never-goes-backwards ()
  "Touching advances the stamp even when the stored one is ahead of the clock.
A collection synced from a machine whose clock runs fast carries a future
`mod\='.  Writing the current time there would move it backwards, and Anki
uses it to decide what changed."
  (emacs-anki-elisp-fixture-with 11 path
    (let* ((db (emacs-anki-elisp-db-open path))
           (h (emacs-anki-elisp-db-handle db))
           (future (+ (truncate (* 1000 (float-time))) 86400000)))
      (unwind-protect
          (progn
            (sqlite-execute h "update col set mod = ?" (list future))
            (emacs-anki-elisp-db-touch db)
            (should (> (caar (sqlite-select h "select mod from col")) future)))
        (emacs-anki-elisp-db-close db)))))

(ert-deftest emacs-anki-elisp-db-test-write-blob-refuses-non-blob ()
  "A non-blob parameter is refused rather than cast into a silent no-op."
  (emacs-anki-elisp-fixture-with 11 path
    (let* ((db (emacs-anki-elisp-db-open path))
           (h (emacs-anki-elisp-db-handle db)))
      (unwind-protect
          (progn
            (sqlite-execute h "create table bt (id integer primary key, v blob)")
            (sqlite-execute h "insert into bt (id,v) values (1,'orig')")
            (should-error (emacs-anki-elisp-db-write-blob
                           h "update bt set v=? where id=?"
                           (list (unibyte-string 1 2 3) 1)))
            ;; And the row is untouched, which is what the refusal protects.
            (should (equal (caar (sqlite-select h "select v from bt where id=1"))
                           "orig")))
        (emacs-anki-elisp-db-close db)))))

(ert-deftest emacs-anki-elisp-db-test-blob-round-trips ()
  "Binary values survive a write and read unchanged.
Plain parameter binding stores a unibyte string as TEXT and decodes it on the
way back, which corrupts it; the write path must cast to BLOB."
  (emacs-anki-elisp-fixture-with 11 path
    (let ((db (emacs-anki-elisp-db-open path)))
      (unwind-protect
          (let* ((bytes (apply #'unibyte-string (number-sequence 0 255)))
                 (h (emacs-anki-elisp-db-handle db)))
            (sqlite-execute h "create table blobtest (id integer primary key, v blob)")
            (emacs-anki-elisp-db-write-blob h "insert into blobtest (id,v) values (1,?)"
                                             (list bytes))
            (should (equal (caar (sqlite-select h "select v from blobtest where id=1"))
                           bytes)))
        (emacs-anki-elisp-db-close db)))))

(provide 'emacs-anki-elisp-db-test)
;;; emacs-anki-elisp-db-test.el ends here
