;;; emacs-anki-elisp-guid-test.el --- The identifier Anki gives a note -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-creation.allium
;;           (gives-a-new-note-an-identity-nothing-else-holds)

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(defconst emacs-anki-elisp-guid-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(add-to-list 'load-path (expand-file-name "lisp" emacs-anki-elisp-guid-test--root))
(require 'emacs-anki-elisp-guid)

(ert-deftest emacs-anki-elisp-guid-test-encodes-as-anki-does ()
  "The encoder agrees with Anki's on the values that pin the rule.

Zero is the empty string, digits are most significant first, and the table
is the printable ASCII set minus the double quote, the quote and the
backslash -- which is why a guid is sometimes nine characters and why
checking its length would reject a valid one."
  (should (equal (emacs-anki-elisp-guid-base91 0) ""))
  (should (equal (emacs-anki-elisp-guid-base91 1) "b"))
  (should (equal (emacs-anki-elisp-guid-base91 90) "~"))
  (should (equal (emacs-anki-elisp-guid-base91 91) "ba"))
  (should (equal (emacs-anki-elisp-guid-base91 92) "bb"))
  (should (equal (emacs-anki-elisp-guid-base91 8281) "baa")))

(ert-deftest emacs-anki-elisp-guid-test-agrees-with-anki-on-a-hundred-numbers ()
  "Every number in `test/data/anki-base91.json' encodes as Anki encoded it.

Ninety-four of them are random 64-bit integers, the size a guid is drawn
from, so a table or digit-order mistake anywhere in the range shows."
  (let* ((cases (json-parse-string
                 (with-temp-buffer
                   (insert-file-contents
                    (expand-file-name "test/data/anki-base91.json"
                                      emacs-anki-elisp-guid-test--root))
                   (buffer-string))
                 :object-type 'alist :array-type 'list))
         (wrong nil))
    (should (= (length cases) 100))
    (dolist (case cases)
      (let ((got (emacs-anki-elisp-guid-base91
                  (string-to-number (alist-get 'n case)))))
        (unless (equal got (alist-get 'b91 case))
          (push (list (alist-get 'n case) (alist-get 'b91 case) got) wrong))))
    (should (equal wrong nil))))

(ert-deftest emacs-anki-elisp-guid-test-is-not-fixed-width ()
  "A guid is at most ten characters and never repeats in a batch."
  (let ((seen (mapcar (lambda (_) (emacs-anki-elisp-guid-new))
                      (number-sequence 1 200))))
    (should (cl-every (lambda (g) (<= 1 (length g) 10)) seen))
    (should (= (length (delete-dups (copy-sequence seen))) 200))))

(provide 'emacs-anki-elisp-guid-test)
;;; emacs-anki-elisp-guid-test.el ends here
