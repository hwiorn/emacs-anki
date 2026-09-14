;;; emacs-anki-elisp-note-test.el --- Writing a note -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(defconst emacs-anki-elisp-note-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-note-test--root)))
(require 'emacs-anki-elisp-note)

;;; The sort field

(ert-deftest emacs-anki-elisp-note-test-sorts-on-the-field-the-notetype-names ()
  "The sort field is the one at the notetype's `sortf', not always the first.

Measured: a notetype with `sortf' of 1 stored its second field."
  (let ((model '((sortf . 1)
                 (flds . (((name . "Front") (ord . 0))
                          ((name . "Back") (ord . 1)))))))
    (should (equal (emacs-anki-elisp-note-sort-text model '("the front" "the back"))
                   "the back"))))

(ert-deftest emacs-anki-elisp-note-test-a-notetype-with-no-sortf-sorts-on-the-first ()
  "A notetype that names no sort field sorts on its first one."
  (let ((model '((flds . (((name . "Front") (ord . 0))
                          ((name . "Back") (ord . 1)))))))
    (should (equal (emacs-anki-elisp-note-sort-text model '("a" "b")) "a"))))

(ert-deftest emacs-anki-elisp-note-test-the-sort-field-is-stripped ()
  "The stored text has its markup gone and its media kept."
  (let ((model '((sortf . 0) (flds . (((name . "Front") (ord . 0)))))))
    (should (equal (emacs-anki-elisp-note-sort-text
                    model '("<b>bold</b> <img src=\"x.png\">"))
                   "bold  x.png "))))

(ert-deftest emacs-anki-elisp-note-test-a-missing-field-sorts-as-nothing ()
  "A note holding fewer fields than its type declares sorts as empty text.

A collection can hold one: a notetype gains a field and the notes are only
rewritten when they are next touched."
  (let ((model '((sortf . 1) (flds . (((name . "A") (ord . 0))
                                      ((name . "B") (ord . 1)))))))
    (should (equal (emacs-anki-elisp-note-sort-text model '("only one")) ""))))

;;; The checksum

(ert-deftest emacs-anki-elisp-note-test-the-checksum-is-the-one-anki-stored ()
  "Every checksum matches what Anki wrote for the same field.

Taken from `test/data/anki-sort-fields.json', which records both, so this
compares against Anki's arithmetic rather than against a restatement of it."
  (let* ((path (expand-file-name "test/data/anki-sort-fields.json"
                                 emacs-anki-elisp-note-test--root))
         (cases (json-parse-string (with-temp-buffer
                                     (insert-file-contents path)
                                     (buffer-string))
                                   :object-type 'alist :array-type 'list))
         (model '((sortf . 0) (flds . (((name . "Front") (ord . 0))
                                       ((name . "Back") (ord . 1))))))
         (differences nil))
    (should (> (length cases) 40))
    (dolist (case cases)
      (let* ((text (emacs-anki-elisp-note-sort-text
                    model (list (alist-get 'field case) "b")))
             (got (emacs-anki-elisp-note-checksum text))
             (want (alist-get 'csum case)))
        (unless (equal got want)
          (push (format "%S: Anki %s, this %s" (alist-get 'field case) want got)
                differences))))
    (should (equal differences nil))))

;;; Which cards a note should have

(defconst emacs-anki-elisp-note-test--optional-reverse
  '((type . 0) (sortf . 0)
    (flds . (((name . "Front") (ord . 0))
             ((name . "Back") (ord . 1))
             ((name . "Add Reverse") (ord . 2))))
    ;; Anki's own: card 0 needs the front, card 1 needs both of the others.
    (req . ((0 "any" (0)) (1 "all" (1 2)))))
  "`Basic (optional reversed card)', as schema 11 stores it.")

(ert-deftest emacs-anki-elisp-note-test-any-needs-one-of-its-fields ()
  "A template asking for any of its fields wants a card when one has content."
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--optional-reverse '("f" "" ""))
                 '(0)))
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--optional-reverse '("" "" ""))
                 nil)))

(ert-deftest emacs-anki-elisp-note-test-all-needs-every-one-of-them ()
  "A template asking for all of its fields wants a card only when none is empty."
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--optional-reverse '("f" "b" ""))
                 '(0)))
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--optional-reverse '("f" "b" "y"))
                 '(0 1)))
  ;; The reverse needs the back as well as the flag.
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--optional-reverse '("f" "" "y"))
                 '(0))))

(ert-deftest emacs-anki-elisp-note-test-markup-alone-does-not-earn-a-card ()
  "The emptiness rule is the one Anki uses, entity and all.

Measured: `<br>' and `<div></div>' are empty, `&nbsp;' is not.  The same rule
decides conditionals in the renderer, and it had `&nbsp;' the wrong way round
until it was measured."
  (dolist (case '(("" . (0)) (" " . (0)) ("<br>" . (0))
                  ("<div></div>" . (0)) ("&nbsp;" . (0 1)) ("y" . (0 1))))
    (should (equal (emacs-anki-elisp-note-wanted-ordinals
                    emacs-anki-elisp-note-test--optional-reverse
                    (list "f" "b" (car case)))
                   (cdr case)))))

(defconst emacs-anki-elisp-note-test--cloze
  '((type . 1) (sortf . 0)
    (flds . (((name . "Text") (ord . 0)) ((name . "Back Extra") (ord . 1)))))
  "A cloze notetype, which takes its ordinals from the markers rather than `req'.")

(ert-deftest emacs-anki-elisp-note-test-cloze-ordinals-come-from-the-markers ()
  "A cloze note wants a card for each deletion number it carries."
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--cloze
                  '("{{c1::a}} and {{c2::b}}" ""))
                 '(0 1)))
  ;; Numbering is one-based on the wire and zero-based in the card.
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--cloze '("{{c3::a}}" ""))
                 '(2)))
  ;; Repeats are one card, not two.
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--cloze
                  '("{{c1::a}} and {{c1::b}}" ""))
                 '(0))))

(ert-deftest emacs-anki-elisp-note-test-a-marker-anywhere-in-the-note-counts ()
  "A deletion in a field no cloze filter names still makes a card.

Measured: a `{{c5::}}' placed in `Back Extra' produced a card at ordinal 4,
although the template only clozes `Text'."
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--cloze
                  '("{{c1::a}}" "{{c5::ignored}}"))
                 '(0 4))))

(ert-deftest emacs-anki-elisp-note-test-a-cloze-note-with-no-markers-still-wants-one ()
  "A cloze note carrying no deletion keeps a card rather than becoming unreachable.

Measured: Anki generates one.  A note with no cards is a note nothing can
find."
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  emacs-anki-elisp-note-test--cloze '("no markers" ""))
                 '(0))))

(ert-deftest emacs-anki-elisp-note-test-a-notetype-with-no-rule-asks-for-nothing ()
  "A standard notetype carrying no `req' generates no cards.

Anki writes one into every notetype, so this is a collection something else
has damaged.  Answering `no cards' leaves what is there alone, which is the
safe direction: the alternative guesses, and a guess here creates cards the
user did not ask for."
  (should (equal (emacs-anki-elisp-note-wanted-ordinals
                  '((type . 0) (flds . (((name . "Front") (ord . 0)))))
                  '("f"))
                 nil)))

;;; Editing

(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-fixture)

(defconst emacs-anki-elisp-note-test--models
  (concat "{\"7\":{\"id\":7,\"name\":\"Basic\",\"type\":0,\"sortf\":0,"
          "\"flds\":[{\"name\":\"Front\",\"ord\":0},{\"name\":\"Back\",\"ord\":1},"
          "{\"name\":\"Add Reverse\",\"ord\":2}],"
          "\"req\":[[0,\"any\",[0]],[1,\"all\",[1,2]]]}}")
  "A notetype with a conditional second card, as schema 11 stores one.")

(defmacro emacs-anki-elisp-note-test--with (db &rest body)
  "Bind DB to a collection holding note 200 and its one card."
  (declare (indent 1))
  `(let* ((path (emacs-anki-elisp-fixture-make 11))
          (,db (emacs-anki-elisp-db-open path)))
     (unwind-protect
         (progn
           (sqlite-execute (emacs-anki-elisp-db-handle ,db)
                           "update col set models = ?"
                           (list emacs-anki-elisp-note-test--models))
           (sqlite-execute
            (emacs-anki-elisp-db-handle ,db)
            "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) \
values (200,'g200',7,11,5,' korean ',?,'front',1,0,'')"
            (list (concat "front" (string 31) "back" (string 31) "")))
           (sqlite-execute
            (emacs-anki-elisp-db-handle ,db)
            "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) \
values (100,200,2,0,11,5,0,0,7,0,2500,0,0,0,0,0,0,'{}')")
           ,@body)
       (emacs-anki-elisp-db-close ,db)
       (when (file-exists-p path) (delete-file path)))))

(defun emacs-anki-elisp-note-test--fields (db)
  "Return note 200's fields in DB, as a list."
  (split-string (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                     "select flds from notes where id = 200"))
                (string 31)))

(ert-deftest emacs-anki-elisp-note-test-an-edit-changes-what-it-names ()
  "The named field changes and the others keep what they had."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "corrected")))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   '("corrected" "back" "")))))

(ert-deftest emacs-anki-elisp-note-test-tags-left-out-are-left-alone ()
  "Editing a field is not a request to clear the note's tags."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "x")))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " korean "))))

