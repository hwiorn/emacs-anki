;;; emacs-anki-elisp-guid.el --- The identifier Anki gives a note -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-creation.allium
;;           (gives-a-new-note-an-identity-nothing-else-holds)
;; Measured: docs/research/2026-09-14-creating-and-deleting-notes.md
;;
;; A note's guid is how a server tells it from every other note ever made,
;; including copies of it in other collections.  Anki writes base91 of a
;; random 64-bit integer.  This file knows nothing else about Anki.

;;; Code:

(defconst emacs-anki-elisp-guid--table
  (concat "abcdefghijklmnopqrstuvwxyz" "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
          "0123456789" "!#$%&()*+,-./:;<=>?@[]^_`{|}~")
  "The ninety-one characters Anki's base91 uses, in digit order.
Read out of the running library by encoding 0 to 90, not remembered.")

(defun emacs-anki-elisp-guid-base91 (number)
  "Return NUMBER, a non-negative integer, in Anki's base91.

Most significant digit first, and zero is the empty string -- so a guid is
not fixed width, and a length check would reject a valid one."
  (let ((digits nil)
        (n number))
    (while (> n 0)
      (push (aref emacs-anki-elisp-guid--table (mod n 91)) digits)
      (setq n (/ n 91)))
    (apply #'string digits)))

(defun emacs-anki-elisp-guid-new ()
  "Return a new note guid in the form Anki writes."
  (emacs-anki-elisp-guid-base91 (random (expt 2 64))))

(provide 'emacs-anki-elisp-guid)
;;; emacs-anki-elisp-guid.el ends here
