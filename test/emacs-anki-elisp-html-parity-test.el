;;; emacs-anki-elisp-html-parity-test.el --- Stripping as Anki strips -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;;
;; `test/data/anki-sort-fields.json' is what Anki 26.8.1 stored in `notes.sfld'
;; for each of forty-nine fields.  That file is the specification; this test
;; is the comparison.
;;
;; It earned its place immediately.  A single hand-read probe concluded that
;; `&quot;' was never decoded; the corpus disagreed on exactly that one case,
;; and the real rule turned out to be that one unknown entity anywhere in a
;; field leaves every other entity in it alone.
;;
;; Regenerate with `scripts/capture-anki-sort-fields.py'; do not edit by hand.

;;; Code:

(require 'ert)
(require 'json)
(defconst emacs-anki-elisp-html-parity-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir
                                            emacs-anki-elisp-html-parity-test--root)))
(require 'emacs-anki-elisp-html)

(ert-deftest emacs-anki-elisp-html-parity-test-every-field-strips-as-anki-did ()
  "Every recorded field strips to exactly what Anki stored for it."
  (let* ((path (expand-file-name "test/data/anki-sort-fields.json"
                                 emacs-anki-elisp-html-parity-test--root))
         (cases (json-parse-string (with-temp-buffer
                                     (insert-file-contents path)
                                     (buffer-string))
                                   :object-type 'alist :array-type 'list))
         (differences nil))
    (should (> (length cases) 40))
    (dolist (case cases)
      (let ((got (emacs-anki-elisp-html-to-sort-text (alist-get 'field case)))
            (want (alist-get 'sfld case)))
        (unless (equal got want)
          (push (format "%S: Anki %S, this %S" (alist-get 'field case) want got)
                differences))))
    (should (equal differences nil))))

(provide 'emacs-anki-elisp-html-parity-test)
;;; emacs-anki-elisp-html-parity-test.el ends here
