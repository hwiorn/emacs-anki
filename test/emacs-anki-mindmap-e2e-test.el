;;; emacs-anki-mindmap-e2e-test.el --- Mindmap over a real collection -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; The mindmap tests stub `emacs-anki--rpc' with rows in the shape the
;; backends are documented to return.  This one does not: it builds a
;; collection with the bundled Anki Python, points the pure-Elisp backend
;; at it and builds the tree from the rows `browser_search' and `notes_info'
;; really answer.  The collection varies what a stub tends to hold fixed:
;; notes with several cards, deck names with a space and an underscore, a
;; sub-deck, a title with a line break and one longer than the title cap.
;;
;; Skipped unless the bundled Anki exists; with EMACS_ANKI_REQUIRE_INTEROP
;; set a missing interpreter is a failure (same gate as
;; test/emacs-anki-lwt-e2e-test.el):
;;
;;   EMACS_ANKI_REQUIRE_INTEROP=1 emacs -Q --batch \
;;       -L lisp -L lisp/vendor -L test -l ert \
;;       -l test/emacs-anki-mindmap-e2e-test.el \
;;       -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-mindmap)

(defconst emacs-anki-mindmap-e2e-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name (buffer-file-name))))))

(defun emacs-anki-mindmap-e2e-test--python ()
  "Return the bundled Anki Python interpreter, or nil when missing."
  (let ((path (expand-file-name "refs/anki-linux/python/bin/python3"
                                emacs-anki-mindmap-e2e-test--root)))
    (and (file-executable-p path) path)))

(defun emacs-anki-mindmap-e2e-test--build-collection (path)
  "Create the sample collection at PATH with the bundled Anki Python."
  (let* ((python (emacs-anki-mindmap-e2e-test--python))
         (packages (expand-file-name "refs/anki-linux/app_packages"
                                     emacs-anki-mindmap-e2e-test--root))
         (script (make-temp-file "emacs-anki-mindmap-e2e" nil ".py"
                                 (format "
from anki.collection import Collection
col = Collection(%S)

def add(model_name, deck_name, **fields):
    note = col.new_note(col.models.by_name(model_name))
    for key, value in fields.items():
        note[key] = value
    col.add_note(note, col.decks.id(deck_name))

add('Basic', 'Spanish', Front='hola', Back='hello')
add('Basic (and reversed card)', 'Spanish', Front='gato', Back='cat')
add('Cloze', 'Spanish',
    Text='el {{c1::mundo}} es muy {{c2::grande}} y necesita mas palabras para describirlo bien',
    **{'Back Extra': ''})
add('Basic', 'Mi_Deck 1', Front='line one\\nline two', Back='x')
add('Basic', 'Mi_Deck 1::Sub', Front='in the sub-deck', Back='y')
add('Basic', 'Japanese', Front='konnichiwa', Back='hi')
col.close(downgrade=True)
" path))))
    (unwind-protect
        (with-temp-buffer
          (let ((process-environment
                 (cons (concat "PYTHONPATH=" packages) process-environment)))
            (unless (eql 0 (call-process python nil t nil script))
              (ert-fail (format "building the collection failed:\n%s"
                                (buffer-string))))))
      (delete-file script))))

(defmacro emacs-anki-mindmap-e2e-test--with-collection (&rest body)
  "Run BODY with the pure-Elisp backend on the sample collection, or skip.
With `EMACS_ANKI_REQUIRE_INTEROP' set, a missing bundled Anki fails."
  (declare (indent 0))
  `(progn
     (if (getenv "EMACS_ANKI_REQUIRE_INTEROP")
         (should (emacs-anki-mindmap-e2e-test--python))
       (skip-unless (emacs-anki-mindmap-e2e-test--python)))
     (let* ((dir (make-temp-file "emacs-anki-mindmap-e2e" t))
            (collection (expand-file-name "collection.anki2" dir)))
       (unwind-protect
           (progn
             (emacs-anki-mindmap-e2e-test--build-collection collection)
             (let ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path collection)
                   (emacs-anki-elisp--db nil)
                   (emacs-anki-mindmap-deck-filter "")
                   (emacs-anki-mindmap-card-limit 5000))
               (emacs-anki-elisp--db)
               (unwind-protect
                   (progn ,@body)
                 (emacs-anki-elisp-close))))
         (delete-directory dir t)))))

(ert-deftest emacs-anki-mindmap-e2e-test-tree-from-a-real-collection ()
  "build-tree is non-empty and holds one node per note, per deck and note type.
The rows come from the backend itself: per-card `browser_search' rows
without `modelName' or fields, and `notes_info' fields as `{value, order}'."
  (emacs-anki-mindmap-e2e-test--with-collection
    (should (equal
             (emacs-anki-mindmap-build-tree)
             '(("Spanish"
                (("Basic" ("hola"))
                 ("Basic (and reversed card)" ("gato"))
                 ("Cloze" ("el {{c1::mundo}} es muy {{c2::grande}} y necesita mas palabr…"))))
               ("Mi_Deck 1" (("Basic" ("line one line two"))))
               ("Mi_Deck 1::Sub" (("Basic" ("in the sub-deck"))))
               ("Japanese" (("Basic" ("konnichiwa")))))))))

(ert-deftest emacs-anki-mindmap-e2e-test-deck-filter-and-card-limit ()
  "The deck filter keeps exactly that deck (not its sub-deck); the limit is honoured.
The deck name has a space and an underscore, and `deck:' also matches the
sub-deck, which the exact comparison removes.  With the limit below the
collection's card count the map is partial and says so."
  (emacs-anki-mindmap-e2e-test--with-collection
    (let ((emacs-anki-mindmap-deck-filter "Mi_Deck 1"))
      (should (equal (emacs-anki-mindmap-build-tree)
                     '(("Mi_Deck 1" (("Basic" ("line one line two"))))))))
    (let ((messages nil)
          (emacs-anki-mindmap-card-limit 2))
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args)
                   (push (apply #'format fmt args) messages))))
        (should (equal (emacs-anki-mindmap-build-tree)
                       '(("Spanish" (("Basic" ("hola"))
                                     ("Basic (and reversed card)" ("gato"))))))))
      (should (string-match-p "first 2 of 8 cards" (car messages))))))

(provide 'emacs-anki-mindmap-e2e-test)
;;; emacs-anki-mindmap-e2e-test.el ends here
