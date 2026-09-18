# Org<->Anki sync state design (ORG-IMPORT-UPSERT-1, round 6)

Four review rounds in a row found "new data loss next to the fix". This
document is the state model those rounds kept re-deriving ad hoc: what each
property on a note heading means, who writes it, and what condition makes
import or sync skip / update / refuse. Round 5's fixes are implemented
against this table, and the matrix test in `test/emacs-anki-test.el`
(`emacs-anki-org-sync-state-matrix-*`) pins it down as scenarios instead of
prose. Round 6 (this revision) fixes the round-5 diff's own new bugs,
found by an independent review (job `0c672f15-c069-4d7c-a740-bd94f01aac68`):
see "Round 6" below for the full list. The Properties and Decision table
sections below are updated in place to describe the current (round-6)
behavior; where round 6 changed something round 5's own text asserted,
the "Round 6" section explains what was wrong and why.

## Properties

| Property | Space | Written by | Meaning |
|---|---|---|---|
| `ANKI_NOTE_ID` | -- | sync (create), import (new note) | The Anki note this heading owns. Read without inheritance for ownership checks: an inherited value would also match a heading nested under some other note. |
| `ANKI_CONTENT_HASH` | **push** (raw org text, or HTML-exported if `emacs-anki-org-export-note-fields-on-push`) | sync only | Hash of the fields *as sync last pushed them*. Sync's own skip check (`emacs-anki--org-sync-select-update-entries`) compares a fresh push-space hash against this; equal means "nothing to push". Import never writes this property (round 5's stated intent; round 5's *code* still did, mislabeling its own import-space `note-hash` under this property's name -- fixed in round 6, CRITICAL-2; see below). `emacs-anki-org-accept-local-state` clears it (round 6, CRITICAL-4) so the next sync recognizes the accepted local text still needs pushing. |
| `ANKI_IMPORT_HASH` | **import** (raw org text after `emacs-anki--org-import-normalize-fields`, i.e. the shape `browser_card` would hand back) | sync (after a push) and import (after a pull, and after `emacs-anki-org-accept-local-state`) | Hash of the fields *in the representation import compares itself against*. New in round 5. **Round 6 (CRITICAL-1):** sync no longer predicts this from the pushed spec's own field set -- `browser_card` always echoes back every field the note type defines, in the type's own order, regardless of which fields (or what order) the org heading wrote, so a prediction from the spec alone diverged whenever those differed. Sync now re-fetches the note after the push (`browser_search` + `browser_card`, the same round trip `emacs-anki-org-force-import-note-at-point` already used) and hashes the real result with `emacs-anki--org-import-note-hash` -- the exact function import itself calls on a freshly fetched card -- falling back to the old prediction only if the re-fetch itself fails. Import stamps it too, from the `note-hash` it already computed for the note it just wrote, so a repeated import with no Anki-side change also skips without needing an intervening sync. `emacs-anki-org-accept-local-state` also re-fetches and stamps this (round 6, CRITICAL-4; see below). |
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
| sync | note has no `ANKI_NOTE_ID` | create | `ANKI_NOTE_ID`, `ANKI_CONTENT_HASH`, `ANKI_IMPORT_HASH` (if style supports it, via a real re-fetch -- round 6, CRITICAL-1), `ANKI_ORG_FINGERPRINT` -- but only if the heading is still where it was collected from (`emacs-anki--org-sync-entry-still-there-p`); otherwise nothing (a message names the heading that moved) |
| sync | note has `ANKI_NOTE_ID`; fresh push-space hash == `ANKI_CONTENT_HASH` | skip (no RPC) | `ANKI_ORG_FINGERPRINT`, but **only if absent** (bootstrap; see MAJOR-C below); never bootstraps for an entry that instead falls into the update row (round 6, M25) |
| sync | note has `ANKI_NOTE_ID`; fresh push-space hash != `ANKI_CONTENT_HASH`; a re-fetch of the note (only when a prior `ANKI_IMPORT_HASH` baseline exists) matches that baseline -- Anki has **not** changed since the last agreed sync | update (RPC push) | `ANKI_CONTENT_HASH`, `ANKI_IMPORT_HASH` (if style supports it, via a real re-fetch **after** the push -- round 6, CRITICAL-1), `ANKI_ORG_FINGERPRINT` -- but only if the marker still owns that exact `ANKI_NOTE_ID` at apply time (`emacs-anki--org-sync-update-entry-owns-marker-p`, which reads `ANKI_NOTE_ID` without inheritance -- round 6, M23); the fingerprint stamped is the one **collected before the push**, not one recomputed against the buffer at apply time (CRITICAL-B) |
| sync | note has `ANKI_NOTE_ID`; fresh push-space hash != `ANKI_CONTENT_HASH`; a re-fetch of the note does **not** match the prior `ANKI_IMPORT_HASH` baseline -- Anki has also changed ("both sides edited") | refuse (no RPC) | nothing (failure reason recorded; message names `emacs-anki-org-accept-local-state` / `emacs-anki-org-force-import-note-at-point` -- round 6, M6, new row) |
| import | note-id matches an indexed heading; `ANKI_IMPORT_HASH` present and equals the freshly fetched note-hash (or, when absent, legacy fallback: `ANKI_CONTENT_HASH` equals it) | skip | nothing |
| import | note-id matches; hash differs; heading holds a nested `ANKI_NOTE_ID` (even when its title matches a field/style-body name, or -- for `field-headings` -- when the matched field HEADING itself owns an `ANKI_NOTE_ID` -- round 6 keeps this check, reviewer S8) or an unrecognized heading import would delete | refuse | nothing (failure reason recorded) |
| import | note-id matches; hash differs; no foreign headings; org text edited since last agreed fingerprint (or, absent a fingerprint, the `ANKI_CONTENT_HASH`/current-content-hash fallback disagrees) | refuse | nothing (message names `emacs-anki-org-accept-local-state` / `emacs-anki-org-force-import-note-at-point`) |
| import | note-id matches; hash differs; no foreign headings; not locally edited | update | **Round 6 (CRITICAL-3): merges, does not replace.** For `field-headings` style (and only when the existing subtree is already in that style -- otherwise falls back to a full replace, the same as a MAJOR-D downgrade already did): a child heading whose title exactly matches a field name has only its own body replaced; a field with no matching heading is appended; everything else -- heading title, TODO state, priority, headline tags, planning line (`SCHEDULED`/`DEADLINE`), every property this update does not itself manage (`:ID:`, a user's own), and any org-authored text above the first field heading -- is left exactly as written. For every other style, only the body region below the drawer is replaced; the heading line, planning line, and drawer are still preserved. Both paths merge only the Anki-managed properties (`ANKI_DECK`/`ANKI_NOTE_TYPE`/`ANKI_TAGS`/`ANKI_STYLE`/overlap and ovcloze settings/`ANKI_AUTHOR`) in place. Stamps `ANKI_IMPORT_HASH`, `ANKI_ORG_FINGERPRINT` (`ANKI_NOTE_ID` is never touched by an update, since it cannot change) |
| import | note-id absent from the index, or its marker no longer owns it and no heading anywhere else in the (widened) buffer does either | insert as new | new subtree with `ANKI_NOTE_ID`, `ANKI_IMPORT_HASH`, `ANKI_ORG_FINGERPRINT` |
| import | note-id's marker stale, but some heading in the buffer does own it | relocate (reuse that heading as `existing-marker`) | (falls into the update/skip rows above) |

Known, documented (not solved) gaps in this table, both MINOR:

- **S1**: a batch import whose job style differs from a note's own current
  `ANKI_STYLE` still rewrites that note under the job's requested style
  (e.g. a note the user switched to `heading-body` reverts to
  `field-headings` if a `field-headings` import job later updates it).
  The job's style parameter is a deliberate, explicit choice for that run;
  a user who wants a specific note to keep a different style can re-run
  import with a matching style, or avoid including that note in a
  mismatched-style batch. Not fixed in round 6.
- **S2**: a field heading the user deleted (`** Back` removed entirely) is
  resurrected on the next import that touches that field, the same as a
  brand new note gets that field rendered. This was previously masked by
  CRITICAL-1's own bug (a mispredicted `ANKI_IMPORT_HASH` made this
  specific case skip instead of update, in the reviewer's own r6-style.el
  reproduction); round 6's real-re-fetch fix (CRITICAL-1) resolves that
  masking, so the resurrection is now the update path's own, consistent
  behavior, matching what CRITICAL-3's field-append-when-missing rule
  does for a brand-new field. Recorded as a known behavior, not solved.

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

## Round 6

An independent review (job `0c672f15-c069-4d7c-a740-bd94f01aac68`) found
five CRITICAL, seven MAJOR, and three MINOR issues in round 5's own diff.
All are fixed or documented below; each has a dedicated regression test
in `test/emacs-anki-test.el` and, where the reviewer supplied a
reproduction script (`scratchpad/import-r6/r6-*.el`), was re-run against
the fixed tree.

### CRITICAL-1 (round 6): ANKI_IMPORT_HASH predicted, not fetched

Sync predicted the hash a later import would compute from the
org-authored spec's own `fields` alist (`emacs-anki--org-spec-import-hash`),
assuming that alist already matched what `browser_card` would echo back
in field name, order, and count. It does not: `browser_card` (and the
bridge's `notes_update_batch`/`notes_create_batch`) always return every
field the note TYPE defines, in the type's own order, regardless of
which fields the org heading mentioned or what order it wrote them in.
Whenever a heading's field order differed from the model (`Back` written
before `Front`), `ANKI_NOTE_TYPE` was omitted (so the note's actual type
differed from what the spec assumed), or the model had a field the
heading did not mention (Cloze's `Back Extra`, `BasicX`'s `Extra`), the
predicted hash never matched a later import's freshly fetched note-hash.
Import's skip check then missed, and import replaced the subtree from
Anki's own HTML-exported echo of it -- discarding org-only markup
(tables, source blocks, comments) the user's original text held
(reviewer r6-scen1.el, scenario P1).

Fixed by re-fetching the note after a push (`browser_search` +
`browser_card`) and hashing the real result with
`emacs-anki--org-import-note-hash`, agreeing with import by construction
instead of by prediction. Falls back to the prediction only when the
re-fetch itself fails.

### CRITICAL-2 (round 6): import wrote ANKI_CONTENT_HASH after all

Despite round 5's own stated rule ("Import never writes this
property"), `emacs-anki--org-import-render-note` wrote its import-space
`note-hash` into the property named `ANKI_CONTENT_HASH` -- a
sync-only, push-space property. Whether a later sync's push-space
comparison happened to agree with that mislabeled value (and so
skipped, coincidentally preserving whatever changed on the Anki side
between the import and that sync) depended entirely on
`emacs-anki-org-export-note-fields-on-push`: raw push left push-space
and import-space coincidentally equal for simple content; HTML push did
not, so sync always pushed, clobbering the Anki-side edit (reviewer
r6-scen1.el/r6-ae.el, AE1/AE3).

Fixed by dropping the `content-hash` parameter from
`emacs-anki--org-import-render-note` and
`emacs-anki--org-import-note-properties` entirely. A freshly imported
note now has no `ANKI_CONTENT_HASH` at all; its first sync legitimately
pushes once to establish that baseline (an accepted, documented cost --
see `emacs-anki-org-sync-state-matrix-3-*`), consistently across both
push modes instead of by accident in only one of them.

### CRITICAL-3 (round 6): update replaced the whole subtree

Import's update path replaced an existing note's ENTIRE subtree with a
freshly rendered one, discarding every bit of org-only content Anki has
no way to send back: a heading title different from the Front field,
`TODO` state, headline tags, planning lines (`SCHEDULED`/`DEADLINE`), a
user-added `:ID:`, every other property, and any org-authored paragraph
above the first field heading (reviewer r6-orgonly.el, scenario OO1).

Fixed with a field-by-field merge for `field-headings` style: a child
heading whose title exactly matches a field name has only its own body
replaced; everything else in the subtree is left untouched. A field
with no matching child heading is appended at the end (see S2 above).
For every other style, only the body region below the drawer is
replaced, still preserving the heading line, planning line, and every
property the update does not itself manage. Both paths merge only the
Anki-managed properties via `org-entry-put`, in place. A note mid a
MAJOR-D style downgrade (or otherwise not already in the shape the
merge expects) falls back to a full subtree replace, matching this
code's pre-round-6 behavior for that case.

Foreign-heading protection is preserved, scoped to what each path
actually touches: a matched field heading that itself owns an
`ANKI_NOTE_ID` (reviewer S8) is still refused, and so is any heading
nested under a field or (off the merge path) anywhere in the body
region -- but an unmatched sibling heading the merge simply never
visits is no longer at risk at all.

### CRITICAL-4 (round 6): accept-local-state didn't actually stick