(ert-deftest emacs-anki-elisp-note-test-tags-given-replace-what-was-there ()
  "Tags are stored the way Anki stores them: space separated, space wrapped."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("marked" "vocab::core"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " marked vocab::core "))))

(ert-deftest emacs-anki-elisp-note-test-an-edit-is-marked-unsent ()
  "The note is marked as changed here, and its modification time advances."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "x")) :now 99)
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select usn, mod from notes where id = 200"))))
      (should (= (nth 0 row) -1))
      (should (= (nth 1 row) 99)))))

(ert-deftest emacs-anki-elisp-note-test-an-edit-refiles-the-note ()
  "The sort text and checksum follow the new contents."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "<b>new</b>")))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select sfld, csum from notes where id = 200"))))
      (should (equal (nth 0 row) "new"))
      (should (= (nth 1 row) (emacs-anki-elisp-note-checksum "new"))))))

;;; Cards

(ert-deftest emacs-anki-elisp-note-test-an-edit-generates-the-card-it-earns ()
  "Filling the fields a template needs creates that template's card."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "yes")))
    (let ((cards (sqlite-select (emacs-anki-elisp-db-handle db)
                                "select ord, did, due, usn, type, queue, ivl, \
factor, reps, lapses, data from cards where nid = 200 order by ord")))
      (should (equal (mapcar #'car cards) '(0 1)))
      (let ((new (nth 1 cards)))
        ;; Its siblings' deck and position, not whichever deck is current.
        (should (= (nth 1 new) 2))
        (should (= (nth 2 new) 7))
        (should (= (nth 3 new) -1))
        (should (equal (nthcdr 4 new) '(0 0 0 0 0 0 "{}")))))))

(ert-deftest emacs-anki-elisp-note-test-an-edit-leaves-a-card-it-can-no-longer-explain ()
  "Emptying the field a card depended on leaves the card where it is.

Measured: Anki keeps it too.  It becomes an empty card, which a separate tool
reports when the user asks -- and a backend that deleted it would throw away
study history Anki would have kept."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "yes")))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from cards where nid = 200")) 2))
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "")))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from cards where nid = 200")) 2))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select count(*) from graves")) 0))))

