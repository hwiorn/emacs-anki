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
                    ;; Composed first, as the note writer composes every
                    ;; field before deriving anything from it.
                    model (list (ucs-normalize-NFC-string (alist-get 'field case)) "b")))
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

(ert-deftest emacs-anki-elisp-note-test-only-whitespace-and-line-breaks-earn-no-card ()
  "The emptiness rule is the one Anki uses: whitespace, `br' and `div' only.

Measured: `<br>' and `<div></div>' are empty; `&nbsp;', an image alone and
`<b></b>' are not.  An earlier version stripped every tag first and called an
image-only field empty, withholding the card Anki makes for it."
  (dolist (case '(("" . (0)) (" " . (0)) ("<br>" . (0))
                  ("<div></div>" . (0)) ("&nbsp;" . (0 1)) ("y" . (0 1))
                  ("<img src=\"x.jpg\">" . (0 1)) ("<b></b>" . (0 1))))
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
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update notes set flds = 'x' where id = 200")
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


;;; The shapes a caller really sends

(ert-deftest emacs-anki-elisp-note-test-a-symbol-names-a-field-too ()
  "A field named by a symbol is the same field named by a string.

Five callers in this repository build their payload as an elisp alist with
symbol keys -- `emacs-anki-ir-dashboard.el\\=' and the four reading backends --
because nothing serialises it when this backend answers in process.  Matching
only strings refuses them, and refuses them with a message naming the field
as missing when the notetype has it."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '((Front . "by symbol")))
    (should (equal (car (emacs-anki-elisp-note-test--fields db)) "by symbol"))))

(ert-deftest emacs-anki-elisp-note-test-a-number-is-written-as-its-digits ()
  "A numeric field value is stored as its digits, the way the bridge stores it.

`emacs-anki-ir-backend-eww.el\\=' and its three siblings send a buffer position,
which is a number.  The Python bridge writes `str(value)\\=', so the two
backends agree only if this one does the same."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :fields '((Front . 1234)))
    (should (equal (car (emacs-anki-elisp-note-test--fields db)) "1234"))))

(ert-deftest emacs-anki-elisp-note-test-a-value-that-is-not-text-is-refused-by-name ()
  "A field value that is neither text nor a number is refused naming the field.

The bridge would write `str([1 2])\\=' into the note.  Refusing beats storing
something nobody meant, and the refusal has to say which field it was."
  (emacs-anki-elisp-note-test--with db
    (let ((err (should-error (emacs-anki-elisp-note-update
                              db 200 :fields '((Front . (1 2)))))))
      (should (string-match-p "Front" (error-message-string err))))
    (should (equal (car (emacs-anki-elisp-note-test--fields db)) "front"))))

(ert-deftest emacs-anki-elisp-note-test-tags-may-arrive-as-a-vector ()
  "Tags parsed from JSON are a vector, and a vector is a list of tags."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags ["beta" "alpha"])
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " alpha beta "))))

;;; Tags as Anki stores them

(ert-deftest emacs-anki-elisp-note-test-tags-are-sorted-and-de-duplicated ()
  "Tags are stored de-duplicated and ordered, both ignoring case.

Measured against Anki 26.08.1: [\"zebra\" \"apple\"] stores as \" apple zebra \",
[\"Case\" \"case\"] as \" Case \" -- first spelling wins, comparison ignores
case.  Storing them as given writes a value Anki rewrites the moment it
opens the note."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("zebra" "apple" "Apple"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " apple zebra "))))

(ert-deftest emacs-anki-elisp-note-test-a-tag-holding-a-space-becomes-two ()
  "A tag with a space in it is two tags, because that is what Anki makes it.

Measured: [\"with space\"] stores as \" space with \".  Refusing it, which is
what this backend used to do, rejects input Anki accepts."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("with space"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " space with "))))

(ert-deftest emacs-anki-elisp-note-test-no-tags-is-the-empty-string ()
  "Clearing the tags stores the empty string, not a lone space."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '())
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   ""))))

(ert-deftest emacs-anki-elisp-note-test-a-new-tag-is-registered-in-the-collection ()
  "A tag the collection has not seen is added to its tag list, marked unsent.

Schema 11 keeps the tag list in the `col\\=' row and the upload sends the names
marked -1.  A tag written only into `notes.tags\\=' never reaches the server."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("brandnew"))
    (should (eql (alist-get 'brandnew
                            (emacs-anki-elisp-db--col-json db "tags" 'list))
                 -1))))

;;; A card generated beside a sibling in a filtered deck

(ert-deftest emacs-anki-elisp-note-test-a-new-card-keeps-its-siblings-home-deck ()
  "A card generated beside a sibling in a filtered deck gets the home deck too.

A filtered deck puts the home deck in `odid\\=' and its own id in `did\\='.  Copying
only `did\\=' leaves the new card in the filtered deck with nowhere to return to,
so emptying the deck strands it there for good."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update cards set did = 900, odid = 2, odue = 7 where id = 100")
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "yes")))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select did, odid from cards where nid = 200 \
and ord = 1"))))
      (should row)
      (should (equal (nth 0 row) 2))
      (should (equal (nth 1 row) 0)))))


;;; The checksum comes from a different field than the sort text

(ert-deftest emacs-anki-elisp-note-test-the-checksum-is-the-first-field-not-the-sort-one ()
  "The checksum is the first field stripped, whatever field the note sorts on.

Measured against Anki 26.8.1 with `sortf\\=' of 1, Front `<b>AAA</b>\\=' and Back
`<i>BBB</i>\\=': Anki stored sfld `BBB\\=' and csum 1617872617, which is the
checksum of `AAA\\='.  The two values are read off two different fields and only
coincide when the notetype sorts on its first -- which every notetype in the
old corpus did, which is why nothing reported this."
  (should (equal (emacs-anki-elisp-note-checksum-text
                  '("<b>AAA</b>" "<i>BBB</i>"))
                 "AAA"))
  (should (eql (emacs-anki-elisp-note-checksum "AAA") 1617872617)))

(ert-deftest emacs-anki-elisp-note-test-an-edit-checksums-the-first-field ()
  "An edit stores the checksum of the first field even when it sorts on another."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?"
                    (list (replace-regexp-in-string
                           "\"sortf\":0" "\"sortf\":1"
                           emacs-anki-elisp-note-test--models)))
    (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "<b>AAA</b>")
                                                   ("Back" . "<i>BBB</i>")))
    (let ((row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                   "select sfld, csum from notes where id = 200"))))
      (should (equal (nth 0 row) "BBB"))
      (should (eql (nth 1 row) 1617872617)))))

;;; What the write path refuses rather than quietly mangling

(ert-deftest emacs-anki-elisp-note-test-a-note-whose-notetype-is-gone-is-refused ()
  "A note whose notetype is missing is refused, not emptied.

With no notetype the field list is empty, and an edit that asked only to
change the tags would join an empty list and commit `\\=' over every field --
silently, marked unsent, and uploaded on the next sync."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update notes set mid = 999 where id = 200")
    (should-error (emacs-anki-elisp-note-update db 200 :tags '("x")))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   '("front" "back" "")))))