`emacs-anki-org-accept-local-state` re-stamped only
`ANKI_ORG_FINGERPRINT`, clearing the "locally edited" refusal -- but the
note's stale `ANKI_IMPORT_HASH` (from before the accepted edit) stayed
in place. The very next import, no longer refused, still compared that
stale hash against Anki's current fields, saw them as different, and
pulled them in right over the local edit the command was supposed to
keep (reviewer r6-scen2.el, scenario R2). `ANKI_CONTENT_HASH` was
likewise left at whatever sync last pushed, so a sync run right after
accepting never noticed the local text needed pushing either.

Fixed by having `emacs-anki-org-accept-local-state` also re-fetch the
note's current Anki-side value and stamp the hash it computes as
`ANKI_IMPORT_HASH` (so the next import's skip check agrees with the
state the user just accepted), and clear `ANKI_CONTENT_HASH` (so the
next sync recognizes the accepted local text as unpushed and sends it).
Both are best-effort: an RPC failure re-fetching the import hash does
not fail the command, since the fingerprint stamp (which resolves the
refusal itself) already succeeded.

**Follow-up regression, found while re-running the reviewer's own R3
scenario end to end (not just the isolated unit assertions the first
fix was tested against):** doing the re-fetch-and-freeze
unconditionally broke the case the fix's own docstring already named as
`accept-local-state`'s primary use -- a HEADING-ONLY edit (`:ID:`
added, `org-indent-region`, a tag). Freezing `ANKI_IMPORT_HASH` to
whatever Anki happened to hold at that moment, then clearing
`ANKI_CONTENT_HASH`, made the very next sync push the org side's STALE
field text over a field change Anki-side that sync had not even had a
chance to detect yet -- silently discarding it, the same class of bug
this whole round exists to fix, introduced by this round's own first
attempt.

Fixed by making the re-fetch-and-freeze conditional: only when the
note's FIELD content has itself diverged from the last agreed
import-space baseline (compared via
`emacs-anki--org-import-current-content-hash` against the existing
`ANKI_IMPORT_HASH`) does accepting re-fetch and freeze it, protecting a
real field edit the way R2 needs. A heading-only edit (fields
unchanged) leaves both hashes alone: the existing `ANKI_IMPORT_HASH'
baseline stays comparable, so a later import can still detect and pull
a genuine Anki-side field change, and sync's own M6 conflict check
(below) still refuses to push the unrelated, unedited local field text
over it instead of clobbering it. With no prior baseline to compare
against, or no comparable current hash (a style import does not
render), the field is treated conservatively as edited -- the original,
protective behavior.

### CRITICAL-5 (round 6 regression): escape broke inline emphasis

`emacs-anki--org-import-escape-leading-stars` escaped ANY line-leading
`*`, not only one shaped like an Org heading (`^\*+[ \t]`). A field body
starting a line with Org's own bold emphasis (`*bold*`, no space after
the opening `*`) got the marker inserted between the `*` and the word
it wraps on an HTML-exporting push; Org's emphasis parser requires
whitespace, certain punctuation, or a line start immediately before the
opening marker with nothing else in between, so the marker broke that
match and the pushed HTML held literal asterisks instead of
`<b>bold</b>`.

Fixed by requiring the same shape Org's own heading regexp and the
import machinery's plain heading-scan already require. A line whose
leading `*` is not in that shape needs no protection either way, so it
is left alone. The marker's own self-escaping (MINOR-2) stays
unconditional. A heading-shaped leading star is escaped exactly as
before, so an existing note's push hash is unaffected by this fix.

### MAJOR-1 (round 6): src block's own opening line leaked the marker

`emacs-anki--org-import-strip-leading-star-marker` only stripped a
marker anchored to a true line start (right after a newline). Org's
HTML exporter places a paragraph's text starting on the line after its
opening `<p>` tag, but a `#+begin_src`/`#+begin_example` block's own
first line of content on the SAME line as the opening `<pre
class="...">` tag instead. A heading-shaped first line of such a block
is still escaped for the same reason any other heading-shaped line is,
but the marker then sits right after the opening tag, not after a
newline, so the line-start anchor missed it and it leaked into the HTML
pushed to Anki.

Fixed by also stripping a marker that immediately follows a `<pre ...>`
opening tag, alongside the existing line-start case.

### MAJOR-2 (round 6): legacy U+200B marker never migrated

Round 5 replaced the escape marker (U+200B -> U+E000, MINOR-2) but
`emacs-anki--org-import-unescape-leading-stars` only ever recognized the
current marker afterward. A note escaped under round 4's convention,
and never re-imported or re-pushed since, still has the old marker on
disk; pushing it raw leaked the invisible zero-width space straight
into the field value sent to Anki (reviewer r6-pua.el, "legacy
U+200B-escaped note (round 4) raw push").

Fixed by having the unescape function strip either marker -- the
current one or `emacs-anki--org-import-legacy-leading-star-marker`
(U+200B) -- exactly one per line. Escaping still only ever writes the
current marker; this is read-side migration only.

### MAJOR-3 (round 6): MAJOR-D downgrade repeated every cycle

`emacs-anki--org-import-note-hash` computed its hash under the style AS
REQUESTED, unadjusted, while `emacs-anki--org-import-note-plan` (and the
render it drives) silently downgrades `heading-body` to
`field-headings` when a card's Front value contains an embedded newline
(MAJOR-D). The hash bakes the style name into its input, so a
downgraded note's stamped `ANKI_IMPORT_HASH` and a later re-fetch's
freshly computed note-hash disagreed purely from that label mismatch,
even when the note's fields never changed -- looping update/skip every
cycle (reviewer r6-scen1.el, scenario P5).

Fixed by applying the same downgrade check note-plan uses before
building the hash spec.

### MAJOR-4 (round 6): the update-path ownership test had no discriminating assertion

`emacs-anki-org-sync-update-path-refuses-to-stamp-a-marker-that-no-longer-owns-the-note`
collected an entry whose marker sits on `* Two` but whose `:note-id` is
`1` -- exactly the chunk-boundary-deletion scenario
`emacs-anki--org-sync-update-entry-owns-marker-p` exists to guard
against -- but asserted on `* One` instead of `* Two`. Since nothing was
ever going to be written to `* One` either way, the assertion passed
regardless of whether the ownership guard ran at all; removing the
guard entirely still passed this test.

Fixed by asserting on the heading the marker actually points at. No
production code change was needed -- the guard itself was already
correct.

### MAJOR-5 (round 6): mutation survivors

`mutate6.py`, re-run against this branch's fixed tree, still left these
mutations of already-fixed code SURVIVED because no test exercised the
exact behavior they remove: **M09**/**M10**/**M20** (import's update
path, new-note path, and force-import must each stamp
`ANKI_IMPORT_HASH` -- a test checking only that SOME value is present
did not catch removing the update-path stamp specifically, since the
earlier create-path stamp is still there, just stale); **M22**
(`emacs-anki--org-set-raw-fingerprint-at-marker` must widen before
writing); **M23** (`emacs-anki--org-sync-update-entry-owns-marker-p`
must not read `ANKI_NOTE_ID` with inheritance); **M24**
(`emacs-anki--org-spec-import-hash` must hash under the style it is
given, not a fixed one); **M25** (`emacs-anki--org-sync-select-update-entries`
must not bootstrap an entry's fingerprint at selection time when the
entry still needs a push). All six now have a dedicated regression test,
re-confirmed CAUGHT by `mutate6.py`.

**N17-relocate-no-puthash** remains a survivor, and is an equivalent
mutation: it removes the `puthash` that updates `existing-index` after
`emacs-anki--org-import-process-next` relocates a stale-indexed note via
`relocation-index`. This only matters for a note-id referenced more
than once within a single import batch (otherwise unusual -- a repeated
card id in one search result, say). Even then, the second reference
still resolves correctly through `relocation-index` (built once per
batch and reused), whose cached markers stay valid via Emacs's own
marker auto-adjustment regardless of whether `existing-index` itself
was updated; the only effect of the mutation is one extra
`emacs-anki--org-import-existing-heading-owns-note-p` check before
falling through to `relocation-index` again, not a data-correctness
difference. No test added; documented here instead.

### MAJOR-6 (round 6): no row for "both sides edited"

Import already refuses when org was locally edited while Anki also
changed (a genuine conflict). Sync had no such check at all: an update
candidate (org content differs from the last pushed
`ANKI_CONTENT_HASH`) was always pushed, silently discarding whatever
had also changed on the Anki side since the last agreed sync, with no
warning and no recovery path -- the decision table's missing row,
asymmetric with import's own behavior.

Fixed by re-fetching each update candidate's note (reusing the same
round trip CRITICAL-1's fix uses) and comparing it against the entry's
stored `ANKI_IMPORT_HASH` baseline before pushing: a mismatch means
Anki's fields changed since that baseline, so the entry is excluded
from the push batch and reported as a failure whose message names the
same recovery commands import's own local-edit refusal already points
at. A note with no import-hash baseline yet is unaffected -- there is
nothing to detect a conflict against.

### MAJOR-7 (round 6): match-data clobber corrupted src-block conversion

`emacs-anki--org-import-html-to-org`'s `<pre><code
class="language-...">` -> `#+begin_src` loop captured `attrs` and
`raw-code` via `match-string`, then computed the language with a nested
`string-match` on `attrs` and the code via
`emacs-anki--html-unescape-basic` (itself regex-based) before finally
calling `replace-match`/`match-beginning` on the ORIGINAL match. Emacs
match data is a single global slot, not scoped per string, so both
nested calls silently overwrote it; `replace-match`/`match-beginning`
then used whatever the last nested search left behind -- offsets into
the short `attrs` string -- applied to the whole `text`, corrupting the
conversion. With two consecutive blocks in one call, the corrupted
`start` the loop continued from could make it never advance past the
first block, looping forever. Existing tests missed this because they
only checked that the desired strings appeared somewhere in the
(garbled) output, which they still did.

Fixed by capturing `match-beginning`/`match-end` as plain integers
immediately, before any nested regex call can run, and splicing the
replacement with `substring`/`concat` instead of relying on
`replace-match`'s implicit dependency on match data surviving untouched
through the rest of the loop body.

### MAJOR-8 (round 6, found by the completion gate's own fuzz run): field-heading-nested-headings could hang indefinitely

Not one of the reviewer's named findings -- surfaced only by actually
running `scratchpad/import-r6/r6-fuzz.el` for 400+ runs per push mode,
one of this round's own completion criteria. Both runs hung
indefinitely (`ps`/`strace` confirmed ~98% CPU, zero syscalls -- a pure
computational spin, not I/O-bound). Bisected with an instrumented copy
of the fuzz script (seed/step markers, then entry/exit logging on every
helper `emacs-anki--org-import-process-next` calls) down to a chunked
(chunk-size 1) import interleaving a subtree relocation (`fz-move`,
`org-cut-subtree` + `org-paste-subtree`) between chunks; the hang was
inside `emacs-anki--org-import-field-heading-nested-headings`'s inner
`(while (re-search-forward "^\*+ " field-end t) ...)` loop.

Confirmed by wrapping the exact original function body, byte for byte,
with only outer entry/exit prints: it hung at the identical point every
time, while a minimal isolated buffer holding the exact same text,
bound, and starting position did not hang at all -- ruling out the
regex, bound, and content themselves and pointing at the call context
instead. This `re-search-forward` runs against the live buffer while
`org-map-entries` is itself still walking that same buffer to drive the
outer scan: the same class of bug as MAJOR-7 (a nested regex operation
corrupting state a still-in-flight outer regex-driven scan depends on),
one level further from the buffer this time -- nested inside
`org-map-entries`'s own traversal rather than inside a manual loop.
Genuinely a heisenbug in the strict sense: several otherwise-inert
instrumentation changes (an extra `princ`, an extra `org-get-heading`
call) made it stop reproducing, consistent with corrupted shared
match-data/scan state rather than a logic error in the search's own
bound or pattern.

First fix: extracting the field body's text once with
`buffer-substring-no-properties` and scanning that independent STRING
with `string-match`, instead of re-searching the live buffer a second
time while `org-map-entries`'s own buffer-level scan is still in
progress -- removing the nested live-buffer search entirely rather than
relying on the regex engine staying reentrant across it. Two
correctness tests confirm the rewrite is behaviorally identical to the
original (a nested non-note heading is still reported; a nested heading
that itself owns an `ANKI_NOTE_ID` is still reported too, reviewer S8).

That alone was not the whole story: re-running the completion gate's
400-run fuzz harness against the fix still hung, on the exact same
seed. Re-bisected with the same technique (entry/exit tracing, then
wrapping the exact fixed body byte for byte) down to `org-map-entries`
itself hanging advancing between two headings of a plain, unremarkable
two-field subtree; `(save-match-data ...)` around the whole callback
did not help either. Traced to Org's element cache (on by default
since Org 9.6): by the time this runs the subtree has been through many
cycles of `with-temp-buffer`-local programmatic surgery the fuzz
harness performs (direct `org-entry-put` calls, raw `insert`, repeated
`org-cut-subtree`/`org-paste-subtree` pairs relocating other notes),
none of which is guaranteed to keep that cache consistent the way
normal interactive editing does, and `org-map-entries` relies on it.
Binding `org-element-use-cache` to nil for the call reliably avoided
the hang, but silently changed `org-map-entries`'s own traversal for a
note nested below the top level, breaking 8 existing tests (a field
heading one level deeper than the default, `** Five` / `*** Front`, was
no longer visited). Replaced with `(org-element-cache-reset)` called
once right before `org-map-entries`: forcing a fresh, consistent
rebuild instead of disabling the cache fixed the hang without changing
traversal behavior.

