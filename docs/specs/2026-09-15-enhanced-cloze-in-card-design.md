# Enhanced Cloze: uncovering deletions one at a time, inside a card

**Research:** `docs/research/2026-09-13-memory-palace-and-text-features.md`,
section "Enhanced Cloze" — addon 1990296174, specified by 873439973
**Decision:** user, 2026-09-15 — add the in-card reveal and keep the
cross-card record (`decisions/emacs-anki-483b2109/…3bd1a1f60d45b6c6.org`)
**Contract:** `docs/requirements/2026-09-15-enhanced-cloze-in-card.allium`

## What the addon does, and what was built instead

Enhanced Cloze changes when information appears inside one card. Anki's own
cloze card for c1 hides c1 and leaves c2, c3 showing their answers, so a later
sentence leaks an earlier answer. The addon hides every deletion on the front
and lets the reader uncover them one at a time — `n` for the next other
deletion, `j` for the card's own — so each is recalled before the next one
can give it away.

The absorption slice built something else: a record that keeps a deletion
answered on an earlier card visible on later cards. Review named the gap. Both
are kept; they answer different questions — the record is about what the
reader has earned across cards, this is about the order things appear within
one.

## Scope

**In:** overlapping-cloze (ovcloze) cards, which this project renders in
Emacs Lisp rather than through Anki's HTML.

1. `emacs-anki-study-enhanced-cloze`, default nil. When set, the front of an
   ovcloze card starts with every deletion in the rendered window hidden —
   including the preceding context the overlapping style would otherwise show.
2. `v` uncovers the next hidden deletion in reading order, other than the
   card's own; `V` uncovers the card's own. They work whether or not the option
   is set: without it they uncover what lies beyond the context.
3. Uncovering is scoped to the card being shown. Moving to another card starts
   fresh. It changes nothing in the collection and does not grade.
4. On a card that is not an overlapping cloze, `v` and `V` refuse by name.

**Out:** plain Anki cloze notes (rendered from Anki's HTML, not by this
code); clicking to uncover; persisting what was uncovered.

## Design notes

- **Keys.** The addon's `n` and `j` are taken here (next card, add tags).
  `v`/`V` are free in study mode: lower case moves through the others, upper
  case is the answer — the same split the addon makes between blue and red.
- **Within the window.** Uncovering walks the deletions already on screen.
  The research frames Enhanced Cloze as the time axis inside ovcloze's space
  axis — "of what is shown, what to uncover first" — so `v` does not pull in
  deletions the window left out.
- **State is keyed to the card.** The uncovered set is stored with the id of
  the card it belongs to and read as empty for any other, so every path that
  replaces the card — answer, next, undo, bury — starts fresh without each one
  having to remember to clear it.
- **Initial state ignores the cross-card record** when the option is set. The
  addon starts fully hidden; showing earned deletions would reintroduce the
  context it exists to withhold. With the option unset, the record works as
  before.

## Testing

Render-level tests over the thirty-deletion fixture, so the window is smaller
than the note; command-level tests that `v`/`V` change what the next render
shows; a test that a new card starts with nothing uncovered; refusal on a plain
card; and mutation checks on the masking and on the per-card scoping.
