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
once a `}}' closes it, so `{{c1::unclosed' names nothing; openings past ten
deep are ignored while their closings still close; a `}}' with nothing open is
text."
  (let ((start 0) (open nil) (found nil) (case-fold-search nil))
    (while (string-match "{{c\\([0-9,]*\\)::\\|}}" text start)
      (let ((at (match-beginning 0)))
        (if (equal (match-string 0 text) "}}")
            (progn
              (setq start (+ at 2))
              (when open
                (dolist (n (pop open))
                  (unless (zerop n) (cl-pushnew n found)))))
          (let ((numbers (emacs-anki-elisp-note--cloze-numbers text)))
            (if numbers
                (progn
                  (when (< (length open) emacs-anki-elisp-note--cloze-depth)
                    (push numbers open))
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
  "Return VALUE as the text field NAME stores, or refuse naming NAME.

A number is written as its digits, because the Python bridge writes
`str(value)' and the four reading backends send a buffer position.  The two
backends have to store the same thing for the same call.

Anything else is refused rather than coerced.  The bridge would write
`str([1, 2])' into the note, and a field holding that is worse than an edit
that failed, because nothing reports it afterwards.

The field separator is refused for the reason a tag cannot hold one: writing
it gives the note more fields than its notetype has, and Anki's own check
repairs that by merging the extras with `; ' -- so the text is not merely
misfiled, it is rewritten."
  (let ((text (cond ((stringp value) value)
                    ((numberp value) (number-to-string value))
                    (t (user-error "Field %s takes text, not %S" name value)))))
    (when (string-search (string 31) text)
      (user-error "Field %s cannot hold the field separator" name))
    ;; Composed, as Anki composes every field before storing or deriving
    ;; from it: measured, `가' written as two jamo is stored as one syllable.
    (ucs-normalize-NFC-string text)))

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

(defun emacs-anki-elisp-note--generate (db note-id model fields now)
  "Create the cards note NOTE-ID in DB should have and does not.

A new card joins its siblings' deck -- measured: a note whose only card had
been moved elsewhere got its second card in that deck too, rather than in
the note's original one or in whichever deck happened to be current.

A sibling sitting in a filtered deck is the exception, and it is the one
worth spelling out.  Such a card keeps its home deck in `odid' and its real
position in `odue', while `did' is the filtered deck and `due' is a sort key
of Anki's own.  The new card joins the *home* deck: putting it in the
filtered deck with an `odid' of zero would leave it nowhere to return to, so
emptying that deck would strand it there permanently.

Where the card lands in the new queue depends on what the sibling is.  One
that is itself a new card lends its position.  One being reviewed has none to
lend -- its `due' is a day count, and a learning card's is a timestamp -- so
the collection's next position is taken instead.  Both measured: a sibling
with `type' 2 and `due' 500 produced a card at the collection's next
position, not at 500.

Nothing is deleted.  A card whose reason to exist an edit removed stays,
because Anki keeps it too."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (existing (sqlite-select handle "select ord, did, due, type, odid, odue \
from cards where nid = ? order by ord" (list note-id)))
         (have (mapcar #'car existing))
         (sibling (car existing))
         (filtered (and sibling (not (eql (nth 4 sibling) 0))))
         (deck (or (if filtered (nth 4 sibling) (nth 1 sibling)) 1))
         (position nil)
         (made 0))
    (dolist (ordinal (emacs-anki-elisp-note-wanted-ordinals model fields) made)
      (unless (memql ordinal have)
        (unless position
          (setq position
                (if (and sibling (eql (nth 3 sibling) 0))
                    (if filtered (nth 5 sibling) (nth 2 sibling))
                  (emacs-anki-elisp-note--next-position db))))
        (emacs-anki-elisp-note--insert-card db note-id deck ordinal now position)
        (setq made (1+ made))))))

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
                    (emacs-anki-elisp-note-checksum
                     (emacs-anki-elisp-note-checksum-text fields))
                    now emacs-anki-elisp-note--unsent note-id))
             (when (plist-member options :tags)
               (emacs-anki-elisp-note--register-tags db tags))
             (let ((made (emacs-anki-elisp-note--generate
                          db note-id model fields now)))
               (emacs-anki-elisp-db-touch db)
               (list :fields (length fields) :cards-created made)))))))))


;;; Creating

