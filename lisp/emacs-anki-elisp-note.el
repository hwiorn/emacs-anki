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
(require 'emacs-anki-elisp-db)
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

;;; Editing

(defconst emacs-anki-elisp-note--unsent -1
  "The update number marking a row as changed here and not yet sent.")

(defun emacs-anki-elisp-note--field-names (model)
  "Return MODEL's field names, in the order a note stores them."
  (mapcar (lambda (field) (alist-get 'name field))
          (sort (copy-sequence (alist-get 'flds model))
                (lambda (a b) (< (or (alist-get 'ord a) 0)
                                 (or (alist-get 'ord b) 0))))))

(defun emacs-anki-elisp-note--apply-fields (names current changes)
  "Return CURRENT with CHANGES applied, matching by the field NAMES.

A change naming a field the notetype does not have is refused rather than
dropped: a caller who misspelled one would otherwise be told the edit
worked while the text went nowhere."
  (dolist (change changes)
    (unless (member (car change) names)
      (user-error "This note's type has no field called %s" (car change))))
  (let ((index 0) (result nil))
    (dolist (name names (nreverse result))
      (let ((change (assoc name changes)))
        (push (if change (cdr change) (or (nth index current) "")) result))
      (setq index (1+ index)))))

(defun emacs-anki-elisp-note--tags-string (tags)
  "Return TAGS as the string a note stores.

Space separated with a space at each end, which is how Anki writes them and
what makes `tags like \\='% marked %\\='' a search that works.  A tag holding a
space would be two tags nobody asked for, so it is refused."
  (dolist (tag tags)
    (when (string-match-p "[ \t\n]" tag)
      (user-error "A tag cannot contain a space: %S" tag)))
  (if tags (concat " " (string-join tags " ") " ") ""))

(defun emacs-anki-elisp-note--generate (db note-id model fields now)
  "Create the cards note NOTE-ID in DB should have and does not.

A new card joins its siblings\\=' deck and position -- measured: a note whose
only card had been moved elsewhere got its second card in that deck too,
rather than in the note\\='s original one or in whichever deck was current.

Nothing is deleted.  A card whose reason to exist an edit removed stays,
because Anki keeps it too."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (existing (sqlite-select handle "select ord, did, due from cards \
where nid = ? order by ord" (list note-id)))
         (have (mapcar #'car existing))
         (sibling (car existing))
         (deck (or (nth 1 sibling) 1))
         (position (or (nth 2 sibling) 0))
         (made 0))
    (dolist (ordinal (emacs-anki-elisp-note-wanted-ordinals model fields) made)
      (unless (memql ordinal have)
        (sqlite-execute
         handle
         "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,?,?,?,0,0,?,0,0,0,0,0,0,0,0,'{}')"
         (list (emacs-anki-elisp-db-free-id db "cards" (* 1000 now))
               note-id deck ordinal now emacs-anki-elisp-note--unsent position))
        (setq made (1+ made))))))

(defun emacs-anki-elisp-note-update (db note-id &rest options)
  "Change note NOTE-ID in DB.  Return what the edit did, as a plist.

OPTIONS carries `:fields\\=', an alist of field name to new text, `:tags\\=', the
note\\='s tags in full, and `:now\\=', the second it happened.  Fields not named
keep what they had, and leaving `:tags\\=' out leaves the tags alone -- editing
one field is not a request to clear them.

Everything happens together.  A note whose fields moved but whose cards did
not is a note the user sees half-edited."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (now (or (plist-get options :now) (floor (float-time))))
         (row (car (sqlite-select handle "select mid, flds, tags from notes \
where id = ?" (list note-id)))))
    (unless row
      (user-error "No note %s in this collection" note-id))
    (let* ((model (emacs-anki-elisp-db-model db (nth 0 row)))
           (names (emacs-anki-elisp-note--field-names model))
           (fields (emacs-anki-elisp-note--apply-fields
                    names (split-string (or (nth 1 row) "") (string 31))
                    (plist-get options :fields)))
           (tags (if (plist-member options :tags)
                     (emacs-anki-elisp-note--tags-string (plist-get options :tags))
                   (nth 2 row)))
           (sort-text (emacs-anki-elisp-note-sort-text model fields)))
      (emacs-anki-elisp-db-transaction
       db
       (lambda ()
         (sqlite-execute
          handle
          "update notes set flds = ?, tags = ?, sfld = ?, csum = ?, mod = ?, \
usn = ? where id = ?"
          (list (string-join fields (string 31)) tags sort-text
                (emacs-anki-elisp-note-checksum sort-text)
                now emacs-anki-elisp-note--unsent note-id))
         (let ((made (emacs-anki-elisp-note--generate db note-id model fields now)))
           (emacs-anki-elisp-db-touch db)
           (list :fields (length fields) :cards-created made)))))))

(provide 'emacs-anki-elisp-note)
;;; emacs-anki-elisp-note.el ends here
