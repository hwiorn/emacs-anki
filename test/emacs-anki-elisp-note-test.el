;;; emacs-anki-elisp-note-test.el --- Writing a note -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md

;;; Code:

(require 'ert)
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

(provide 'emacs-anki-elisp-note-test)
;;; emacs-anki-elisp-note-test.el ends here
