;;; emacs-anki-elisp-render-test.el --- Rendering a card -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;; Spec:     docs/research/2026-09-14-card-template-rendering.md
;;
;; Every expected string here was printed by Anki 26.8.1 rendering the same
;; template over the same fields.  Where a test says "measured", the value is
;; a transcript, not a preference.

;;; Code:

(require 'ert)
(defconst emacs-anki-elisp-render-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-render-test--root)))
(require 'emacs-anki-elisp-render)

(defconst emacs-anki-elisp-render-test--basic-css
  ".card {\n    font-family: arial;\n}\n")

(ert-deftest emacs-anki-elisp-render-test-a-field-becomes-its-content ()
  "A field reference is replaced by the field, HTML and all.

Anki does not escape it: `Q<b>bold</b>' came back as `Q<b>bold</b>'."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{Front}}"
              :answer-template "{{Back}}"
              :fields '(("Front" . "Q<b>bold</b>") ("Back" . "A")))))
    (should (equal (plist-get out :question) "Q<b>bold</b>"))
    (should (equal (plist-get out :answer) "A"))))

(ert-deftest emacs-anki-elisp-render-test-the-style-leads-each-side-once ()
  "The notetype CSS is part of the rendered string, once per side."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{Front}}"
              :answer-template "{{FrontSide}}\n\n<hr id=answer>\n\n{{Back}}"
              :fields '(("Front" . "Q") ("Back" . "A"))
              :css emacs-anki-elisp-render-test--basic-css)))
    ;; Measured: <style>…</style>Q\n\n<hr id=answer>\n\nA
    (should (equal (plist-get out :question)
                   (concat "<style>" emacs-anki-elisp-render-test--basic-css
                           "</style>Q")))
    (should (equal (plist-get out :answer)
                   (concat "<style>" emacs-anki-elisp-render-test--basic-css
                           "</style>Q\n\n<hr id=answer>\n\nA")))))

(ert-deftest emacs-anki-elisp-render-test-frontside-carries-no-style ()
  "`FrontSide' expands to the question body, not the styled question.

Prepending the style twice is the mistake this rules out."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{Front}}"
              :answer-template "{{FrontSide}}|{{Back}}"
              :fields '(("Front" . "Q") ("Back" . "A"))
              :css ".card {}")))
    (should (equal (plist-get out :answer) "<style>.card {}</style>Q|A"))))

(ert-deftest emacs-anki-elisp-render-test-a-typed-answer-stays-a-marker ()
  "`type:' is not rendered.  Anki leaves `[[type:Back]]' for the frontend."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{Front}}\n\n{{type:Back}}"
              :answer-template "{{Front}}\n\n{{type:Back}}"
              :fields '(("Front" . "capital of France") ("Back" . "Paris")))))
    (should (equal (plist-get out :question) "capital of France\n\n[[type:Back]]"))
    (should (equal (plist-get out :answer) "capital of France\n\n[[type:Back]]"))))

(ert-deftest emacs-anki-elisp-render-test-an-empty-conditional-drops-its-block ()
  "`{{#Field}}…{{/Field}}' keeps its block only when the field has content."
  (let ((empty (emacs-anki-elisp-render
                :question-template "{{#Add Reverse}}{{Back}}{{/Add Reverse}}"
                :answer-template "x"
                :fields '(("Back" . "b") ("Add Reverse" . ""))))
        (filled (emacs-anki-elisp-render
                 :question-template "{{#Add Reverse}}{{Back}}{{/Add Reverse}}"
                 :answer-template "x"
                 :fields '(("Back" . "b") ("Add Reverse" . "y")))))
    (should (equal (plist-get empty :question) ""))
    (should (equal (plist-get filled :question) "b"))))

(ert-deftest emacs-anki-elisp-render-test-a-negated-conditional-is-the-other-way ()
  "`{{^Field}}…{{/Field}}' keeps its block only when the field is empty."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{^Extra}}nothing here{{/Extra}}"
              :answer-template "x"
              :fields '(("Extra" . "")))))
    (should (equal (plist-get out :question) "nothing here"))))

(ert-deftest emacs-anki-elisp-render-test-markup-alone-is-not-content ()
  "A field holding only markup keeps a conditional shut; an entity does not.

Measured from Anki 26.8.1, which applies one rule to conditionals and to card
generation alike: an empty string, a space, `<br>\=' and `<div></div>\=' are
empty, and `&nbsp;\=' is not.

This file previously asserted the opposite for `&nbsp;\=', from an assumption
that it was whitespace a user had left behind.  It is text, Anki treats it as
text, and the test agreeing with the code was the only thing making the
disagreement invisible."
  (dolist (case '(("" . "") (" " . "") ("<br>" . "")
                  ("<div></div>" . "") ("&nbsp;" . "shown") ("y" . "shown")))
    (let ((out (emacs-anki-elisp-render
                :question-template "{{#Extra}}shown{{/Extra}}"
                :answer-template "x"
                :fields (list (cons "Extra" (car case))))))
      (should (equal (plist-get out :question) (cdr case))))))

(ert-deftest emacs-anki-elisp-render-test-cloze-hides-its-own-ordinal ()
  "On the question the card's ordinal is hidden and the others are shown."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{cloze:Text}}"
              :answer-template "{{cloze:Text}}"
              :fields '(("Text" . "The {{c1::mitochondrion}} is the \
{{c2::powerhouse}} of the cell"))
              :cloze-ordinal 1)))
    ;; Measured, Anki 26.8.1.
    (should (equal (plist-get out :question)
                   "The <span class=\"cloze\" data-cloze=\"mitochondrion\" \
data-ordinal=\"1\">[...]</span> is the <span class=\"cloze-inactive\" \
data-ordinal=\"2\">powerhouse</span> of the cell"))
    (should (equal (plist-get out :answer)
                   "The <span class=\"cloze\" data-ordinal=\"1\">mitochondrion\
</span> is the <span class=\"cloze-inactive\" data-ordinal=\"2\">powerhouse\
</span> of the cell"))))