(ert-deftest emacs-anki-elisp-note-test-control-characters-leave-a-field ()
  "Every ASCII control character but newline and tab is removed from a field.

Measured against Anki 26.08.1: a Front of `a', U+001F, `b', CRLF, U+0001,
U+007F, `c', tab, `d', U+000B is stored as `ab', newline, `c', tab, `d'.  The
field separator is removed like the rest rather than refused -- written, it
would give the note more fields than its notetype has."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update
     db 200 :fields (list (cons "Front" (concat "a" (string 31) "b" (string 13 10 1 127)
                                                "c" (string 9) "d" (string 11)))))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   (list (concat "ab" (string 10) "c" (string 9) "d") "back" "")))))

(ert-deftest emacs-anki-elisp-note-test-a-note-narrower-than-its-notetype-is-padded ()
  "A note holding fewer fields than its notetype is padded when an edit writes.

Kept on purpose, as the editing contract records: the bridge raises
IndexError here, while a notetype that just gained a field is an ordinary
state.  Sending the values it already holds still writes nothing."
  (emacs-anki-elisp-note-test--with db
    (let ((handle (emacs-anki-elisp-db-handle db)))
      (sqlite-execute handle "update notes set flds = ? where id = 200"
                      (list (concat "front" (string 31) "back")))
      (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "front")))
      (should (equal (caar (sqlite-select handle "select usn from notes where id = 200")) 5))
      (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "new")))
      (should (equal (emacs-anki-elisp-note-test--fields db) '("new" "back" ""))))))

(ert-deftest emacs-anki-elisp-note-test-a-note-wider-than-its-notetype-is-refused ()
  "A note holding more fields than its notetype declares is refused, not trimmed.

Trimming commits the loss and uploads it.  Padding the other direction stays
allowed, because a notetype that just gained a field is an ordinary state."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update notes set flds = ? where id = 200"
                    (list (string-join '("a" "b" "c" "d" "e") (string 31))))
    (let ((err (should-error (emacs-anki-elisp-note-update
                              db 200 :fields '(("Front" . "x"))))))
      (should (string-match-p "5" (error-message-string err))))
    (should (equal (emacs-anki-elisp-note-test--fields db)
                   '("a" "b" "c" "d" "e")))))

;;; Where a generated card lands when its sibling is not a plain new card

(ert-deftest emacs-anki-elisp-note-test-a-new-card-beside-a-review-card-gets-a-fresh-position ()
  "A card generated beside a review card takes a new position, not the review due.

Measured: a sibling with type 2 and due 500 -- a day count, not a queue
position -- gave the generated card due 2, the collection\='s next new-card
position, and advanced it.  Copying 500 would bury the card at the end of the
new queue."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update cards set type = 2, queue = 2, due = 500 where id = 100")
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "yes")))
    (let ((due (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select due from cards where nid = 200 and ord = 1"))))
      (should (integerp due))
      (should (< due 500)))))

(ert-deftest emacs-anki-elisp-note-test-a-fresh-position-advances-the-collection ()
  "Taking a new-card position leaves the next one higher, so two do not collide."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update cards set type = 2, queue = 2, due = 500 where id = 100")
    (let ((before (alist-get 'nextPos (emacs-anki-elisp-db--col-json db "conf" 'list))))
      (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "yes")))
      (let ((after (alist-get 'nextPos (emacs-anki-elisp-db--col-json db "conf" 'list))))
        (should (integerp after))
        (should (= after (1+ (or before 1))))))))


;;; Tags against the collection's own register of them

(ert-deftest emacs-anki-elisp-note-test-a-tag-takes-the-collections-spelling ()
  "A tag already in the collection keeps the collection's capitalisation.

Measured against Anki 26.8.1: with `marked' registered, a note tagged
`Marked' or `MARKED' stores ` marked '.  The rule is not that the first
spelling in this call wins -- it is that the spelling the collection already
holds wins, and only a tag the collection has never seen keeps the caller's.

Getting this wrong is not cosmetic: the register is what the upload sends, so
a second spelling reaches the server as a separate tag."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-db-set-col-json
     db "tags" '((marked . -1) (jp::core . -1)))
    (emacs-anki-elisp-note-update db 200 :tags '("Marked" "JP::CORE"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " jp::core marked "))
    ;; And no second spelling was registered.
    (should (equal (sort (mapcar (lambda (e) (symbol-name (car e)))
                                 (emacs-anki-elisp-db--col-json db "tags" 'list))
                         #'string-lessp)
                   '("jp::core" "marked")))))

(ert-deftest emacs-anki-elisp-note-test-an-unregistered-tag-keeps-what-it-was-given ()
  "A tag the collection has never seen keeps the caller's spelling.

Measured: with nothing registered, [\"Zeta\" \"ZETA\"] stores ` Zeta ' -- the
first spelling wins only when the collection has no opinion."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("Zeta" "ZETA"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " Zeta "))))

(ert-deftest emacs-anki-elisp-note-test-an-empty-tag-component-becomes-blank ()
  "An empty step in a hierarchical tag is filled with the word `blank'.

Measured: `::a' stores as `blank::a', `b::' as `b::blank', `x::::y' as
`x::blank::y', and `::' as `blank::blank'."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("::a" "b::" "x::::y"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " b::blank blank::a x::blank::y "))))

(ert-deftest emacs-anki-elisp-note-test-control-characters-leave-a-tag ()
  "Every control character is removed from a tag, and none of them separates.

Measured one code point at a time: U+0000 to U+001F and U+007F are all
removed, U+0020 and U+3000 are the only two that split, and the C1 controls,
the no-break space and the em space are all kept inside the tag."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update
     db 200 :tags (list (concat "a" (string 0) "b")
                        (concat "c" (string 127) "d")
                        (concat "e" (string 160) "f")))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   (concat " ab cd e" (string 160) "f ")))))


;;; How far the collection's spelling reaches into a hierarchical tag

(ert-deftest emacs-anki-elisp-note-test-an-ancestor-tag-lends-its-spelling ()
  "A registered ancestor decides how its part of a tag is spelled.

Measured: with `jp' registered, `JP::Other' stores ` jp::Other '.  The match
is on `::' boundaries, not on the whole tag -- an earlier version of this
file recorded the whole-tag rule as measured, and it was wrong."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-db-set-col-json db "tags" '((jp . -1)))
    (emacs-anki-elisp-note-update db 200 :tags '("JP::Other"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " jp::Other "))))

(ert-deftest emacs-anki-elisp-note-test-the-longest-registered-ancestor-wins ()
  "With two ancestors registered, the longer one decides.

Measured: `a' and `a::b' registered, `A::B::c' given -> ` a::b::c '.  With
only `a' registered the same input gives ` a::B::c ', so the reach is exactly
as far as the registered tag goes and no further."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-db-set-col-json db "tags" '((a . -1) (a::b . -1)))
    (emacs-anki-elisp-note-update db 200 :tags '("A::B::c"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " a::b::c ")))
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-db-set-col-json db "tags" '((a . -1)))
    (emacs-anki-elisp-note-update db 200 :tags '("A::B::c"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " a::B::c "))))

(ert-deftest emacs-anki-elisp-note-test-an-ancestor-must-be-a-tag-in-its-own-right ()
  "An unregistered middle of a registered tag lends nothing.

Measured: with only `x::y::z' registered, `X::Y::w' keeps every part of the
caller's spelling, because `x::y' is not a tag the collection holds.  And the
match is on whole steps, not substrings: `ab' registered leaves `ABC' alone."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-db-set-col-json db "tags" '((x::y::z . -1) (ab . -1)))
    (emacs-anki-elisp-note-update db 200 :tags '("X::Y::w" "ABC"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " ABC X::Y::w "))))

(ert-deftest emacs-anki-elisp-note-test-a-tag-emptied-by-stripping-becomes-blank ()
  "A tag left empty once its control characters go is `blank', not dropped.

Measured: [\"\\x01\" \"ok\"] stores ` blank ok ', and [\"\\x01\\x02\"] stores
` blank '.  Dropping it instead loses a tag the caller asked for, silently,
and Anki's check cannot put back a tag that was never written.

An input that has no tag in it at all is still nothing: [\"\"] and [\" \"]
both store the empty string."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update
     db 200 :tags (list (string 1) "ok"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " blank ok ")))
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '(" "))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   ""))))

(ert-deftest emacs-anki-elisp-note-test-a-tag-is-composed-before-it-is-matched ()
  "A decomposed tag matches the composed one the collection holds.

Measured: Anki normalises a tag to NFC on the way in, so a note tagged with
the decomposed form of a registered composed tag stores the composed one and
adds nothing to the register.  Without it the two spellings both reach the
server as separate tags -- which is the failure this whole rule exists to
prevent, arriving by another road.

Korean text that has been through macOS is decomposed, so this is not a
theoretical input for this project."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-db-set-col-json db "tags" (list (cons (intern "\uac00") -1)))
    (emacs-anki-elisp-note-update db 200 :tags (list "\u1100\u1161"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " \uac00 "))
    (should (equal (mapcar (lambda (e) (symbol-name (car e)))
                           (emacs-anki-elisp-db--col-json db "tags" 'list))
                   (list "\uac00")))))

(ert-deftest emacs-anki-elisp-note-test-an-ideographic-space-separates-tags ()
  "U+3000 splits a tag, the way an ASCII space does.

Measured: it and U+0020 are the only two that separate -- the no-break space
and the em space stay inside the tag.  Without a case that uses it, half of
the separator rule goes unwatched."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags (list "alpha\u3000beta"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " alpha beta "))))

(ert-deftest emacs-anki-elisp-note-test-tags-are-ordered-ignoring-case ()
  "The order ignores case, so `A' sorts before `b' rather than after it.

Measured against Anki: ['b' 'A' '1' '_z'] stores ` 1 _z A b '.  Every other
fixture here uses lower-case tags, which the case-sensitive order happens to
agree with, so this rule had nothing watching it."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("b" "A" "1" "_z"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " 1 _z A b "))))

;;; Creating

(defconst emacs-anki-elisp-note-test--creation-models
  (concat "{\"7\":{\"id\":7,\"name\":\"Basic\",\"type\":0,\"sortf\":0,"
          "\"flds\":[{\"name\":\"Front\",\"ord\":0},{\"name\":\"Back\",\"ord\":1},"
          "{\"name\":\"Add Reverse\",\"ord\":2}],"
          "\"req\":[[0,\"any\",[0]],[1,\"all\",[1,2]]]},"
          "\"8\":{\"id\":8,\"name\":\"Cloze\",\"type\":1,\"sortf\":0,"
          "\"flds\":[{\"name\":\"Text\",\"ord\":0},{\"name\":\"Back Extra\",\"ord\":1}]},"
          "\"9\":{\"id\":9,\"name\":\"Only\",\"type\":0,\"sortf\":0,"
          "\"flds\":[{\"name\":\"Only\",\"ord\":0}],\"req\":[[0,\"all\",[0]]]}}")
  "Basic with a conditional reverse, Cloze, and a type whose one card needs
its one field -- the shape that lets a note earn no card at all.")

(defmacro emacs-anki-elisp-note-test--creating (db &rest body)
  "Bind DB to a collection holding note 200 and the creation notetypes.
`nextPos' is 5 and the current notetype is Basic."
  (declare (indent 1))
  `(emacs-anki-elisp-note-test--with ,db
     (sqlite-execute (emacs-anki-elisp-db-handle ,db)
                     "update col set models = ?, conf = ?"
                     (list emacs-anki-elisp-note-test--creation-models
                           "{\"curDeck\":2,\"curModel\":7,\"nextPos\":5}"))
     ,@body))

(defun emacs-anki-elisp-note-test--row (db sql &rest args)
  "Return the first row SQL selects from DB with ARGS."
  (car (sqlite-select (emacs-anki-elisp-db-handle db) sql args)))

(defun emacs-anki-elisp-note-test--count (db table)
  "Return how many rows TABLE in DB holds."
  (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                       (format "select count(*) from %s" table))))

(ert-deftest emacs-anki-elisp-note-test-a-new-note-has-the-shape-anki-writes ()
  "id from the millisecond, mod the second, usn unsent, flags 0, data empty,
fields joined by the separator, sort text and checksum by the edit rules."
  (emacs-anki-elisp-note-test--creating db
    (let* ((made (emacs-anki-elisp-note-create
                  db :deck-id 2 :notetype "Basic" :now 1000
                  :fields '(("Front" . "<b>hello</b>") ("Back" . "world"))))
           (row (emacs-anki-elisp-note-test--row
                 db "select id, guid, mid, mod, usn, tags, flds, sfld, csum, \
flags, data from notes where id = ?" (plist-get made :note-id))))
      (should (>= (nth 0 row) 1000000))
      (should (<= 1 (length (nth 1 row)) 10))
      (should (equal (nthcdr 2 row)
                     (list 7 1000 -1 ""
                           (concat "<b>hello</b>" (string 31) "world" (string 31))
                           "hello" (emacs-anki-elisp-note-checksum "hello")
                           0 ""))))))

(ert-deftest emacs-anki-elisp-note-test-a-padded-notetype-name-is-trimmed-python-style ()
  "MINOR-7 (review round 4). The bridge builds `note_type_name = str(args.get(
\"noteType\") or ...).strip()' before looking the note type up -- Python's
`.strip()', which also trims U+001C-U+001F.  `emacs-anki-elisp-note--notetype'
used plain `string-trim', Emacs's narrower default whitespace set, so a
`:notetype' padded with a trailing U+001F was refused as \"No note type
called Basic\\x1f\" instead of finding `Basic'."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create
                 db :deck-id 2 :notetype (concat "Basic" (string #x1f)) :now 1000
                 :fields '(("Front" . "f") ("Back" . "b")))))
      (should (equal (plist-get made :notetype) "Basic")))))

(ert-deftest emacs-anki-elisp-note-test-a-whitespace-only-notetype-name-uses-the-current-type ()
  "Review round 5 (N1).  The bridge strips `noteType' before asking whether
it is empty, so a name of only U+001F falls to `models.current()' as an
absent name does.  A plain `string-trim' keeps U+001F, so the name would
look non-empty and be refused as a note type that does not exist."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create
                 db :deck-id 2 :notetype (string #x1f) :now 1000
                 :fields '(("Front" . "f") ("Back" . "b")))))
      (should (equal (plist-get made :notetype) "Basic")))))

(ert-deftest emacs-anki-elisp-note-test-a-new-note-gets-its-cards ()
  "Every ordinal its content earns, in the deck it was added to, as new cards."
  (emacs-anki-elisp-note-test--creating db
    (let* ((made (emacs-anki-elisp-note-create
                  db :deck-id 3 :now 1000
                  :fields '(("Front" . "f") ("Back" . "b") ("Add Reverse" . "y"))))
           (cards (sqlite-select (emacs-anki-elisp-db-handle db)
                                 "select ord, did, mod, usn, type, queue, ivl, factor, \
reps, lapses, left, odue, odid, flags, data from cards where nid = ? order by ord"
                                 (list (plist-get made :note-id)))))
      (should (equal (mapcar #'car cards) '(0 1)))
      (dolist (card cards)
        (should (equal (cdr card) '(3 1000 -1 0 0 0 0 0 0 0 0 0 0 "{}"))))
      (should (= (plist-get made :cards-created) 2))
      (should (= (length (plist-get made :card-ids)) 2)))))

(ert-deftest emacs-anki-elisp-note-test-a-notes-cards-share-one-position ()
  "Two cards, one `due', and `nextPos' advanced by one -- not by two."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create
                 db :deck-id 2 :notetype "Cloze" :now 1000
                 :fields '(("Text" . "{{c1::a}} {{c2::b}}")))))
      (should (equal (mapcar #'car (sqlite-select
                                    (emacs-anki-elisp-db-handle db)
                                    "select due from cards where nid = ?"
                                    (list (plist-get made :note-id))))
                     '(5 5)))
      (should (= (alist-get 'nextPos (emacs-anki-elisp-db-config db)) 6)))))

(ert-deftest emacs-anki-elisp-note-test-a-note-earning-no-card-still-gets-one ()
  "Measured: a note satisfying no template got card 0.  A note with no cards
can be reached from nowhere."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create
                 db :deck-id 2 :notetype "Only" :now 1000
                 :fields '(("Only" . "")))))
      (should (equal (mapcar #'car (sqlite-select
                                    (emacs-anki-elisp-db-handle db)
                                    "select ord from cards where nid = ?"
                                    (list (plist-get made :note-id))))
                     '(0))))))

(ert-deftest emacs-anki-elisp-note-test-unknown-field-names-are-all-refused-at-once ()
  "Every unknown name in one message, sorted, and nothing written."
  (emacs-anki-elisp-note-test--creating db
    (let ((err (should-error (emacs-anki-elisp-note-create
                              db :deck-id 2 :now 1000
                              :fields '(("zeta" . "1") ("Front" . "f") ("alpha" . "2")))
                             :type 'user-error)))
      (should (equal (error-message-string err)
                     "Unknown fields for note type: alpha, zeta"))
      (should (= (emacs-anki-elisp-note-test--count db "notes") 1))
      (should (= (emacs-anki-elisp-note-test--count db "cards") 1)))))

(ert-deftest emacs-anki-elisp-note-test-a-note-with-no-fields-is-refused ()
  (emacs-anki-elisp-note-test--creating db
    (should-error (emacs-anki-elisp-note-create db :deck-id 2 :fields nil)
                  :type 'user-error)
    (should (= (emacs-anki-elisp-note-test--count db "notes") 1))))

(ert-deftest emacs-anki-elisp-note-test-fields-left-unnamed-are-empty ()
  "The note is built from the notetype, and symbol keys are accepted."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                              :fields '((Back . 42)))))
      (should (equal (car (emacs-anki-elisp-note-test--row
                           db "select flds from notes where id = ?"
                           (plist-get made :note-id)))
                     (concat "" (string 31) "42" (string 31) ""))))))

(ert-deftest emacs-anki-elisp-note-test-a-duplicate-first-field-is-written ()
  "Anki admits it and reports it.  Refusing would reject notes Anki takes."
  (emacs-anki-elisp-note-test--creating db
    (let ((first (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                               :fields '(("Front" . "same"))))
          (second (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                                :fields '(("Front" . "<i>same</i>")))))
      (should-not (plist-get first :duplicate))
      (should (plist-get second :duplicate))
      (should (= (emacs-anki-elisp-note-test--count db "notes") 3))
      (should-not (= (plist-get first :note-id) (plist-get second :note-id))))))

(ert-deftest emacs-anki-elisp-note-test-a-new-notes-tags-are-normalised ()
  "The rule editing uses, and the new tag reaches the collection's list."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                              :fields '(("Front" . "f"))
                                              :tags ["zebra" "Apple" "apple" "a b"])))
      (should (equal (car (emacs-anki-elisp-note-test--row
                           db "select tags from notes where id = ?"
                           (plist-get made :note-id)))
                     " a Apple b zebra "))
      (should (equal (alist-get 'zebra (emacs-anki-elisp-db--col-json db "tags"))
                     -1)))))

(ert-deftest emacs-anki-elisp-note-test-the-current-notetype-is-used-when-none-is-named ()
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                              :fields '(("Front" . "f")))))
      (should (equal (plist-get made :notetype) "Basic")))))

(ert-deftest emacs-anki-elisp-note-test-an-unknown-notetype-or-no-deck-is-refused ()
  "An unknown notetype, a deck id that is not positive, and no deck are refused.
A positive deck id the collection lacks is not: see
`emacs-anki-elisp-note-test-a-deck-id-the-collection-lacks-lands-in-default'."
  (emacs-anki-elisp-note-test--creating db
    (let ((err (should-error (emacs-anki-elisp-note-create
                              db :deck-id 2 :notetype "Nope" :fields '(("Front" . "f")))
                             :type 'user-error)))
      (should (string-search "Nope" (error-message-string err))))
    (should-error (emacs-anki-elisp-note-create db :deck-id 0 :fields '(("Front" . "f")))
                  :type 'user-error)
    (should-error (emacs-anki-elisp-note-create db :fields '(("Front" . "f")))
                  :type 'user-error)
    (should (= (emacs-anki-elisp-note-test--count db "notes") 1))))

;;; A deck named rather than numbered

(ert-deftest emacs-anki-elisp-note-test-a-deck-name-finds-the-deck-ignoring-case ()
  "Measured: `parent::child' and ` Parent :: Child ' both find `Parent::Child'."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create db :deck " jp :: core " :now 1000
                                              :fields '(("Front" . "f")))))
      (should (= (plist-get made :deck-id) 2))
      (should (= (length (emacs-anki-elisp-db-decks db)) 7)))))

(ert-deftest emacs-anki-elisp-note-test-a-missing-deck-is-created-with-its-parents ()
  "Measured: `Parent::Child' created `Parent' too, each row unsent, in the
shape schema 11 stores; an existing ancestor keeps its spelling."
  (emacs-anki-elisp-note-test--creating db
    (let* ((made (emacs-anki-elisp-note-create db :deck "banana:: New ::::Leaf" :now 1000
                                               :fields '(("Front" . "f"))))
           (decks (emacs-anki-elisp-db-decks db))
           (names (mapcar (lambda (d) (alist-get 'name (cdr d))) decks))
           (leaf (emacs-anki-elisp-db-deck db (plist-get made :deck-id))))
      (should (member "Banana::New" names))
      (should (member "Banana::New::blank" names))
      (should (equal (alist-get 'name leaf) "Banana::New::blank::Leaf"))
      (should (= (length decks) 10))
      (should (equal (alist-get 'usn leaf) -1))
      (should (equal (alist-get 'mod leaf) 1000))
      (should (equal (alist-get 'conf leaf) 1))
      (should (equal (alist-get 'dyn leaf) 0))
      ;; Measured: Anki writes a new deck collapsed in both places.
      (should (eq (alist-get 'collapsed leaf) t))
      (should (eq (alist-get 'browserCollapsed leaf) t))
      (should (equal (alist-get 'newToday leaf) '(0 0)))
      (should (eq (alist-get 'reviewLimit leaf) :null))
      (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                      "select did from cards where nid = ?"
                                      (list (plist-get made :note-id))))
                 (plist-get made :deck-id))))))

(defun emacs-anki-elisp-note-test--deck-created (name)
  "Return the name of the deck a note created with deck NAME lands in, or the
symbol `refused'."
  (emacs-anki-elisp-note-test--creating db
    (condition-case nil
        (alist-get 'name (emacs-anki-elisp-db-deck
                          db (plist-get (emacs-anki-elisp-note-create
                                         db :deck name :now 1000
                                         :fields '(("Front" . "f")))
                                        :deck-id)))
      (user-error 'refused))))

(ert-deftest emacs-anki-elisp-note-test-a-deck-name-is-normalized-as-anki-does ()
  "Each step loses its control characters, then Unicode space and colons at
its edges.

Measured against Anki 26.08.1 through the bridge's by_name and
add_normal_deck_with_name, on a collection without these decks."
  (pcase-dolist (`(,given . ,stored)
                 `((" a :: b: " . "a::b")
                   ("a:::b" . "a::b")
                   ("a:b:" . "a:b")
                   ("::a" . "blank::a")
                   (,(concat "a::" (string #xa0) "::b") . "a::blank::b")
                   (,(concat (string #x3000) "c" (string #x2003)) . "c")
                   (,(concat "x" (string #xa0)) . "x")
                   (,(concat "a::" (string 1) "b") . "a::b")
                   (,(concat "a" (string 31) "b") . "ab")
                   (,(concat "e" (string #x301)) . ,(string #xe9))
                   (,(string #xa0) . refused)))
    (should (equal (cons given (emacs-anki-elisp-note-test--deck-created given))
                   (cons given stored)))))

(ert-deftest emacs-anki-elisp-note-test-a-deck-too-deep-to-create-is-refused ()
  "Anki walks at most eleven missing ancestors looking for an existing one.

rslib's first_existing_parent, measured: twelve new steps are refused and
eleven are created, and under the existing `Banana' eleven more are created
where twelve are refused -- the limit counts the steps that do not exist."
  (let ((path (lambda (top n) (string-join (cons top (mapcar (lambda (i) (format "d%d" i))
                                                             (number-sequence 1 (1- n))))
                                           "::"))))
    (should (eq (emacs-anki-elisp-note-test--deck-created (funcall path "new" 12)) 'refused))
    (should (equal (emacs-anki-elisp-note-test--deck-created (funcall path "new" 11))
                   (funcall path "new" 11)))
    (should (equal (emacs-anki-elisp-note-test--deck-created (funcall path "Banana" 12))
                   (funcall path "Banana" 12)))
    (should (eq (emacs-anki-elisp-note-test--deck-created (funcall path "Banana" 13))
                'refused))))

(ert-deftest emacs-anki-elisp-note-test-a-filtered-deck-takes-no-child ()
  "Measured: `Filt::child' raises FilteredDeckError, and nothing is written."
  (emacs-anki-elisp-note-test--creating db
    (let ((decks (emacs-anki-elisp-db--col-json db "decks" 'array)))
      (setf (alist-get 'dyn (alist-get '\6 decks)) 1)
      (emacs-anki-elisp-db-set-col-json db "decks" decks))
    (should-error (emacs-anki-elisp-note-create db :deck "Banana::Child::Leaf" :now 1000
                                                :fields '(("Front" . "f")))
                  :type 'user-error)
    (should (= (length (emacs-anki-elisp-db-decks db)) 7))
    (should (= (emacs-anki-elisp-note-test--count db "notes") 1))))

(ert-deftest emacs-anki-elisp-note-test-a-deck-id-the-collection-lacks-lands-in-default ()
  "The bridge passes a deck id through unchecked, and Anki puts the cards in
deck 1 -- measured against Anki 26.08.1 -- while the answer and the
notetype's last deck keep the id asked for."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create db :deck-id 4242 :now 1000
                                              :fields '(("Front" . "f")))))
      (should (= (plist-get made :deck-id) 4242))
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select did from cards where nid = ?"
                                          (list (plist-get made :note-id))))
                     1))
      (should (equal (alist-get '_nt_7_lastDeck (emacs-anki-elisp-db-config db)) 4242)))))

(ert-deftest emacs-anki-elisp-note-test-a-notetype-name-matches-ignoring-case ()
  "Measured: `models.by_name' finds `Basic' from `basic' and `BASIC'."
  (emacs-anki-elisp-note-test--creating db
    (should (equal (plist-get (emacs-anki-elisp-note-create
                               db :deck-id 2 :notetype "bASIC" :now 1000
                               :fields '(("Front" . "f")))
                              :notetype)
                   "Basic"))))

(ert-deftest emacs-anki-elisp-note-test-an-empty-first-field-is-no-duplicate ()
  "Anki calls a note whose first field strips to nothing empty, not duplicate.
Measured with `fields_check': a second note with Front `', `<br>' or ` '
beside an identical one is EMPTY, and with `x' is DUPLICATE."
  (dolist (front '("" "<br>" " "))
    (emacs-anki-elisp-note-test--creating db
      (dotimes (_ 2)
        (should-not (plist-get (emacs-anki-elisp-note-create
                                db :deck-id 2 :now 1000
                                :fields `(("Front" . ,front) ("Back" . "b")))
                               :duplicate)))))
  (emacs-anki-elisp-note-test--creating db
    (emacs-anki-elisp-note-create db :deck-id 2 :now 1000 :fields '(("Front" . "x")))
    (should (plist-get (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                                     :fields '(("Front" . "x")))
                       :duplicate))))

(ert-deftest emacs-anki-elisp-note-test-a-refused-note-creates-no-deck ()
  "The deck a refused note named is not left behind."
  (emacs-anki-elisp-note-test--creating db
    (should-error (emacs-anki-elisp-note-create db :deck "Fresh" :now 1000
                                                :fields '(("Nope" . "f")))
                  :type 'user-error)
    (should (= (length (emacs-anki-elisp-db-decks db)) 7))))

(ert-deftest emacs-anki-elisp-note-test-a-failure-inside-creation-leaves-nothing ()
  "A failure after the note row is written leaves no note, card, deck or position."
  (emacs-anki-elisp-note-test--creating db
    (cl-letf (((symbol-function 'emacs-anki-elisp-note--insert-card)
               (lambda (&rest _) (error "Injected"))))
      (should-error (emacs-anki-elisp-note-create db :deck "Fresh" :now 1000
                                                  :fields '(("Front" . "f")))))
    (should (= (emacs-anki-elisp-note-test--count db "notes") 1))
    (should (= (emacs-anki-elisp-note-test--count db "cards") 1))
    (should (= (length (emacs-anki-elisp-db-decks db)) 7))
    (should (= (alist-get 'nextPos (emacs-anki-elisp-db-config db)) 5))))

;;; Removing

(ert-deftest emacs-anki-elisp-note-test-removing-a-note-takes-its-cards-and-leaves-graves ()
  "type 1 for the note, type 0 for every card, all at usn -1 whatever the
collection's own usn is."
  (emacs-anki-elisp-note-test--creating db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set usn = 7")
    (should (= (emacs-anki-elisp-notes-delete db '(200)) 1))
    (should (= (emacs-anki-elisp-note-test--count db "notes") 0))
    (should (= (emacs-anki-elisp-note-test--count db "cards") 0))
    (should (equal (sqlite-select (emacs-anki-elisp-db-handle db)
                                  "select oid, type, usn from graves order by type")
                   '((100 0 -1) (200 1 -1))))))

(ert-deftest emacs-anki-elisp-note-test-a-reused-id-keeps-one-grave ()
  "Removing a row whose id already has a grave leaves one grave, unsent.

Ids are reused, so a card can take the id of one removed earlier.  Anki's
schema-18 graves table keys on (oid, type), so it keeps one row -- measured,
it keeps the old row and its usn, which never sends this removal.  This
backend keeps one row too, marked unsent, so the server hears of it."
  (emacs-anki-elisp-note-test--creating db
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into graves (usn, oid, type) values (3, 100, 0), (3, 200, 1)")
    (emacs-anki-elisp-notes-delete db '(200))
    (should (equal (sqlite-select (emacs-anki-elisp-db-handle db)
                                  "select oid, type, usn from graves order by type")
                   '((100 0 -1) (200 1 -1))))))

(ert-deftest emacs-anki-elisp-note-test-removing-what-is-not-there-is-success ()
  "A missing id and a repeat are both no-ops, and the count is what was asked."
  (emacs-anki-elisp-note-test--creating db
    (should (= (emacs-anki-elisp-notes-delete db '(200 999)) 2))
    (should (= (emacs-anki-elisp-notes-delete db [200]) 1))
    (should (= (emacs-anki-elisp-note-test--count db "graves") 2))))

(ert-deftest emacs-anki-elisp-note-test-a-removal-leaves-the-deck-alone ()
  (emacs-anki-elisp-note-test--creating db
    (let ((before (emacs-anki-elisp-note-test--row db "select decks from col")))
      (emacs-anki-elisp-notes-delete db '(200))
      (should (equal (emacs-anki-elisp-note-test--row db "select decks from col")
                     before)))))

(ert-deftest emacs-anki-elisp-note-test-a-removal-naming-nothing-is-refused ()
  (emacs-anki-elisp-note-test--creating db
    (should-error (emacs-anki-elisp-notes-delete db nil) :type 'user-error)
    (should-error (emacs-anki-elisp-notes-delete db '("200")) :type 'user-error)
    (should (= (emacs-anki-elisp-note-test--count db "notes") 1))))

(ert-deftest emacs-anki-elisp-note-test-a-created-note-can-be-removed ()
  "What creation writes, removal takes away again, with a grave per row."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create
                 db :deck-id 2 :notetype "Cloze" :now 1000
                 :fields '(("Text" . "{{c1::a}} {{c2::b}}")))))
      (emacs-anki-elisp-notes-delete db (list (plist-get made :note-id)))
      (should (= (emacs-anki-elisp-note-test--count db "notes") 1))
      (should (= (emacs-anki-elisp-note-test--count db "cards") 1))
      (should (= (emacs-anki-elisp-note-test--count db "graves") 3)))))

;;; Cloze ordinals, as Anki finds them

(ert-deftest emacs-anki-elisp-note-test-every-cloze-gets-the-cards-anki-gave ()
  "Every recorded Cloze note gets exactly the card ordinals Anki gave it.

Recorded by `scripts/capture-anki-field-rules.py'.  Covers `{{c1,2::}}', a
repeated or empty ordinal, deletions left unclosed, nesting past ten levels,
and `{{c65536::}}', which Anki does not read as a deletion at all."
  (let* ((path (expand-file-name "test/data/anki-cloze-ordinals.json"
                                 emacs-anki-elisp-note-test--root))
         (cases (json-parse-string (with-temp-buffer
                                     (insert-file-contents path)
                                     (buffer-string))
                                   :object-type 'alist :array-type 'list))
         (model '((type . 1) (flds . (((name . "Text") (ord . 0))))))
         (wrong nil))
    (should (> (length cases) 20))
    (dolist (case cases)
      (let ((got (or (emacs-anki-elisp-note-wanted-ordinals
                      model (list (alist-get 'field case)))
                     '(0)))
            (want (alist-get 'ords case)))
        (unless (equal got want)
          (push (format "%S: Anki %S, this %S" (alist-get 'field case) want got)
                wrong))))
    (should (equal wrong nil))))

(ert-deftest emacs-anki-elisp-note-test-fields-are-composed-to-nfc ()
  "A decomposed field is stored composed, and sorted and checksummed as such.

Measured by the third review: Anki composes every field before deriving
anything from it, so `가' written as its two jamo is stored as one syllable.
Korean text that passed through macOS arrives decomposed."
  (emacs-anki-elisp-note-test--creating db
    (let ((decomposed (string #x1100 #x1161))
          (composed (string #xAC00)))
      (emacs-anki-elisp-note-update db 200 :fields `(("Front" . ,decomposed)))
      (should (equal (emacs-anki-elisp-note-test--row
                      db "select flds, sfld, csum from notes where id = 200")
                     (list (concat composed (string 31) "back" (string 31))
                           composed
                           (emacs-anki-elisp-note-checksum composed))))
      (let ((made (emacs-anki-elisp-note-create db :deck-id 2 :now 1000
                                                :fields `((Front . ,decomposed)))))
        (should (equal (car (emacs-anki-elisp-note-test--row
                             db "select sfld from notes where id = ?"
                             (plist-get made :note-id)))
                       composed))))))

(ert-deftest emacs-anki-elisp-note-test-an-edit-cleans-every-field ()
  "Editing one field removes the control characters from all of them.

Measured against Anki 26.08.1: a stored Front of `line', CRLF, `next', CR
becomes `line', LF, `next' when only Back is changed, because Anki cleans
every field it saves.  Reading the stored field is still done in bytes: an
edit that changes nothing has to see the carriage return to leave it."
  (emacs-anki-elisp-note-test--with db
    (let ((handle (emacs-anki-elisp-db-handle db)))
      (sqlite-execute handle "update notes set flds = ? where id = 200"
                      (list (concat "line" (string 13 10) "next" (string 13)
                                    (string 31) "back" (string 31))))
      (emacs-anki-elisp-note-update db 200 :fields '(("Back" . "back")))
      (should (equal (caar (sqlite-select handle "select instr(cast(flds as blob), \
x'0d') from notes where id = 200"))
                     5))
      (emacs-anki-elisp-note-update db 200 :fields '(("Back" . "changed")))
      (should (equal (caar (sqlite-select handle "select hex(flds) from notes where id = 200"))
                     (upcase (mapconcat (lambda (byte) (format "%02x" byte))
                                        (encode-coding-string
                                         (concat "line" (string 10) "next" (string 31)
                                                 "changed" (string 31))
                                         'utf-8-unix)
                                        "")))))))

(ert-deftest emacs-anki-elisp-note-test-creating-cleans-every-field ()
  "A new note's fields lose their control characters too."
  (emacs-anki-elisp-note-test--creating db
    (let ((made (emacs-anki-elisp-note-create
                 db :deck-id 2 :now 1000
                 :fields `((Front . ,(concat "new" (string 13 10) "line" (string 1 127)))
                           (Back . ,(concat "b" (string 31)))))))
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select hex(flds) from notes where id = ?"
                                          (list (plist-get made :note-id))))
                     (upcase (mapconcat (lambda (byte) (format "%02x" byte))
                                        (concat "new" (string 10) "line" (string 31) "b"
                                                (string 31))
                                        "")))))))

(ert-deftest emacs-anki-elisp-note-test-a-tag-lends-its-spelling-within-one-call ()
  "A tag written earlier in the same call spells a later one's ancestor.

Measured by the third review against Anki 26.08.1: `(\"FOO\" \"foo::bar\")'
stores ` FOO FOO::bar ', while `(\"Foo::a\" \"FOO::b\")' keeps `FOO::b' --
`Foo::a' is not an ancestor of it.  Matching only the tags registered before
the call put a second spelling, `foo::bar', on the server."
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("FOO" "foo::bar"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " FOO FOO::bar ")))
  ;; A fresh collection: the call above registered `FOO', which would now
  ;; spell `Foo::a' too.
  (emacs-anki-elisp-note-test--with db
    (emacs-anki-elisp-note-update db 200 :tags '("Foo::a" "FOO::b"))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select tags from notes where id = 200"))
                   " Foo::a FOO::b "))))

;;; Where a new card goes, as rslib/src/notetype/cardgen.rs places it

(defun emacs-anki-elisp-note-test--placement-models (override last-deck)
  "Return the Basic-with-reverse notetype, its reverse template sent to
deck OVERRIDE and its last-used deck LAST-DECK (either may be nil)."
  (format (concat "{\"7\":{\"id\":7,\"name\":\"Basic\",\"type\":0,\"sortf\":0,"
                  "\"did\":%s,"
                  "\"flds\":[{\"name\":\"Front\",\"ord\":0},{\"name\":\"Back\",\"ord\":1},"
                  "{\"name\":\"Add Reverse\",\"ord\":2}],"
                  "\"tmpls\":[{\"name\":\"Card 1\",\"ord\":0,\"did\":null},"
                  "{\"name\":\"Card 2\",\"ord\":1,\"did\":%s}],"
                  "\"req\":[[0,\"any\",[0]],[1,\"all\",[1,2]]]}}")
          (if last-deck (number-to-string last-deck) "null")
          (if override (number-to-string override) "null")))

(defun emacs-anki-elisp-note-test--reverse-card (db)
  "Return (did due) of note 200's reverse card in DB."
  (car (sqlite-select (emacs-anki-elisp-db-handle db)
                      "select did, due from cards where nid = 200 and ord = 1")))

(ert-deftest emacs-anki-elisp-note-test-a-template-deck-override-wins ()
  "A template that names its own deck puts its new card there."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?"
                    (list (emacs-anki-elisp-note-test--placement-models 3 nil)))
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "y")))
    (should (equal (car (emacs-anki-elisp-note-test--reverse-card db)) 3))))

(ert-deftest emacs-anki-elisp-note-test-an-override-to-a-missing-deck-falls-back-to-default ()
  "A deck that does not exist, or is filtered, is replaced by deck 1."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?"
                    (list (emacs-anki-elisp-note-test--placement-models 4242 nil)))
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "y")))
    (should (equal (car (emacs-anki-elisp-note-test--reverse-card db)) 1))))

(ert-deftest emacs-anki-elisp-note-test-siblings-in-several-decks-send-it-to-the-last-deck ()
  "Siblings spread over decks name no deck, so the notetype's last deck is used.

The last deck is the configuration's `_nt_<id>_lastDeck', which adding a
note writes -- not the notetype's own `did'.  Measured against Anki 26.08.1:
with siblings in two decks the new card goes to `lastDeck', and with no
`lastDeck' to deck 1 whatever `did' says."
  (dolist (case '(("{\"_nt_7_lastDeck\":6}" . 6) ("{}" . 1)))
    (emacs-anki-elisp-note-test--with db
      (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?, conf = ?"
                      (list (concat
                             (substring (emacs-anki-elisp-note-test--placement-models nil 4) 0 -2)
                             ",\"tmpls\":[{\"ord\":0},{\"ord\":1},{\"ord\":2}],"
                             "\"req\":[[0,\"any\",[0]],[1,\"any\",[1]],[2,\"any\",[2]]]}}")
                            (car case)))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (101,200,3,1,11,5,0,0,7,0,0,0,0,0,0,0,0,'{}')")
      (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "y")))
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select did from cards where nid = 200 and ord = 2"))
                     (cdr case)))
      (should (equal (emacs-anki-elisp-db--col-json db "conf" 'array)
                     (json-parse-string (car case) :object-type 'alist
                                        :array-type 'array))))))

(ert-deftest emacs-anki-elisp-note-test-adding-a-note-remembers-its-deck-and-type ()
  "Adding a note records the deck, the notetype and the current notetype.

Anki's add_note_inner writes `_nt_<notetype>_lastDeck', `_deck_<deck>_lastNotetype'
and `curModel' -- measured against Anki 26.08.1 -- and a later edit places a
card by the first of them."
  (emacs-anki-elisp-note-test--creating db
    (emacs-anki-elisp-note-create db :deck-id 4 :notetype "Cloze" :now 1000
                                  :fields '((Text . "{{c1::x}}")))
    (let ((conf (emacs-anki-elisp-db--col-json db "conf" 'array)))
      (should (equal (alist-get '_nt_8_lastDeck conf) 4))
      (should (equal (alist-get '_deck_4_lastNotetype conf) 8))
      (should (equal (alist-get 'curModel conf) 8))
      (should (equal (alist-get 'nextPos conf) 6)))))

(ert-deftest emacs-anki-elisp-note-test-the-current-notetype-is-the-bridges ()
  "With no notetype named, a note takes the one `models.current()' returns.

Measured against Anki 26.08.1: with `curModel' naming a notetype that is gone,
the first notetype by name -- ignoring case -- and not the first by id; with
no `curModel' at all, `models.current()' raises, so the note is refused."
  (emacs-anki-elisp-note-test--creating db
    (let ((handle (emacs-anki-elisp-db-handle db)))
      (sqlite-execute handle "update col set models = ?, conf = ?"
                      (list (replace-regexp-in-string
                             "\"Cloze\"" "\"cloze\""
                             (replace-regexp-in-string
                              "\"Basic\"" "\"Zed\"" emacs-anki-elisp-note-test--creation-models))
                            "{\"curModel\":4242,\"nextPos\":5}"))
      (should (equal (plist-get (emacs-anki-elisp-note-create
                                 db :deck-id 2 :now 1000 :fields '((Text . "{{c1::x}}")))
                                :notetype)
                     "cloze"))
      (sqlite-execute handle "update col set conf = ?" (list "{\"nextPos\":5}"))
      (let ((count (emacs-anki-elisp-note-test--count db "notes")))
        (should-error (emacs-anki-elisp-note-create
                       db :deck-id 2 :now 1000 :fields '((Text . "{{c1::y}}")))
                      :type 'user-error)
        (should (equal (emacs-anki-elisp-note-test--count db "notes") count))))))

(ert-deftest emacs-anki-elisp-note-test-any-new-sibling-lends-its-position ()
  "A new sibling lends its position even when it is not the first card."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?"
                    (list (concat
                           (substring (emacs-anki-elisp-note-test--placement-models nil nil) 0 -2)
                           ",\"tmpls\":[{\"ord\":0},{\"ord\":1},{\"ord\":2}],"
                           "\"req\":[[0,\"any\",[0]],[1,\"any\",[1]],[2,\"any\",[2]]]}}")))
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update cards set type = 2, queue = 2, due = 500 where id = 100")
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (101,200,2,1,11,5,0,0,7,0,0,0,0,0,0,0,0,'{}')")
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "y")))
    (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                        "select due from cards where nid = 200 and ord = 2"))
                   7))))

(ert-deftest emacs-anki-elisp-note-test-a-filtered-sibling-lends-its-original-position ()
  "A new sibling sitting in a filtered deck lends `odue', and its home deck.

Its `due' there is the filtered deck's order, not a new-card position, and
its `did' is the filtered deck, which cannot take a new card."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?"
                    (list (concat
                           (substring (emacs-anki-elisp-note-test--placement-models nil nil) 0 -2)
                           ",\"tmpls\":[{\"ord\":0},{\"ord\":1},{\"ord\":2}],"
                           "\"req\":[[0,\"any\",[0]],[1,\"any\",[1]],[2,\"any\",[2]]]}}")))
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update cards set did = 5, odid = 3, due = -100000, odue = 33 where id = 100")
    (emacs-anki-elisp-note-update db 200 :fields '(("Add Reverse" . "y")))
    (should (equal (emacs-anki-elisp-note-test--row
                    db "select did, due from cards where nid = 200 and ord = 2")
                   '(3 33)))))

(ert-deftest emacs-anki-elisp-note-test-two-cards-made-in-one-edit-share-a-position ()
  "With no new sibling to borrow from, one position is taken for the whole edit."
  (emacs-anki-elisp-note-test--with db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?, conf = ?"
                    (list (concat "{\"7\":{\"id\":7,\"name\":\"C\",\"type\":1,\"sortf\":0,"
                                  "\"flds\":[{\"name\":\"Text\",\"ord\":0}]}}")
                          "{\"nextPos\":40}"))
    (sqlite-execute (emacs-anki-elisp-db-handle db)
                    "update cards set type = 2, queue = 2, due = 500 where id = 100")
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update notes set flds = 'x' where id = 200")
    (emacs-anki-elisp-note-update db 200 :fields '(("Text" . "{{c1::a}} {{c2::b}} {{c3::c}}")))
    (should (equal (mapcar #'car (sqlite-select (emacs-anki-elisp-db-handle db)
                                                "select due from cards where nid = 200 \
and ord > 0 order by ord"))
                   '(40 40)))
    (should (= (alist-get 'nextPos (emacs-anki-elisp-db-config db)) 41))))

(ert-deftest emacs-anki-elisp-note-test-creating-uses-the-override-and-refuses-filtered-decks ()
  "Adding follows the same placement: a template override wins over the given
deck, and a filtered deck given is replaced by deck 1."
  (emacs-anki-elisp-note-test--creating db
    (sqlite-execute (emacs-anki-elisp-db-handle db) "update col set models = ?, decks = ?"
                    (list (emacs-anki-elisp-note-test--placement-models 3 nil)
                          (concat "{\"1\":{\"id\":1,\"name\":\"Default\",\"dyn\":0},"
                                  "\"2\":{\"id\":2,\"name\":\"JP::Core\",\"dyn\":0},"
                                  "\"3\":{\"id\":3,\"name\":\"JP\",\"dyn\":0},"
                                  "\"9\":{\"id\":9,\"name\":\"Filtered\",\"dyn\":1}}")))
    (let* ((made (emacs-anki-elisp-note-create
                  db :deck-id 2 :now 1000
                  :fields '(("Front" . "f") ("Back" . "b") ("Add Reverse" . "y")))))
      (should (equal (mapcar #'car (sqlite-select (emacs-anki-elisp-db-handle db)
                                                  "select did from cards where nid = ? \
order by ord" (list (plist-get made :note-id))))
                     '(2 3))))
    (let* ((made (emacs-anki-elisp-note-create db :deck-id 9 :now 1000
                                               :fields '(("Front" . "g")))))
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select did from cards where nid = ?"
                                          (list (plist-get made :note-id))))
                     1)))))

(ert-deftest emacs-anki-elisp-note-test-an-edit-that-changes-nothing-writes-nothing ()
  "Sending a note the values it already holds leaves it unsent and unmodified.

Measured by the third review: Anki keeps `mod' and `usn' as they were.  The
reading backends send the same reading position repeatedly, and stamping the
note each time queued an upload that changed nothing."
  (emacs-anki-elisp-note-test--with db
    (let ((before (emacs-anki-elisp-note-test--row
                   db "select mod, usn, flds, tags from notes where id = 200"))
          (col-mod (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select mod from col"))))
      (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "front")) :tags '("korean")
                                    :now 99999)
      (should (equal (emacs-anki-elisp-note-test--row
                      db "select mod, usn, flds, tags from notes where id = 200")
                     before))
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select mod from col"))
                     col-mod))
      ;; And a real change still writes.
      (emacs-anki-elisp-note-update db 200 :fields '(("Front" . "changed")) :now 99999)
      (should (equal (car (emacs-anki-elisp-note-test--row
                           db "select usn from notes where id = 200"))
                     -1)))))

(ert-deftest emacs-anki-elisp-note-test-tags-are-compared-as-given ()
  "An edit writes when the tags it sends differ from the stored ones as given.

Anki compares the raw list before tidying it: measured against Anki 26.08.1,
sending `(b a)', `(A b)' or `(a b a)' for a note tagged ` a b ' each marked it
unsent while storing ` a b ' again; `(a b)' wrote nothing."
  (dolist (case '((("b" "a") . -1) (("A" "b") . -1) (("a" "b" "a") . -1) (("a" "b") . 5)))
    (emacs-anki-elisp-note-test--with db
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update notes set tags = ' a b ' where id = 200")
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update col set tags = '{\"a\":0,\"b\":0,\"korean\":0}'")
      (emacs-anki-elisp-note-update db 200 :tags (car case) :now 99999)
      (should (equal (cons (car case)
                           (emacs-anki-elisp-note-test--row
                            db "select usn, tags from notes where id = 200"))
                     (list (car case) (cdr case) " a b "))))))

(provide 'emacs-anki-elisp-note-test)
;;; emacs-anki-elisp-note-test.el ends here
