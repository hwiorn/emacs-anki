# What Anki does when a note is made, and when it is removed

**Measured against** Anki 26.08.1 (`refs/anki-linux`), by
`scripts/capture-anki-note-lifecycle.py`. Every number below was printed by
that script; nothing here is inferred from reading Anki's source.

The backend can already edit a note. It cannot make one or remove one, and
almost everything still unbuilt -- Image Occlusion, incremental reading,
Memory Palace -- is a thing that makes notes. So this is the measurement that
has to come before them.

## Making a note

### The row

```
notes: id, guid, mid, mod, usn, tags, flds, sfld, csum, flags, data
       1789368331011, 'E~R*!BXePz', 1789368331009, 1789368331, -1,
       ' alpha beta ', 'front one\x1fback one', 'front one', 3919822811, 0, ''
```

* **`id`** is the epoch millisecond of the add. Adding three notes in one
  millisecond produced `…016, …017, …018` -- the same bump-by-one free-id rule
  already used for `revlog`, so the allocator this project has is the right one.
* **`guid`** is base91 of a random integer and is **not fixed width**: over 40
  notes it came back 9 or 10 characters. Eighty-eight distinct characters
  appeared; the alphabet excludes `"`, `'` and `\`. All 40 were unique.
* **`mod`** is epoch *seconds*, `usn` is `-1`, `flags` is `0`, `data` is `''`.
* **`csum`** of an empty sort field is `3661210606`, which is `0xda39a3ee` --
  the first eight hex digits of the SHA-1 of the empty string. The rule has no
  special case for empty.

### The cards

```
cards: id, nid, did, ord, mod, usn, type, queue, due, ivl, factor,
       reps, lapses, left, odue, odid, flags, data
       …012, …011, <deck>, 0, 1789368331, -1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, '{}'
