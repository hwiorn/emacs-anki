;;; emacs-anki-note-type-specs-test.el --- Every spec builder against the pure backend -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; The Elisp spec builders write `fields' and `templates' as lists; a JSON
;; array decodes to a vector.  The pure backend takes the spec as it is, so
;; it has to read both, or a list of templates is taken for no templates and
;; the note type comes out with the default Front/Back card.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (dolist (dir '("lisp" "lisp/vendor" "test"))
    (add-to-list 'load-path (expand-file-name dir root))))
(require 'emacs-anki-elisp-notetype)
(require 'emacs-anki-elisp-fixture)
(require 'emacs-anki)
(require 'emacs-anki-palace)
(require 'emacs-anki-ovcloze)
(require 'emacs-anki-mchoice)
(require 'emacs-anki-lpcg)
(require 'emacs-anki-cloze-overlapper)
(require 'emacs-anki-image-occlusion)
(require 'emacs-anki-ir)

(defun emacs-anki-note-type-specs-test--rows (value)
  "Return VALUE, a list or a vector, as a list."
  (append value nil))

(defun emacs-anki-note-type-specs-test--ensure-and-read (spec)
  "Ensure SPEC on a fixture collection; return the stored note type alist."
  (let* ((path (emacs-anki-elisp-fixture-make 11 "{\"curModel\":7}"))
         (db (emacs-anki-elisp-db-open path)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-notetype-ensure db spec :now 1000)
          (cdr (seq-find (lambda (entry)
                           (equal (alist-get 'name (cdr entry)) (alist-get 'name spec)))
                         (emacs-anki-elisp-db--col-json db "models"))))
      (emacs-anki-elisp-db-close db)
      (when (file-exists-p path) (delete-file path)))))

(defun emacs-anki-note-type-specs-test--shape (spec)
  "Return the field names and template rows stored for SPEC, ids left out."
  (let ((model (emacs-anki-note-type-specs-test--ensure-and-read spec)))
    (list (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
          (mapcar (lambda (tm) (list (alist-get 'name tm) (alist-get 'qfmt tm)
                                     (alist-get 'afmt tm)))
                  (alist-get 'tmpls model)))))

(defun emacs-anki-note-type-specs-test--check (spec)
  "Assert the note type stored for SPEC has the fields and templates SPEC declares."
  (let ((model (emacs-anki-note-type-specs-test--ensure-and-read spec)))
    (should model)
    (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                   (emacs-anki-note-type-specs-test--rows (alist-get 'fields spec))))
    (let ((declared (emacs-anki-note-type-specs-test--rows (alist-get 'templates spec))))
      (should (equal (mapcar (lambda (tm) (list (alist-get 'name tm) (alist-get 'qfmt tm)
                                                (alist-get 'afmt tm)))
                             (alist-get 'tmpls model))
                     (mapcar (lambda (row) (list (alist-get 'name row) (alist-get 'qfmt row)
                                                 (alist-get 'afmt row)))
                             declared))))
    (should (equal (alist-get 'css model) (alist-get 'css spec)))))

(ert-deftest emacs-anki-note-type-specs-test-palace-keeps-its-own-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-palace-note-type-spec)))

(ert-deftest emacs-anki-note-type-specs-test-ovcloze-is-accepted-with-its-own-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-ovcloze-note-type-spec)))

(ert-deftest emacs-anki-note-type-specs-test-mchoice-keeps-its-own-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-mchoice-note-type-spec)))

(ert-deftest emacs-anki-note-type-specs-test-lpcg-keeps-its-own-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-lpcg-note-type-spec)))

(ert-deftest emacs-anki-note-type-specs-test-overlapper-keeps-its-own-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-cloze-overlapper-note-type-spec)))

(ert-deftest emacs-anki-note-type-specs-test-image-occlusion-enhanced-keeps-its-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-io-note-type-spec 'ioe)))

(ert-deftest emacs-anki-note-type-specs-test-ir-meta-keeps-its-template ()
  (emacs-anki-note-type-specs-test--check (emacs-anki-ir--meta-model-spec)))

(ert-deftest emacs-anki-note-type-specs-test-a-vector-spec-reads-as-a-list-spec ()
  "The JSON-decoded shape (vectors) and the Elisp shape (lists) are one spec."
  (let* ((list-spec (emacs-anki-palace-note-type-spec))
         (vector-spec `((name . ,(alist-get 'name list-spec))
                        (type . "basic")
                        (fields . ,(vconcat (alist-get 'fields list-spec)))
                        (templates . ,(vconcat (alist-get 'templates list-spec)))
                        (css . ,(alist-get 'css list-spec)))))
    (should (equal (emacs-anki-note-type-specs-test--shape vector-spec)
                   (emacs-anki-note-type-specs-test--shape list-spec)))))

(ert-deftest emacs-anki-note-type-specs-test-an-object-for-templates-is-still-ignored ()
  "A JSON object (an alist of key/value conses) is not a list of templates."
  (let ((model (emacs-anki-note-type-specs-test--ensure-and-read
                '((name . "Objecty") (fields . ("Front" "Back"))
                  (templates . ((name . "Odd") (qfmt . "{{Front}}") (afmt . "{{Back}}")))))))
    (should (equal (mapcar (lambda (tm) (alist-get 'name tm)) (alist-get 'tmpls model))
                   '("Card 1")))))

(provide 'emacs-anki-note-type-specs-test)
;;; emacs-anki-note-type-specs-test.el ends here
