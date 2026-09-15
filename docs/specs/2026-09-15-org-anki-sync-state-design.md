# Org<->Anki sync state design (ORG-IMPORT-UPSERT-1, round 5)

Three review rounds in a row found "new data loss next to the fix". This
document is the state model those rounds kept re-deriving ad hoc: what each
property on a note heading means, who writes it, and what condition makes
import or sync skip / update / refuse. Round 5's fixes are implemented
against this table, and the matrix test in `test/emacs-anki-test.el`
(`emacs-anki-org-sync-state-matrix-*`) pins it down as scenarios instead of
prose.

## Properties

| Property | Space | Written by | Meaning |
|---|---|---|---|
| `ANKI_NOTE_ID` | -- | sync (create), import (new note) | The Anki note this heading owns. Read without inheritance for ownership checks: an inherited value would also match a heading nested under some other note. |
| `ANKI_CONTENT_HASH` | **push** (raw org text, or HTML-exported if `emacs-anki-org-export-note-fields-on-push`) | sync only | Hash of the fields *as sync last pushed them*. Sync's own skip check (`emacs-anki--org-sync-select-update-entries`) compares a fresh push-space hash against this; equal means "nothing to push". Import never writes this property (round 5; previously import also wrote it using an import-space hash -- see CRITICAL-A). |
| `ANKI_IMPORT_HASH` | **import** (raw org text after `emacs-anki--org-import-normalize-fields`, i.e. the shape `browser_card` would hand back) | sync (after a push) and import (after a pull) | Hash of the fields *in the representation import compares itself against*. New in round 5. Sync computes it from the exact value it just sent, run through the same html-to-org normalization import applies to a card fetched from Anki -- so if Anki stores the pushed value unchanged, a later import's freshly fetched note-hash equals this. Import stamps it too, from the `note-hash` it already computed for the note it just wrote, so a repeated import with no Anki-side change also skips without needing an intervening sync. |
| `ANKI_ORG_FINGERPRINT` | **org text** (heading + drawer + body, verbatim, minus the properties this table's own writers rewrite) | sync (create/update) and import (new/updated) | A snapshot of "what the user's org text looked like the moment sync/import last agreed with Anki". Compared against a fresh one to answer "did the user edit this heading's org text since" -- independent of both push and import hash spaces, so it needs no re-export and carries none of Org HTML export's per-call nondeterminism (a fresh `id="org..."` on every export -- CRITICAL-3, round 4). |

`ANKI_CONTENT_HASH` and `ANKI_IMPORT_HASH` deliberately never substitute for
each other: one is keyed to what sync sends, the other to what import reads
back, and a push pipeline (raw vs HTML-exported) can make the same field
text hash differently in each space. Comparing across them is exactly
CRITICAL-A (below).

`ANKI_IMPORT_HASH` is meaningful only for the two styles import itself
renders, `field-headings` and `heading-body` (the same restriction
`emacs-anki--org-import-current-content-hash` already applied before this
round): a note pushed in another style gets no `ANKI_IMPORT_HASH`, and
import's skip check for such a note falls back to `ANKI_CONTENT_HASH`, the
same as it did before round 5 -- no regression, but no new protection
either. `ANKI_IMPORT_HASH` also assumes a later import is run with the
style that matches the note's own `ANKI_STYLE`; importing an existing note
under a *different* style than it was written in is an existing degree of
freedom this round does not attempt to make hash-symmetric.

## Decision table

| Actor | Condition | Action | What it writes |
|---|---|---|---|
| sync | note has no `ANKI_NOTE_ID` | create | `ANKI_NOTE_ID`, `ANKI_CONTENT_HASH`, `ANKI_IMPORT_HASH` (if style supports it), `ANKI_ORG_FINGERPRINT` -- but only if the heading is still where it was collected from (`emacs-anki--org-sync-entry-still-there-p`); otherwise nothing (a message names the heading that moved) |
| sync | note has `ANKI_NOTE_ID`; fresh push-space hash == `ANKI_CONTENT_HASH` | skip (no RPC) | `ANKI_ORG_FINGERPRINT`, but **only if absent** (bootstrap; see MAJOR-C below) |
| sync | note has `ANKI_NOTE_ID`; fresh push-space hash != `ANKI_CONTENT_HASH` | update (RPC push) | `ANKI_CONTENT_HASH`, `ANKI_IMPORT_HASH` (if style supports it), `ANKI_ORG_FINGERPRINT` -- but only if the marker still owns that exact `ANKI_NOTE_ID` at apply time (`emacs-anki--org-sync-update-entry-owns-marker-p`); the fingerprint stamped is the one **collected before the push**, not one recomputed against the buffer at apply time (CRITICAL-B) |
| import | note-id matches an indexed heading; `ANKI_IMPORT_HASH` present and equals the freshly fetched note-hash (or, when absent, legacy fallback: `ANKI_CONTENT_HASH` equals it) | skip | nothing |
| import | note-id matches; hash differs; heading holds a nested `ANKI_NOTE_ID` or an unrecognized heading import would delete | refuse | nothing (failure reason recorded) |
| import | note-id matches; hash differs; no foreign headings; org text edited since last agreed fingerprint (or, absent a fingerprint, the `ANKI_CONTENT_HASH`/current-content-hash fallback disagrees) | refuse | nothing (message names `emacs-anki-org-accept-local-state` / `emacs-anki-org-force-import-note-at-point`) |
| import | note-id matches; hash differs; no foreign headings; not locally edited | update | replaces subtree; stamps `ANKI_NOTE_ID` (unchanged), `ANKI_IMPORT_HASH`, `ANKI_ORG_FINGERPRINT` |
| import | note-id absent from the index, or its marker no longer owns it and no heading anywhere else in the (widened) buffer does either | insert as new | new subtree with `ANKI_NOTE_ID`, `ANKI_IMPORT_HASH`, `ANKI_ORG_FINGERPRINT` |
| import | note-id's marker stale, but some heading in the buffer does own it | relocate (reuse that heading as `existing-marker`) | (falls into the update/skip rows above) |

## CRITICAL-A: import's skip check compared the wrong hash space

Before this round, import's skip check compared `ANKI_CONTENT_HASH`
(whatever space it happened to hold -- push-space once a sync had ever run)
against a freshly computed *import*-space hash. Once a note had been synced
even once, the two could never match, so the org-authored -> sync ->
(Anki unchanged) -> import loop rewrote the note from Anki's own
(possibly lossy, re-exported) representation on every cycle and pushed it
straight back, discarding nothing on any *single* run but slowly drifting
the org source away from what the user actually wrote (tables, source
blocks, links, comments -- reviewer LOOP).

Fixed by giving import a hash space of its own (`ANKI_IMPORT_HASH`,
written by both sync and import, read by import) instead of overloading
`ANKI_CONTENT_HASH`. `ANKI_CONTENT_HASH` keeps its original, sync-only
meaning unchanged.

## CRITICAL-B: sync's update-apply recomputed a fingerprint and never checked ownership

`emacs-anki--org-sync-apply-update-results` ran after an async RPC
(`notes_update_batch`); on a chunked buffer sync, a user can edit the *next*
chunk's notes while an earlier chunk's results are still being applied.
Recomputing the fingerprint from whatever the marker's heading looks like
*right now* silently adopted that unpushed edit as the new baseline
(reviewer MS1); if the note the marker was collected from had been deleted
instead, the same call stamped an unrelated neighboring note's fingerprint
and content hash under the wrong `ANKI_NOTE_ID` (reviewer MS2), the update
path's own version of the pre-existing marker-collision bug already fixed
for import (`emacs-anki--org-import-existing-heading-owns-note-p`).

Fixed by: (1) storing the fingerprint at collection time in the entry
(`:org-fingerprint-computed`, already collected for the create path's
still-there-p check) and stamping that value verbatim at apply time instead
of recomputing it; (2) adding
`emacs-anki--org-sync-update-entry-owns-marker-p`, an ownership check
mirroring the create path's `emacs-anki--org-sync-entry-still-there-p`,
gating every property write in the update-apply path. A mid-chunk edit is
now detectable afterward (the stamped fingerprint reflects what was
actually pushed, not what the buffer later became); a mid-chunk deletion
leaves the surviving neighbor's properties untouched.

## MAJOR-C: no permanent refusal; an explicit recovery path

A note synced before `ANKI_ORG_FINGERPRINT` existed (or one whose property
was otherwise lost) has no fingerprint baseline. Its local-edit check falls
back to comparing `ANKI_CONTENT_HASH` (push-space) against a fresh
import-space hash -- the same cross-space mismatch as CRITICAL-A -- and
without a *skipped* push ever establishing a baseline, that comparison
mismatches forever (reviewer LEG1: sync skips because the fields did not
change; skipping never used to stamp anything).

Fixed with two mechanisms:

1. **Bootstrap on skip.** When sync decides *not* to push a note (push-space
   hash unchanged) and that note has no `ANKI_ORG_FINGERPRINT` yet, it
   stamps one from the entry's already-collected fingerprint. This is safe
   specifically *because* nothing needed pushing: the org text sync just
   looked at is, by that same skip decision, still what Anki has. If a fingerprint is
   already present but stale (the user edited something outside the pushed
   fields -- a heading, a tag, an `:ID:`, `org-indent-region`), this bootstrap
   does **not** overwrite it; overwriting an existing, legitimately-stale
   fingerprint on every skip would silently erase exactly the protection
   MAJOR-2 (round 4) added fingerprinting for. A legacy note recovers within
   one import/sync cycle instead of never (reviewer LEG1's three-cycle loop
   converges after cycle 1's sync).
2. **Explicit recovery commands**, for the case bootstrap does not and
   should not resolve on its own (a real edit outside the tracked fields,
   which sync will never push and so will never bootstrap over):
   - `emacs-anki-org-accept-local-state`: re-stamps the current org text as
     the agreed baseline, without contacting Anki. Use after an edit the
     user wants kept (`:ID:` added, `org-indent-region` run, a title/tag
     changed).
   - `emacs-anki-org-force-import-note-at-point`: re-fetches the note from
     Anki and overwrites the local heading, bypassing only the local-edit
     refusal (the foreign-headings protection against deleting nested
     content stays in force). Use when Anki's version should win instead.

   The local-edit refusal message now names both commands instead of only
   suggesting "push it" -- previously misleading advice for a heading-only
   edit, since sync has nothing field-level to push and would just skip
   again, leaving the same refusal on the next import (the "contradictory
   message" the review named).

Known, accepted gap: a note imported before this round, whose
`ANKI_CONTENT_HASH` still holds an import-space value from that era (the
pre-round-5 behavior), can spuriously match or mismatch import's legacy
fallback depending on whether Anki's fields happen to still agree
byte-for-byte. This is the same fallback round 4 already documented as "an
imperfect signal... not a new regression"; round 5 does not re-derive it,
because both recovery commands resolve it on demand and the bootstrap
mechanism resolves the sync-reachable half of it automatically.

## MAJOR-D: heading-body can't represent a multi-line Front

An Org headline is always exactly one physical line. A `heading-body`
Front containing `<br>` (a real newline after html-to-org conversion)
cannot be written as the note's own heading without collapsing the
newline(s) to a space -- and that collapse changes what a subsequent push
sends to Anki on the very *first* sync, with no user edit involved
(reviewer HB1, STUCK1).

Fixed by detecting this before rendering: a `heading-body` note whose Front
value contains an embedded newline is rendered in `field-headings` style
instead (its own `ANKI_STYLE` is set to match), where the Front becomes a
child heading's *body* text -- which Org does allow to span multiple
physical lines. The heading text itself never needs collapsing again for
that note, so nothing about it changes on the next push. This only affects
notes whose Front would otherwise need collapsing; a single-line Front
still renders as `heading-body` exactly as before.

## MINOR-2: the leading-`*` escape marker

The round-4 marker (U+200B, zero-width space) fixed the comma-collision
problem (CRITICAL-2) but had its own: (a) a field whose *original* Anki
content already began with the marker character followed by `*` was
misread as import's own escape and silently stripped on push
(content loss, not just reformatting); (b) the HTML-push path stripped
*every* occurrence of the marker character from the exported HTML, not
just line-leading ones, corrupting a genuine mid-string zero-width space
the user's own content held; (c) a user who deleted only the visible `*`
(leaving the invisible marker behind, easy to miss) got that marker pushed
to Anki as an invisible junk character; (d) being invisible, none of this
is easy to find by eye or by an ordinary text search.

Measured resolution, in order of what round 5 actually changes:

- **Marker character**: switched from U+200B (zero-width space -- a
  character that legitimately appears in real-world copy-pasted or
  IME-composed text) to a Private Use Area codepoint (`#xE000`). PUA
  codepoints are reserved by the Unicode standard specifically for
  application-private use and are not produced by any keyboard, IME, or
  document format in normal use, which is the actual property needed here
  (not full invisibility, which U+200B also had) -- it is this rarity, not
  visibility, that (a) and (b) needed. This is chosen by reasoning about
  Unicode's own reserved-block semantics, not by empirical sampling of
  real Anki decks (out of scope here); the trade-off is recorded rather
  than "measured" in the stronger sense.
- **Self-escaping (bugs a, c)**: the escape/unescape pair is now
  reversible for a marker that is itself already present at a line's
  start, the same way a backslash-escaping scheme must double a literal
  backslash. Escaping a line starting with the marker doubles it instead
  of leaving it untouched; unescaping always strips exactly one leading
  marker, whether or not a `*` follows it. A field whose real Anki content
  begins with the marker (astronomically unlikely now, but was reproducible
  before) round-trips losslessly on raw push; a user who deletes only the
  visible `*` after an escaped line leaves a bare marker that this same
  unconditional single-layer strip now removes cleanly on the next push,
  instead of leaking it into the field.
- **HTML-push strip (bug b)**: anchored to the start of a line
  (`^`, multiline) instead of matching anywhere in the exported HTML.
  Org's HTML exporter places a paragraph's text starting on the line
  immediately after the opening tag, so a marker inserted at an original
  org line's start is still at an output line's start after export; a
  marker that was never at a line start (a genuine mid-string occurrence)
  is left alone.
- **Searchability (bug d)**: not solved by this round. A visible
  escape (approximately what a comma-based scheme would give) was already
  rejected in round 4 for good reason (CRITICAL-2); inventing a different
  visible convention is a larger redesign than this round's budget covers.
  Recorded as a known gap: `M-x re-search-forward` for the literal
  character (`#xE000`) still finds every occurrence; there is no dedicated
  finder command yet.

## MINOR-1: notes imported by round <= 4's comma-escape convention

Round <= 4 wrote a literal `,` before a field-body `*`, not a marker
character. This round's escape/unescape pair only recognizes the marker;
it does not retroactively rewrite a `,*` a pre-round-5 import already wrote
to disk. This is a deliberate non-fix, not an oversight: a leading `,*`
in a field body is genuinely ambiguous between "round <= 4's escape
artifact" and "text the user or Org's own src-block comma-quoting wrote
on purpose" (exactly the ambiguity CRITICAL-2 already established makes a
comma-based marker unsafe to blanket-convert). An automatic one-time
rewrite would need to guess which case it is looking at and would be wrong
some of the time in the same silent, hard-to-notice way this whole review
has been finding bugs in. Recorded here rather than acted on; a
narrowly-scoped, opt-in migration command (reviewing each match before
converting it) is future work, not part of round 5.

## MINOR-3: relocation rescanned the whole buffer per note

`emacs-anki--org-import-find-note-owner` did its own full `org-map-entries`
scan every time a chunk-stale marker needed re-locating, so a batch with M
relocated notes cost O(N x M) instead of O(N) for a buffer of N headings.
Fixed by building one id -> marker relocation index lazily (on first need)
per `emacs-anki--org-import-process-next` call and reusing it for every
relocation in that batch; later edits in the same batch keep the index
valid because it is built from real markers, which Emacs moves with
buffer edits the same way `existing-note-index` already relies on.

## Verification

- Scenario matrix: `test/emacs-anki-test.el`,
  `emacs-anki-org-sync-state-matrix-*` (fake-Anki backend, multiple
  import/sync cycles per scenario).
- Full suite: `emacs -Q --batch -L lisp -L test -l test/emacs-anki-test.el
  --eval '(ert-run-tests-batch-and-exit "org-import\|org-sync\|org-subtree")'`.
- Reviewer reproduction scripts re-run against the fixed tree: r5-loop,
  r5-loop2, r5-midsync, r5-zwsp, r5-adjust, r5-owner, r5-stuck (round 5);
  r4-* (round 4), for regression.
- Mutation harness `mutate5.py`, including the three survivors the review
  named (N11, N16, N19) and the two the round-5 diff itself did not yet
  cover (N17, N18) where a matching regression test was cheap to add.
