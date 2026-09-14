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

(provide 'emacs-anki-elisp-note-test)
;;; emacs-anki-elisp-note-test.el ends here
