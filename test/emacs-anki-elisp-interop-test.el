;;; emacs-anki-elisp-interop-test.el --- Letting Anki judge -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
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
              (should (string-match-p "CARDS \\[\\[0, 1\\], \\[0, 1\\]\\]" output))
              (should (string-match-p "SAME True" output))))
        (delete-directory dir t)))))

(provide 'emacs-anki-elisp-interop-test)
;;; emacs-anki-elisp-interop-test.el ends here
