;;; emacs-anki-elisp-fixture.el --- A schema-11 collection to test against -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Three test files need a collection file at a chosen schema version.  The
;; fixture lives here rather than in one of them because a test file that
;; requires another test file cannot be loaded alongside it: ERT refuses a
;; test defined twice, so the whole suite could not run in one process, and
;; counting the files separately counted the shared tests more than once.

;;; Code:

(defconst emacs-anki-elisp-fixture-decks
  ;; `JP Extra' sorts between `JP' and `JP::Core' under plain string<, so a
  ;; fixture without it cannot tell hierarchy-preserving order from accidental
  ;; alphabetical order.
  ;; Deck 1 carries the shapes a real collection has and a hand-written
  ;; fixture does not: JSON `null' in `reviewLimit' and friends, and `false'
  ;; in `collapsed'.  Every deck Anki writes has both.  Without them a write
  ;; path that cannot round-trip null, or that turns false into null, passes
  ;; every test here and fails on the first real collection -- which is what
  ;; happened.
  (concat "{\"1\":{\"id\":1,\"name\":\"Default\",\"collapsed\":false,"
          "\"browserCollapsed\":true,\"reviewLimit\":null,\"newLimit\":null,"
          "\"desiredRetention\":null,\"dyn\":0},"
          "\"2\":{\"id\":2,\"name\":\"JP::Core\"},"
          "\"3\":{\"id\":3,\"name\":\"JP\"},"
          "\"4\":{\"id\":4,\"name\":\"JP Extra\"},"
          ;; Lower-case name sorting between two capitalised ones.  Without it
          ;; a comparator that forgets to downcase still passes, because every
          ;; other name in this fixture starts with a capital.
          "\"5\":{\"id\":5,\"name\":\"apple\"},"
          "\"6\":{\"id\":6,\"name\":\"Banana\"},"
          ;; A child whose case differs from its parent\='s, which is how a
          ;; case-sensitive rollup loses a subtree.
          "\"7\":{\"id\":7,\"name\":\"jp::lower\"}}"))

(defconst emacs-anki-elisp-fixture-models
  ;; `did' is null and `sticky' is false in every notetype Anki writes.
  (concat "{\"7\":{\"id\":7,\"name\":\"Basic\",\"did\":null,\"latexsvg\":false,"
          "\"flds\":[{\"name\":\"Front\",\"sticky\":false},"
          "{\"name\":\"Back\",\"sticky\":false}]}}"))

(defun emacs-anki-elisp-fixture-make (ver &optional conf)
  "Write a collection file at schema VER and return its path.
CONF is the collection configuration JSON; the default carries no
`collapseTime\=', so a test that cares about the collection overriding the
built-in default has to pass its own."
  (let* ((path (make-temp-file "emacs-anki-elisp-db" nil ".anki2"))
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
values (1,0,0,0,?,0,0,0,?,?,?,'{}','{}')"
     (list ver (or conf "{\"curDeck\":2}")
           emacs-anki-elisp-fixture-models emacs-anki-elisp-fixture-decks))
    (sqlite-close db)
    path))

(defmacro emacs-anki-elisp-fixture-with (ver var &rest body)
  "Bind VAR to a collection path at schema VER for BODY, then delete it."
  (declare (indent 2))
  `(let ((,var (emacs-anki-elisp-fixture-make ,ver)))
     (unwind-protect (progn ,@body)
       (when (file-exists-p ,var) (delete-file ,var)))))

(provide 'emacs-anki-elisp-fixture)
;;; emacs-anki-elisp-fixture.el ends here
