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
;; Regenerate with `scripts/capture-anki-sort-fields.py' and
;; `scripts/capture-anki-field-rules.py'; do not edit by hand.

;;; Code:

(require 'ert)
(require 'json)
(require 'ucs-normalize)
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
    (should (> (length cases) 160))
    (dolist (case cases)
      (let ((got (emacs-anki-elisp-html-parity-test--stored
                  ;; Composed first: Anki composes a field to NFC before it
                  ;; strips it, and the note writer here does the same.
                  (emacs-anki-elisp-html-to-sort-text
                   (ucs-normalize-NFC-string (alist-get 'field case)))))
            (want (alist-get 'sfld case)))
        (unless (equal got want)
          (push (format "%S: Anki %S, this %S" (alist-get 'field case) want got)
                differences))))
    (should (equal differences nil))))

(defun emacs-anki-elisp-html-parity-test--stored (text)
  "Return TEXT as a column declared `integer' stores it, as `notes.sfld' is.

Anki's recording holds `123' for the field `0123', because SQLite's integer
affinity turns number-shaped text into a number on the way in.  The backend
writes text into that same column, so the comparison goes through the same
conversion rather than pretending the two are different values."
  (let ((db (sqlite-open)))
    (unwind-protect
        (progn
          (sqlite-execute db "create table t (s integer)")
          (sqlite-execute db "insert into t values (?)" (list text))
          ;; Read back as bytes when it stayed text: `sqlite-select' decodes
          ;; text with end-of-line conversion, and would report a stored
          ;; carriage return as a newline.
          (let ((row (car (sqlite-select db "select typeof(s), cast(s as blob), s from t"))))
            (if (equal (nth 0 row) "text")
                (decode-coding-string (nth 1 row) 'utf-8-unix)
              (nth 2 row))))
      (sqlite-close db))))

(defun emacs-anki-elisp-html-parity-test--corpus (name)
  "Return the recorded cases in test/data/NAME."
  (json-parse-string (with-temp-buffer
                       (insert-file-contents
                        (expand-file-name (concat "test/data/" name)
                                          emacs-anki-elisp-html-parity-test--root))
                       (buffer-string))
                     :object-type 'alist :array-type 'list
                     :false-object nil))

(ert-deftest emacs-anki-elisp-html-parity-test-every-field-is-empty-as-anki-judged ()
  "Every recorded field is empty exactly when Anki withheld the card it decides.

Recorded by `scripts/capture-anki-field-rules.py'.  Anki's rule is whitespace
and bare `br'/`div' tags only -- so an image alone, `<b></b>' and `&nbsp;'
all earn a card, and a form feed does not."
  (let ((wrong nil))
    (dolist (case (emacs-anki-elisp-html-parity-test--corpus "anki-field-empty.json"))
      (let ((got (and (emacs-anki-elisp-html-blank-p (alist-get 'field case)) t))
            (want (alist-get 'empty case)))
        (unless (eq got want)
          (push (format "%S: Anki %s, this %s" (alist-get 'field case) want got) wrong))))
    (should (equal wrong nil))))

(provide 'emacs-anki-elisp-html-parity-test)
;;; emacs-anki-elisp-html-parity-test.el ends here