A `with-timeout`-guarded test on a multi-note buffer shaped like the
fuzz scenario stands in as a regression guard, since the exact hang
itself is not reliably pinned to one deterministic unit test (it did
not reproduce at all against a hand-built buffer shaped the same way,
only against the fuzz harness's own accumulated buffer history) -- the
400-run fuzz gate this round already requires is the real regression
protection for this class of bug, and both push modes now complete
their full 400 iterations with zero distinct violation kinds.

### MINOR (round 6): user-typed U+E000 is indistinguishable from the marker

A user who directly types or pastes a Private Use Area character (a
Nerd Font icon glyph -- the Pomicons set in particular maps several
icons into this exact block -- or any other PUA-codepoint text a font
or input method produces) at the start of a field-body line gets it
silently stripped on push, the same as an orphaned escape marker would
be. This is a genuine, unavoidable ambiguity of a marker-based scheme:
`emacs-anki--org-import-unescape-leading-stars` cannot tell "the user's
own PUA character" apart from "import's escape marker" without
additional state this design does not keep. MINOR-2's own text
overstated the marker's rarity ("no keyboard, IME, or document format
produces it in ordinary use") -- Nerd Font icon insertion, a genuinely
common Emacs practice (`all-the-icons`, `doom-modeline`,
`org-modern` bullets, and similar), can and does produce PUA
codepoints, including ones in the U+E000 range specifically. Recorded
here as a corrected, honest account of the trade-off (not "no
keyboard/IME produces it", but "rare enough in field-body first
characters that the marker's alternative -- staying ambiguous forever
with round <= 4's comma convention, MINOR-1 -- was worse"); not solved
in round 6.

### MINOR (round 6): force-import had no confirmation

`emacs-anki-org-force-import-note-at-point` overwrites the org subtree
at point with Anki's current fields, discarding whatever local text or
edits it held -- destructive, with no confirmation prompt at all. Fixed
with a `yes-or-no-p` confirmation before any RPC call or buffer change.

## Round 7

An independent review (job `5725bea8-d45a-4f9b-9ed8-c7f164fbd06d`) found
one CRITICAL, five MAJOR, and several MINOR issues in round 6's own
diff. All CRITICAL/MAJOR items are fixed or documented below, each with
a dedicated regression test in `test/emacs-anki-test.el`; the reviewer's
own reproduction scripts (`scratchpad/import-r7/*.el`, not part of this
repository) were re-run against the fixed tree. Two further MAJOR
issues (R7-6, R7-7) were not named by the reviewer at all -- they
surfaced only from actually running the round's own completion-gate
fuzz harness, extended per the reviewer's own MAJOR-R7-5 finding to
exercise `emacs-anki-org-accept-local-state`/
`emacs-anki-org-force-import-note-at-point` -- the same pattern MAJOR-8
(round 6) already set as precedent for this codebase.

### CRITICAL-R7-1: shr's rendering context poisoned ANKI_IMPORT_HASH

`emacs-anki--html-to-plain-text` (inside
`emacs-anki--org-import-html-to-org`, the HTML-from-Anki-to-org-text
conversion import-space hashing depends on) rendered HTML via
`shr-insert-document` and returned the buffer's content WITH shr's own
text properties still attached (`(buffer-string)`, not
`buffer-substring-no-properties`). `emacs-anki--org-content-hash` hashes
`prin1-to-string` of its input, which serializes those properties right
alongside the text, so any field whose HTML round-trips through this
function -- in practice most fields, since the default
`emacs-anki-org-export-note-fields-on-push` wraps even plain text in
`<p>...</p>` on push -- got an `ANKI_IMPORT_HASH` that could never again
equal a hash computed from the org buffer's own always-property-free
`buffer-substring-no-properties` reads
(`emacs-anki--org-import-current-content-hash`), even moments after
being stamped with nothing edited in between.
`emacs-anki-org-accept-local-state`'s field-edited check (comparing
exactly those two hashes) was therefore always true, so a HEADING-ONLY
edit (an `:ID:` added, no field touched) always re-froze
`ANKI_IMPORT_HASH` to Anki's current value and let the very next sync
push the org side's stale field text right back over a phone-side edit
`accept-local-state` was supposed to protect (reviewer `guided.el`).

Fixed at the source: `emacs-anki--html-to-plain-text` now reads the shr
buffer with `buffer-substring-no-properties'.

**Transitional handling for `ANKI_IMPORT_HASH` values already on disk**,
stamped under the old (property-poisoned) algorithm -- required because
the fix changes the hash space for any field that ever exercised the shr
path, so an old on-disk value can never again equal a freshly computed
one even though the underlying text never changed: every writer of
`ANKI_IMPORT_HASH` now tags its value with a `"v2:"` prefix
(`emacs-anki--org-import-hash-tag`), and the sole reader
(`emacs-anki--org-entry-import-hash`) treats a stored value without that
prefix as absent, the same as a note that never had the property at
all. That routes every previously-affected note through this code's own
existing "no baseline yet" paths (MAJOR-C's bootstrap-on-skip; M6's own
"nothing to detect a conflict against"; import's legacy
`ANKI_CONTENT_HASH` fallback) instead of comparing an old and a new hash
that were never computed the same way -- one push/pull cycle to acquire
a fresh baseline, not a permanent refusal loop (an untagged value can
never match a fresh one, so it can never mismatch forever either), and
no data loss (the same conflict/local-edit protections that already
guard a baseline-less note keep guarding it during that cycle). Verified
with a scenario reproducing a note whose `ANKI_IMPORT_HASH` was stamped
under the pre-fix algorithm: the next import/sync drifts exactly once
(a harmless re-merge from Anki's own, unchanged content) and then stays
stable, with no local or Anki-side edit discarded at any point.

### MAJOR-R7-2: ANKI_IMPORT_HASH was a function of the caller's shr context

The same `emacs-anki--html-to-plain-text` function also let
`shr-insert-document` choose where to insert LITERAL hard newlines to
wrap long text, depending on `shr-width` (the ambient window/frame
width, when unset) and, with the default `shr-use-fonts` non-nil, on
actual font pixel metrics queried from a live window
(`shr-pixel-column`) -- meaningless in a `--batch` Emacs, where
`frame-char-width` is 1 and every word of even a short sentence landed
on its own line in an early attempt at CRITICAL-R7-1's own fix. A
user's own `shr-width`/`shr-indentation` customization (reviewer
`probe-shr.el`), or simply running the same code `--batch` vs. in a GUI
frame, changed the literal text this function returned for identical
HTML input, and so changed the hash, for text that never changed at
all.

Fixed in the same commit as CRITICAL-R7-1: binding `shr-use-fonts` to
nil (character-column filling, not font-pixel filling) and `shr-width`
to a fixed, effectively unbounded constant
(`emacs-anki--html-to-plain-text-width`) for this specific call makes
the conversion depend on nothing but the HTML text itself. Re-verified
with `probe-shr.el` (a `(setq shr-indentation 2)` customization no
longer changes a re-import's hash) and a permanent unit test
(`emacs-anki-org-import-note-hash-is-independent-of-shr-customization`).

### MAJOR-R7-3: sync's M6/CRITICAL-1 re-fetch cost 4 RPCs per note

The M6 "both sides edited" conflict pre-check and CRITICAL-1's
post-push `ANKI_IMPORT_HASH` stamp each made their own
`browser_search` + `browser_card` round trip PER NOTE, so a chunk of N
notes needing an update cost 4N RPCs total (2 for the pre-check, 2 for
the post-push stamp) -- reviewer `probe-rpc.el` measured 201 RPCs for
50 notes, growing linearly with the buffer's note count.

Fixed with `emacs-anki--org-sync-batch-fetch-import-hashes`: one
`browser_search` combining every note id needing a re-fetch with
`" OR "` (which also returns each note's DECK, a card-level property
the existing `notes_info` RPC does not carry) plus one `notes_info`
call (an existing bridge RPC, `scripts/emacs_anki_bridge.py` -- no
bridge changes needed) for every requested note's fields/tags/note-type,
replacing N pairs of single-note round trips with one pair for the
whole batch.
`emacs-anki--org-sync-partition-conflicted-entries`/
`emacs-anki--org-sync-apply-update-results`/
`emacs-anki--org-sync-apply-create-results` now request one combined
pre-fetch each instead of calling the single-note fetch per entry (the
create path only knows its note ids after `notes_create_batch`
responds, so it resolves entry/note-id pairs from the results first,
then fetches once for all of them). Re-measured with `probe-rpc.el`:
the 50-note UPDATE pass is now 5 RPCs total (0.1 per note) instead of
~201; the CREATE pass is 3 RPCs regardless of note count. Round trips no
longer grow with the buffer's note count.

### MAJOR-R7-4: the ANKI_CONTENT_HASH delete line had no test under the default push mode

`emacs-anki-org-accept-local-state`'s field-edited branch deletes
`ANKI_CONTENT_HASH` so a following sync recognizes the accepted local
text still needs pushing; the only existing regression test for this
forced `emacs-anki-org-export-note-fields-on-push` to nil (raw push),
so it never ran under the DEFAULT configuration (`t`, HTML push).
Investigating this surfaced something sharper than a coverage gap: a
scenario where the org field text itself changed already makes a fresh
push-space hash differ from ANY prior stored `ANKI_CONTENT_HASH`
regardless of whether this line clears it, so neither the existing
raw-push test nor a same-shaped html=t version actually depends on the
delete (confirmed empirically by temporarily removing the line -- both
still passed). The line's real purpose only shows up when
`ANKI_CONTENT_HASH` already holds exactly the CURRENT buffer's
push-space hash (as a caught-up sync would leave it) while field-edited
is still conservatively true because no `ANKI_IMPORT_HASH` baseline
exists yet at all: without the delete, the next sync would SKIP (fresh
hash == stored hash) and never establish a baseline either, leaving the
note stuck. Added a test constructing that precondition directly, under
the default `t` push mode.

### MAJOR-R7-5: the completion gate's own fuzz harness never called the recovery commands

`scratchpad/import-r7/r6-fuzz.el`'s operation mix never called
`emacs-anki-org-accept-local-state` or
`emacs-anki-org-force-import-note-at-point`, and
`fz-anki-edit`'s phone-side mutation never inserted real HTML markup --
so neither recovery command nor the HTML/shr path CRITICAL-R7-1/
MAJOR-R7-2 target was ever exercised by the round's own 400-run
completion gate. Fixed by adding `fz-accept-local-state` and
`fz-force-import` fuzz operations (with data-loss exemptions scoped
precisely to each command's own DELIBERATE overwrite direction -- see
their docstrings in the harness) and making half of `fz-anki-edit`'s
phone edits wrap the token in `<b>...</b>`. This is precisely what
surfaced MAJOR-R7-6 and MAJOR-R7-7 below, neither of which the
reviewer's own named findings covered.

### MAJOR-R7-6 (found by the completion gate's own fuzz run): import could overwrite an accepted-but-unpushed local edit

`emacs-anki--org-import-existing-heading-locally-edited-p` compared only
the raw-text fingerprint. `emacs-anki-org-accept-local-state`'s
field-edited branch freezes `ANKI_IMPORT_HASH` to whatever Anki held at
ACCEPT time (so the very next import/sync's hash check agrees and does
not re-trigger the refusal it just resolved) while also re-stamping the
fingerprint to the CURRENT org text (so that check stops objecting too)
-- correct for the immediate next import (CRITICAL-4/CRITICAL-R7-1's
own scenario), but the org field text being protected was never
actually pushed, so the frozen baseline does not describe it. A further
Anki-side change after that accept, before the protected local edit is
ever pushed, makes a fresh re-fetch mismatch the frozen baseline again;
with the fingerprint no longer objecting either, the old check alone
concluded "not locally edited" and let import silently overwrite the
still-unpushed local field text with Anki's newest value.

Fixed by also refusing when the org side's current field content, in
import-space, no longer equals its own stored `ANKI_IMPORT_HASH' -- the
same comparison `accept-local-state` itself makes to decide
field-edited. Immediately after a fresh accept both hashes are
identical (the same Anki snapshot), so this never fires on the case
CRITICAL-4/CRITICAL-R7-1 already protect; it only fires once Anki drifts
again afterward.

### MAJOR-R7-7 (found by the completion gate's own fuzz run): a second element-cache hang

Once MAJOR-R7-5's extra fuzz operations ran, the `FZ_N=60+` smoke run
hung indefinitely -- the same signature MAJOR-8 (round 6) already
diagnosed (near-100% CPU, a pure computational spin): Org's element
cache going stale after many cycles of `with-temp-buffer`-local
programmatic surgery in one long-lived buffer, which `org-map-entries`
relies on staying consistent. Round 6's fix
(`org-element-cache-reset` right before ONE function's own
`org-map-entries` call,
`emacs-anki--org-import-field-heading-nested-headings`) did not cover
this codebase's other `org-map-entries` call sites
(`emacs-anki--org-import-build-note-index`,
`emacs-anki--org-import-merge-field-headings-at-marker`,
`emacs-anki--org-subtree-fields-field-headings`,
`emacs-anki--org-collect-note-specs`,
`emacs-anki--org-collect-entries`); round 7's new fuzz operations added
enough extra buffer churn (and, via `accept-local-state`'s own
field-edited check and MAJOR-R7-6's extra disjunct, far more calls into
`emacs-anki--org-subtree-fields-field-headings` specifically) to reach
the same stale-cache state through one of these instead.

Bisected by running the fuzz harness at `FZ_N=1` per seed (all 60
individually completed well under the batched run's 300s timeout,
ruling out a single-seed trigger) against the batched `FZ_N=60` run
(hung), narrowing it to cross-run state accumulation within one Emacs
process. Fixed the same way round 6 did: `org-element-cache-reset'
right before each of the remaining call sites.

### MINOR items

- The R3 regression test
  (`emacs-anki-org-sync-accept-local-state-heading-only-edit-does-not-block-a-later-pull`)
  used only plain-text fields, so it could not have caught
  CRITICAL-R7-1 on its own (a coincidental pass, not a real guard).
  CRITICAL-R7-1's own new test
  (`emacs-anki-org-sync-accept-local-state-heading-only-edit-with-html-field-does-not-block-a-later-pull`)
  reproduces the identical scenario end to end under the DEFAULT `t`
  push mode, which wraps even plain text in `<p>...</p>` -- covering
  this gap without duplicating the existing plain-text test.
- `mutate6.py`'s ERT selector (`"org-import\|org-sync\|org-subtree"`)
  misses 2 of the round's newer test names; reviewed but not widened --
  it is a `scratchpad/`-only verification tool, not shipped code, and
  the two round-7 mutation harness runs actually used
  (`mutate6.py`/`mutate7.py` against this branch's head, see
  Verification below) both ran and reported results, so the gap did not
  block verification this round either.
- The stale "1250 tests" figure two sections below is replaced with
  this round's own count (see Verification).
- M13/M14/M15's "no longer reachable code shapes" wording (this file,
  Verification section) was itself inaccurate, not just imprecise --
  corrected in place; see that section.
- No new Allium contract file was added under `docs/requirements/` for
  round 7. All of this round's fixes are internal correctness/
  performance repairs of contracts this design document (and round 6's
  own scenario matrix, `emacs-anki-org-sync-state-matrix-*`) already
  states in prose and pins in tests; no NEW externally observable
  behavior contract was introduced (accept-local-state, force-import,
  and the decision table's rows are all unchanged in their documented
  shape -- round 7 only fixes cases where the implementation did not
  yet match what this document already said they should do). A future
  round that changes the decision table's own rows, rather than fixing
  a mismatch against it, should pair that change with a delta Allium
  file per `rules/spec-artifact-workflow.md`.

## Round 8

An independent review (job `9681f65c-cce4-442c-86ca-48925cd1e955`) found
two CRITICAL, one MAJOR, one MAJOR (mutation-coverage), and three MINOR
issues in round 7's own diff. Every CRITICAL/MAJOR item is fixed with a
dedicated regression test in `test/emacs-anki-test.el`, each confirmed
by hand to fail against the exact reviewer-supplied mutation and pass
against the real code before being committed; the reviewer's own
reproduction scripts (`scratchpad/import-r8/*.el`, not part of this
repository) were re-run against the fixed tree.

### CRITICAL-R8-1: field-alist key-space mismatch between browser_card and notes_info

`emacs-anki--org-content-hash' hashes `prin1-to-string' of its input, so
a field alist's KEY TYPE is part of the hashed value, not just its
name/value pairs. `browser_card`'s `fields` result is JSON parsed by
`emacs-anki--consume-line` with `:object-type 'alist` and no `:key-type`
override, which Emacs's `json-parse-string` interns into Lisp SYMBOLS
for every JSON object, nested ones included -- confirmed directly:
`(json-parse-string "{\"fields\":{\"Front\":\"x\"}}" :object-type 'alist
...)` returns `((fields (Front . "x")))`, not string keys. Round 7's own
`emacs-anki--org-sync-notes-info-fields` (MAJOR-R7-3's batch path)
explicitly re-strings its field names with `(symbol-name (car pair))`,
and an org-buffer read (`emacs-anki--org-subtree-fields-field-headings`)
is always string-keyed already. The result: `emacs-anki--org-sync-fetch-
import-hash` (the per-note `browser_card` path) and `emacs-anki--org-
sync-batch-fetch-import-hashes` (the `notes_info` batch path) computed
DIFFERENT hashes for the identical note, and round 7's own new M6
disjunct in `emacs-anki--org-import-existing-heading-locally-edited-p`
(comparing a `browser_card`-sourced stored baseline against an org-buffer-
sourced current hash) flagged a freshly imported, completely unedited
note as "locally edited" -- permanently refusing every later import of
it, and separately making `emacs-anki-org-accept-local-state`'s frozen
baseline never agree with a later batch M6 re-fetch for the same note.

The existing r6 fake test backend (`test/emacs-anki-test.el`) could not
have caught this: it builds `browser_card`'s `fields` from ELisp
literals with hardcoded STRING keys, never exercising a real JSON parse.
Fixed at the single point every field alist -- `browser_card`'s,
`notes_info`'s (already re-stringed), and the org-authored spec's -- has
always passed through before hashing or rendering:
`emacs-anki--org-import-normalize-fields` now runs each key through the
new `emacs-anki--org-field-name-to-string`, canonicalizing it to a
string regardless of the source. Verified with a new "real bridge" test
fake that round-trips every RPC result through actual
`json-encode`/`json-parse-string` instead of ELisp literals
(`emacs-anki-test--r8-*` helpers), matching production's own parsing
exactly; the fix incidentally also makes `emacs-anki--org-import-
heading-candidate` and the render path correctly read a real (symbol-
keyed) `browser_card` result's `Front`/`Back` field, which the pre-fix
code's `(alist-get "Front" fields nil nil #'equal)` string lookups could
never have matched against a real symbol key either -- not a new,
separately-scoped bug, but the same root cause.

### CRITICAL-R8-2: batch browser_search's limit undercounts multi-card notes, and a missing prefetch entry read as "no conflict"

`emacs-anki--org-sync-batch-fetch-import-hashes` asked `browser_search`
for `limit . (length ids)` -- a limit on NOTE count -- but the bridge's
`browser_search` (`scripts/emacs_anki_bridge.py`) slices `col.find_cards
(query)`'s result, which is CARD ids, not note ids. A note with more
than one card (e.g. "Basic (and reversed card)", or a multi-index
cloze) ate more than one slot in that limit, silently dropping a later
note in the same batch from `prefetched` entirely. `emacs-anki--org-
sync-entry-anki-conflict-p` then read that missing entry the same way
it reads a genuinely untracked note -- `(and fresh (not (equal fresh
stored)))` is nil when `fresh` (the prefetched lookup) is nil -- fail-
open, "no conflict", exactly the data loss M6 exists to prevent.

Fixed two ways: `browser_search`'s response reports `total` (the bridge's
true pre-slice card count, `len(card_ids)`, always present regardless of
the limit used); when it exceeds what was just requested, one more round
trip with `limit . total` is guaranteed to cover every matching card.
Separately, `emacs-anki--org-sync-entry-anki-conflict-p` now fails SAFE:
a checkable entry (has both a stored baseline and a `:note-id`, meaning
this check WAS asked to verify it) whose note-id is still missing from
`prefetched` -- whether from a still-truncated batch, or the whole
prefetch round trip failing (see the MINOR logging fix below) -- is now
treated as a conflict, not "no conflict", so a note this code could not
verify blocks the push instead of silently losing an undetected edit.

Verified against the reviewer's `probe-limit.el` (three notes, two cards
each, `limit=3` on the first `browser_search` call now retries at
`limit=6` and resolves all three) and a dedicated fuzz harness
(`scratchpad/r8-2-fuzz.el`, not part of this repository, built on the
same real-bridge fake as CRITICAL-R8-1 extended with per-note card
lists) run 1200 iterations in each of `FZ_HTML=0`/`FZ_HTML=1`: `html=nil
runs=1200 distinct violation kinds=0`, `html=t runs=1200 distinct
violation kinds=0`. Reverting either half of the fix independently
reproduces "PHONE-LOST ... org-conflict" violations in ~200 runs,
confirming the fuzz harness actually exercises this bug rather than
trivially passing.

### MAJOR-R8-3: M6 was inactive for a note with an untagged (pre-v2) baseline

`emacs-anki--org-entry-import-hash` treats a stored `ANKI_IMPORT_HASH`
that does not carry `emacs-anki--org-import-hash-version` ("v2:", from
CRITICAL-R7-1's tagging) as absent -- the same as a note that never had
the property at all, by design, so a note fetched under the pre-v2
(property-poisoned) algorithm does not get compared against an
incompatibly-computed fresh hash. But `emacs-anki--org-sync-entry-anki-
conflict-p`'s `(when (and stored note-id) ...)` guard could not tell
"no baseline was ever recorded" (safe to skip M6 -- nothing to compare)
from "a baseline WAS recorded but is unverifiable" (unknown, must not
silently skip either) -- both read as `stored` = nil. A note migrating
through the v2 hash-version upgrade window, edited on BOTH sides, then
synced, lost its Anki-side edit silently on the very first sync after
the upgrade instead of refusing, the way the already-tagged (post-
migration) case already does.

Fixed with a new predicate, `emacs-anki--org-entry-import-hash-present-
untagged-p`, that distinguishes the two cases by reading the raw
property directly instead of through `emacs-anki--org-entry-import-hash`.
`emacs-anki--org-sync-entry-anki-conflict-p` now treats the untagged-
but-present case as a conflict too (fail safe, same reasoning as
CRITICAL-R8-2's PREFETCHED-miss case) -- costing the note one manual
`emacs-anki-org-accept-local-state`/`emacs-anki-org-force-import-note-
at-point` resolution during the migration window, not a silent loss.
This is a real, accepted behavior change for that transitional window:
a pre-v2-baseline note that is due for a sync UPDATE and has NOT
actually changed on the Anki side will now also be refused.

**Correction (round 9, MAJOR-R9-3):** this section previously claimed
that refusal converges the note to a v2-tagged baseline "on the very
next successful sync/accept/force-import" -- as if plain SYNC alone,
repeated, eventually gets there on its own. It does not. The refusal
path stamps nothing: `emacs-anki--org-sync-entry-anki-conflict-reason`
(round 9) returning `'untagged-legacy` only adds the note to
`conflicted-entries`, and neither `emacs-anki--org-sync-run-entries` nor
anything it calls writes `ANKI_IMPORT_HASH` for a refused entry. Running
sync again re-reads the same untagged property and refuses again,
unchanged, indefinitely -- confirmed against `probe-r9.el` scenario D
(4 consecutive syncs, all refused, `ANKI_IMPORT_HASH` byte-for-byte
identical after each one) and reproduced directly against this
codebase's own `r6-` test harness (6 consecutive syncs, same result).
The three real escapes are:

- `emacs-anki-org-accept-local-state`, which stamps a fresh, correctly
  tagged `ANKI_IMPORT_HASH` without contacting Anki when the field
  content has not itself changed, or re-fetches and stamps one when it
  has (see that command's own docstring).
- `emacs-anki-org-force-import-note-at-point`, which overwrites the org
  subtree from Anki's current fields and stamps a fresh tagged hash.
- A *successful* IMPORT of the same note -- but only when the org side
  was not also edited: import has its own, symmetric local-edit
  refusal, so a note edited on both sides is refused by both commands
  until one of the first two above resolves it manually.

Sync alone, however many times it is run, is not one of the three.

Verified against all four of the reviewer's `probe-mig.el` scenarios:
A (migration, nothing edited -- one harmless drift then stable, import-
side, unaffected), B (migration + local org edit -- import refuses,
unaffected), C (migration + BOTH sides edited, then SYNC -- now refuses;
before this fix, sync silently pushed org's text over Anki's PHONETOK
edit), C' (same as C with a v2-tagged baseline, control -- unchanged,
still refuses).

### MAJOR-R8-4: mutate8.py's own re-placed patterns found M11/M18b surviving

Round 7's own Verification section recorded M11 (sync's update-apply
path stamping `ANKI_IMPORT_HASH`) and M18b (accept-local-state's field-
edited branch re-stamping it) as `PATTERN COUNT 0` against round 7's own
refactor and treated that as "the same stale-pattern-text situation
round 6 already documented... not re-derived here as new findings" --
i.e., assumed still covered without actually re-measuring. Round 8's
reviewer re-placed both patterns against the current code shape
(`mutate8.py`) and found BOTH mutants apply cleanly AND survive: no
existing test asserted on `ANKI_IMPORT_HASH` strongly enough to notice
either mutation being silently dropped. The nearest-looking existing
test for M18b
(`emacs-anki-org-sync-accept-local-state-stamps-a-real-import-hash-so-
the-next-import-skips`) only checks that a LATER import leaves the local
edit's TEXT alone, which holds whether that import actually skips or
simply refuses again -- too weak to distinguish the two.

Two new targeted tests close the gap, each confirmed (by hand, applying
the exact `mutate8.py` replacement string to a scratch copy) to fail
against its named mutant and pass against the real code:
`emacs-anki-org-sync-update-path-stamps-a-real-import-hash-so-the-next-
import-skips` (M11) and `emacs-anki-org-sync-accept-local-state-stamps-
the-import-hash-tag-not-just-recomputes-it` (M18b, asserts directly that
the stored `ANKI_IMPORT_HASH` after accepting equals a fresh re-fetch of
Anki's own current fields, not merely that the edit survives). Re-run:
M11, M12, M18b, and the reviewer's own new R8b/R8c/R8d mutants all
CAUGHT. R8a's exact pattern text no longer matches (CRITICAL-R8-2's fix
rewrote `emacs-anki--org-sync-entry-anki-conflict-p`'s body into a
`cond`), so `mutate8.py` reports `PATTERN COUNT 0` for it; a hand-applied
equivalent ("ignore `prefetched`, always return nil") is now caught by
FOUR tests, including the new CRITICAL-R8-2 fail-safe test -- a stronger
position than round 7's own bare "0 unexpected" claim left it in.

The general lesson recorded here rather than left implicit: **a
mutation pattern that no longer applies to the current code is not
evidence the mutant is still caught -- it is simply unmeasured**, and
each round's own remediation must re-place the previous round's mutation
patterns against ITS OWN final code shape (not just accept the prior
round's "still covered" assumption) before claiming mutation coverage
is maintained.

### MINOR items (round 8)

- The batch prefetch round trip in `emacs-anki--org-sync-batch-fetch-
  import-hashes` was wrapped in a bare `(error nil)`: one bad id used to
  invalidate the ENTIRE batch's re-fetch silently, with no way to tell
  "nothing needed re-fetching" from "the re-fetch itself failed". Now
  logs the error (`message`) before returning the still-empty table;
  behavior otherwise unchanged.
- Its `cl-loop for id in ids for note-row in info` pairs two lists with
  parallel `for` clauses, which stop silently at whichever is shorter --
  a `notes_info` response with fewer rows than requested ids used to
  drop every id past that point from the result with no signal at all.
  Now logs the length mismatch before continuing.
- `emacs-anki--org-subtree-fields-field-headings` resets the org-element
  cache on every call (MAJOR-R7-7) so its own nested `org-map-entries`
  sees a fresh one; called once per note from inside `emacs-anki--org-
  collect-entries`'s own outer `org-map-entries` scan, that reset also
  invalidated the cache the outer scan itself relies on, forcing a
  rebuild on every note instead of once for the whole scan (measured
  17-26% slower on a 100-400 note buffer via reviewer `probe-perf.el`).
  `emacs-anki--org-batch-cache-reset-active` lets an outer scan that
  never mutates the buffer between notes (`emacs-anki--org-collect-
  entries` is a pure read) claim the reset for its own run; left unbound
  everywhere else -- including `emacs-anki--org-import-field-heading-
  nested-headings` and `emacs-anki--org-import-merge-field-headings-at-
  marker`, both deliberately left untouched since they run from chunked
  import/merge flows that DO mutate the buffer between notes, where a
  stale cache would be unsafe, not just slower.

## Round 9

Independent review (job `ea18cc8a-a392-4949-86e9-959f5f2db748`) of the
round-8 diff found one CRITICAL, two MAJOR, and two MINOR issues. All
five findings shared one blind spot: every reviewer/test fake used
against `emacs-anki--org-sync-*` through round 8 (the `matrix-*` mock in
`test/emacs-anki-test.el`, and the reviewer's own probe libraries)
answers `notes_info` and `browser_card`, whether by hand-written Elisp
literals or a "real bridge" JSON round trip -- none of them ever asked
what the pure Elisp backend (`emacs-anki-backend` = `'emacs-anki') ITSELF
serves, which was neither.

### CRITICAL-R9-1: sync permanently refused every update under the pure Elisp backend

`emacs-anki--org-sync-batch-fetch-import-hashes` (MAJOR-R7-3) resolves a
sync batch's fresh Anki-side hashes with one `browser_search` call using
a combined `nid:A OR nid:B ...` query, then one `notes_info` call. Under
`emacs-anki-backend` = `'emacs-anki', **both** calls failed:
`emacs-anki-elisp--search-term` had no `nid:` branch at all (it fell
into the generic `":"` refusal), `emacs-anki-elisp--compile-query` had
no `OR` combinator, and `notes_info` was entirely absent from
`emacs-anki-elisp--implemented`. The batch prefetch's own
`condition-case` caught whichever of the two failed first and returned
an empty hash table, and `emacs-anki--org-sync-entry-anki-conflict-p`'s
round-8 fail-safe design (CRITICAL-R8-2: a checkable entry missing from
the prefetch table is a conflict, not "no conflict") then treated EVERY
update after a note's first sync as an unresolvable conflict, forever --
on a backend where nothing on the Anki side had actually changed.
Reproduced with reviewer `probe-r9c.el`: four consecutive syncs of a
note only edited on the org side, all four refused; the same buffer
under `emacs-anki-backend` = `'anki-native` updates normally every time.

Two design options existed: teach the sync-side prefetch a fallback for
backends lacking these RPCs, or serve the RPCs from the pure Elisp
backend itself. The second was taken, and turned out to be the smaller
change: `emacs-anki-elisp--study-note` and
`emacs-anki-elisp--study-field-alist` (already reading a note's
model/fields/tags for `study_next`) cover everything `notes_info` needs,
and Anki's `nid:`/`OR` search grammar is a handful of lines against the
existing term-compiler and tokenizer. Fixed:

- `emacs-anki-elisp--search-term` gained an `nid:` branch (`c.nid = ?`;
  a non-numeric or unmatched id is an empty result, like an unknown deck
  name already is for `deck:`).
- `emacs-anki-elisp--compile-query` now splits its query on a bare `OR`
  keyword into AND-groups (`emacs-anki-elisp--search-split-or` +
  `emacs-anki-elisp--compile-and-group`), each compiled independently
  and then OR'd together -- the one boolean combinator the sync batch
  path needs, and the only place in this codebase that emits it.
- `emacs-anki-elisp--notes-info` (new) answers `notes_info` by reusing
  `emacs-anki-elisp--study-note`/`--study-field-alist`, registered in
  `emacs-anki-elisp--implemented`. An id that does not resolve answers
  nil at its position, matching the bridge's own `{}`-at-that-position
  contract `emacs-anki--org-sync-batch-fetch-import-hashes`'s docstring
  already documents.

`emacs-anki-org-force-import-note-at-point` still refuses under the pure
Elisp backend (it needs `browser_card`'s full rendered-card shape, not
just fields/tags/model, to reconstruct org markup) -- this was already
true before round 9 and is unrelated to the sync path CRITICAL-R9-1 is
about; recorded here as a known limitation rather than silently
expanded into this round's scope. `emacs-anki-org-accept-local-state`'s
own re-stamp path (`emacs-anki--org-sync-fetch-import-hash`) still calls
`browser_card` too and is equally unaffected by this fix, but no longer
needs to be reached at all for the common case: with `notes_info`
working, an Anki-unchanged note's update now succeeds through plain
`sync` without any manual recovery command.

**Backend parity gate** (the review's own stated lesson): new
`test/emacs-anki-elisp-org-sync-parity-test.el` drives
`emacs-anki--org-sync-run-entries` against the REAL
`emacs-anki-elisp-dispatch` and a real schema-11 collection -- no RPC
mock stands between the test and the backend -- covering create,
repeated update (the exact CRITICAL-R9-1 regression), and the
conflict-refuse leg (M6 still correctly refuses a genuine Anki-side
edit under this backend). Every other org-sync test in the suite mocks
`notes_info`/`browser_card`; this file is the one that cannot.

Verified against reviewer `probe-r9c.el` re-run as-is (the probe's own
mock hardcodes `notes_info`/`browser_card` as permanently unsupported,
so it still reproduces the pre-fix symptom by construction -- it is
testing the "sync-side fallback" design option this round did not take,
not the real backend) and against an adapted version driving the REAL
`emacs-anki-elisp-dispatch`: `sync#1 (create) -> (:c 1 :u 0 :f 0)`,
`sync#2..4 (org edit) -> (:c 0 :u 1 :f 0)` each time, with Anki's own
`Back` field reading the latest edit after each one.

### MAJOR-R9-2: three different refusal causes shared one message and one recommendation

`emacs-anki--org-sync-conflict-message` sent three causes to the
identical "has changed in Anki since it was last synced" text and the
identical `accept-local-state`/`force-import-note-at-point`
recommendation: (a) a confirmed Anki-side edit, (b) a prefetch that
could not confirm Anki's state either way (transient RPC failure,
self-healing on a plain retry -- or a note no longer resolving in Anki
at all, folded into the same bucket; see the MINOR item below), and (c)
an untagged pre-v2 `ANKI_IMPORT_HASH` baseline that cannot be compared.
For (b), the shared recommendation was actively dangerous: if it
coincides with a genuine, simultaneous Anki-side edit, following the
message's own advice to run `accept-local-state` overwrites that edit --
exactly what M6 (round 6) exists to refuse (reviewer probe D).

Fixed with a new `emacs-anki--org-sync-entry-anki-conflict-reason`,
which `emacs-anki--org-sync-entry-anki-conflict-p` now wraps, returning
one of `'anki-edited` / `'unresolved` / `'untagged-legacy` instead of a
bare boolean. `emacs-anki--org-sync-partition-conflicted-entries` carries
the reason through as `(entry . reason)` pairs, and
`emacs-anki--org-sync-conflict-message` now takes the reason and gives
each cause its own text: `'unresolved` recommends retrying first and
warns that `accept-local-state` pushes regardless of whether Anki's side
also changed; `'untagged-legacy` names the un-migrated baseline as the
reason the check could not run; `'anki-edited` keeps the original
wording, since that is the one cause where sync really did confirm
Anki's fields moved.

`emacs-anki--org-sync-run-entries`'s result plist gains `:failure-
reasons`, a list of reason symbols parallel to the conflict portion of
`:errors` -- the shape reviewer `probe-r9b.el` already expected from a
`:why` field it read off the result, confirming the review's own
verification tooling anticipated this exact change.

MINOR (round 9, solved together with MAJOR-R9-2 per the review): a note
deleted in Anki (`probe-r9.el` scenario G) hit the identical false "has
changed in Anki" message forever, for the same structural reason as (b)
above -- `emacs-anki--org-sync-batch-fetch-import-hashes` cannot
currently distinguish "the whole round trip failed" from "this specific
id resolved to nothing" (both leave that id absent from the returned
hash table), so both fold into the same `'unresolved` reason and now
share its more honest message ("... or the note no longer resolves in
Anki -- it may have been deleted"). Verified directly: `sync ->
(:failed 1 :failure-reasons (unresolved))` with the deleted-note error
text naming that possibility, instead of falsely asserting a change.

Verified against `probe-r9.el` scenario D (untagged baseline) and G
(deleted note), and `probe-r9b.el`'s E/* (style-change) matrix, G'
(deleted note) and F' (transient prefetch failure + retry) scenarios,
all re-run against the fixed tree; `:why`/`:failure-reasons` now reports
`unresolved` for the transient/deleted cases and `anki-edited` for a
genuine Anki-side edit, and F''s retry (no longer under the broken rpc)
self-heals as the probe's own comment expects.

### MAJOR-R9-3: see the "Correction (round 9, MAJOR-R9-3)" note inside MAJOR-R8-3 above

MAJOR-R8-3's own section claimed an untagged-baseline refusal
"converg[es] to a v2-tagged baseline on the very next successful
sync/accept/force-import" -- worded to suggest plain `sync` alone,
repeated, eventually resolves it. It does not: the refusal path stamps
nothing, so sync refuses again every time, unchanged, until
`accept-local-state`, `force-import-note-at-point`, or a successful
import (itself refused if the org side was also edited) intervenes.
Corrected in place rather than duplicated here; see that note for the
measurement (`probe-r9.el` scenario D, and this codebase's own `r6-`
harness, 6 consecutive syncs).

### MINOR items (round 9)

- `test/emacs-anki-test.el`'s `notes_info`-length-mismatch test stubbed
  `emacs-anki--rpc` with an unused `args` parameter, tripping
  `byte-compile-error-on-warn`. Renamed to `_args`; pre-existing (present
  at `main` `17141d2`, not introduced this round), fixed as named by the
  review. Three other, unrelated `Unused lexical argument` notes remain
  at `test/emacs-anki-test.el:4213/4233/7303` and
  `test/emacs-anki-elisp-test.el:76/224/244` (`variable '_path' not left
  unused`) -- all confirmed present at `main` before this round's first
  commit, out of this round's named scope, the same treatment round 8's
  own verification section gave the first of these.

## Round 10

### CRITICAL-R10-1: accept-local-state reported success on a failed re-fetch, with no working escape on the pure Emacs backend

`emacs-anki-org-accept-local-state`'s re-fetch of a note's current
Anki-side value (needed only when a field edit is being accepted, to
protect it from a later import overwriting it, CRITICAL-4/round 6) went
through `emacs-anki--org-sync-fetch-import-hash`, which used only
`browser_search`/`browser_card`. The pure Emacs backend does not
implement `browser_card` at all, so this re-fetch failed every single
time under it -- silently, inside a bare `condition-case` -- and the
caller treated nil the same as "nothing needed re-fetching": the
command always printed "Accepted..." while `ANKI_IMPORT_HASH` never
moved, so the very next sync refused with the same `anki-edited' (or
`untagged-legacy') conflict, forever, with no working escape a pure
Emacs backend user could take (reviewer probe-d.el, scenario D1;
completion gate probe-c.el, scenario C7 already showed
`emacs-anki-org-force-import-note-at-point' honestly refusing the same
gap -- `accept-local-state`'s silent "success" was the dangerous half).

Fixed with two independent changes (`eb44a2b`):

1. `emacs-anki--org-sync-fetch-import-hash` now falls back to the same
   `notes_info`-based re-fetch `emacs-anki--org-sync-batch-fetch-import-
   hashes` already uses for a whole sync batch's prefetch (CRITICAL-R9-1,
   round 9), when the active backend serves `notes_info` but not
   `browser_card` -- a single-note request is just a one-entry batch,
   reused rather than duplicated. This alone makes accept-local-state
   actually succeed under the pure Emacs backend.
2. `emacs-anki-org-accept-local-state` no longer reports success when a
   re-fetch it DID attempt (field-edited, a numeric note id, a style the
   hash re-fetch supports) still comes back nil -- it refuses by name
   (`user-error`) instead, writing nothing, not even the fingerprint,
   until a needed re-fetch is known to have succeeded. This covers the
   residual genuine-failure case (a note deleted in Anki, or a backend
   serving neither `browser_card` nor `notes_info`) that change 1 does
   not turn into a real success.

`emacs-anki-org-force-import-note-at-point` is unaffected -- it calls
`browser_card` directly, not this function, and already refuses
honestly.

Two pre-existing tests asserted the old silent-success behavior as
their pass condition: `emacs-anki-org-sync-accept-local-state-restamps-
the-fingerprint-without-contacting-anki` stubbed `emacs-anki--rpc` to
always error and asserted no error propagated, which the OLD swallow-
and-succeed behavior happened to satisfy for the wrong reason (the
scenario had no `ANKI_IMPORT_HASH` baseline at all, so `field-edited`
was conservatively true and a re-fetch WAS attempted and silently
failed); it now sets a real matching baseline first, so `field-edited`
is genuinely false and no re-fetch is attempted at all, restoring the
test's own stated intent. `emacs-anki-org-sync-accept-local-state-
clears-a-content-hash-that-already-matches-under-html-push` stubbed
`browser_search` to answer empty rows for every query, which the OLD
behavior read as "card not found, nothing to re-fetch"; the stub now
resolves note 7 with the same fields the buffer already holds, the way
a real backend would, since a re-fetch this scenario's own
conservatively-true `field-edited` branch requires must now actually
resolve.

Verification: probe-d.el re-run against the fixed worktree -- D1 (pure
Emacs backend) now matches its own D2 (bridge-equivalent control)
exactly: `hash after` moves to the same value D2 computes, and
`sync after accept 0` shows `updated=1 failed=0` where it used to show
`updated=0 failed=1 reasons=(anki-edited)` forever. D3 (untagged-legacy)
now shows `still untagged? nil` and converges the same way. Three new
tests in `test/emacs-anki-elisp-org-sync-parity-test.el` (the "backend
parity gate", CRITICAL-R9-1) pin this against the REAL
`emacs-anki-elisp-dispatch`, no RPC mock: the D1 recovery, the D3
migration, and a genuine-failure refusal (a deleted note) that must
leave `ANKI_IMPORT_HASH`/`ANKI_ORG_FINGERPRINT` untouched.

### MAJOR-R10-2: a literal or dangling `OR` compiled to match-all under the pure Emacs backend's search

`emacs-anki-elisp--search-tokens` stripped quote marks while splitting
a `browser_search` query into terms, without remembering a token had
been quoted -- so a literal search for `"OR"` read back identical to
the bare `OR` combinator `emacs-anki-elisp--search-split-or` looks for.
Separately, a leading, trailing, or doubled `OR` left an empty
AND-group on one side of the split, which
`emacs-anki-elisp--compile-and-group` compiled to the unconditional-
true SQL literal `"1"` -- OR'd with anything, still unconditional-true.
Both silently matched the WHOLE collection instead of the intended
text, or instead of refusing the query the way this module already
refuses everything else it cannot compile (reviewer probe-a-search.el,
scenarios A2/A4/A6/A7). This search path is reachable well beyond the
browser: org import's own note-card-id resolution and the
CRITICAL-R9-1 batch import-hash prefetch (`nid:A OR nid:B OR ...`) both
compile through it.

Fixed (`3facc6d`): `emacs-anki-elisp--search-tokens` now returns
`(TEXT . QUOTED-P)` pairs instead of bare strings, so quoted-ness
survives quote-stripping; `emacs-anki-elisp--search-split-or` only
treats an UNQUOTED `"OR"` token as the combinator; and
`emacs-anki-elisp--compile-query` refuses by name (the same
`emacs-anki-unsupported` path everything else uses) when a query that
DID split on `OR` leaves any group empty. A query with no `OR` at all
-- including `""`, meaning "everything" -- is untouched: only a group
that came from an actual split can be dangling, so the existing
match-all-on-empty-query behavior is preserved.

### MAJOR-R10-3: the native backend's `notes_info` never reported `cards`, and being registered as implemented silently widened what that gap could do

`emacs-anki-elisp--notes-info-row` never built the `cards` key the
bridge's own `notes_info` (`scripts/emacs_anki_bridge.py`) always
carries alongside `noteId`/`modelName`/`tags`/`fields`. On its own this
would be a shape gap; combined with `notes_info` already being
registered as implemented (CRITICAL-R9-1, round 9), it became worse:
`emacs-anki-backend-supports-p` answering non-nil for `notes_info` lets
`emacs-anki-connect--serve`'s pre-dispatch gate stop refusing
AnkiConnect's `notesInfo` against the pure Emacs backend, so the
missing key did not surface as a clean refusal any more -- it surfaced
as AnkiConnect silently telling a caller like Yomitan that a real note
with real cards has none at all (reviewer probe-b-notesinfo.el,
scenario B1; probe-f.el, through `emacs-anki-connect--serve` itself).

Fixed (`b87ffb6`): `cards` is now filled from the `cards` table by
`nid`, the same way the bridge builds it from `note.cards()`.

### MAJOR-R10-4: a large sync batch's `nid:A OR nid:B OR ...` prefetch exceeded SQLite's own expression-depth limit

`emacs-anki--org-sync-batch-fetch-import-hashes` compiles a whole sync
batch's ids into one `nid:A OR nid:B OR ...` query (CRITICAL-R9-1,
round 9) so a large batch's re-fetch costs one round trip instead of
one per note. Compiled the ordinary way, N-1 nested boolean `or`s in
one SQL expression, a batch above roughly 1000 notes built an
expression tree deeper than SQLite's own parser limit and the WHOLE
prefetch failed with `Database error: Expression tree is too large
(maximum depth 1000)` -- reachable both through
`emacs-anki-org-create-chunk-size`, a `defcustom` a user can raise
above its default of 50, and through `emacs-anki--org-sync-run-entries`
itself, a public entry point the parity tests call directly (reviewer
probe-e.el). Combined with CRITICAL-R10-1's old "a failed prefetch
reads as nothing needed re-fetching", a batch this large would have
refused every note in it forever, not just failed once.

Fixed (`13e52a2`): `emacs-anki-elisp--compile-nid-or-chain` recognizes
when every `OR`-split group is exactly one un-negated `nid:` term and
compiles the whole chain as a single flat `c.nid in (...)` clause
instead -- an `IN`-list carries no expression-depth limit no matter how
many ids it holds. Any other `OR`-chain shape is unaffected, still
compiled the existing nested-`OR` way.

Verification: probe-e.el re-run against the fixed worktree -- n=1000
and n=1500 now both show `updated=<n> failed=0 reasons=nil` where they
used to show `updated=0 failed=<n> reasons=(unresolved)` with the SQL
depth error logged.

### MINOR items (round 10)

- `emacs-anki--org-sync-conflict-message`'s `unresolved` case named two
  possible causes -- a transient re-fetch failure, or the note having
  been deleted in Anki -- then unconditionally advised "Try syncing
  again first, since this usually clears on its own," which is true for
  only one of the two causes it had just named (a deleted note is never
  transient). Scoped the retry advice to the transient case explicitly
  (`b155652`).
- Not fixed, left as documented, deliberate round-9 behavior: `nid:`
  with a non-numeric argument (`string-to-number` reading it as `0`)
  compiles to `c.nid = 0`, an empty result rather than a refusal --
  CRITICAL-R9-1's own comment at the `nid:` branch in
  `emacs-anki-elisp--search-term` explains this was chosen deliberately
  so a non-numeric or unmatched id behaves the same as a deck name
  nothing holds, not to relitigate here without being asked. Unlike
  MAJOR-R10-2's match-ALL failure mode, this fails toward an honest
  empty result (no note has `nid = 0`), not a dangerous over-broad one.
  Comma-separated `nid:1,2` lists and case-insensitive `or` are real
  Anki search-grammar features this backend does not implement; left as
  scope for a future round rather than added speculatively here.
- The bridge's own `notes_info` argument validation (rejecting a
  non-list `notes`) is not mirrored by the pure Emacs backend's
  `emacs-anki-elisp--notes-info`, observable only through the
  AnkiConnect surface, not the sync path CRITICAL-R9-1/R10-1 depend on;
  left as scope for a future round.

## Round 11

No CRITICAL findings this round -- the lightest verdict of the eleven
rounds so far. Two MAJOR issues (review job
`b743237d-5598-453c-8ba9-840474ab9ba7`), both fixed.

### MAJOR-R11-1: accept-local-state's docstring contradicted CRITICAL-R10-1 (round 10)

`emacs-anki-org-accept-local-state`'s docstring still opened with "without
contacting Anki" and called its field-edited re-fetch "best-effort; an
RPC failure here does not fail the command" -- true before round 10, but
CRITICAL-R10-1 (round 10, `eb44a2b`) changed exactly that: a re-fetch
this command DOES attempt now signals `user-error` instead of proceeding
to report "Accepted..." success, as the CRITICAL-R10-1 paragraph
appended later in the SAME docstring already said. Round 10 only updated
that trailing paragraph; the opening framing it contradicted was left in
place, and the CRITICAL-R10-1 paragraph's own "the best-effort framing
above" cross-reference would have gone dangling once that framing was
removed.

Fixed (`c1c1bb0`, docstring only, no code change): "without contacting
Anki" is now scoped to the case where it is actually true (no field
edit, so the fingerprint restamp is the only work done); the
"best-effort ... does not fail the command" framing is removed and
replaced with a pointer to CRITICAL-R10-1 for what a failed required
re-fetch does; and CRITICAL-R10-1's own cross-reference is reworded so
it no longer points at removed text. Cross-checked directly against the
code: `emacs-anki-org-accept-local-state` signals `user-error` when
`refetchable` is non-nil and the re-fetch returns nil, before writing
anything -- matching the corrected docstring, not the old one.

Verification: a new regression test,
`emacs-anki-org-sync-accept-local-state-docstring-does-not-contradict-critical-r10-1`,
asserts the docstring no longer contains "best-effort" or "does not
fail the command", still scopes "without contacting Anki" to the
no-field-edit case, and still carries the CRITICAL-R10-1 explanation it
must not contradict -- confirmed RED against the pre-fix docstring and
GREEN after; manually reverting the docstring back to the old wording
reproduced the RED failure again. All 11 `accept-local-state` tests
pass; checkdoc reports no new warnings for this function.

### MAJOR-R11-2: a bare `AND` or lowercase `or` silently returned fewer notes, no error

`emacs-anki-elisp--search-split-or` only recognized the exact string
`"OR"` (uppercase, MAJOR-R10-2's own fix) as the OR combinator, but
Anki's own search grammar reads `or` and `OR` the same way
(case-insensitive) -- a lowercase `alpha or delta` silently compiled
`or` as a third AND'd text term instead of splitting into two groups,
returning FEWER notes than the query asked for, with no error at all to
say so. Separately, `AND` (Anki's other combinator, already this
backend's implicit within-group join) fell through the same plain-text
branch in either case, so `tag:kanji AND deck:JP::Core` silently
searched for notes whose fields contain the literal text "AND" instead
of the tag/deck conjunction the query described -- again fewer notes,
no error (reviewer probe-search.el, scenario S4; round 10's own MINOR
list at "Comma-separated `nid:1,2` lists and case-insensitive `or`"
above had named this exact gap and deferred it).

Fixed (`df2fc18`): `emacs-anki-elisp--search-split-or` now compares an
unquoted token's downcased text against `"or"`, so any case of `or`
splits a group, matching the existing uppercase-only behavior for every
other shape (quoted `"OR"` still a literal, dangling-OR still refused,
`nid:` OR-chain fast path still applies). A bare, unquoted `AND` (any
case) is refused by name via `emacs-anki-elisp--search-refuse` instead
of compiling as a text term -- the same policy this module already
applies to a dangling `OR` and to everything else it cannot compile --
rather than implemented as a second combinator, since `AND` is already
the implicit join within one group here.

Verification: two new tests,
`emacs-anki-elisp-test-search-case-insensitive-or-combines-groups` and
`emacs-anki-elisp-test-search-bare-and-is-refused-not-a-text-term`,
confirmed RED against the pre-fix code (lowercase `or` returned 0 of 2
expected notes; `AND` queries returned a plausible-looking empty/short
result instead of signalling `emacs-anki-unsupported`) and GREEN after;
manually reverting the fix reproduced both RED failures again. Full
`test/emacs-anki-elisp-test.el` suite: 61/61, 0 unexpected, no
regression in the existing OR scenarios (multi-group OR, quoted OR,
dangling OR, `nid:` OR-chain fast path).

### MINOR items (round 11)

Left for a future round, per the reviewer's own triage (none of these
change scope beyond the two MAJOR fixes above): cards sort order, the
documented `IN`-list SQLite variable-count limit, a raw DB error on a
large non-`nid:` OR chain, the style gate's own rationale not being
documented inline, offline `accept-local-state` test coverage without a
baseline, the deleted-vs-transient-failure message still not fully
distinguished in one remaining case, and a grammar-error message
occasionally misattributing which term was at fault.

## Verification

- Scenario matrix: `test/emacs-anki-test.el`,
  `emacs-anki-org-sync-state-matrix-*` (fake-Anki backend, multiple
  import/sync cycles per scenario).
- Full suite: `emacs -Q --batch -L lisp -L test -l test/emacs-anki-test.el
  --eval '(ert-run-tests-batch-and-exit "org-import\|org-sync\|org-subtree")'`.
- Round 5 reviewer reproduction scripts re-run against the fixed tree:
  r5-loop, r5-loop2, r5-midsync, r5-zwsp, r5-adjust, r5-owner, r5-stuck;
  r4-* (round 4), for regression.
- Round 5 mutation harness `mutate5.py`, including the three survivors
  the review named (N11, N16, N19) and the two the round-5 diff itself
  did not yet cover (N17, N18) where a matching regression test was
  cheap to add.
- Round 6 reviewer reproduction scripts (`scratchpad/import-r6/r6-*.el`,
  not part of this repository) re-run against the fixed tree: r6-scen1
  (P1-P5), r6-scen2 (C1, R1-R5), r6-scen3 (R1b, AE1-AE2), r6-ae (AE1,
  AE3), r6-orgonly (OO1), r6-pua/r6-pua2 (marker round-trips), r6-style
  (S1, S2), r6-m11 (U1) -- all resolve as intended; the reviewer's own
  `:ID: kept` check in r6-scen2.el R1/R3 and r6-style.el R1b prints
  `nil` even though the property IS preserved (confirmed directly with
  `org-entry-get`), because Org's property-drawer alignment pads the
  stored value with extra spaces the reviewer's literal single-space
  string match does not allow for -- a false negative in the reproduction
  script, not a data-loss bug.
- `r6-fuzz.el`, `FZ_N=400`, both `FZ_HTML=0` and `FZ_HTML=1`: the first
  full run of each hung indefinitely (MAJOR-8, found by running this
  gate for the first time, not a reviewer-named finding); the first fix
  for that (string-based nested-heading scan) resolved the specific
  match-data risk it targeted but the gate still hung on the same seed,
  tracked to Org's element cache and fixed with `org-element-cache-reset`
  instead (see MAJOR-8 above for the full story). With that landed, both
  modes complete their full 400 runs: `html=t runs=400 distinct
  violation kinds=0`, `html=nil runs=400 distinct violation kinds=0`.
- Full suite (`emacs -Q --batch -L lisp -L test $(for f in test/*-test.el;
  do echo -l $f; done) -f ert-run-tests-batch-and-exit`, with
  `EMACS_ANKI_REQUIRE_INTEROP=1` and a local, gitignored `refs` symlink
  to a bundled Anki so the real-Anki interop suite runs rather than
  skips): 1250 tests, 0 unexpected, 11 skipped as of round 6. Stale as
  of round 7 -- see the round-7 entry below, which reports this round's
  own count under the conditions this round could actually run
  (no credentials/AnkiWeb access, so the interop suite skips rather
  than runs; the counts are not directly comparable to this line's).
- Round 6 mutation harness `mutate6.py`, re-run against this branch's
  final head: every named mutation is CAUGHT except N17, documented
  below as an equivalent mutation. `M04-spec-import-hash-no-normalize`
  -- not named by the review or the earlier M5 pass -- SURVIVED on the
  first post-fix full re-run (the only existing test for
  `emacs-anki--org-spec-import-hash` used plain-text fields, for which
  the HTML-to-org normalization it must apply is a no-op, so it could
  not tell a normalized hash from an unnormalized one apart); fixed with
  a sibling test using a field value the transform actually changes
  (`<br>` -> a newline), confirmed CAUGHT afterward. Six of this file's
  own mutation definitions (M11, M12, M13, M14, M15, M18) report
  `PATTERN COUNT 0` and one (M16) reports `PATTERN COUNT 2`: the
  round-6 fixes themselves (C1's real re-fetch replacing the old
  unconditional stamp for M11/M12; C5/M2/M1 rewriting the exact code
  shapes M13/M14/M15 targeted; M3 intentionally sharing one check
  between two functions for M16; CRITICAL-4's added field-edited branch
  for M18) changed the surrounding code enough that these mutations'
  hardcoded search-and-replace text no longer matches verbatim, so the
  harness cannot even apply them to test against. Each was checked by
  hand instead -- manually applying the same mutation intent to a
  scratch copy of the current code and re-running the org-* suite --
  and every one is still caught by an existing test (M11/M12 by
  `emacs-anki-org-sync-buffer-upserts-by-note-id` and five siblings;
  M13/M14/M15's own CODE SHAPES are still fully present and reachable --
  round 7's independent review supplied refreshed patterns matching the
  round-6 text verbatim (`scratchpad/import-r7/mutate7.py`, M13/
  M14/M14b/M15) and re-running them against this branch's head confirms
  each is CAUGHT; only `mutate6.py`'s own HARDCODED pattern strings (not
  the underlying code) went stale, because round 6's fixes rewrote the
  surrounding text slightly from round 5's shape. (Corrected here in
  round 7 -- the "no longer reachable" wording above was itself
  inaccurate, not just imprecise: it implied the mutation concept, not
  merely the harness's pattern text, no longer applied.) M16's two
  occurrences are each independently caught, one by three tests and the
  other by
  `emacs-anki-org-import-note-hash-shares-major-d-downgrade-with-render`;
  M18 by three accept-local-state tests) -- not a coverage gap, just
  the harness's own pattern text going stale.
- Round 7 reviewer reproduction scripts (`scratchpad/import-r7/*.el`,
  not part of this repository) re-run against the fixed tree:
  `guided.el` (the phone edit survives accept-local-state + sync, where
  it was previously silently destroyed), `probe-fix2.el` (field-edited
  is nil for an untouched import), `probe-shr.el` (a
  `(setq shr-indentation 2)` customization no longer makes a re-import
  see an unchanged note as changed), `probe-ctx.el` and `probe-prop.el`
  (identical hashes across shr rendering contexts; no property leakage
  into the hashed s-expression), `probe-imported-html.el` (a note whose
  Anki field holds real inline HTML formatting keeps a later phone edit
  through the same accept-local-state + sync journey), `probe-rpc.el`
  (updated to exercise the new `browser_search` `"OR"` query and
  `notes_info` shapes; re-measured at 5 RPCs total for a 50-note UPDATE
  pass and 3 for a CREATE pass, regardless of note count, down from
  ~201/2N).
- `r7-fuzz.el` (`scratchpad/import-r7/r6-fuzz.el`, extended per
  MAJOR-R7-5 with `fz-accept-local-state`/`fz-force-import` operations
  and HTML-wrapped phone edits), `FZ_N=400`, both `FZ_HTML=0` and
  `FZ_HTML=1`: the first extended run hung at `FZ_N=60+` (MAJOR-R7-7,
  found by running this gate with the new operations, not a
  reviewer-named finding), fixed with `org-element-cache-reset` at the
  remaining `org-map-entries` call sites (see MAJOR-R7-7 above); an
  intermediate run (before that fix, at a smaller `FZ_N`) also
  surfaced MAJOR-R7-6, fixed and re-verified before the full gate run.
  With both landed, both modes complete their full 400 runs: `html=nil
  runs=400 distinct violation kinds=0`, `html=t runs=400 distinct
  violation kinds=0`.
- Full suite (`emacs -Q --batch -L lisp -L test --eval '(progn (dolist
  (f (directory-files "test" t "-test\\.el$")) (load f))
  (ert-run-tests-batch-and-exit))'`), WITHOUT
  `EMACS_ANKI_REQUIRE_INTEROP=1` (no credentials or AnkiWeb access used
  or available for this round -- the real-Anki interop suite skips
  rather than runs, unlike round 6's own count above): 1297 tests, 0
  unexpected, 15 skipped (all 15 skips are the real-Anki interop/live
  sync tests this round did not attempt to run). Byte-compiled clean
  with `byte-compile-error-on-warn` bound to `t`.
- Round 7 mutation harness runs against this branch's final head:
  `mutate6.py` (unmodified, its own selector against the round-6 code
  shapes) and `mutate7.py` (the reviewer's refreshed patterns for the
  mutants `mutate6.py` could no longer place) -- see the M13/M14/M15
  correction above for the M13/M14/M14b/M15 results; M11/M12/M18b
  report `PATTERN COUNT 0` against this round's own further refactor of
  those exact lines (MAJOR-R7-3's batching, MAJOR-R7-1's hash tagging),
  the same stale-pattern-text situation round 6 already documented for
  the prior round's own rewrite, not re-derived here as new findings.
  `M15b-strip-loses-pre-anchor` (the round-7 reviewer's own addition,
  the `<pre>`-anchor half of MAJOR-1's round-6 fix) SURVIVED against
  this round's test suite -- a genuine mutation-coverage gap this round
  did not fix (out of this round's named-findings scope; recorded here
  rather than silently dropped).
- `git rebase main` (main at `a8513b8`) completed with no conflicts
  before this round's work began; the branch's single prior commit
  (`chore: add claude.md`) was already present on `main` and was
  skipped by the rebase as a no-op.
- Round 8: `git rebase main` (main at `8e7ad69`) completed with no
  conflicts before this round's work began (the branch's own prior
  history was unrelated, non-org-import work; the rebase left the
  worktree identical to `main`).
- Round 8 reviewer probes (`scratchpad/import-r8/*.el`, not part of
  this repository) re-run against the fixed tree: `probe-real.el`
  (`locally-edited-p (NOTHING edited) = nil`, `import#2 -> (:i 0 :u 1 :s
  0 :f 0)`, `A1-changed` present -- CRITICAL-R8-1 fixed),
  `probe-parity.el` (`OLD(browser_card) hash` and `NEW(notes_info) hash`
  now identical, `PARITY: SAME`), `probe-limit.el` (the first
  `browser_search` call under-fetches at `limit=3` for 6 matching cards;
  a second call at `limit=6` resolves all three notes to a fresh hash,
  none `*** MISSING ***` -- CRITICAL-R8-2 fixed), `probe-mig.el`
  (scenarios A/B/C/C', see MAJOR-R8-3 above), `probe-r76.el`
  (MAJOR-R7-6 regression check: an accept-local-state-protected local
  edit still survives a further Anki-side change; `org-has-LOCALEDIT
  after import = t`), `probe-perf.el` (`emacs-anki--org-collect-
  entries`, 50/100/200/400 notes: 0.460s/0.742s/1.527s/3.069s with the
  MINOR cache-reset fix, versus 0.482s/0.922s/2.061s/3.864s without it
  on the same run -- 17-26% faster at 100-400 notes, matching the
  reviewer's measured range).
- Dedicated CRITICAL-R8-2 fuzz harness (`scratchpad/r8-2-fuzz.el`, not
  part of this repository; built on the round-8 "real bridge" test fake
  extended with per-note card lists so `browser_search`'s card-level
  slicing is actually reproduced), `FZ_N=1200`, both `FZ_HTML=0` and
  `FZ_HTML=1`: `html=nil runs=1200 distinct violation kinds=0`, `html=t
  runs=1200 distinct violation kinds=0`. Confirmed meaningful (not a
  trivial pass) by reverting either half of the CRITICAL-R8-2 fix and
  re-running at `FZ_N=200`: both reproduce `PHONE-LOST ... org-conflict`
  violations.
- Full `test/emacs-anki-test.el` suite: 444/444, 0 unexpected. Full ERT
  across all 46 `test/*-test.el` files: 1307 tests, 0 unexpected, 11
  skipped (all 11 skips are `emacs-anki-elisp-sync-live-test-*`, which
  need real AnkiWeb credentials -- none used or available this round,
  per this round's own constraint). Re-run identically with
  `EMACS_ANKI_REQUIRE_INTEROP=1` against a bundled Anki (a local,
  gitignored `refs` symlink to the main checkout's own bundled Anki, not
  committed): same 1307 tests, 0 unexpected, same 11 skips (confirming
  the bundled interpreter was found and the interop-only tests ran as
  real tests both times, not skipped either way). `lisp/emacs-anki.el`
  byte-compiles clean with `byte-compile-error-on-warn` bound to `t` (a
  pre-existing, unrelated `Unused lexical argument` note in
  `test/emacs-anki-test.el:4213` -- confirmed present against `main` at
  `8e7ad69` before any round-8 change -- is untouched by this round and
  out of its named-findings scope).
- Round 8 mutation harness run against this branch's final head
  (`mutate8.py`, the reviewer's own re-placed patterns for M11/M12/M18b
  plus new R8a-R8d mutants targeting round 7's own MAJOR-R7-3/R7-6
  code): M11, M12, M18b, R8b, R8c, R8d all CAUGHT (M11/M18b required the
  two new tests this round adds; see MAJOR-R8-4 above for the full
  story and R8a's own `PATTERN COUNT 0` explanation).
- `git rebase main` (main at `17141d2`) completed with no conflicts
  before round 9's work began.
- Round 9 reviewer probes (`scratchpad/import-r9/probe/*.el`, not part
  of this repository) re-run against the fixed tree: `probe-r9c.el`
  as-is still reproduces the pre-fix symptom (its own mock hardcodes
  `notes_info`/`browser_card` as unsupported, so it tests the
  sync-side-fallback design option this round did not take); an adapted
  version driving the REAL `emacs-anki-elisp-dispatch` instead shows
  `sync#1 (create) -> (:c 1 :u 0 :f 0)` then three consecutive
  `sync#N (org edit) -> (:c 0 :u 1 :f 0)`, each reflecting the latest
  edit -- CRITICAL-R9-1 fixed. `probe-r9.el` scenario D (untagged
  baseline, org-only edit): 4 consecutive plain syncs all refused,
  `ANKI_IMPORT_HASH` unchanged throughout, `accept-local-state` then
  resolves it and sync#5 succeeds -- confirming the MAJOR-R9-3 doc
  correction's own measurement. Scenario E (v2 baseline + `ANKI_STYLE`
  change) and F (prefetch RPC failure -> blast radius, `:f 4`)
  unaffected. Scenario G (deleted note): now reports `:failure-reasons
  (unresolved)` with an honest message naming "the note no longer
  resolves in Anki -- it may have been deleted" rather than the old
  false "has changed in Anki" claim -- MINOR (round 9) fixed.
  `probe-r9b.el`'s E/mchoice, E/lpcg (3 notes, `:why (unresolved
  unresolved unresolved)` -- a non-`field-headings`/`heading-body`
  style the hash check cannot compute for, correctly unresolved rather
  than silently treated as no-conflict), E/overlapper, E/remnote,
  E/heading-body (genuine conflict: `:why (anki-edited anki-edited
  anki-edited)` for two refused syncs, then resolves via
  accept-local-state), G' (deleted note, `:why (unresolved)`), and F'
  (transient `notes_info` failure, `:why (unresolved)`, then the retry
  -- no longer under the broken rpc -- self-heals to `:u 1 :f 0`) all
  read exactly as MAJOR-R9-2's fix intends; the probe's own `:why
  (plist-get r :failure-reasons)` line, written by the reviewer before
  this round's `:failure-reasons` field existed, now resolves to real
  data instead of `nil`.
- Three of `mutate9.py`'s mutants (R9a "M6 ignores prefetch entirely",
  R9b "PREFETCHED-miss reverts to fail-open", R9c "untagged baseline
  skips the check entirely") target the exact `cond` body this round
  restructured into `emacs-anki--org-sync-entry-anki-conflict-reason`,
  so the script's own hardcoded pattern text no longer matches (the
  same "stale pattern, not stale protection" situation round 7
  documented for round 6's rewrite) -- each was hand-applied as an
  equivalent mutation directly to the restructured function instead:
  R9a-equivalent (function body replaced with a bare `nil`) CAUGHT by 5
  tests; R9b-equivalent (a PREFETCHED miss returns nil instead of
  `'unresolved`) CAUGHT by 3 tests; R9c-equivalent (the untagged-legacy
  branch removed) CAUGHT by 2 tests. `mutate9.py`'s remaining mutants
  (R9d-R9k) target `emacs-anki--org-sync-batch-fetch-import-hashes` and
  other round-7/8 code this round did not touch; already covered by the
  existing round-7/8 regression tests, which remain green throughout
  this round's changes (confirmed by the full-suite run below).
- Full suite (`emacs -Q --batch -L lisp -L test -l ert $(for f in
  test/*-test.el; do echo -l "$f"; done) -f
  ert-run-tests-batch-and-exit`), WITHOUT `EMACS_ANKI_REQUIRE_INTEROP=1`:
  1318 tests, 0 unexpected, 15 skipped. Re-run identically WITH
  `EMACS_ANKI_REQUIRE_INTEROP=1` against a bundled Anki (a local,
  gitignored `refs/anki-linux` symlink to the main checkout's own
  bundled Anki, not committed, no credentials or AnkiWeb access
  involved): 1318 tests, 0 unexpected, 11 skipped (all 11 are
  `emacs-anki-elisp-sync-live-test-*`, which need real AnkiWeb
  credentials; none used or available this round). Both
  `lisp/emacs-anki.el` and `lisp/emacs-anki-elisp.el` byte-compile
  clean with `byte-compile-error-on-warn` bound to `t`; the four
  pre-existing `Unused lexical argument`/`variable not left unused`
  notes untouched by this round's named findings (three in
  `test/emacs-anki-test.el`, three in `test/emacs-anki-elisp-test.el`)
  are confirmed present against `main` at `17141d2` before this round's
  first commit and left as-is, the same treatment round 8 gave the
  first of these.
- Every commit in this round (`acdff9f`..`f9c12ed`) was built with a
  RED test confirmed failing before the fix, then a mutation applied to
  the landed fix (reverting or inverting exactly the changed logic) to
  confirm the new test actually fails again, not just incidentally
  passes -- documented per-commit above and cross-checked against
  `mutate9.py`'s own equivalent mutants where its patterns still apply.
- Round 10 reviewer reproduction scripts (`scratchpad/import-r10/probe/
  probe-*.el`, not part of this repository) re-run against the fixed
  tree: probe-d.el D1 now matches its own D2 bridge-equivalent control
  exactly (hash moves, `sync after accept 0` shows `updated=1 failed=0`
  instead of refusing forever) and D3 shows `still untagged? nil`
  instead of `t`; probe-a-search.el's quoted-`"OR"` (A2) and dangling-OR
  (A4/A6/A7) scenarios now compile as intended (a literal one-note
  match, or a named refusal) instead of matching the whole collection;
  probe-e.el's n=1000/1500 batches now show `updated=<n> failed=0
  reasons=nil` instead of the SQL expression-tree-depth error; probe-b-
  notesinfo.el's B1 and probe-f.el's AnkiConnect `notesInfo` now report
  the note's real card ids instead of an empty list.
- Each of this round's four commits with a distinct finding
  (`b87ffb6` MAJOR-R10-3, `3facc6d` MAJOR-R10-2, `13e52a2` MAJOR-R10-4,
  `eb44a2b` CRITICAL-R10-1) plus the MINOR wording fix (`b155652`) was
  built with a RED test confirmed failing against the pre-fix code,
  then GREEN after the minimal fix, then a targeted mutation reverting
  exactly the changed logic re-confirmed as CAUGHT (the new test fails
  again) before moving to the next finding -- documented per-finding
  above.
- Full suite (`test/*.el` except the `emacs-anki-elisp-fixture.el`
  helper, 47 files), WITH `EMACS_ANKI_REQUIRE_INTEROP=1` against a
  bundled Anki (the same local, gitignored `refs/anki-linux` symlink to
  the main checkout's own bundled Anki round 6/9 used, not committed,
  no credentials or AnkiWeb access involved -- this worktree needed the
  symlink re-created, since a fresh `git worktree` checkout does not
  carry a gitignored directory): 1329 tests, 1318 as expected, 0
  unexpected, 11 skipped (all 11 are `emacs-anki-elisp-sync-live-test-
  *`, which need real AnkiWeb credentials; none used or available this
  round, per this round's own instructions). `lisp/emacs-anki.el`,
  `lisp/emacs-anki-elisp.el`, and `lisp/emacs-anki-connect.el` (named
  explicitly this round, previously unmentioned since it was
  untouched -- confirmed still clean, this round's MAJOR-R10-3 fix
  landed entirely in `emacs-anki-elisp.el`, `emacs-anki-connect.el`
  itself unchanged) all byte-compile clean with
  `byte-compile-error-on-warn' bound to `t'.
- Round 11 reviewer reproduction scripts
  (`scratchpad/import-r11/probe/p-search.el`, `p-accept.el`, not part of
  this repository) re-run against the fixed tree: `p-search.el`'s S4
  `\"lowercase: alpha or delta\"` scenario now returns both notes
  instead of one; its `\"tag:kanji AND deck:JP::Core\"` and `\"alpha
  AND delta\"` scenarios now signal `emacs-anki-unsupported` naming
  `AND` instead of silently compiling a plausible-looking but wrong
  result. S5's parenthesised-group query,
  `\"tag:kanji OR (deck:JP::Core AND tag:vocab)\"`, tokenizes to a bare
  `AND` too (this backend does not special-case parentheses, so
  `\"(deck:JP::Core\"` and `\"tag:vocab)\"` are just two more literal
  tokens) and is now ALSO refused by name for the same reason -- before
  this fix it silently compiled `AND` as a third literal text term,
  which is exactly the failure mode MAJOR-R11-2 targets, so this is the
  fix reaching correctly, not a regression. Every OR-only scenario in
  the file (S1 normal multi-group OR, S2 quoted OR, S3 dangling OR,
  S6/S7/S8 the `nid:` OR-chain fast path and its edge cases, S9 the
  1000/1500-id depth scenarios) is unchanged from round 10's own
  passing state. `p-accept.el`'s D1-D8 branch matrix is unaffected --
  this round's MAJOR-R11-1 fix touched only the docstring, not the
  branches D1-D8 already pin.
- Both of this round's commits (`df2fc18` MAJOR-R11-2, `c1c1bb0`
  MAJOR-R11-1) were built with a RED test confirmed failing against the
  pre-fix code, then GREEN after the minimal fix, then the fix manually
  reverted to confirm the new test fails again (RED) before restoring
  it -- documented per-finding above.
- Full suite (`test/*-test.el`, 46 files), WITH
  `EMACS_ANKI_REQUIRE_INTEROP=1` against a bundled Anki (the same
  local, gitignored `refs` -> `refs/anki-linux` symlink to the main
  checkout's own bundled Anki round 6/9/10 used, not committed, no
  credentials or AnkiWeb access involved -- this worktree needed the
  symlink re-created, the same as round 10 already noted a fresh `git
  worktree` checkout requires): 1332 tests, 1321 as expected, 0
  unexpected, 11 skipped (all 11 are
  `emacs-anki-elisp-sync-live-test-*`, which need real AnkiWeb
  credentials; none used or available this round). `lisp/emacs-anki.el`
  and `lisp/emacs-anki-elisp.el` (the only two files this round
  touched) byte-compile clean with `byte-compile-error-on-warn' bound
  to `t'; a whole-tree batch compile surfaces five pre-existing
  warnings in files this round did not touch
  (`emacs-anki-io-editor.el`, `emacs-anki-ir-backend-pdf.el`,
  `emacs-anki-ir-dashboard.el`, `emacs-anki-ir.el`,
  `emacs-anki-mchoice.el`) -- an optional-dependency (`pdf-tools`) and
  pre-existing docstring-width/obsolete-function warnings unrelated to
  this round's two findings, left untouched as out of scope, the same
  narrower-scope treatment round 10 gave `emacs-anki-connect.el`.
