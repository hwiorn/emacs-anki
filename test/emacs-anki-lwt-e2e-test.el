;;; emacs-anki-lwt-e2e-test.el --- LWT end-to-end smoke -*- lexical-binding: t -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;;           docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;;
;; The other LWT tests pre-stage the dict and stub out the
;; RPC so the reader + push paths run in a hermetic batch.  This
;; one does NOT stub the RPC: it points the `emacs-anki'
;; pure-Elisp backend at a fresh collection on disk, stages a
;; real TSV dictionary, calls the LWT push path against the
;; LWT-Term note type, then reads the resulting notes back
;; through the bundled Anki Python so the test is anchored in
;; the storage contract the LWT-Term note type was designed for
;; (field set, status field + LWT::status::N tag, push path
;; uses the existing note_create, not a separate code path).
;;
;; Skipped by default so the regular `emacs -batch' run stays
;; fast and hermetic.  Opt in with:
;;
;;   EMACS_ANKI_REQUIRE_INTEROP=1 emacs -Q --batch \
;;       -L lisp -L test -l ert \
;;       -l test/emacs-anki-lwt-e2e-test.el \
;;       -f ert-run-tests-batch-and-exit
;;
;; Requires the bundled Anki at refs/anki-linux/python (same
;; gate as the existing elisp interop tests).  When the bundled
;; interpreter is missing, the test skips unless
;; EMACS_ANKI_REQUIRE_INTEROP is set, in which case the
;; missing interpreter is a hard failure.

;;; Code:

(require 'ert)

(defconst emacs-anki-lwt-e2e-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))

(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-lwt-e2e-test--root)))

