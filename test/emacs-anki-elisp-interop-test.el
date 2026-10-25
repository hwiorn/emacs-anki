;;; emacs-anki-elisp-interop-test.el --- Letting Anki judge -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;;           docs/requirements/2026-09-14-note-creation.allium
;;           docs/requirements/2026-09-15-native-note-type-ensure.allium
;;
;; Every other test here compares this backend against what this project
;; believes Anki does.  This one asks Anki.
;;
;; Its database check is what notices a sort field computed the wrong way, a
;; checksum that matches nothing, and a card a note should have and does not
;; -- every way editing can go quietly wrong.  So the assertion is not that
;; the check passes, which it does even when it has repaired things silently:
;; it is that the values before the check and after it are the same, which
;; means there was nothing to repair.
;;
;; Needs the bundled Anki.  Set EMACS_ANKI_REQUIRE_INTEROP to make a missing
;; one fail rather than skip, so the review gate cannot pass by skipping.

;;; Code:

(require 'ert)
(defconst emacs-anki-elisp-interop-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-interop-test--root)))
(require 'emacs-anki)
(require 'emacs-anki-elisp)

(defun emacs-anki-elisp-interop-test--python ()
  "Return the bundled interpreter, or nil."
  (let ((path (expand-file-name "refs/anki-linux/python/bin/python3"
                                emacs-anki-elisp-interop-test--root)))
    (and (file-executable-p path) path)))

(defmacro emacs-anki-elisp-interop-test--with (&rest body)
  "Run BODY with the bundled Anki, or skip."
  (declare (indent 0))
  `(let ((python (emacs-anki-elisp-interop-test--python)))
     (if (getenv "EMACS_ANKI_REQUIRE_INTEROP")
         (should python)
       (skip-unless python))
     ,@body))

(defun emacs-anki-elisp-interop-test--run (script)
  "Run SCRIPT with the bundled Anki and return its output."
  (let* ((root emacs-anki-elisp-interop-test--root)
         (python (emacs-anki-elisp-interop-test--python))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (file (make-temp-file "emacs-anki-interop" nil ".py" script)))
    (unwind-protect
        (with-temp-buffer
          (let ((process-environment
                 (cons (concat "PYTHONPATH=" packages) process-environment)))
            (call-process python nil t nil file))
          (buffer-string))
      (delete-file file))))

(defun emacs-anki-elisp-interop-test--line (output key)
  "Return what OUTPUT printed after KEY, or nil.

The assertions compare this with `equal\=' rather than matching a regexp
against the whole output.  `case-fold-search\=' is t in batch Emacs, so a
regexp assertion accepted ` MARKED ' where it meant ` marked ' -- which is
precisely the difference one of these tests exists to catch, and it passed
under a mutation that broke it."
  (when (string-match (concat "^" (regexp-quote key) " \\(.*\\)$") output)
    (match-string 1 output)))

(ert-deftest emacs-anki-elisp-interop-test-anki-finds-nothing-to-repair ()
  "Anki opens a collection edited here and its check has nothing to fix.

Passing the check is not the claim -- it passes even when it has quietly
repaired a wrong sort field.  The claim is that what it reads before the
check is what it reads after, so nothing needed repairing."
  (emacs-anki-elisp-interop-test--with
    (let* ((dir (make-temp-file "emacs-anki-interop" t))
           (path (expand-file-name "collection.anki2" dir)))
      (unwind-protect
          (progn
            ;; Anki makes the collection, with a cloze note and a conditional
            ;; one -- the two shapes whose cards an edit can change.
            (emacs-anki-elisp-interop-test--run
             (format "
from anki.collection import Collection
col = Collection(%S)
deck = col.decks.id('interop')
cloze = col.models.by_name('Cloze')
n = col.new_note(cloze); n['Text'] = '{{c1::one}}'; col.add_note(n, deck)
opt = col.models.by_name('Basic (optional reversed card)')
m = col.new_note(opt); m['Front'] = 'f'; m['Back'] = 'b'; m['Add Reverse'] = ''
col.add_note(m, deck)
print(n.id, m.id)
col.close(downgrade=True)
" path))
            ;; This backend edits both.
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path path)
                   (emacs-anki-elisp--db nil)
                   (db (emacs-anki-elisp--db))
                   (notes (mapcar #'car
                                  (sqlite-select (emacs-anki-elisp-db-handle db)
                                                 "select id from notes order by id"))))
              (should (= (length notes) 2))
              ;; A new cloze deletion, so a card has to appear.
              (emacs-anki-elisp-dispatch
               "note_update"
               `((noteId . ,(nth 0 notes))
                 (fields . (("Text" . "{{c1::one}} and {{c2::<b>two</b>}}")))
                 (tags . ("edited"))))
              ;; And a conditional filled, so another has to.
              (emacs-anki-elisp-dispatch
               "note_update"
               `((noteId . ,(nth 1 notes))
                 (fields . (("Add Reverse" . "yes")
                            ("Front" . "<b>f</b> &amp; more")))))
              (emacs-anki-elisp-close))
            ;; Anki reads it, checks it, and reads it again.
            (let ((output (emacs-anki-elisp-interop-test--run
                           (format "
from anki.collection import Collection
col = Collection(%S)
def state():
    return (col.db.all('select id, sfld, csum from notes order by id'),
            col.db.all('select nid, ord from cards order by nid, ord'))
before = state()
col.fix_integrity()
after = state()
ords = {}
for nid, o in before[1]:
    ords.setdefault(nid, []).append(o)
print('CARDS', sorted(sorted(v) for v in ords.values()))
print('SAME', before == after)
" path))))
              ;; Both notes ended with the two cards their new contents
              ;; call for -- the cloze's second deletion and the conditional
              ;; that was filled in.
              (should (equal (emacs-anki-elisp-interop-test--line output "CARDS")
                             "[[0, 1], [0, 1]]"))
              (should (equal (emacs-anki-elisp-interop-test--line output "SAME")
                             "True"))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-interop-test-anki-accepts-a-notetype-sorting-elsewhere ()
  "Anki has nothing to repair on a note whose notetype sorts on its second field.

This is the shape that tells the sort field and the checksum apart.  Anki
derives `sfld\=' from the field the notetype sorts on and `csum\=' from the first
field whatever that is, so a notetype sorting on its first -- which is every
notetype in the differential corpus and in the test above -- agrees with the
wrong rule as readily as with the right one.

The tags are the second claim: they go in unsorted, duplicated, with a space
in one of them, with a nameless step in another, and with two given in a
capitalisation the collection does not use -- and Anki has to find them all
already in the form it would have written."
  (emacs-anki-elisp-interop-test--with
    (let* ((dir (make-temp-file "emacs-anki-interop" t))
           (path (expand-file-name "collection.anki2" dir)))
      (unwind-protect
          (progn
            (emacs-anki-elisp-interop-test--run
             (format "
from anki.collection import Collection
col = Collection(%S)
deck = col.decks.id('interop')
m = col.models.by_name('Basic')
m['sortf'] = 1
col.models.update_dict(m)
m = col.models.by_name('Basic')
n = col.new_note(m); n['Front'] = 'f'; n['Back'] = 'b'
# Tag it first, so `marked' and `jp::core' are in the collection's register
# with those spellings.  A tag the collection has never seen keeps whatever
# the caller wrote, so only a registered one can show the rule.
n.tags = ['marked', 'jp::core']
col.add_note(n, deck)
# A second note holds `jp' on its own, so `jp' is a registered tag *and* an
# ancestor of a tag the backend is about to write.  It has to stay in use:
# a registered tag no note wears is cleared by the database check before the
# comparison, and the difference this case exists to show disappears with it.
k = col.new_note(m); k['Front'] = 'keeper'; k['Back'] = 'k'
k.tags = ['jp']
col.add_note(k, deck)
col.close(downgrade=True)
" path))
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path path)
                   (emacs-anki-elisp--db nil)
                   (db (emacs-anki-elisp--db))
                   (note (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                              "select id from notes"))))
              (emacs-anki-elisp-dispatch
               "note_update"
               `((noteId . ,note)
                 (fields . (("Front" . "<b>AAA</b> &amp; more")
                            ("Back" . "<i>BBB</i>")))
                 ;; `MARKED' and `JP::Core' are the registered tags in
                 ;; other capitalisations; Anki stores the registered
                 ;; spelling, and a second spelling reaching the register
                 ;; would reach the server as a separate tag.
                 ;; `MARKED' and `JP::Core' are registered tags in other
                 ;; capitalisations.  `JP::Other' is the one that separates a
                 ;; whole-tag match from an ancestor match: `jp' is
                 ;; registered, `jp::Other' is not, and only the ancestor
                 ;; rule lends the lower-case `jp'.
                 (tags . ("zebra" "apple" "Apple" "two words"
                          "MARKED" "JP::Core" "JP::Other" "::hole"))))
              (emacs-anki-elisp-close))
            (let ((output (emacs-anki-elisp-interop-test--run
                           (format "
from anki.collection import Collection
col = Collection(%S)
def state():
    return col.db.all('select id, sfld, csum, tags from notes order by id')
def register():
    return sorted(r[0] for r in col.db.all('select tag from tags'))
before = state()
col.fix_integrity()
after = state()
print('TAGS', repr(before[0][3]))
print('REGISTER', repr(register()))
print('SFLD', repr(before[0][1]))
print('SAME', before == after)
" path))))
              ;; Sorted, de-duplicated ignoring case, and the one holding a
              ;; space split into two -- all of it the way Anki writes it.
              (should (equal (emacs-anki-elisp-interop-test--line output "TAGS")
                             (concat "' apple blank::hole jp::core jp::Other"
                                     " marked two words zebra '")))
              ;; And no second spelling of an existing tag was registered --
              ;; the register is what the upload sends, so a duplicate here
              ;; reaches the server as a tag of its own.
              (should (equal (emacs-anki-elisp-interop-test--line output "REGISTER")
                             (concat "['apple', 'blank::hole', 'jp', 'jp::Other',"
                                     " 'jp::core', 'marked', 'two', 'words', 'zebra']")))
              ;; Filed under the second field, because that is the one it sorts on.
              (should (equal (emacs-anki-elisp-interop-test--line output "SFLD")
                             "'BBB'"))
              ;; And the check found nothing to put right, including the
              ;; checksum it would have taken off the first field.
              (should (equal (emacs-anki-elisp-interop-test--line output "SAME")
                             "True"))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-interop-test-anki-accepts-notes-made-and-removed-here ()
  "Anki has nothing to repair in a collection this backend added to and removed from.

Made here: a cloze note with two deletions, a conditional note that earns
its second card, one that earns no card at all -- the case where adding
differs from editing -- and a note in a deck that did not exist, under a
notetype sorting on its second field.  Removed here: a note Anki made.
Anki then reads the notes, cards and decks, runs its check, and reads them
again; they must match, and the removal must have left the graves Anki
would have left."
  (emacs-anki-elisp-interop-test--with
    (let* ((dir (make-temp-file "emacs-anki-interop" t))
           (path (expand-file-name "collection.anki2" dir)))
      (unwind-protect
          (progn
            (emacs-anki-elisp-interop-test--run
             (format "
from anki.collection import Collection
col = Collection(%S)
deck = col.decks.id('interop')
m = col.models.by_name('Basic')
m['sortf'] = 1
col.models.update_dict(m)
gone = col.new_note(col.models.by_name('Basic')); gone['Front'] = 'gone'; gone['Back'] = 'x'
col.add_note(gone, deck)
col.close(downgrade=True)
" path))
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path path)
                   (emacs-anki-elisp--db nil)
                   (db (emacs-anki-elisp--db))
                   (gone (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                              "select id from notes"))))
              (emacs-anki-elisp-dispatch
               "note_create" '((deck . "interop") (noteType . "Cloze")
                               (fields . (("Text" . "{{c1::one}} {{c2::<b>two</b>}}")))
                               (tags . ("made" "Made" "two words"))))
              (emacs-anki-elisp-dispatch
               "note_create" '((deck . "interop")
                               (noteType . "Basic (optional reversed card)")
                               (fields . ((Front . "f") (Back . "b") (Add\ Reverse . "y")))))
              (emacs-anki-elisp-dispatch
               "note_create" '((deck . "interop")
                               (noteType . "Basic (optional reversed card)")
                               (fields . (("Back" . "no front")))))
              (emacs-anki-elisp-dispatch
               "note_create" '((deck . " Created :: Child ") (noteType . "Basic")
                               (fields . (("Front" . "<b>AAA</b>") ("Back" . "<i>BBB</i>")))))
              (emacs-anki-elisp-dispatch "notes_delete" `((noteIds . [,gone])))
              (emacs-anki-elisp-close))
            (let ((output (emacs-anki-elisp-interop-test--run
                           (format "
from anki.collection import Collection
col = Collection(%S)
def state():
    return (col.db.all('select id, guid, mid, sfld, csum, tags, flds from notes order by id'),
            col.db.all('select id, nid, did, ord, type, queue, due from cards order by id'),
            sorted((d.name, d.id) for d in col.decks.all_names_and_ids()))
before = state()
graves = sorted(col.db.all('select type from graves'))
col.fix_integrity()
after = state()
ords = {}
for _id, nid, did, o, *_ in before[1]:
    ords.setdefault(nid, []).append(o)
print('CARDS', sorted(sorted(v) for v in ords.values()))
print('DECKS', [n for n, _ in before[2]])
print('SFLD', repr(before[0][-1][3]))
print('TAGS', repr(before[0][0][5]))
print('GRAVES', [g[0] for g in graves])
print('DUES', sorted(set(r[6] for r in before[1])))
print('SAME', before == after)
" path))))
              ;; Cloze two cards; conditional two; no-card note given card 0;
              ;; the Basic note in the new deck one.
              (should (equal (emacs-anki-elisp-interop-test--line output "CARDS")
                             "[[0], [0], [0, 1], [0, 1]]"))
              (should (equal (emacs-anki-elisp-interop-test--line output "DECKS")
                             "['Created', 'Created::Child', 'Default', 'interop']"))
              (should (equal (emacs-anki-elisp-interop-test--line output "SFLD")
                             "'BBB'"))
              (should (equal (emacs-anki-elisp-interop-test--line output "TAGS")
                             "' made two words '"))
              (should (equal (emacs-anki-elisp-interop-test--line output "GRAVES")
                             "[0, 1]"))
              ;; One position per note, in the order they were made.  The
              ;; note Anki made first took position 1, and removing it does
              ;; not hand the position back.
              (should (equal (emacs-anki-elisp-interop-test--line output "DUES")
                             "[2, 3, 4, 5]"))
              (should (equal (emacs-anki-elisp-interop-test--line output "SAME")
                             "True"))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-interop-test-anki-accepts-note-types-made-here ()
  "Anki opens note types this backend created and updated, and repairs nothing.

Made here: a standard note type whose second card is conditional, and a cloze
note type, each created by `note_type_ensure' and given notes through
`note_create' with a spec; then the standard one's template text and css are
updated.  Anki reads the note types, runs its check, and regenerates cards for
every note -- it must find the fields and templates asked for, the updated
text, nothing to repair and no card missing.  The schema stays unchanged, so
no full sync is demanded."
  (emacs-anki-elisp-interop-test--with
    (let* ((dir (make-temp-file "emacs-anki-interop" t))
           (path (expand-file-name "collection.anki2" dir))
           (standard '((name . "Interop Pair")
                       (fields . ["Word" "Meaning" "Extra"])
                       (templates . [((name . "Recall")
                                      (qfmt . "{{Word}}")
                                      (afmt . "{{FrontSide}}<hr id=answer>{{Meaning}}"))
                                     ((name . "Reverse")
                                      (qfmt . "{{#Extra}}{{Meaning}}{{/Extra}}")
                                      (afmt . "{{FrontSide}}<hr id=answer>{{Word}}"))])
                       (css . ".a {}")))
           (cloze '((name . "Interop Cloze") (type . "cloze")
                    (fields . ["Text" "Note"])
                    (templates . [((name . "Cloze")
                                   (qfmt . "{{cloze:Text}}")
                                   (afmt . "{{cloze:Text}}<br>{{Note}}"))]))))
      (unwind-protect
          (let ((scm (emacs-anki-elisp-interop-test--line
                      (emacs-anki-elisp-interop-test--run
                       (format "
from anki.collection import Collection
col = Collection(%S)
col.decks.id('interop')
col.close(downgrade=True)
col = Collection(%S)
print('SCM', col.db.scalar('select scm from col'))
col.close(downgrade=True)
" path path))
                      "SCM")))
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path path)
                   (emacs-anki-elisp--db nil))
              (emacs-anki-elisp--db)
              (emacs-anki-elisp-dispatch "note_type_ensure" `((spec . ,standard)))
              (emacs-anki-elisp-dispatch
               "note_create" `((deck . "interop") (noteTypeSpec . ,standard)
                               (fields . (("Word" . "w1") ("Meaning" . "m1") ("Extra" . "x")))))
              (emacs-anki-elisp-dispatch
               "note_create" `((deck . "interop") (noteTypeSpec . ,standard)
                               (fields . (("Word" . "w2") ("Meaning" . "m2")))))
              (emacs-anki-elisp-dispatch
               "note_create" `((deck . "interop") (noteTypeSpec . ,cloze)
                               (fields . (("Text" . "{{c1::a}} {{c3::b}}")))))
              (emacs-anki-elisp-dispatch
               "note_type_ensure"
               `((spec . ,(append '((css . ".a { color: red }"))
                                  (seq-remove (lambda (e) (eq (car e) 'css)) standard)))
                 (updateTemplates . t) (updateCss . t)))
              (emacs-anki-elisp-close))
            (let ((output (emacs-anki-elisp-interop-test--run
                           (format "
from anki.collection import Collection
col = Collection(%S)
def state():
    return (col.db.all('select id, guid, mid, sfld, csum, tags, flds from notes order by id'),
            col.db.all('select id, nid, did, ord, type, queue, due from cards order by id'),
            [(m.id, m.name) for m in col.models.all_names_and_ids()])
before = state()
for name in ('Interop Pair', 'Interop Cloze'):
    m = col.models.by_name(name)
    print('MODEL', name, m['type'], [f['name'] for f in m['flds']],
          [t['name'] for t in m['tmpls']])
print('CSS', repr(col.models.by_name('Interop Pair')['css']))
problems = col.fix_integrity()
col.after_note_updates([n[0] for n in before[0]], mark_modified=False, generate_cards=True)
after = state()
ords = {}
for _id, nid, did, o, *_ in after[1]:
    ords.setdefault(nid, []).append(o)
print('CARDS', sorted(sorted(v) for v in ords.values()))
print('SAME', before == after)
print('SCM', col.db.scalar('select scm from col'))
" path))))
              (should (equal (emacs-anki-elisp-interop-test--line output "MODEL Interop Pair")
                             "0 ['Word', 'Meaning', 'Extra'] ['Recall', 'Reverse']"))
              (should (equal (emacs-anki-elisp-interop-test--line output "MODEL Interop Cloze")
                             "1 ['Text', 'Note'] ['Cloze']"))
              (should (equal (emacs-anki-elisp-interop-test--line output "CSS")
                             "'.a { color: red }'"))
              ;; w1 earns both cards, w2 only Recall, the cloze note c1 and c3.
              (should (equal (emacs-anki-elisp-interop-test--line output "CARDS")
                             "[[0], [0, 1], [0, 2]]"))
              (should (equal (emacs-anki-elisp-interop-test--line output "SAME")
                             "True"))
              (should scm)
              (should (equal (emacs-anki-elisp-interop-test--line output "SCM") scm))))
        (delete-directory dir t)))))

(defconst emacs-anki-elisp-interop-test--tag-removals
  '(("parent") ("PARENT") ("parent::child") ("par*") ("par") ("a") ("a::b") ("*::child")
    ("x_y") ("x\\_y") ("a*b") ("parent" "child") ("Parent::Other") ("unï")
    ("UNÏCODE") ("parent::") ("::child") ("zzz") ("a::b::c") ("*"))
  "The tag arguments of `note_tags_remove', each tried on a note holding every tag.")

(ert-deftest emacs-anki-elisp-interop-test-anki-removes-the-same-tags ()
  "Removing a tag removes what Anki's `bulk_remove' removes, subtree included.
Each case is a note holding the same dozen tags, one removal is made on it in a
copy by Anki and in another here, and the tags left and the notes counted as
changed are compared.  Measured: a tag takes its descendants with it (`parent'
removes `parent::child' and `Parent::Other'), the match ignores case, and `*',
`_' and a backslash are the characters they are, not patterns."
  (emacs-anki-elisp-interop-test--with
    (let* ((dir (make-temp-file "emacs-anki-interop" t))
           (anki-copy (expand-file-name "anki.anki2" dir))
           (here-copy (expand-file-name "here.anki2" dir))
           (cases-file (expand-file-name "cases.json" dir))
           (cases emacs-anki-elisp-interop-test--tag-removals))
      (unwind-protect
          (progn
            (let ((coding-system-for-write 'utf-8))
              (write-region (json-serialize (vconcat (mapcar #'vconcat cases)))
                            nil cases-file nil 'silent))
            (emacs-anki-elisp-interop-test--run
             (format "
import json
from anki.collection import Collection
col = Collection(%S)
tags = ['parent', 'parent::child', 'Parent::Other', 'parentX', 'child', 'par', 'a::b::c',
        'x_y', 'xzy', 'a*b', 'Un\\u00efcode', 'a::b']
basic = col.models.by_name('Basic')
deck = col.decks.id('Default')
for i in range(len(json.load(open(%S, encoding='utf-8')))):
    n = col.new_note(basic); n['Front'] = f'n{i}'; n.tags = list(tags); col.add_note(n, deck)
col.close(downgrade=True)
" anki-copy cases-file))
            (copy-file anki-copy here-copy)
            (let ((counts (json-parse-string
                           (emacs-anki-elisp-interop-test--line
                            (emacs-anki-elisp-interop-test--run
                             (format "
import json
from anki.collection import Collection
col = Collection(%S)
ids = col.db.list('select id from notes order by id')
cases = json.load(open(%S, encoding='utf-8'))
counts = [col.tags.bulk_remove([nid], ' '.join(case)).count for nid, case in zip(ids, cases)]
col.close(downgrade=True)
print('COUNTS', json.dumps(counts))
" anki-copy cases-file))
                            "COUNTS")
                           :array-type 'list))
                  (here-counts nil))
              (let* ((emacs-anki-backend 'emacs-anki)
                     (emacs-anki-collection-path here-copy)
                     (emacs-anki-elisp--db nil)
                     (ids (mapcar #'car (sqlite-select
                                         (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                         "select id from notes order by id"))))
                (cl-mapc (lambda (id case)
                           (push (alist-get 'count
                                            (emacs-anki-elisp-dispatch
                                             "note_tags_remove"
                                             `((noteIds . (,id)) (tags . ,case))))
                                 here-counts))
                         ids cases)
                (emacs-anki-elisp-close))
              (cl-flet ((tags-left (path)
                          (let ((handle (sqlite-open path)))
                            (unwind-protect
                                (mapcar (lambda (row) (split-string (car row) " " t))
                                        (sqlite-select handle "select tags from notes order by id"))
                              (sqlite-close handle)))))
                (cl-mapc (lambda (case anki here)
                           (should (equal (list case here) (list case anki))))
                         cases (tags-left anki-copy) (tags-left here-copy)))
              (should (equal (nreverse here-counts) counts))
              ;; Not vacuous: some removals took tags off and some took none.
              (should (cl-some #'cl-plusp counts))
              (should (memql 0 counts))))
        (delete-directory dir t)))))

(provide 'emacs-anki-elisp-interop-test)
;;; emacs-anki-elisp-interop-test.el ends here