(ert-deftest emacs-anki-elisp-render-test-a-cloze-hint-replaces-the-ellipsis ()
  "`{{c1::Paris::city}}' shows `[city]' where an unhinted cloze shows `[...]'."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{cloze:Text}}"
              :answer-template "{{cloze:Text}}"
              :fields '(("Text" . "Capital is {{c1::Paris::city}}"))
              :cloze-ordinal 1)))
    (should (equal (plist-get out :question)
                   "Capital is <span class=\"cloze\" data-cloze=\"Paris\" \
data-ordinal=\"1\">[city]</span>"))))

(ert-deftest emacs-anki-elisp-render-test-one-ordinal-activates-everywhere ()
  "Two clozes sharing an ordinal are both active on that one card."
  (let ((out (emacs-anki-elisp-render
              :question-template "{{cloze:Text}}"
              :answer-template "{{cloze:Text}}"
              :fields '(("Text" . "{{c1::Paris}} and {{c1::France}} and \
{{c2::67M}}"))
              :cloze-ordinal 1)))
    (should (string-match-p "data-cloze=\"Paris\"" (plist-get out :question)))
    (should (string-match-p "data-cloze=\"France\"" (plist-get out :question)))
    (should (string-match-p "cloze-inactive\" data-ordinal=\"2\">67M"
                            (plist-get out :question)))))

(ert-deftest emacs-anki-elisp-render-test-an-unknown-filter-is-named ()
  "A template using a construct this backend does not implement says so.

Rendering it as an empty string would show the user a card with a hole in it
and no way to tell that something was dropped."
  (let ((err (should-error
              (emacs-anki-elisp-render
               :question-template "{{furigana:Reading}}"
               :answer-template "x"
               :fields '(("Reading" . "日本[にほん]")))
              :type 'emacs-anki-elisp-render-unsupported)))
    (should (string-match-p "furigana" (format "%S" err)))))

(ert-deftest emacs-anki-elisp-render-test-a-missing-field-is-named ()
  "A template naming a field the note does not have says which one.

Anki reports this rather than rendering nothing, and a silently blank card is
indistinguishable from a card whose field is genuinely empty."
  (should-error (emacs-anki-elisp-render
                 :question-template "{{Nonexistent}}"
                 :answer-template "x"
                 :fields '(("Front" . "f")))
                :type 'emacs-anki-elisp-render-unsupported))

(ert-deftest emacs-anki-elisp-render-test-a-cloze-card-with-no-deletion-is-named ()
  "A cloze template whose ordinal has no deletion refuses rather than renders.

Anki generates this card anyway -- a cloze note with no markers still gets
one, so the note cannot become unreachable -- and shows an error in place of
the card.  Rendering the field instead would put the whole text on the
question side, which is the answer shown as the question."
  (should-error (emacs-anki-elisp-render
                 :question-template "{{cloze:Text}}"
                 :answer-template "{{cloze:Text}}"
                 :fields '(("Text" . "no markers at all"))
                 :cloze-ordinal 1)
                :type 'emacs-anki-elisp-render-no-cloze))

(provide 'emacs-anki-elisp-render-test)
;;; emacs-anki-elisp-render-test.el ends here
