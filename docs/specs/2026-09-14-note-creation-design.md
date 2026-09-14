# Making a note, and removing one

**Research:** `docs/research/2026-09-14-creating-and-deleting-notes.md`
**Contract:** `docs/requirements/2026-09-14-native-backend.allium`, and a new
paired contract written alongside this
**Builds on:** `docs/specs/2026-09-14-note-editing-design.md`

## Why now

The backend can change a note it already has. Everything still unbuilt from
the original request -- Image Occlusion, incremental reading, Memory Palace,
Learn Texts -- is a thing that *makes notes*. None of them can start until
something can add one. Deletion comes with it because a tool that can only
add is a tool nobody will point at their real collection.

## Scope

**In:** `note_create` and `notes_delete`, at the same level as `note_update`:
the rows, the cards, the graves, and the collection state that moves with
them.

**Out, and named:** changing a note's notetype, the "empty cards" tool,
bulk import, and undo. Each is its own slice. Undo in particular is not a
small addition -- Anki keeps an operation log this backend has no equivalent
of -- and pretending otherwise in a design that writes to a real collection
would be the wrong kind of optimism.

## Architecture

| File | Responsibility | New? |
|---|---|---|
| `emacs-anki-elisp-note.el` | Add, remove; the shared tag rule | changed |
| `emacs-anki-elisp-guid.el` | base91 of a random 64-bit integer | **new** |
| `emacs-anki-elisp.el` | Serve `note_create`, `notes_delete` | changed |

The guid encoder is its own file for the reason the zip reader is: it knows
nothing about Anki, it is a pure function of an integer, and a file that does
one thing is a file whose failure modes can be enumerated.

Everything else goes into `note.el` beside the editing it shares almost all
of its derivation with. A second module for adding would duplicate the sort
field, the checksum, the card generation and the tag rule, and then the two
would drift -- which is exactly the defect this slice has to fix.

## The shape the API already has

`scripts/emacs_anki_bridge.py` already serves both names, and the two backends
have to answer the same call the same way. Read out of it rather than
invented, because the last slice shipped a handler five in-tree callers could
not use and the reason was that nobody read what they send:

**`note_create`**

| argument | meaning |
|---|---|
| `deckId` | a positive integer, or |
| `deck` | a deck **name** -- and a name that does not exist is **created** |
| `fields` | an object of field name to value; must be **non-empty** |
| `noteType` / `notetype` / `model` | a notetype **name**; absent means the collection's current one |
| `tags` | optional list of strings, each trimmed, empties dropped |

Fields are named, not positional. A name the notetype does not have is
refused -- **all of them at once**, sorted, in one message
(`Unknown fields for note type: a, b`), which is friendlier than failing on
the first. A field the caller did not name is simply empty. So a wrong field
*count* cannot arise through this API: the note is built from the notetype and
only the named fields are filled.

It answers `{noteId, deckId, noteType, cardIds, cardsCreated}`.

**`notes_delete`** takes `noteIds`, a non-empty list, and answers
`{deleted: N}` where N is the number **asked for**, not the number that
existed. Deleting an id that was never there still counts.

Two of these are choices rather than facts about Anki, and this backend
matches them because matching the other backend is the point:

* creating a deck named but absent, which is a write the caller did not
  obviously ask for;
* reporting `deleted` as the requested count.

## Adding

`note_create` writes, all measured against Anki 26.08.1:

* **`id`** from the existing free-id allocator against `notes`, seeded with
  the current epoch millisecond. Anki bumps by one on collision and so does
  this.
* **`guid`** = base91 of `(random (expt 2 64))`, most significant digit
  first.
* **`mod`** epoch seconds, **`usn`** `-1`, **`flags`** `0`, **`data`** `""`.
* **`flds`** joined with `\x1f`, **`sfld`** and **`csum`** from the functions
  editing already uses -- the same ones, not a second copy, and `csum` from
  the first field rather than the sort field.
* **`tags`** through the shared normaliser, and registered in the collection.