(ert-deftest emacs-anki-elisp-note-test-two-cards-made-at-once-get-their-own-ids ()
  "Cards generated in one edit do not collide, even in the same millisecond.

The same trap the review log had: an id that is the clock alone gives two
rows the same name, and one of them is never written."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update col set models = ?"
                    (list (concat "{\"7\":{\"id\":7,\"name\":\"C\",\"type\":1,"
                                  "\"sortf\":0,\"flds\":[{\"name\":\"Text\",\"ord\":0}]}}")))
    (emacs-anki-elisp-note-update
     db 200 :fields '(("Text" . "{{c1::a}} {{c2::b}} {{c3::c}}")))
    (let ((ids (mapcar #'car (sqlite-select (emacs-anki-elisp-db-handle db)
                                            "select id from cards where nid = 200"))))
      (should (= (length ids) 3))
      (should (= (length (delete-dups (copy-sequence ids))) 3)))))

;;; Refusals

(ert-deftest emacs-anki-elisp-note-test-a-note-it-does-not-hold-is-refused ()
  "Editing a note the collection does not have writes nothing."
  (emacs-anki-elisp-note-test--with db
    (should-error (emacs-anki-elisp-note-update db 999 :fields '(("Front" . "x"))))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   '("front" "back" "")))))

(ert-deftest emacs-anki-elisp-note-test-a-field-the-notetype-lacks-is-refused ()
  "A misspelled field name is named rather than dropped.

Dropping it would answer that the edit worked while the text went nowhere."
  (emacs-anki-elisp-note-test--with db
    (let ((err (should-error
                (emacs-anki-elisp-note-update db 200 :fields '(("Frnot" . "x"))))))
      (should (string-match-p "Frnot" (format "%s" err))))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   '("front" "back" "")))))

(ert-deftest emacs-anki-elisp-note-test-a-tag-with-a-space-is-refused ()
  "Tags are stored space separated, so one holding a space is two tags."
  (emacs-anki-elisp-note-test--with db
    (should-error (emacs-anki-elisp-note-update db 200 :tags '("two words")))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " korean "))))

(ert-deftest emacs-anki-elisp-note-test-a-failure-leaves-the-note-alone ()
  "A failure partway leaves the fields, the tags and the cards as they were."
  (emacs-anki-elisp-note-test--with db
    (cl-letf (((symbol-function 'emacs-anki-elisp-note-wanted-ordinals)
               (lambda (&rest _) (error "generation blew up"))))
      (should-error (emacs-anki-elisp-note-update
                     db 200 :fields '(("Front" . "x")) :tags '("new"))))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   '("front" "back" "")))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " korean "))))

(provide 'emacs-anki-elisp-note-test)
;;; emacs-anki-elisp-note-test.el ends here