(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-lwt-dict)
(require 'emacs-anki-lwt)

(defun emacs-anki-lwt-e2e-test--python ()
  "Return the bundled Anki Python interpreter, or nil when missing."
  (let ((path (expand-file-name "refs/anki-linux/python/bin/python3"
                                emacs-anki-lwt-e2e-test--root)))
    (and (file-executable-p path) path)))

(defmacro emacs-anki-lwt-e2e-test--with (&rest body)
  "Run BODY with the bundled Anki, or skip.
When `EMACS_ANKI_REQUIRE_INTEROP' is set, the test fails
rather than skips so the review gate cannot pass by skipping."
  (declare (indent 0))
  `(let ((python (emacs-anki-lwt-e2e-test--python)))
     (if (getenv "EMACS_ANKI_REQUIRE_INTEROP")
         (should python)
       (skip-unless python))
     ,@body))

(defun emacs-anki-lwt-e2e-test--run (script)
  "Run SCRIPT with the bundled Anki and return its output."
  (let* ((root emacs-anki-lwt-e2e-test--root)
         (python (emacs-anki-lwt-e2e-test--python))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (file (make-temp-file "emacs-anki-lwt-e2e" nil ".py" script)))
    (unwind-protect
        (with-temp-buffer
          (let ((process-environment
                 (cons (concat "PYTHONPATH=" packages) process-environment)))
            (call-process python nil t nil file))
          (buffer-string))
      (delete-file file))))

(defun emacs-anki-lwt-e2e-test--write-tsv (path cells)
  "Write a TSV dictionary to PATH. CELLS is a list of (WORD READING TRANSLATION CONTEXT)."
  (with-temp-file path
    (dolist (cell cells)
      (dolist (col cell)
        (insert col)
        (insert "\t"))
      ;; Drop the trailing TAB and end the line.
      (backward-delete-char 1)
      (insert "\n"))))

(defun emacs-anki-lwt-e2e-test--line (output key)
  "Return what OUTPUT printed after KEY, or nil."
  (when (string-match (concat "^" (regexp-quote key) " \\(.*\\)$") output)
    (match-string 1 output)))

(ert-deftest emacs-anki-lwt-e2e-test-lookup-push-status-roundtrip ()
  "LWT lookup + push + status update writes a correct LWT-Term note to disk.

The test stages a 2-row TSV dictionary, points
`emacs-anki-lwt-dict-source' at it, calls
`emacs-anki-lwt-lookup-at-point' to build the `*LWT-Lookup*'
buffer, then calls `emacs-anki-lwt-mark-status-3' to push
the entry at point with status 3.  The pure-Elisp backend
(emacs-anki) writes the note to a real .anki2 on disk; the
bundled Anki Python opens that collection, finds the
LWT-Term note, and confirms that the field set, the Status
field, and the LWT::status::N tag all match what the LWT
reader asked for.

This is the round-trip the Allium contract's
`term-push-uses-existing-path' and `status-update' rules
require: a single `note_create' call (no separate code
path) followed by a single `emacs-anki-lwt-status-update'
call that converges field + tag in one step."
  (emacs-anki-lwt-e2e-test--with
    (let* ((dir (make-temp-file "emacs-anki-lwt-e2e" t))
           (collection (expand-file-name "collection.anki2" dir))
           (dict (expand-file-name "lwt-dict.tsv" dir)))
      (unwind-protect
          (progn
            ;; Pre-create the collection with the bundled Anki Python:
            ;; the pure-Elisp backend's `emacs-anki-elisp-db-open' refuses
            ;; to open a path that does not already exist (same bootstrap
            ;; the existing emacs-anki-elisp-interop-test uses).
            (emacs-anki-lwt-e2e-test--run
             (format "
from anki.collection import Collection
col = Collection(%S)
col.close(downgrade=True)
" collection))
            (emacs-anki-lwt-e2e-test--write-tsv
             dict
             '(("alpha" "" "first letter" "greek")
               ("beta"  "" "second letter" "greek")))
            ;; Drive the pure-Elisp backend at a fresh collection on disk,
            ;; then push `alpha' with status 3 through the LWT reader.
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path collection)
                   (emacs-anki-elisp--db nil)
                   (emacs-anki-lwt-dict-source dict)
                   (emacs-anki-lwt-dict-backend 'tsv)
                   (emacs-anki-lwt-dict--test-mode t)
                   (emacs-anki-lwt--notetype-registered nil))
              (emacs-anki-elisp--db)
              ;; The LWT reader does not auto-load the dictionary on mode
              ;; entry; the caller is expected to load it explicitly
              ;; (e.g. via a hook in their init).  Production flow will
              ;; call `emacs-anki-lwt-dict-load' once at startup; the
              ;; e2e test mirrors that here.
              (emacs-anki-lwt-dict-load)
              (with-temp-buffer
                (insert "alpha")
                (goto-char (point-min))
                (emacs-anki-lwt-mode 1)
                (emacs-anki-lwt-lookup-at-point)
                (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
                  (should buf)
                  (with-current-buffer buf
                    (emacs-anki-lwt-mark-status-3))))
              (emacs-anki-elisp-close))
            ;; Read the result back through the bundled Anki Python so
            ;; the assertion is anchored in the storage contract the
            ;; LWT-Term note type was designed for.
            (let ((output (emacs-anki-lwt-e2e-test--run
                           (format "
from anki.collection import Collection
col = Collection(%S)
n = col.models.by_name('LWT-Term')
print('FIELDS', [f['name'] for f in n['flds']])
notes = col.db.all('select id, flds, tags from notes order by id')
for _nid, flds, tags in notes:
    parts = flds.split(chr(31))
    print('WORD', repr(parts[0]))
    print('TRANSLATION', repr(parts[2]))
    print('STATUS', repr(parts[4]))
    print('TAGS', repr(tags))
col.close()
" collection))))
              (should (equal (emacs-anki-lwt-e2e-test--line output "FIELDS")
                             "['Word', 'Reading', 'Translation', 'Context', 'Status', 'Session']"))
              (should (equal (emacs-anki-lwt-e2e-test--line output "WORD")
                             "'alpha'"))
              (should (equal (emacs-anki-lwt-e2e-test--line output "TRANSLATION")
                             "'first letter'"))
              (should (equal (emacs-anki-lwt-e2e-test--line output "STATUS")
                             "'3'"))
              ;; The status-update converges the field to '3' AND adds
              ;; the matching LWT::status::3 tag in a single call.
              (should (equal (emacs-anki-lwt-e2e-test--line output "TAGS")
                             "' LWT::status::3 '"))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-lwt-e2e-test-push-survives-other-note-type-between-pushes ()
  "A push still lands in LWT-Term after another note type became current.

`note_create' moves the collection's current note type to the one it
just used, so a Basic note created between two pushes leaves Basic
current.  The second push must name LWT-Term explicitly (`noteType');
relying on the current note type fails with `Unknown fields for note
type: Context, ...'.  The same happens on the first push of a fresh
Emacs session when LWT-Term already exists but is not current."
  (emacs-anki-lwt-e2e-test--with
    (let* ((dir (make-temp-file "emacs-anki-lwt-e2e" t))
           (collection (expand-file-name "collection.anki2" dir))
           (dict (expand-file-name "lwt-dict.tsv" dir)))
      (unwind-protect
          (progn
            (emacs-anki-lwt-e2e-test--run
             (format "
from anki.collection import Collection
col = Collection(%S)
col.close(downgrade=True)
" collection))
            (emacs-anki-lwt-e2e-test--write-tsv
             dict
             '(("alpha" "" "first letter" "greek")
               ("beta"  "" "second letter" "greek")))
            (let* ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path collection)
                   (emacs-anki-elisp--db nil)
                   (emacs-anki-lwt-dict-source dict)
                   (emacs-anki-lwt-dict-backend 'tsv)
                   (emacs-anki-lwt--notetype-registered nil))
              (emacs-anki-elisp--db)
              (emacs-anki-lwt-dict-load)
              (cl-flet ((push-word
                          (word status)
                          (with-temp-buffer
                            (insert word)
                            (goto-char (point-min))
                            (emacs-anki-lwt-lookup-at-point)
                            (with-current-buffer
                                (get-buffer emacs-anki-lwt-lookup-buffer-name)
                              (funcall (intern (format "emacs-anki-lwt-mark-status-%d"
                                                       status)))))))
                (push-word "alpha" 3)
                (emacs-anki--rpc "note_create"
                                 '((deck . "Default")
                                   (noteType . "Basic")
                                   (fields . ((Front . "q") (Back . "a")))))
                (push-word "beta" 2))
              (emacs-anki-elisp-close))
            (let ((output (emacs-anki-lwt-e2e-test--run
                           (format "
from anki.collection import Collection
col = Collection(%S)
rows = col.db.all('select n.id, m.name, n.flds from notes n join notetypes m on m.id = n.mid order by n.id')
for _nid, model, flds in rows:
    print('NOTE', model, repr(flds.split(chr(31))[0]))
col.close()
" collection))))
              (should (equal (split-string output "\n" t)
                             '("NOTE LWT-Term 'alpha'"
                               "NOTE Basic 'q'"
                               "NOTE LWT-Term 'beta'")))))
        (delete-directory dir t)))))

(provide 'emacs-anki-lwt-e2e-test)
;;; emacs-anki-lwt-e2e-test.el ends here
