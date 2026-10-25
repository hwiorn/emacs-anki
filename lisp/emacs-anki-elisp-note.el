;;; emacs-anki-elisp-note.el --- Writing a note -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;;           docs/requirements/2026-09-14-note-creation.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md
;;           docs/research/2026-09-14-creating-and-deleting-notes.md
;;
;; What a note stores besides its fields: the text it is sorted and
;; de-duplicated by, and the cards its contents call for.  Both are derived,
;; and both go wrong quietly -- a sort field computed differently from Anki's
;; files the note somewhere else in the browser, and a checksum computed
;; differently makes duplicate detection miss.

;;; Code:

(require 'cl-lib)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-guid)
(require 'emacs-anki-elisp-html)
(require 'emacs-anki-elisp-notetype)
(require 'seq)
(require 'ucs-normalize)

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

(defun emacs-anki-elisp-note-checksum-text (fields)
  "Return the text Anki checksums for a note holding FIELDS.

Its *first* field, stripped the same way the sort text is -- not the field
the notetype sorts on.  Anki reads the two values off two different fields,
and they agree only when a notetype sorts on its first.

Measured against Anki 26.8.1 with `sortf' of 1, Front `<b>AAA</b>' and Back
`<i>BBB</i>': it stored `sfld' of `BBB' beside the checksum of `AAA'.  Every
notetype in the differential corpus sorts on its first field, so the corpus
agreed with the wrong rule as readily as with the right one."
  (emacs-anki-elisp-html-to-sort-text (or (car fields) "")))

(defun emacs-anki-elisp-note-checksum (text)
  "Return the checksum Anki stores for TEXT.

The first eight hex digits of its SHA-1, read as a number.  Anki finds
duplicates with it, so a value computed any other way makes every note look
unique -- or, worse, makes two unrelated notes look like a pair."
  (string-to-number (substring (secure-hash 'sha1 text) 0 8) 16))


;;; Which cards a note should have

(defconst emacs-anki-elisp-note--cloze-open "{{c\\([0-9,]*\\)::"
  "The start of a cloze deletion and the ordinals it names, as Anki tokenizes it.")

(defconst emacs-anki-elisp-note--cloze-depth 10
  "How many deletions Anki keeps open at once; an eleventh opening is ignored.")

(defconst emacs-anki-elisp-note--cloze-cards 500
  "How many cards a cloze note can have.
Measured: `{{c65535::}}' produced card ordinal 499, not 65534.")

(defun emacs-anki-elisp-note--cloze-numbers (text)
  "Return the numbers in `{{cN,M::' at the start of TEXT's match data, or nil.

Anki reads the digits and commas, splits on commas, keeps what parses as a
16-bit number and drops duplicates.  None left means it is not a deletion:
`{{c::' and `{{c65536::' are text."
  (let ((numbers nil))
    (dolist (part (split-string (match-string 1 text) "," t))
      (let ((n (string-to-number part)))
        (when (<= n 65535)
          (cl-pushnew n numbers))))
    numbers))

(defun emacs-anki-elisp-note--cloze-ordinals-in (text)
  "Return the cloze numbers TEXT's closed deletions name, zero excluded.

A port of Anki's tokenizer in rslib/src/cloze.rs.  An opening counts only
once a `}}' closes it, so `{{c1::unclosed' names nothing -- and neither does
a closed deletion inside it, which Anki turns back into text with it
(measured: `{{c1::a {{c2::b}}' earns no deletion).  Openings past ten deep
are ignored while their closings still close; a `}}' with nothing open is
text."
  ;; Each open entry is (NUMBERS . INNER): its own numbers, and those of the
  ;; deletions already closed inside it, which count only if it closes too.
  (let ((start 0) (open nil) (found nil) (case-fold-search nil))
    (while (string-match "{{c\\([0-9,]*\\)::\\|}}" text start)
      (let ((at (match-beginning 0)))
        (if (equal (match-string 0 text) "}}")
            (progn
              (setq start (+ at 2))
              (when open
                (let ((closed (pop open)))
                  (dolist (n (append (car closed) (cdr closed)))
                    (unless (zerop n)
                      (if open
                          (push n (cdr (car open)))
                        (cl-pushnew n found)))))))
          (let ((numbers (emacs-anki-elisp-note--cloze-numbers text)))
            (if numbers
                (progn
                  (when (< (length open) emacs-anki-elisp-note--cloze-depth)
                    (push (list numbers) open))
                  (setq start (match-end 0)))
              ;; Not a deletion: step past the brace and look again, as the
              ;; tokenizer does one character at a time.
              (setq start (1+ at)))))))
    found))

(defun emacs-anki-elisp-note--cloze-ordinals (fields)
  "Return the card ordinals the deletions in FIELDS call for.

Every field is searched, not only the one a `{{cloze:}}' filter names:
measured, a deletion placed in `Back Extra' still produced its card.

A note carrying no deletion at all still wants one card, because Anki gives
it one -- a note with no cards is a note nothing can find."
  (let ((ordinals nil))
    (dolist (field fields)
      (dolist (n (emacs-anki-elisp-note--cloze-ordinals-in (or field "")))
        (cl-pushnew (min (1- n) (1- emacs-anki-elisp-note--cloze-cards)) ordinals)))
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

(defun emacs-anki-elisp-note--field-text (name value)
  "Return VALUE as the text given for field NAME, or refuse naming NAME.

A number is written as its digits, because the Python bridge writes
`str(value)' and the four reading backends send a buffer position.  The two
backends have to store the same thing for the same call.

Anything else is refused rather than coerced.  The bridge would write
`str([1, 2])' into the note, and a field holding that is worse than an edit
that failed, because nothing reports it afterwards."
  (cond ((stringp value) value)
        ((numberp value) (number-to-string value))
        (t (user-error "Field %s takes text, not %S" name value))))

(defconst emacs-anki-elisp-note--field-strip "[\0-\10\13-\37\177]"
  "The characters Anki removes from every field it saves.

rslib's `invalid_char_for_field': an ASCII control character that is
neither a newline nor a tab.  Measured against Anki 26.08.1 with CR, VT,
U+0001, U+001F and U+007F.  The field separator is among them, so a value
cannot split itself into two fields.")

(defun emacs-anki-elisp-note--clean-field (text)
  "Return TEXT as Anki stores a field: control characters gone, then NFC.
Measured: `가' written as two jamo is stored as one syllable."
  (ucs-normalize-NFC-string
   (replace-regexp-in-string emacs-anki-elisp-note--field-strip "" text t t)))

(defun emacs-anki-elisp-note--apply-fields (names current changes)
  "Return CURRENT with CHANGES applied, matching by the field NAMES.

A field may be named by a string or by a symbol.  This backend answers in
process, so a caller's alist arrives with whatever keys it was built with and
nothing serialises them on the way: the card editor writes strings, while the
dashboard and the four reading backends write symbols.  Matching only strings
refused those callers -- and refused them by saying the notetype had no such
field when it had it.

A change naming a field the notetype really does not have is refused rather
than dropped: a caller who misspelled one would otherwise be told the edit
worked while the text went nowhere."
  (let ((wanted nil))
    (dolist (change changes)
      (let ((name (format "%s" (car change))))
        (unless (member name names)
          (user-error "This note's type has no field called %s" name))
        (push (cons name (emacs-anki-elisp-note--field-text name (cdr change)))
              wanted)))
    (let ((index 0) (result nil))
      (dolist (name names (nreverse result))
        (let ((change (assoc name wanted)))
          (push (if change (cdr change) (or (nth index current) "")) result))
        (setq index (1+ index))))))


(defconst emacs-anki-elisp-note--tag-separator "[ \u3000]+"
  "What Anki breaks a tag on.

Measured against Anki 26.8.1 one character at a time: an ASCII space
separates, and so does the ideographic space U+3000 -- but the no-break
space and the em space do not, and stay inside the tag.  It is not the
Unicode whitespace property; it is these two.")

(defconst emacs-anki-elisp-note--tag-strip "[[:cntrl:]\177]"
  "What Anki removes from a tag rather than breaking it on.

Measured one code point at a time: everything from U+0000 to U+001F, and
U+007F, is removed -- so `a\tb' is stored as `ab', one tag.  They neither
separate nor survive.  The C1 controls, the no-break space and the em space
are all kept inside the tag, so this is not the Unicode control property
either; it is the ASCII controls and delete.

Emacs's own `[:cntrl:]' stops at U+001F, so U+007F is named separately.")

(defun emacs-anki-elisp-note--tag-blanks (tag)
  "Return TAG with every nameless step of its hierarchy filled in.

Measured: Anki stores `::a' as `blank::a', `b::' as `b::blank', `x::::y' as
`x::blank::y' and `::' as `blank::blank'.  A tag is a path, and Anki will not
keep a step in one that has no name.

A tag with no hierarchy at all is a path of one step, so a tag left empty --
by having held nothing but control characters, which are removed -- becomes
`blank' rather than disappearing.  Dropping it instead loses a tag the caller
asked for without saying so, and Anki's own check cannot put back a tag that
was never written."
  (mapconcat (lambda (part) (if (string-empty-p part) "blank" part))
             (split-string tag "::")
             "::"))

(defun emacs-anki-elisp-note--canonical-tag (tag known)
  "Return TAG spelled the way the collection's KNOWN tags spell it.

Anki matches on `::' boundaries: the longest registered tag that is TAG
itself or one of its ancestor paths decides how that much of it is spelled,
and whatever is left keeps the caller's spelling.  Measured, registered tags
on the left and the caller's on the right:

  jp            JP::Other   ->  jp::Other
  a, a::b       A::B::c     ->  a::b::c
  a             A::B::c     ->  a::B::c
  jp::core      JP::Other   ->  JP::Other    (no ancestor in common)
  ab            ABC         ->  ABC          (not a substring match)
  x::y::z       X::Y::w     ->  X::Y::w      (`x::y' is not registered)

The last two are the ones that make this more than a prefix test: the match
runs step by step, and every step of the ancestor has to belong to a tag the
collection actually holds.

This file recorded the rule as a whole-tag match once, with `measured' beside
it.  It was measured only against inputs whose whole-tag answer and ancestor
answer agree."
  (let ((parts (split-string tag "::"))
        (best nil)
        (best-length 0))
    (dolist (candidate known)
      (let* ((candidate-parts (split-string candidate "::"))
             (length (length candidate-parts)))
        (when (and (<= length (length parts))
                   (> length best-length)
                   (cl-every #'string-equal-ignore-case
                             candidate-parts
                             (seq-take parts length)))
          (setq best candidate
                best-length length))))
    (if best
        (string-join (cons best (nthcdr best-length parts)) "::")
      tag)))

(defun emacs-anki-elisp-note--tags-string (tags &optional known)
  "Return TAGS as the string a note stores, given the collection's KNOWN ones.

Space separated with a space at each end, which is how Anki writes them and
what makes `tags like \='% marked %\='' a search that works.  No tags at all is
the empty string rather than a lone space.

TAGS arrives as a list, or as a vector when it came through JSON.  KNOWN is
the tag names the collection already holds.

The order of the steps is itself measured, because two of them interact.  A
tag is composed to NFC, then split -- on a space or an ideographic space, the
only two that separate -- and only then are its control characters removed,
so a step emptied by that removal becomes `blank' instead of vanishing.  The
nameless steps are filled before the collection's spelling is applied, which
is why a registered `BLANK' claims the one that filling just created.

The step that is easiest to get wrong is that spelling: **the collection's
wins**, as far as its registered ancestor reaches, and only the rest keeps
what the caller wrote.  Storing the caller's throughout writes a value Anki
rewrites the moment it next opens the note -- and, because the register is
what the upload sends, puts a second spelling of the same tag on the server."
  (let ((kept nil))
    (dolist (tag (append tags nil))
      (dolist (part (split-string (ucs-normalize-NFC-string (format "%s" tag))
                                  emacs-anki-elisp-note--tag-separator t))
        (let* ((cleaned (replace-regexp-in-string
                         emacs-anki-elisp-note--tag-strip "" part))
               (filled (emacs-anki-elisp-note--tag-blanks cleaned))
               (canonical (emacs-anki-elisp-note--canonical-tag filled known)))
          (unless (member-ignore-case canonical kept)
            (push canonical kept)
            ;; A tag written earlier in the call spells a later one's
            ;; ancestor, as a registered tag does: measured, ("FOO"
            ;; "foo::bar") stores ` FOO FOO::bar '.
            (push canonical known)))))
    (if kept
        (concat " "
                (string-join (sort (nreverse kept)
                                   (lambda (a b)
                                     (string-lessp (downcase a) (downcase b))))
                             " ")
                " ")
      "")))


(defun emacs-anki-elisp-note--known-tags (db)
  "Return the tag names DB already holds."
  (mapcar (lambda (entry) (symbol-name (car entry)))
          (emacs-anki-elisp-db--col-json db "tags" 'array)))

(defun emacs-anki-elisp-note--register-tags (db tags-string)
  "Record every tag in TAGS-STRING in DB's tag list, if it is not there yet.

Schema 11 keeps that list as a map of name to update number in the `col' row,
and the upload sends exactly the names marked unsent.  A tag written only
into `notes.tags' never reaches the server: the note arrives wearing a tag
the server has never been told exists.

The lookup is by name alone because the names arriving here have already been
matched against this same list, so a tag that differs only in case has been
rewritten to the spelling below before it gets here."
  (let ((current (emacs-anki-elisp-db--col-json db "tags" 'array))
        (added nil))
    (dolist (tag (split-string tags-string " " t))
      (unless (assq (intern tag) current)
        (setq current (append current
                              (list (cons (intern tag)
                                          emacs-anki-elisp-note--unsent)))
              added t)))
    (when added
      (emacs-anki-elisp-db-set-col-json db "tags" current))))


(defun emacs-anki-elisp-note--next-position (db)
  "Take DB's next new-card position, leaving the one after it behind.

Measured: adding a note reads `nextPos' from the configuration, gives it to
every card the note gets, and writes it back one higher -- once per note and
not once per card, which is why a cloze note's cards share a position and
stay together in the new queue instead of scattering through it."
  (let* ((conf (emacs-anki-elisp-db--col-json db "conf" 'array))
         (position (or (alist-get 'nextPos conf) 1))
         (updated (copy-alist conf)))
    (setf (alist-get 'nextPos updated) (1+ position))
    (emacs-anki-elisp-db-set-col-json db "conf" updated)
    position))

(defun emacs-anki-elisp-note--last-deck-key (notetype-id)
  "Return the configuration key naming NOTETYPE-ID's last deck."
  (intern (format "_nt_%s_lastDeck" notetype-id)))

(defun emacs-anki-elisp-note--last-deck (db notetype-id)
  "Return the deck a note of NOTETYPE-ID was last added to in DB, or nil.

An edit's new card goes there when its siblings name no deck.  It is the
configuration entry adding a note writes, not the notetype's `did': measured
against Anki 26.08.1, a notetype with no entry sends the card to deck 1."
  (alist-get (emacs-anki-elisp-note--last-deck-key notetype-id)
             (emacs-anki-elisp-db-config db)))

(defun emacs-anki-elisp-note--remember-adding (db notetype-id deck)
  "Record in DB that a note of NOTETYPE-ID was just added to DECK.

rslib's add_note_inner: the notetype's last deck, the deck's last notetype,
and the current notetype -- which is what the next add with no notetype
named uses."
  (let ((conf (copy-alist (emacs-anki-elisp-db--col-json db "conf" 'array))))
    (setf (alist-get (emacs-anki-elisp-note--last-deck-key notetype-id) conf) deck
          (alist-get (intern (format "_deck_%s_lastNotetype" deck)) conf) notetype-id
          (alist-get 'curModel conf) notetype-id)
    (emacs-anki-elisp-db-set-col-json db "conf" conf)))

(defun emacs-anki-elisp-note--insert-card (db note-id deck ordinal now position)
  "Write a new card of note NOTE-ID at ORDINAL in DECK of DB, and return its id.

A new card as Anki writes one, measured: nothing scheduled, unsent, placed at
new-card POSITION, and `data' the string `{}' rather than empty."
  (let ((id (emacs-anki-elisp-db-free-id db "cards" (* 1000 now))))
    (sqlite-execute
     (emacs-anki-elisp-db-handle db)
     "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,?,?,?,0,0,?,0,0,0,0,0,0,0,0,'{}')"
     (list id note-id deck ordinal now emacs-anki-elisp-note--unsent position))
    id))

(defun emacs-anki-elisp-note--deck-for-adding (db deck)
  "Return DECK when DB holds it as a normal deck, and deck 1 otherwise.
Anki's deck_for_adding: a deck that does not exist, or is filtered, cannot
take a new card, and the card goes to the default deck instead."
  (let ((row (and (integerp deck) (> deck 0) (emacs-anki-elisp-db-deck db deck))))
    (if (and row (memql (alist-get 'dyn row) '(nil 0)))
        deck
      1)))

(defun emacs-anki-elisp-note--template-deck (model ordinal)
  "Return the deck MODEL's template ORDINAL sends its cards to, or nil."
  (let* ((templates (append (alist-get 'tmpls model) nil))
         (template (or (seq-find (lambda (tmpl) (eql (alist-get 'ord tmpl) ordinal))
                                 templates)
                       (nth ordinal templates)))
         (deck (alist-get 'did template)))
    (and (integerp deck) (> deck 0) deck)))

(defun emacs-anki-elisp-note--generate (db note-id model fields now target)
  "Create the cards note NOTE-ID in DB should have and does not; return their ids.

Placement follows rslib/src/notetype/cardgen.rs.  A new card of a standard
notetype goes to its template's deck when the template names one; otherwise
to the deck every existing card calls home, when they agree; otherwise to
TARGET -- the deck a new note was added to, or the notetype's last deck for
an edit.  Whatever that is, a deck that is missing or filtered is replaced by
deck 1.  A card's home is `odid' when it sits in a filtered deck, so a sibling
there never strands the new card in the filtered deck.

Any existing new card lends its position (`odue' when filtered); without one
the collection's next position is taken, once for all the cards made here.

A note left with no card at all is given card 0, as Anki gives it one, and
nothing is deleted: a card an edit no longer explains stays, as in Anki."
  (let* ((existing (sqlite-select
                    (emacs-anki-elisp-db-handle db)
                    "select ord, case odid when 0 then did else odid end, \
case when type = 0 then (case when odid != 0 then odue else due end) end \
from cards where nid = ? order by id"
                    (list note-id)))
         (have (mapcar #'car existing))
         (homes (delete-dups (mapcar #'cadr existing)))
         (home (and (= (length homes) 1) (car homes)))
         (lent (seq-some #'caddr existing))
         (cloze (eql (alist-get 'type model) 1))
         (missing (seq-remove (lambda (ordinal) (memql ordinal have))
                              (emacs-anki-elisp-note-wanted-ordinals model fields)))
         (position lent)
         (ids nil))
    (when (and (null have) (null missing))
      (setq missing '(0)))
    (dolist (ordinal missing (nreverse ids))
      (unless position
        (setq position (emacs-anki-elisp-note--next-position db)))
      (push (emacs-anki-elisp-note--insert-card
             db note-id
             (emacs-anki-elisp-note--deck-for-adding
              db (or (and (not cloze) (emacs-anki-elisp-note--template-deck model ordinal))
                     home target))
             ordinal now position)
            ids))))

(defun emacs-anki-elisp-note-update (db note-id &rest options)
  "Change note NOTE-ID in DB.  Return what the edit did, as a plist.

OPTIONS carries `:fields', an alist of field name to new text, `:tags', the
note's tags in full, and `:now', the second it happened.  Fields not named
keep what they had, and leaving `:tags' out leaves the tags alone -- editing
one field is not a request to clear them.

Everything happens together.  A note whose fields moved but whose cards did
not is a note the user sees half-edited."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (now (or (plist-get options :now) (floor (float-time))))
         ;; Fields and tags are read as bytes: `sqlite-select' would turn a
         ;; stored carriage return into a newline, and this edit writes the
         ;; fields it read straight back.
         (row (mapcar (lambda (value)
                        (if (stringp value) (emacs-anki-elisp-db-text value) value))
                      (car (sqlite-select handle "select mid, cast(flds as blob), \
cast(tags as blob) from notes where id = ?" (list note-id))))))
    (unless row
      (user-error "No note %s in this collection" note-id))
    (let ((model (emacs-anki-elisp-db-model db (nth 0 row))))
      ;; Without the notetype there are no field names, and an edit that asked
      ;; only to change the tags would join an empty field list and commit the
      ;; empty string over every field -- silently, marked unsent, and uploaded
      ;; on the next sync with no way back.
      (unless model
        (user-error "Note %s is of notetype %s, which this collection does not \
have" note-id (nth 0 row)))
      (let ((names (emacs-anki-elisp-note--field-names model))
            (current (split-string (or (nth 1 row) "") (string 31))))
        ;; Fewer fields than the notetype declares is an ordinary state -- a
        ;; notetype that just gained one -- and they are padded.  More is not,
        ;; and trimming them would commit the loss and upload it.
        (when (> (length current) (length names))
          (user-error "Note %s holds %d fields and its notetype declares %d; \
Anki's database check repairs that, and an edit will not guess which to drop"
                      note-id (length current) (length names)))
        (let* ((fields (emacs-anki-elisp-note--apply-fields
                        names current (plist-get options :fields)))
               (tags (if (plist-member options :tags)
                         (emacs-anki-elisp-note--tags-string
                          (plist-get options :tags)
                          (emacs-anki-elisp-note--known-tags db))
                       (nth 2 row))))
          (if (and (equal fields (emacs-anki-elisp-note--apply-fields names current nil))
                   (or (not (plist-member options :tags))
                       (equal (mapcar (lambda (tag) (format "%s" tag))
                                      (plist-get options :tags))
                              (split-string (or (nth 2 row) "") " " t))))
              ;; Nothing differs, so nothing is written: Anki leaves `mod'
              ;; and `usn' alone, and stamping them would queue an upload
              ;; that changes nothing -- which the reading backends, sending
              ;; the same position again and again, would do constantly.
              ;; Anki compares the fields and tags as given, before
              ;; cleaning them, so reordering tags is a change.
              (list :fields (length fields) :cards-created 0)
            (let ((fields (mapcar #'emacs-anki-elisp-note--clean-field fields)))
              (emacs-anki-elisp-db-transaction
               db
               (lambda ()
                 (sqlite-execute
                  handle
                  "update notes set flds = ?, tags = ?, sfld = ?, csum = ?, mod = ?, \
usn = ? where id = ?"
                  (list (string-join fields (string 31)) tags
                        (emacs-anki-elisp-note-sort-text model fields)
                        (emacs-anki-elisp-note-checksum
                         (emacs-anki-elisp-note-checksum-text fields))
                        now emacs-anki-elisp-note--unsent note-id))
                 (when (plist-member options :tags)
                   (emacs-anki-elisp-note--register-tags db tags))
                 (let ((made (length (emacs-anki-elisp-note--generate
                                      db note-id model fields now
                                      (emacs-anki-elisp-note--last-deck
                                       db (alist-get 'id model))))))
                   (emacs-anki-elisp-db-touch db)
                   (list :fields (length fields) :cards-created made)))))))))))


;;; Creating

(defun emacs-anki-elisp-note--notetype (db name)
  "Return the notetype of DB called NAME, or the current one when NAME is nil.

The current one is the notetype `conf.curModel' names, as the bridge's
`models.current()' uses.  A name that matches nothing is refused by name
rather than replaced by the current notetype: the caller's fields were
written for the type it asked for.

NAME is trimmed the bridge's own way -- `note_type_name = str(args.get(
\"noteType\") or ...).strip()' runs before the note type is ever looked up
-- so a name padded with Python whitespace, U+001C-U+001F included, still
finds an unpadded match; see `emacs-anki-elisp-note--bridge-whitespace'."
  (let ((models (mapcar #'cdr (emacs-anki-elisp-db-models db))))
    (if (and name (not (string-empty-p (emacs-anki-elisp-note--bridge-trim (format "%s" name)))))
        (or (cdr (emacs-anki-elisp-db-find-named
                  (emacs-anki-elisp-db-models db)
                  (emacs-anki-elisp-note--bridge-trim (format "%s" name))))
            (user-error "No note type called %s in this collection" name))
      (let ((conf (emacs-anki-elisp-db-config db)))
        ;; `models.current()': a missing `curModel' raises, and one naming a
        ;; notetype that is gone falls back to the first by name, which
        ;; Anki's notetype table orders ignoring case.
        (unless (assq 'curModel conf)
          (user-error "This collection has no current note type; name one"))
        (or (emacs-anki-elisp-db-model db (alist-get 'curModel conf))
            (car (sort (copy-sequence models)
                       (lambda (a b) (string< (downcase (alist-get 'name a))
                                              (downcase (alist-get 'name b))))))
            (user-error "This collection has no note types"))))))

(defconst emacs-anki-elisp-note--white-space
  "\t-\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000"
  "Rust's `char::is_whitespace' -- Unicode's White_Space -- as the inside of a
regexp character class.")

(defconst emacs-anki-elisp-note--deck-step-edge
  (concat "[" emacs-anki-elisp-note--white-space ":]+")
  "What Anki trims from each end of a deck name's step: whitespace and colons.")

(defconst emacs-anki-elisp-note--bridge-whitespace
  (concat emacs-anki-elisp-note--white-space (string #x1c #x1d #x1e #x1f))
  "Python's whitespace -- the bridge's own `str.strip()' set -- as the
inside of a regexp character class: Unicode's White_Space
(`emacs-anki-elisp-note--white-space') plus U+001C-U+001F, which are not
`White_Space=Yes' but which Python's `str.isspace' also treats as
whitespace.")

(defconst emacs-anki-elisp-note--bridge-strip
  (concat "\\`[" emacs-anki-elisp-note--bridge-whitespace "]*\\'")
  "Matches a deck name the bridge's `str.strip()' leaves empty.
Python's whitespace, which adds U+001C to U+001F to Unicode's.")

(defun emacs-anki-elisp-note--bridge-trim (string)
  "Trim leading and trailing Python whitespace from STRING, as `str.strip'."
  (string-trim string
               (concat "[" emacs-anki-elisp-note--bridge-whitespace "]+")
               (concat "[" emacs-anki-elisp-note--bridge-whitespace "]+")))

(defun emacs-anki-elisp-note--deck-name (name known)
  "Return deck NAME spelled as Anki stores it, given KNOWN deck names.

rslib's normalized_deck_name_component, applied to each `::' step: composed
to NFC, every ASCII control character removed, then Unicode whitespace and
colons trimmed from both ends, and a step left empty called `blank'.
Measured against Anki 26.08.1: ` a :: b: ' is `a::b', `a:::b' is `a::b' and
`a::' followed by a no-break space and `::b' is `a::blank::b'.  As much of
the path as an existing deck already spells keeps that spelling --
`parent::New' beside `Parent' is `Parent::New' -- which is the rule tags
follow, so it is the same function."
  (emacs-anki-elisp-note--canonical-tag
   (mapconcat (lambda (step)
                (let ((clean (string-trim
                              (replace-regexp-in-string
                               emacs-anki-elisp-note--tag-strip ""
                               (ucs-normalize-NFC-string step))
                              emacs-anki-elisp-note--deck-step-edge
                              emacs-anki-elisp-note--deck-step-edge)))
                  (if (string-empty-p clean) "blank" clean)))
              (split-string (format "%s" name) "::")
              "::")
   known))

(defun emacs-anki-elisp-note--deck-row (id name now)
  "Return a new normal deck ID called NAME, in the shape schema 11 stores.
Every key and value was read back from a deck Anki 26.08.1 created."
  `((browserCollapsed . t) (collapsed . t) (conf . 1) (desc . "")
    (desiredRetention . :null) (dyn . 0) (extendNew . 0) (extendRev . 0)
    (id . ,id) (lrnToday . [0 0]) (mod . ,now) (name . ,name)
    (newLimit . :null) (newLimitToday . :null) (newToday . [0 0])
    (revToday . [0 0]) (reviewLimit . :null) (reviewLimitToday . :null)
    (timeToday . [0 0]) (usn . ,emacs-anki-elisp-note--unsent)))

(defconst emacs-anki-elisp-note--deck-new-steps-limit 11
  "The most steps of a deck path that can be created at once.
rslib's first_existing_parent gives up after walking this many missing
ancestors; measured, the limit counts only the steps that do not exist yet.")

(defun emacs-anki-elisp-note--deck-by-name (db name now)
  "Return the id of DB's deck called NAME, creating it and its parents.

Measured: a name that does not exist is created, and so is every missing
ancestor, parent first; lookup ignores case.  Creating a deck the caller did
not obviously ask for is what the other backend does, and the two have to
answer one call the same way.

A new deck is refused, as Anki refuses it, when its nearest existing
ancestor is a filtered deck, or when more than
`emacs-anki-elisp-note--deck-new-steps-limit' of its steps are new."
  (when (string-match-p emacs-anki-elisp-note--bridge-strip (format "%s" name))
    (user-error "note_create needs a deck id or a deck name"))
  (let* ((decks (emacs-anki-elisp-db--col-json db "decks" 'array))
         (known (mapcar (lambda (entry) (alist-get 'name (cdr entry))) decks))
         (steps (split-string (emacs-anki-elisp-note--deck-name name known) "::"))
         (row-at (lambda (depth)
                   ;; The name already carries every existing ancestor's
                   ;; spelling, so matching ignoring case would only restate it.
                   (let ((path (string-join (seq-take steps depth) "::")))
                     (seq-find (lambda (entry) (equal (alist-get 'name (cdr entry)) path))
                               decks))))
         (found nil)
         (changed nil))
    (unless (funcall row-at (length steps))
      (let ((depth (1- (length steps))))
        (while (and (> depth 0) (not (funcall row-at depth)))
          (setq depth (1- depth)))
        (when (> (- (length steps) depth) emacs-anki-elisp-note--deck-new-steps-limit)
          (user-error "Deck %s is nested too deeply to create"
                      (string-join steps "::")))
        (when (and (> depth 0)
                   (not (memql (alist-get 'dyn (cdr (funcall row-at depth))) '(nil 0))))
          (user-error "Filtered deck %s cannot have child decks"
                      (string-join (seq-take steps depth) "::")))))
    (dotimes (index (length steps))
      (let ((entry (funcall row-at (1+ index))))
        (if entry
            (setq found (alist-get 'id (cdr entry)))
          (let ((id (* 1000 now)))
            (while (assq (intern (number-to-string id)) decks)
              (setq id (1+ id)))
            (setq decks (append decks
                                (list (cons (intern (number-to-string id))
                                            (emacs-anki-elisp-note--deck-row
                                             id (string-join (seq-take steps (1+ index)) "::")
                                             now))))
                  found id
                  changed t)))))
    (when changed
      (emacs-anki-elisp-db-set-col-json db "decks" decks))
    found))

(defun emacs-anki-elisp-note--deck (db deck-id deck-name now)
  "Return the deck a new note goes in: DECK-ID if given, else DECK-NAME."
  (cond
   (deck-id
    (unless (and (integerp deck-id) (> deck-id 0))
      (user-error "Deck id must be a positive integer, not %S" deck-id))
    ;; Not checked: the bridge passes the id through, and Anki files the
    ;; cards in deck 1 while remembering the id asked for.
    deck-id)
   (deck-name (emacs-anki-elisp-note--deck-by-name db deck-name now))
   (t (user-error "note_create needs a deck id or a deck name"))))

(defun emacs-anki-elisp-note--build-fields (names given)
  "Return the fields of a new note with NAMES, filled from GIVEN.

Every unknown name is refused in one message, sorted, which is what the
bridge does: failing on the first would make a caller fix them one round
trip at a time."
  (let ((unknown (sort (seq-remove (lambda (name) (member name names))
                                   (mapcar (lambda (entry) (format "%s" (car entry)))
                                           given))
                       #'string<)))
    (when unknown
      (user-error "Unknown fields for note type: %s" (string-join unknown ", "))))
  (mapcar #'emacs-anki-elisp-note--clean-field
          (emacs-anki-elisp-note--apply-fields names nil given)))

(defun emacs-anki-elisp-note--duplicate-p (db note-id model fields)
  "Return non-nil when another note of MODEL in DB has NOTE-ID's first field.

Anki compares the stripped first field among notes of one type, and reports
the match without refusing the note."
  (let ((text (emacs-anki-elisp-note-checksum-text fields)))
    ;; A first field that strips to nothing is reported empty, never duplicate.
    (and (not (string-match-p (concat "\\`[" emacs-anki-elisp-note--white-space "]*\\'")
                              text))
         (seq-some (lambda (row)
                     (equal (emacs-anki-elisp-note-checksum-text
                             (split-string (emacs-anki-elisp-db-text (car row)) (string 31)))
                            text))
                   (sqlite-select (emacs-anki-elisp-db-handle db)
                                  "select cast(flds as blob) from notes where mid = ? \
and csum = ? and id != ?"
                                  (list (alist-get 'id model)
                                        (emacs-anki-elisp-note-checksum text)
                                        note-id))))))

(defun emacs-anki-elisp-note--cloze-field-names (model)
  "Return the names of the fields MODEL's question templates run `cloze' on.

Only the question side counts, measured against Anki 26.8.1: a field that
only an answer template clozes is not a cloze field.  `{{type:cloze:Name}}'
counts, because a filter chain's last element is the field and any earlier
one may be `cloze'."
  (let ((names nil))
    (dolist (template (alist-get 'tmpls model))
      (let ((qfmt (or (alist-get 'qfmt template) "")) (start 0))
        (while (string-match "{{\\([^{}]*\\)}}" qfmt start)
          (let ((parts (split-string (match-string 1 qfmt) ":")))
            (when (member "cloze" (butlast parts))
              (push (string-trim (car (last parts))) names)))
          (setq start (match-end 0)))))
    names))

(defun emacs-anki-elisp-note--cloze-misplaced-p (model fields)
  "Return non-nil when FIELDS hold a cloze deletion MODEL cannot use.

A standard note type has no use for one anywhere.  A cloze note type needs one
in a field its question template clozes, and has no use for one in any other
field.  Anki answers a different number for each of these three cases; every
caller here treats them alike, so they are one answer."
  (let* ((names (emacs-anki-elisp-note--field-names model))
         (clozed (lambda (index)
                   (and (emacs-anki-elisp-note--cloze-ordinals-in
                         (or (nth index fields) ""))
                        t)))
         (indices (number-sequence 0 (1- (length names)))))
    (if (eql (alist-get 'type model) 1)
        (let ((cloze-names (emacs-anki-elisp-note--cloze-field-names model)))
          (or (cl-some (lambda (i) (and (not (member (nth i names) cloze-names))
                                        (funcall clozed i)))
                       indices)
              (not (cl-some (lambda (i) (and (member (nth i names) cloze-names)
                                             (funcall clozed i)))
                            indices))))
      (cl-some clozed indices))))

(defun emacs-anki-elisp-note-fields-state (db model fields)
  "Return what Anki's `fields_check' finds in a new note of MODEL holding FIELDS.

One of `empty', `unusable' (a cloze deletion where the note type cannot use
it, or none where it needs one), `duplicate' or `normal', checked in that
order -- measured: a cloze note whose first field is empty is empty, and a
duplicate that also holds a stray cloze deletion is unusable.  Empty is the
first field stripped of markup and Unicode whitespace, so `<br>' and
`&nbsp;' are empty and a zero width space is not."
  (cond
   ((string-match-p (concat "\\`[" emacs-anki-elisp-note--white-space "]*\\'")
                    (emacs-anki-elisp-note-checksum-text fields))
    'empty)
   ((emacs-anki-elisp-note--cloze-misplaced-p model fields) 'unusable)
   ((emacs-anki-elisp-note--duplicate-p db 0 model fields) 'duplicate)
   (t 'normal)))

(defun emacs-anki-elisp-note-create (db &rest options)
  "Add a note to DB.  Return what was made, as a plist.

OPTIONS: `:deck-id' or `:deck' (a name, created when missing), `:notetype'
(a name; nil uses the current one), `:fields' (an alist of field name to
text, not empty), `:tags' and `:now', the second it happened.

Answers `:note-id', `:deck-id', `:notetype', `:card-ids', `:cards-created'
and `:duplicate'.  Everything is one transaction, deck creation included, so a
refused or failed note leaves no deck, position or tag behind."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (now (or (plist-get options :now) (floor (float-time))))
         (given (plist-get options :fields)))
    (unless (and (consp given) given)
      (user-error "note_create needs at least one field"))
    (emacs-anki-elisp-db-transaction
     db
     (lambda ()
       ;; Inside the transaction: a note type the spec creates is part of this
       ;; note, and goes if the note is refused.  The bridge creates it with
       ;; template and css updates off, and so does this.
       (when (plist-get options :notetype-spec)
         (emacs-anki-elisp-notetype-ensure db (plist-get options :notetype-spec)
                                           :update-templates nil :update-css nil
                                           :now now))
       (let* ((model (emacs-anki-elisp-note--notetype db (plist-get options :notetype)))
              (names (emacs-anki-elisp-note--field-names model))
              (fields (emacs-anki-elisp-note--build-fields names given)))
         (let* ((deck (emacs-anki-elisp-note--deck
                       db (plist-get options :deck-id) (plist-get options :deck) now))
                (tags (emacs-anki-elisp-note--tags-string
                       (plist-get options :tags)
                       (emacs-anki-elisp-note--known-tags db)))
                (note-id (emacs-anki-elisp-db-free-id db "notes" (* 1000 now))))
           (sqlite-execute
            handle
            "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) \
values (?,?,?,?,?,?,?,?,?,0,'')"
            (list note-id (emacs-anki-elisp-guid-new) (alist-get 'id model) now
                  emacs-anki-elisp-note--unsent tags
                  (string-join fields (string 31))
                  (emacs-anki-elisp-note-sort-text model fields)
                  (emacs-anki-elisp-note-checksum
                   (emacs-anki-elisp-note-checksum-text fields))))
           (emacs-anki-elisp-note--register-tags db tags)
           ;; The same placement an edit uses, with the deck asked for as the
           ;; target; a note earning no card still gets card 0 there.
           (let ((card-ids (emacs-anki-elisp-note--generate
                            db note-id model fields now deck)))
             (emacs-anki-elisp-note--remember-adding db (alist-get 'id model) deck)
             (emacs-anki-elisp-db-touch db)
             (list :note-id note-id
                   :deck-id deck
                   :notetype (alist-get 'name model)
                   :card-ids card-ids
                   :cards-created (length card-ids)
                   :duplicate (and (emacs-anki-elisp-note--duplicate-p
                                    db note-id model fields)
                                   t)))))))))

;;; Removing

(defun emacs-anki-elisp-note--bury (db id type)
  "Leave one unsent grave of TYPE for ID in DB.

Ids are reused, so ID may already have a grave from a row removed before.
Schema 11 does not key the table, and a second row would send the removal
twice; Anki's schema-18 key keeps one, and so does this -- marked unsent,
where Anki keeps the old row's usn and never sends the new removal."
  (let ((handle (emacs-anki-elisp-db-handle db)))
    (sqlite-execute handle "delete from graves where oid = ? and type = ?" (list id type))
    (sqlite-execute handle "insert into graves (usn, oid, type) values (?, ?, ?)"
                    (list emacs-anki-elisp-note--unsent id type))))

(defun emacs-anki-elisp-notes-delete (db note-ids)
  "Remove the notes NOTE-IDS from DB with their cards; return how many were asked.

Each removed row leaves a grave -- type 0 for a card, 1 for the note -- at the
unsent update number whatever the collection's own is, so the next sync tells
the server instead of the rows coming back.  An id that is not there, or one
already removed, is a no-op rather than an error.  The count is the number
asked for, as the bridge reports it, so it acknowledges the request rather
than measuring it."
  (let ((ids (append note-ids nil))
        (handle (emacs-anki-elisp-db-handle db)))
    (unless ids
      (user-error "notes_delete needs at least one note id"))
    (dolist (id ids)
      (unless (integerp id)
        (user-error "Note ids are integers, not %S" id)))
    (emacs-anki-elisp-db-transaction
     db
     (lambda ()
       (let ((removed nil))
         (dolist (id ids)
           (when (sqlite-select handle "select 1 from notes where id = ?" (list id))
             (dolist (card (sqlite-select handle "select id from cards where nid = ?"
                                          (list id)))
               (emacs-anki-elisp-note--bury db (car card) 0))
             (sqlite-execute handle "delete from cards where nid = ?" (list id))
             (sqlite-execute handle "delete from notes where id = ?" (list id))
             (emacs-anki-elisp-note--bury db id 1)
             (setq removed t)))
         (when removed
           (emacs-anki-elisp-db-touch db))
         (length ids))))))


(provide 'emacs-anki-elisp-note)
;;; emacs-anki-elisp-note.el ends here
