# Creating a Memory Palace from Org

> Allium: `docs/requirements/2026-09-15-palace-creation.allium` ·
> Plan: `docs/plans/2026-09-15-palace-creation-plan.md` ·
> Decision: user chose "생성 경로 먼저" (decision key
> `emacs-anki-483b2109.c190db949f5c4d05`)

## Problem

`emacs-anki-palace-open` walks a palace and `b` binds an item, but nothing
creates one. `emacs-anki-palace-note-type-spec` has no caller, so the
"Memory Palace" note type and every locus note had to be made by hand, with
`LocusIndex` typed as text in the right order. Review named this as the gap
between what the README described and what shipped.

## Shape in Org

A palace is a heading whose own property drawer says `ANKI_STYLE: palace`.
Its direct children are the loci, in walk order.

```org
* Childhood home
:PROPERTIES:
:ANKI_STYLE: palace
:ANKI_DECK: Palaces
:END:
The house on Elm Street, entered from the front gate.

** Front gate
** Hallway
Mitochondria
** Kitchen
:PROPERTIES:
:ANKI_SYMBOL: a power plant humming by the stove
:END:
Ribosome
```

| Field        | Comes from                                               |
|--------------|----------------------------------------------------------|
| `LocusName`  | locus heading title                                      |
| `PalaceName` | palace heading title                                     |
| `Setting`    | palace heading body                                      |
| `LocusIndex` | 1-based position among the palace's child headings        |
| `Concept`    | locus body — **omitted when empty**                      |
| `Symbol`     | locus `ANKI_SYMBOL` property — **omitted when absent**   |

The note type is always `emacs-anki-palace-note-type`, and its spec is sent as
`noteTypeSpec`, so the sync path provisions it through `note_type_ensure`
before the first note.

## Decisions

**Created by sync, never by push.** `emacs-anki-org-push-buffer` only
creates and records no note ids, so pushing twice makes every locus twice and
`palace-open` refuses the result (two loci on each position). Push commands
refuse a palace and name `emacs-anki-org-sync-buffer`, which records each id
on its heading and updates on the next run. *(Review C1.)*

**The order of headings is the walk.** An index property would let two loci
claim one place and let the file disagree with itself about the route; the
order of children cannot. Reordering headings and syncing again renumbers.

**Empty Concept is not sent.** Loci are laid out before anything is bound to
them, and `b` in the palace buffer writes `Concept` to the collection, not the
file. `note_update` on both backends writes only the fields it is given, so
leaving `Concept` out keeps a sync from erasing a binding. A locus body that
says something is the file stating the item, and it is rewritten whenever the
palace's content hash changes.

**A locus owns its note id, and a palace owns its note type.** Org inherits
`ANKI_NOTE_ID` and `ANKI_NOTE_TYPE`. Inherited, one id above a palace makes
every locus update the same note, and a file-wide `ANKI_NOTE_TYPE Basic`
adds the six palace fields to the user's Basic type. For palace style both
are read without inheritance / ignored. *(Review M3, M4.)*

**Only a palace heading makes a palace, and only palace style writes palace
notes.** Refusals stop a buffer only when the heading is a palace or inside
one — an inherited palace style makes no palace. A heading in another style
naming the palace note type is refused, and import skips palace notes, so no
path writes a locus through field headings. *(Re-review N1, N2, N4.)*

**Fields are plain text, never exported to HTML.** `emacs-anki-palace-open`
finds loci with `"PalaceName:<name>"`; a name wrapped in `<p>` would not match.

**Refused, by name, and never skipped:**
- the palace heading itself as a note (it is the palace, not a locus);
- a palace with no child headings;
- an untitled palace or locus;
- a palace name containing `"` (the same refusal `palace-open` makes);
- two loci of one palace with the same name;
- a locus with child headings of its own.

Walking a whole buffer normally passes over headings that cannot become
notes. A palace is one walk, so leaving a refused locus out would create it
with a place missing (review M1): inside a palace the refusal stops the sync
before anything is written.

## Out of scope

- Pure Emacs backend: needs `note_create` and `note_type_ensure` there
  (NOTE-CREATE-1-IMPLEMENT). Until then the sync fails with the backend's
  existing unsupported-API refusal.
- Palace names containing Anki search wildcards `*` or `_`: open would match
  other palaces too. Recorded as a known gap; the fix belongs in `palace-open`
  (escaping), not in creation.
- Deleting a locus heading does not delete its note; opening then reports two
  loci on one position, and that refusal names deletion as the likely cause.
  Detecting orphaned loci needs a search per palace during sync. *(Review M2.)*
- Org markup in titles and bodies (links, comment lines) is sent as text.
- Syncing one locus with `emacs-anki-org-sync-subtree` checks that locus and
  its palace heading but not its siblings, and a backend that fails one note
  of a batch (`continueOnError`) can leave a place missing; both show as a
  failed or partial count, not a refusal. *(Re-review N6.)*
- A palace still being written (no loci yet) stops a whole-buffer sync; it is
  refused rather than skipped, which is stricter than needed. *(Re-review N3.)*
- Import renders no palace layout: palace notes are left in Anki and counted.
- Images, scene generation.

## Testing

ERT against `emacs-anki--org-subtree-note-spec` on temp org buffers: field
mapping and indices for three loci; omission of empty Concept and absent
Symbol; `noteTypeSpec` present and named; each refusal; whole-buffer
collection yields exactly the loci (not the palace heading); `ANKI_STYLE`
accepts `palace`; push refused in both scopes; the update payload sync sends
for an unbound locus; inherited `ANKI_NOTE_ID` and `ANKI_NOTE_TYPE` ignored;
whole-buffer refusals signalled. Mutations: index from a property instead of
order, Concept sent empty, palace heading emitted as a note, push allowed,
refusals swallowed, note type inherited, note id inherited.