(defun emacs-anki-elisp-note--notetype (db name)
  "Return the notetype of DB called NAME, or the current one when NAME is nil.

The current one is the notetype `conf.curModel' names, as the bridge's
`models.current()' uses.  A name that matches nothing is refused by name
rather than replaced by the current notetype: the caller's fields were
written for the type it asked for."
  (let ((models (mapcar #'cdr (emacs-anki-elisp-db-models db))))
    (if (and name (not (string-empty-p (string-trim (format "%s" name)))))
        (or (seq-find (lambda (model)
                        (equal (alist-get 'name model) (string-trim (format "%s" name))))
                      models)
            (user-error "No note type called %s in this collection" name))
      (or (emacs-anki-elisp-db-model
           db (alist-get 'curModel (emacs-anki-elisp-db-config db)))
          (car models)
          (user-error "This collection has no note types")))))

(defun emacs-anki-elisp-note--deck-name (name known)
  "Return deck NAME spelled as Anki stores it, given KNOWN deck names.

Measured against Anki 26.08.1: composed to NFC, control characters removed,
each `::' step trimmed, an empty step filled with `blank', and as much of the
path as an existing deck already spells keeping that spelling --
` Spaced :: Out ' is `Spaced::Out', `a::::b' is `a::blank::b' and
`parent::New' beside `Parent' is `Parent::New'.  The same path rule tags
follow, so it is the same function."
  (let* ((cleaned (replace-regexp-in-string
                   emacs-anki-elisp-note--tag-strip ""
                   (ucs-normalize-NFC-string (format "%s" name))))
         (steps (mapcar #'string-trim (split-string cleaned "::"))))
    (emacs-anki-elisp-note--canonical-tag
     (emacs-anki-elisp-note--tag-blanks (string-join steps "::"))
     known)))

(defun emacs-anki-elisp-note--deck-row (id name now)
  "Return a new normal deck ID called NAME, in the shape schema 11 stores.
Every key and value was read back from a deck Anki 26.08.1 created."
  `((browserCollapsed . t) (collapsed . t) (conf . 1) (desc . "")
    (desiredRetention . :null) (dyn . 0) (extendNew . 0) (extendRev . 0)
    (id . ,id) (lrnToday . [0 0]) (mod . ,now) (name . ,name)
    (newLimit . :null) (newLimitToday . :null) (newToday . [0 0])
    (revToday . [0 0]) (reviewLimit . :null) (reviewLimitToday . :null)
    (timeToday . [0 0]) (usn . ,emacs-anki-elisp-note--unsent)))

(defun emacs-anki-elisp-note--deck-by-name (db name now)
  "Return the id of DB's deck called NAME, creating it and its parents.

Measured: a name that does not exist is created, and so is every missing
ancestor, parent first; lookup ignores case.  Creating a deck the caller did
not obviously ask for is what the other backend does, and the two have to
answer one call the same way."
  (let* ((decks (emacs-anki-elisp-db--col-json db "decks" 'array))
         (known (mapcar (lambda (entry) (alist-get 'name (cdr entry))) decks))
         (full (emacs-anki-elisp-note--deck-name name known))
         (steps (split-string full "::"))
         (found nil)
         (changed nil))
    (when (string-empty-p (string-trim (format "%s" name)))
      (user-error "note_create needs a deck id or a deck name"))
    (dotimes (depth (length steps))
      (let* ((path (string-join (seq-take steps (1+ depth)) "::"))
             ;; `full' already carries every existing ancestor's spelling, so
             ;; matching ignoring case here would only restate that.
             (entry (seq-find (lambda (entry)
                                (equal (alist-get 'name (cdr entry)) path))
                              decks)))
        (if entry
            (setq found (alist-get 'id (cdr entry)))
          (let ((id (* 1000 now)))
            (while (assq (intern (number-to-string id)) decks)
              (setq id (1+ id)))
            (setq decks (append decks
                                (list (cons (intern (number-to-string id))
                                            (emacs-anki-elisp-note--deck-row
                                             id path now))))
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
    (unless (emacs-anki-elisp-db-deck db deck-id)
      (user-error "No deck %s in this collection" deck-id))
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
  (emacs-anki-elisp-note--apply-fields names nil given))

(defun emacs-anki-elisp-note--duplicate-p (db note-id model fields)
  "Return non-nil when another note of MODEL in DB has NOTE-ID's first field.

Anki compares the stripped first field among notes of one type, and reports
the match without refusing the note."
  (let ((text (emacs-anki-elisp-note-checksum-text fields)))
    (seq-some (lambda (row)
                (equal (emacs-anki-elisp-note-checksum-text
                        (split-string (emacs-anki-elisp-db-text (car row)) (string 31)))
                       text))
              (sqlite-select (emacs-anki-elisp-db-handle db)
                             "select cast(flds as blob) from notes where mid = ? \
and csum = ? and id != ?"
                             (list (alist-get 'id model)
                                   (emacs-anki-elisp-note-checksum text)
                                   note-id)))))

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
    (let* ((model (emacs-anki-elisp-note--notetype db (plist-get options :notetype)))
           (names (emacs-anki-elisp-note--field-names model))
           (fields (emacs-anki-elisp-note--build-fields names given)))
      (emacs-anki-elisp-db-transaction
       db
       (lambda ()
         (let* ((deck (emacs-anki-elisp-note--deck
                       db (plist-get options :deck-id) (plist-get options :deck) now))
                (tags (emacs-anki-elisp-note--tags-string
                       (plist-get options :tags)
                       (emacs-anki-elisp-note--known-tags db)))
                (note-id (emacs-anki-elisp-db-free-id db "notes" (* 1000 now)))
                ;; Adding is not editing: a note whose content earns no card
                ;; is still given card 0, because a note with no cards can be
                ;; reached from nowhere.  Editing leaves such a note alone.
                (ordinals (or (emacs-anki-elisp-note-wanted-ordinals model fields)
                              '(0)))
                (position (emacs-anki-elisp-note--next-position db)))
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
           (let ((card-ids (mapcar (lambda (ordinal)
                                     (emacs-anki-elisp-note--insert-card
                                      db note-id deck ordinal now position))
                                   ordinals)))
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
               (sqlite-execute handle "insert into graves (usn, oid, type) values (?, ?, 0)"
                               (list emacs-anki-elisp-note--unsent (car card))))
             (sqlite-execute handle "delete from cards where nid = ?" (list id))
             (sqlite-execute handle "delete from notes where id = ?" (list id))
             (sqlite-execute handle "insert into graves (usn, oid, type) values (?, ?, 1)"
                             (list emacs-anki-elisp-note--unsent id))
             (setq removed t)))
         (when removed
           (emacs-anki-elisp-db-touch db))
         (length ids))))))


(provide 'emacs-anki-elisp-note)
;;; emacs-anki-elisp-note.el ends here
