;;; emacs-anki-elisp-note.el --- Writing a note -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md
;;
;; What a note stores besides its fields: the text it is sorted and
;; de-duplicated by, and the cards its contents call for.  Both are derived,
;; and both go wrong quietly -- a sort field computed differently from Anki's
;; files the note somewhere else in the browser, and a checksum computed
;; differently makes duplicate detection miss.

;;; Code:

(require 'cl-lib)
(require 'emacs-anki-elisp-html)

(defun emacs-anki-elisp-note--sort-index (model)
  "Return which of MODEL's fields it sorts on.
A notetype that names none sorts on its first."
  (or (alist-get 'sortf model) 0))

(defun emacs-anki-elisp-note-sort-text (model fields)
  "Return the text a note of MODEL holding FIELDS is sorted by.

The field MODEL sorts on, with its markup stripped and its media references
kept.  A note holding fewer fields than its notetype declares -- which
happens when a notetype gains one and the notes are rewritten later -- sorts
as empty text rather than failing."
  (emacs-anki-elisp-html-to-sort-text
   (or (nth (emacs-anki-elisp-note--sort-index model) fields) "")))

(defun emacs-anki-elisp-note-checksum (sort-text)
  "Return the checksum Anki stores for SORT-TEXT.

The first eight hex digits of its SHA-1, read as a number.  Anki finds
duplicates with it, so a value computed any other way makes every note look
unique -- or, worse, makes two unrelated notes look like a pair."
  (string-to-number (substring (secure-hash 'sha1 sort-text) 0 8) 16))

(provide 'emacs-anki-elisp-note)
;;; emacs-anki-elisp-note.el ends here
