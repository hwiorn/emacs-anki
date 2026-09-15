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

The note type is `emacs-anki-palace-note-type` unless `ANKI_NOTE_TYPE`
names another, and its spec is sent as `noteTypeSpec`, so the existing push
path provisions it through `note_type_ensure` before the first note.

## Decisions

**The order of headings is the walk.** An index property would let two loci
claim one place and let the file disagree with itself about the route; the
order of children cannot. Reordering headings and pushing again renumbers.

**Empty Concept is not sent.** Loci are laid out before anything is bound to
them — that is how the technique is used — and `b` in the palace buffer
writes `Concept` to the collection, not the file. `note_update` on both
backends writes only the fields it is given, so leaving `Concept` out keeps
an org push from erasing a binding made in the palace buffer. A locus body
that says something is the file stating the item, and it is written.

**Fields are plain text, never exported to HTML.** `emacs-anki-palace-open`
finds loci with `"PalaceName:<name>"`; a name wrapped in `<p>` would not match
and the palace would be created and then be impossible to open.

**Refused, by name:**
- the palace heading itself as a note (it is the palace, not a locus);
- a palace with no child headings;
- a palace name containing `"` (the same refusal `palace-open` makes, so a
  palace is never created that cannot be opened);
- two loci of one palace with the same name (the palace buffer tells loci
  apart by name in its messages);
- a locus with child headings of its own (their text would silently not
  reach `Concept`).

In whole-buffer push these refusals follow the existing rule that a heading
which cannot become a note is skipped; pushing the subtree reports them.

## Out of scope

- Pure Emacs backend: needs `note_create` and `note_type_ensure` there
  (NOTE-CREATE-1-IMPLEMENT). Until then the push fails with the backend's
  existing unsupported-API refusal.
- Palace names containing Anki search wildcards `*` or `_`: open would match
  other palaces too. Recorded as a known gap; the fix belongs in `palace-open`
  (escaping), not in creation.
- Images, scene generation.

## Testing

ERT against `emacs-anki--org-subtree-note-spec` on temp org buffers: field
mapping and indices for three loci; omission of empty Concept and absent
Symbol; `noteTypeSpec` present and named; each refusal; whole-buffer
collection yields exactly the loci (not the palace heading); `ANKI_STYLE`
accepts `palace`. Mutations: index from a property instead of order, Concept
sent empty, palace heading emitted as a note.
