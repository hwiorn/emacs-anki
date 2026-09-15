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
| `['::a']` | `' blank::a '` |
| `['x::::y']` | `' x::blank::y '` |
| `['MARKED']`, with `marked` registered | `' marked '` |
| `['b', 'A', 'c']` | `' A b c '` |
| `['10', '2', '1']` | `' 1 10 2 '` |

Read off that table: **a tag containing a space becomes two tags**, duplicates
collapse, the comparison for both deduplication and ordering is
case-insensitive, a tab is **deleted** rather than split on, the sort is
lexicographic on strings (`1 10 2`, not `1 2 10`), and a nameless step in a
hierarchical tag is filled with the literal word `blank`.

**The stored spelling is the one the collection already holds**, not the one
first seen in the call. That distinction was missed on the first pass and is
the one that matters: with `marked` registered, a note tagged `MARKED` stores
` marked `. Only a tag the collection has never seen keeps what the caller
wrote, and then the first spelling in the call wins. The match is on the whole
tag -- `jp::core` being registered leaves `JP::Other` alone.

**The match runs on `::` boundaries, not on the whole tag.** The longest
registered tag that is an ancestor path of the one being written decides how
that much of it is spelled, and the rest keeps the caller's:

| registered | given | stored |
|---|---|---|
| `jp` | `JP::Other` | `jp::Other` |
| `a`, `a::b` | `A::B::c` | `a::b::c` |
| `a` | `A::B::c` | `a::B::c` |
| `jp::core` | `JP::Other` | `JP::Other` |
| `ab` | `ABC` | `ABC` |
| `x::y::z` | `X::Y::w` | `X::Y::w` |

The last two are what make it more than a prefix test: the comparison is step
by step, and every step of the ancestor has to belong to a tag the collection
actually holds — `x::y` is not one.

This page said "the match is on the whole tag" and called it measured. It was
measured only against inputs where the whole-tag answer and the ancestor
answer agree, which is the same mistake as the sort-field corpus.

It matters beyond capitalisation because the register is what the upload
sends: writing the caller's spelling puts a second spelling of an existing tag
on the server as a separate tag, and `marked` and `leech` are Anki's own.

**A tag emptied by stripping becomes `blank`, not nothing.** The order is
split, then strip, then fill: `["\x01", "ok"]` stores ` blank ok `. Stripping
first and dropping what is left loses a tag the caller asked for silently, and
Anki's check cannot restore a tag that was never written. An input holding no
tag at all is still nothing: `[""]` and `[" "]` both store the empty string.

**Tags are composed to NFC on the way in**, by the add path itself and not
only by the database check. A note tagged with the decomposed form of a
registered composed tag stores the composed one and adds nothing to the
register. This page previously logged NFC as an out-of-scope gap; it is not a
gap. Korean text that has passed through macOS is decomposed, and without
normalising, the two spellings both reach the server as separate tags — the
very thing the register rule exists to prevent.

Splitting and stripping were measured a code point at a time. **U+0020 and
U+3000 are the only two that separate.** Everything from **U+0000 to U+001F,
and U+007F, is removed** -- not split on, removed. The C1 controls, the
no-break space and the em space are all kept inside the tag, so this is not
the Unicode whitespace or control property; it is the ASCII controls and
delete. (U+2000 came back as U+2002, which is NFC normalisation: U+2000 composes to
U+2002. The tag path normalises now. Fields still do not, and that remains a
gap.)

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

## Defects this measurement found, and what happened to them

Measuring the add path made the edit path checkable against the same rules,
and two divergences fell out. A three-lens review of the same slice, run
alongside, found four more. All six are fixed; they are recorded here because
the reason each went unseen is more useful than the fix.

**Tags were not normalised.** `emacs-anki-elisp-note--tags-string` joined what
it was given and refused any tag holding whitespace. Anki splits on a space,
deduplicates ignoring case keeping the first spelling, and sorts ignoring
case. The refusal rejected input Anki accepts; the missing ordering wrote a
value Anki rewrites the moment it opens the note.

**A new tag never reached the server.** Schema 11 keeps the tag list as a map
of name to usn in the `col` row and the upload sends exactly the names marked
unsent. A tag written only into `notes.tags` left the note wearing a tag the
server had never been told exists.

**The checksum was read off the wrong field.** `sfld` comes from the field a
notetype sorts on; `csum` comes from the note's **first** field. Both were
being taken from the sort field. Every notetype in the 49-case differential
corpus sorts on its first field, so the corpus agreed with the wrong rule as
readily as the right one, and Anki's database check had nothing to repair
either way. The sync path had the same bug pointing the other direction. A
notetype sorting on its second field is the only shape that separates them,
and one now sits in the interop test.

**A missing notetype emptied the note.** With no notetype there are no field
names, so an edit that asked only to change the tags joined an empty field
list and committed the empty string over every field -- silently, marked
unsent, uploaded on the next sync.

**A field value holding the separator broke the note's shape.** Nothing
checked for U+001F, and writing one gave the note more fields than its type
has. Anki's check "repairs" that by merging the extras with `; `, so the text
is not merely misfiled afterwards, it is rewritten.

**Five of the six in-tree callers could not use the feature at all.** The
dashboard and the four reading backends build their payload in process with
symbol keys and send a buffer position as a number; the handler matched only
strings, and refused them by reporting that the notetype had no such field
when it had it. Four of those callers wrap the call in `condition-case` and
return nil, so a reading position simply vanished.

The last one is the one worth keeping. Every other defect here was a
disagreement with Anki, findable by measuring Anki. That one was a
disagreement with this repository's own callers, and no amount of measuring
Anki would have shown it -- only reading who calls the thing.

## Adding into a deck that does not exist (measured 2026-09-15)

Measured with `col.decks.add_normal_deck_with_name` and `col.decks.by_name`
on Anki 26.08.1, then `close(downgrade=True)` to read the schema 11 row.

* **Missing parents are created.** `Parent::Child` in an empty collection
  created `Parent` and then `Parent::Child`, ids a millisecond apart
  (`…905`, `…906`); the call returned the child's id.
* **The row**, as schema 11 stores it in `col.decks`:
  `{"browserCollapsed": true, "collapsed": true, "conf": 1, "desc": "",
  "desiredRetention": null, "dyn": 0, "extendNew": 0, "extendRev": 0,
  "id": <id>, "lrnToday": [0, 0], "mod": <epoch seconds>, "name": <name>,
  "newLimit": null, "newLimitToday": null, "newToday": [0, 0],
  "revToday": [0, 0], "reviewLimit": null, "reviewLimitToday": null,
  "timeToday": [0, 0], "usn": -1}`.
* **Lookup ignores case and the spaces around `::`**: `parent::child`,
  `Parent :: Child` and ` Parent::Child ` all found `Parent::Child`.
* **A new name is normalised the way a tag path is**: each step trimmed
  (` Spaced :: Out ` → `Spaced::Out`), an empty step filled with `blank`
  (`a::::b` → `a::blank::b`, creating `a` and `a::blank` too), control
  characters removed (`Tab\there` → `Tabhere`), and an existing ancestor's
  spelling kept (`parent::New` → `Parent::New`).
* **No notetype named** uses `conf.curModel`, a notetype id (a number).
