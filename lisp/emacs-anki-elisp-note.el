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

;;; Which cards a note should have

(defconst emacs-anki-elisp-note--cloze-marker "{{c\\([0-9]+\\)::"
  "The start of a cloze deletion, and the number that names its card.

One-based on the page and zero-based in the card, which is the sort of
off-by-one that shows up as a note whose first deletion never appears.")

(defun emacs-anki-elisp-note--cloze-ordinals (fields)
  "Return the card ordinals the deletions in FIELDS call for.

Every field is searched, not only the one a `{{cloze:}}' filter names:
measured, a deletion placed in `Back Extra' still produced its card.

A note carrying no deletion at all still wants one card, because Anki gives
it one -- a note with no cards is a note nothing can find."
  (let ((ordinals nil))
    (dolist (field fields)
      (let ((start 0))
        (while (and field
                    (string-match emacs-anki-elisp-note--cloze-marker field start))
          (setq start (match-end 0))
          (let ((number (string-to-number (match-string 1 field))))
            (when (> number 0)
              (cl-pushnew (1- number) ordinals))))))
    (or (sort ordinals #'<) '(0))))

(defun emacs-anki-elisp-note--required (rule fields)
  "Return non-nil when FIELDS satisfy RULE, one entry of a notetype's `req'.

RULE is (ORDINAL KIND INDICES): `any' wants one of those fields to have
content, `all' wants every one of them to."
  (let* ((kind (nth 1 rule))
         (indices (append (nth 2 rule) nil))
         (filled (lambda (index)
                   (not (emacs-anki-elisp-html-blank-p (nth index fields))))))
    (cond
     ((equal kind "any") (and indices (cl-some filled indices)))
     ((equal kind "all") (and indices (cl-every filled indices)))
     ;; "none", and anything a later Anki invents: no card.
     (t nil))))

(defun emacs-anki-elisp-note-wanted-ordinals (model fields)
  "Return the card ordinals a note of MODEL holding FIELDS should have.

A cloze notetype takes them from its deletions.  A standard one takes them
from `req', the rule Anki writes into every notetype, so the templates never
have to be evaluated.

A standard notetype with no `req' asks for nothing.  Anki writes one into
every notetype it makes, so a collection without it has been damaged by
something else, and answering `nothing' leaves the cards that exist alone --
the alternative is a guess, and a guess here invents cards."
  (if (eql (alist-get 'type model) 1)
      (emacs-anki-elisp-note--cloze-ordinals fields)
    (let ((wanted nil))
      (dolist (rule (alist-get 'req model))
        (let ((rule (append rule nil)))
          (when (emacs-anki-elisp-note--required rule fields)
            (push (nth 0 rule) wanted))))
      (sort wanted #'<))))

(provide 'emacs-anki-elisp-note)
;;; emacs-anki-elisp-note.el ends here
