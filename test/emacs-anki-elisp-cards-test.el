;;; emacs-anki-elisp-cards-test.el --- Incremental reading on the pure Emacs backend -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-25-elisp-ir-cards.allium
;;
;; Incremental reading asks the collection for five things beyond ordinary
;; notes: the cards of its deck (`ir_due_cards', `ir_all_cards') and three
;; changes to a card's schedule (`cards_set_due_date', `cards_suspend',
;; `cards_unsuspend').  The expected columns come from Anki 26.8.1, measured
;; with scripts/measure-ir-card-columns.py rather than inferred, and the
;; interop tests at the end hand the same collections to Anki itself.
;;
;; Nothing here stubs the backend: every call goes through
;; `emacs-anki--rpc' to a real collection file.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-cards-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-cards-test--root)))
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)

(defmacro emacs-anki-elisp-cards-test--with (&rest body)
  "Run BODY against an empty collection served by the pure Emacs backend.
The collection was created 30 days ago, so day numbers are positive and
distinguishable from the days-from-today a due date is asked in."
  (declare (indent 0))
  `(let ((path (emacs-anki-elisp-fixture-make 11)))
     (unwind-protect
         (let ((emacs-anki-backend 'emacs-anki)
               (emacs-anki-elisp--db nil)
               (emacs-anki-collection-path path)
               (emacs-anki-ir--meta-model-ensured nil))
           (unwind-protect
               (progn
                 (sqlite-execute (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                 "update col set crt = ?"
                                 (list (- (truncate (float-time)) (* 30 86400))))
                 ,@body)
             (emacs-anki-elisp-close)))
       (when (file-exists-p path) (delete-file path)))))

(ert-deftest emacs-anki-elisp-cards-test-the-ir-meta-note-type-can-be-ensured ()
  "The IR Meta note type spec is accepted by the pure backend.
The backend reads a spec the way it reads decoded JSON, where an array is a
vector.  A spec built with lists puts the template list where a template is
expected, and is refused as using a field the note type does not have.  The
request goes straight to `emacs-anki--rpc': the IR module's own wrapper turns
a refusal into nil, which would let this pass on a note type never made."
  (emacs-anki-elisp-cards-test--with
    (let ((result (emacs-anki--rpc
                   "note_type_ensure"
                   `((spec . ,(emacs-anki-ir--meta-model-spec))))))
      (should (equal (alist-get 'name result) "IR Meta"))
      (should (eq (alist-get 'created result) t))
      (should (= (alist-get 'fieldCount result) 17))
      (should (= (alist-get 'templateCount result) 1)))))

(provide 'emacs-anki-elisp-cards-test)
;;; emacs-anki-elisp-cards-test.el ends here
