;;; emacs-anki-real-collection.el --- An empty collection written by Anki itself -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Tests that must not stub `emacs-anki--rpc' need a collection file the pure
;; Elisp backend can open, which it only does for one that already exists.
;; This builds an empty one with the bundled Anki Python (`refs/anki-linux'),
;; points the backend at it and lets the test read the result back through
;; Anki.  It lives here, not in a test file, because a test file that requires
;; another test file cannot be loaded alongside it.
;;
;; Without the bundled Anki a test skips, unless EMACS_ANKI_REQUIRE_INTEROP is
;; set, in which case the missing interpreter is a failure, so the gate cannot
;; pass by skipping.

;;; Code:

(require 'ert)
(require 'emacs-anki)
(require 'emacs-anki-elisp)

(defconst emacs-anki-real-collection--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name (buffer-file-name))))))

(defun emacs-anki-real-collection-python ()
  "Return the bundled Anki Python interpreter, or nil when it is missing."
  (let ((path (expand-file-name "refs/anki-linux/python/bin/python3"
                                emacs-anki-real-collection--root)))
    (and (file-executable-p path) path)))

(defun emacs-anki-real-collection-run (script)
  "Run the Python SCRIPT with the bundled Anki and return its output."
  (let ((file (make-temp-file "emacs-anki-real-collection" nil ".py" script))
        (process-environment
         (cons (concat "PYTHONPATH="
                       (expand-file-name "refs/anki-linux/app_packages"
                                         emacs-anki-real-collection--root))
               process-environment)))
    (unwind-protect
        (with-temp-buffer
          (call-process (emacs-anki-real-collection-python) nil t nil file)
          (buffer-string))
      (delete-file file))))

(defun emacs-anki-real-collection-query (path sql)
  "Return the rows of SQL against the collection at PATH, read by Anki.
Each row is a list of its columns."
  (json-parse-string
   (emacs-anki-real-collection-run
    (format "
import json
from anki.collection import Collection
col = Collection(%S)
print(json.dumps(col.db.all(%S)))
col.close()
" path sql))
   :array-type 'list))

(defmacro emacs-anki-real-collection-with (path &rest body)
  "Run BODY with the pure Elisp backend on a fresh collection at PATH.
Skip, or fail under EMACS_ANKI_REQUIRE_INTEROP, without the bundled Anki.
Read the file back with `emacs-anki-real-collection-query' only after
`emacs-anki-elisp-close', which releases the backend's handle on it."
  (declare (indent 1))
  `(progn
     (if (getenv "EMACS_ANKI_REQUIRE_INTEROP")
         (should (emacs-anki-real-collection-python))
       (skip-unless (emacs-anki-real-collection-python)))
     (let* ((dir (make-temp-file "emacs-anki-real-collection" t))
            (,path (expand-file-name "collection.anki2" dir)))
       (unwind-protect
           (progn
             (emacs-anki-real-collection-run
              (format "
from anki.collection import Collection
col = Collection(%S)
col.close(downgrade=True)
" ,path))
             (let ((emacs-anki-backend 'emacs-anki)
                   (emacs-anki-collection-path ,path)
                   (emacs-anki-elisp--db nil))
               (emacs-anki-elisp--db)
               (unwind-protect (progn ,@body)
                 (emacs-anki-elisp-close))))
         (delete-directory dir t)))))

(provide 'emacs-anki-real-collection)
;;; emacs-anki-real-collection.el ends here
