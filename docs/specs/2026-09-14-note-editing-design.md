# Editing a note

**Research:** `docs/research/2026-09-14-editing-a-note.md`
**Contract:** `docs/requirements/2026-09-14-note-editing.allium`

## Why now

The backend studies and syncs, and cannot fix a typo. A user who spots one on
the card in front of them has to open Anki, which is the thing this backend
exists to do without. Editing is also the floor under nearly everything else
the project has been asked for -- image occlusion, incremental reading, a
memory palace -- because all of them make and change notes.

## Scope

**In:** `note_update`. Set a note's fields and tags, rewrite what is derived
from them, and generate the cards the note now needs.

**Out:** creating notes, deleting them, and changing a note's notetype. Each
is its own write path with its own ways of going wrong, and none is needed to
fix a typo. Also out: deleting cards that lost their reason to exist --
**Anki does not delete them either.** They become empty cards, which a
separate tool reports when the user asks.

## What an edit does

1. Replace the named fields. Fields not named keep what they had.
2. Replace the tags when tags were given; leave them when they were not.
3. Recompute `sfld` and `csum` from the field the notetype sorts on.
4. Stamp `mod`, and set `usn` to -1 so the next sync carries it.
5. Generate the cards the note should have and does not.

All of it in one transaction. A note whose fields moved but whose cards did
not is a note the user sees half-edited.

## Which cards it generates

Measured, and simpler than evaluating templates:

* **Standard notetypes** carry the rule in `req`: `[ordinal, "any" | "all",
  [field indices]]`. Generate that ordinal's card when any -- or all -- of
  those fields is non-empty.
* **Cloze notetypes** take their ordinals from the `{{cN::}}` markers, found
  **anywhere in the note**, not only in the field a `{{cloze:}}` filter
  names.

A generated card joins **its siblings' deck and their position**, which is
what Anki does: the probe moved a note's only card to another deck, edited
the note, and the new card followed it rather than going to the note's
original deck or to the current one. It is otherwise a new card --
`type=0, queue=0, ivl=0, factor=0, reps=0, lapses=0, data='{}'` -- and
carries `usn = -1`.

A note with no cards at all cannot happen through this path: a note only
reaches it by already existing.

## What counts as an empty field

Strip the tags; what is left counts unless it is only whitespace. So `<br>`
and `<div></div>` are empty and `&nbsp;` is not. One rule, used both here and
by the renderer's conditionals -- the renderer had it wrong about `&nbsp;`
until this was measured, and that fix ships ahead of this work.

## Architecture

| File | Responsibility | New? |
|---|---|---|
| `emacs-anki-elisp-html.el` | Strip HTML as Anki strips it. No Anki knowledge. | **new** |
| `emacs-anki-elisp-note.el` | The note write path and card generation | **new** |
| `emacs-anki-elisp-sync-apply.el` | Use the same sort field and checksum | changed |
| `emacs-anki-elisp.el` | Serve `note_update` | changed |

The stripper is its own file for the same reason the zip reader is: it knows
nothing about Anki, it is pure text in and text out, and its failure modes
are worth enumerating on their own.

## The sort field and the checksum, corrected

`sfld` is the field at the notetype's `sortf` index, stripped. `csum` is the
first eight hex digits of the SHA-1 of that, as an integer.

The sync path has been writing the raw first field and its hash. Anki's own
database check silently repairs both, so this has cost a browser sorting on
the wrong text and duplicate detection that did not match -- not data loss.
It is corrected here rather than left, because editing computes the same two
values and having one path right and the other wrong is worse than either.

## Error handling

* A note the collection does not hold is refused by name, and nothing is
  written.
* A field name the notetype does not have is refused, naming it, rather than
  silently dropped. A caller who misspells a field would otherwise be told
  the edit succeeded.
* Tags are stored the way Anki stores them: space separated, with a leading
  and trailing space. A tag containing a space would make that ambiguous, so
  it is refused.
* Everything happens in one transaction, so a failure part-way leaves the
  note as it was.

## Testing

* The stripper against the measured table, entry by entry.
* `req` in both forms, and cloze ordinals found outside the cloze field.
* A generated card joins its siblings' deck and position.
* An edit that removes a cloze ordinal leaves the card alone.
* Refusals: unknown note, unknown field, a tag with a space in it.
* Rollback: a failure during generation leaves the fields as they were.
* Interop: Anki 26.8.1 opens a collection edited here and its database check
  reports nothing to repair -- which is the check that would notice a wrong
  `sfld`, a wrong `csum`, or a card that should exist and does not.