```

Everything scheduling-related is zero, `usn` is `-1`, and `data` is the string
`'{}'` rather than empty.

**`due` is a position, and it comes from the collection, not the card.** The
config key `nextPos` starts at 1; each *note* added takes the current value and
leaves it one higher. A cloze note with two ordinals produced two cards that
**share one `due`** (both `3`) and advanced `nextPos` by one. So the counter is
per note, not per card -- getting this wrong would scatter a note's cards
across the new-card queue instead of keeping them together.

### Anki accepts notes it cannot build a card for

This is the finding that changes the design. Two separate cases, both measured:

* A **wholly empty** Basic note was added without complaint: `flds` is
  `'\x1f'`, `sfld` is `''`, and it still got **one card, ordinal 0**.
* A notetype whose only template is `{{#Only}}{{Only}}{{/Only}}`, given a note
  that leaves `Only` empty, also got **one card, ordinal 0**.

So the emptiness rule that governs *editing* -- generate the cards the note
wants, which may be none -- does not govern *adding*. On add, a note that
wants no cards is given card 0 anyway, because a note with no cards is
unreachable and would be silently lost. `add_note` returned a normal change
count in both cases; it raised nothing.

### What it does refuse

A wrong field count, and only that:

```
note has 1 fields, expected 2   -> InvalidInput
note has 4 fields, expected 2   -> InvalidInput
```

A **duplicate first field is allowed.** Two notes with `Front` = `front one`
were both stored, with the same `csum`. `duplicate_or_empty()` reported the
duplicate, so the check exists -- but it is advice for the editor, not a
constraint on the collection.

### Tags are rewritten on the way in

The stored value is space-delimited **with a leading and trailing space**, and
a note with no tags stores `''` rather than `' '`. Between the caller and the
column, Anki:

| given | stored |
|---|---|
| `['  padded  ']` | `' padded '` |
| `['dup', 'dup']` | `' dup '` |
| `['Case', 'case']` | `' Case '` |
| `['with space']` | `' space with '` |
| `['a\tb']` | `' ab '` |
| `['zebra', 'apple', 'mango']` | `' apple mango zebra '` |
| `['b', 'A', 'c']` | `' A b c '` |
| `['10', '2', '1']` | `' 1 10 2 '` |

Read off that table: **a tag containing a space becomes two tags**, duplicates
collapse, the comparison for both deduplication and ordering is
case-insensitive while the stored spelling is the one first seen, a tab is
**deleted** rather than split on, and the sort is lexicographic on strings
(`1 10 2`, not `1 2 10`). `parent::child` survives intact.

`update_note` applies the same rewriting, so this is one rule for both paths --
which means the note-editing code already shipped is wrong about tags, and
that is recorded as a defect below rather than as new work.

Each distinct tag is also registered in the `tags` table with `usn = -1` and
`collapsed = 1`.

### The guid alphabet, taken from Anki rather than remembered

`guid64()` is base91 of a random 64-bit integer. The table was read out of the
running library by encoding 0..90, not from memory:

```
abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&()*+,-./:;<=>?@[]^_`{|}~
```

Ninety-one characters -- the printable ASCII set minus `"`, `'`, `\` and
space. Digits are **most significant first**: `base91(91)` is `"ba"`, not
`"ab"`. `base91(0)` is the **empty string**, which is why a guid can come back
9 characters instead of 10 and why a length check would be wrong.

Emacs can produce the input: `(random (expt 2 64))` returns a bignum on
Emacs 29.4, so no splicing of smaller draws is needed.

## Removing a note

`remove_notes` deletes the `notes` row and every `cards` row, and leaves a
grave for each:

```
graves (oid integer, type integer, usn integer, primary key (oid, type))
  <card id>, 0, -1
  <note id>, 1, -1
```

Type 0 is a card and type 1 is a note; one note removal left two rows, and
removing three notes with three cards left six. **`usn` is `-1` whatever the
collection's own usn is** -- forcing `col.usn` to 7 first changed nothing, so a
grave is a pending local change like any other and gets stamped at sync time.

Removing an id that is not there returns a zero count and writes no grave.
Removing the same note twice does the same. Both are safe no-ops rather than
errors.

The deck row is untouched -- neither `mtime_secs` nor `usn` moves, because deck
counts are derived from the cards rather than stored. Anki 26.08.1 writes **no
`deleted.txt`**; only `collection.anki2`, its WAL, and `collection.media` were
beside the collection afterwards. That file belonged to older versions and
must not be reproduced.

## What this settles

1. Card ids and note ids are allocated by the same free-id rule the backend
   already has.
2. `due` for a new card is `nextPos`, taken once per note and written back
   incremented.
3. Adding is not editing: an add that would produce no cards produces card 0.
4. Only a field-count mismatch is refused. Duplicates are not.
5. Tag normalisation is a single shared rule, and the backend does not
   implement it yet.
6. Deletion is note row + card rows + one grave each at `usn = -1`, and is
   idempotent.

## Defects found while measuring

Measuring the add path made the edit path testable against the same rule, and
two divergences fell out. Both are in the note editing already merged.

**1. Tags are not normalised.** `emacs-anki-elisp-note--tags-string`
(`lisp/emacs-anki-elisp-note.el:132`) joins what it is given with spaces after
refusing any tag containing whitespace. Against the table above:

* `["dup", "dup"]` is stored as `" dup dup "`; Anki stores `" dup "`.
* `["zebra", "apple"]` is stored in that order; Anki sorts, case-insensitively.
* `["with space"]` raises `user-error`; Anki accepts it and makes two tags.

The refusal is deliberate and documented, and it is the defensible half -- a
tag with a space in it is an ambiguity worth handing back to the caller rather
than silently resolving. The missing deduplication and ordering are not
defensible: they write a value Anki will rewrite the next time it touches the
note, which is the same class of defect as the sort field found earlier in the
same slice.

**2. A new tag is never registered in the collection.** Schema 11 keeps the
tag list as a map of name to usn in the `col` row, and
`emacs-anki-elisp-sync-collect--changed-tags`
(`lisp/emacs-anki-elisp-sync-collect.el:180`) uploads exactly the names marked
`-1` there. `emacs-anki-elisp-note-update` writes the tag into `notes.tags` and
touches that map nowhere, so **a tag created by editing a note is never sent to
the server.** The note arrives tagged and the tag itself does not exist as far
as the server is concerned, until something else rebuilds the list.

Both are listed here rather than fixed here: they belong to the note editing
contract, and that slice is under review as this is written.