Then the cards. `emacs-anki-elisp-note--generate` already works out which
ordinals a note wants and inserts the ones missing, so adding reuses it rather
than growing a second card builder.

**With one difference that the measurement forced.** A note that wants no
cards is still given card 0. Anki does this for a wholly empty note and for a
note that satisfies no template, and the reason is not cosmetic: a note with
no cards cannot be reached from any queue or browser row, so it would be lost
the moment it was written. The emptiness rule that governs editing does not
govern adding, and the code has to say so rather than let it emerge.

The bridge refuses an empty `fields` object outright, so the wholly-empty case
cannot arrive through the API -- but a note whose named fields are all empty
strings can, and it is the same situation.

`due` for each new card is the collection's `nextPos`, read once per note and
written back incremented -- **once per note, not once per card**, so a cloze
note's cards share a position and stay together in the new-card queue.

### What it refuses

An unknown field name, an unknown notetype name, a `deckId` that is not
positive, neither `deckId` nor `deck`, and an empty `fields` object -- each
naming what was wrong.

A **duplicate first field is not refused**, because Anki does not refuse it.
Anki's own editor only warns. The duplicate is reported back to the caller so
a front end can warn too, and the note is written.

## The tag rule, shared and corrected

Measuring the add path made the edit path checkable, and the edit path is
wrong. One normaliser now serves both:

1. Split every given tag on whitespace, so `"with space"` becomes two tags --
   Anki accepts it and splits it, and refusing it (which is what the code
   does today) rejects input Anki takes.
2. Drop empties.
3. Deduplicate, comparing case-insensitively, keeping the spelling seen first.
4. Sort, comparing case-insensitively.
5. Join with single spaces and wrap in one space at each end; no tags at all
   is the empty string, not `" "`.

A tab is deleted rather than split on, which is odd enough that it is
recorded in the research and implemented as measured rather than tidied.

**And a new tag is registered in the collection.** Schema 11 keeps the tag
list as a map of name to usn in the `col` row, and the upload sends exactly
the names marked `-1`. Today a tag created by an edit is written into
`notes.tags` and nowhere else, so it never reaches the server. Adding and
editing both register through one function.

## Removing

`notes_delete` takes note ids and, for each one that exists:

* deletes its `cards` rows and its `notes` row;
* writes a grave per card with `type` 0 and one per note with `type` 1, each
  at **`usn = -1`** regardless of the collection's own usn -- a grave is a
  pending local change like any other.

An id that is not there is a no-op, not an error, and so is removing the same
note twice; both were measured. The count reported back is the number asked
for rather than the number found, which is what the bridge reports -- so
`deleted` is an acknowledgement, not a measurement, and the tests say so. The deck is not touched, because deck counts
are derived from the cards rather than stored. No `deleted.txt` is written:
Anki 26.08.1 does not write one, and reviving a file older versions used
would be inventing a format.

All of it in one transaction, so a failure leaves the collection as it was.

## Error handling

Every refusal names what was wrong and what was expected, matching the
existing rules: an unknown deck, an unknown notetype, a field count
mismatch, a note id that is not an integer. Nothing is swallowed, and
nothing is half-written -- the transaction is the guarantee, and a test
injects a failure inside it to prove the guarantee rather than assert it.

## Testing

* Against a real collection: the row written for a new note matches the
  column-by-column shape the research recorded, including `data` being the
  string `"{}"` for a card and `""` for a note.
* A cloze note's two cards share one `due`, and `nextPos` advances by one.
* An empty note gets card 0; so does a note satisfying no template.
* A field count mismatch is refused and writes nothing.
* A duplicate first field is written and reported.
* The tag table above, case by case, against both `note_create` and
  `note_update` -- one rule means one test corpus.
* A tag new to the collection appears in the `col` row's tag map marked
  unsent, and the upload collector picks it up.
* Deletion leaves the right graves; a missing id and a repeat are no-ops.
* **Interop:** a collection this backend added and deleted notes in is
  handed to Anki's own database check, and the check finds nothing to
  repair -- the same judge the editing slice used, because passing our own
  tests only proves we agree with ourselves.
