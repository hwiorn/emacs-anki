# SPEC-TASKS

Task status for `emacs-anki`. This is the status source of truth; the plans in
`docs/plans/` say what the work is, and this says where it stands.

## Active slice: Note editing in the pure Emacs backend (2026-09-14)

> Design: `docs/specs/2026-09-14-note-editing-design.md` ·
> Allium: `docs/requirements/2026-09-14-note-editing.allium` ·
> Plan: `docs/plans/2026-09-14-note-editing-plan.md` ·
> Measurement: `docs/research/2026-09-14-editing-a-note.md`

- ✅ **NOTE-EDIT-1** Implementation complete and remediated; **approved** in
  round nine on `5197103` (job `eb06a2c4`), with the round-nine MINOR (larger
  small sides for the three no-`>` timing shapes) followed up after approval. Six planned tasks delivered across
  `1985c67..a639f49`: `emacs-anki-elisp-html.el` (Anki's own stripping, 49/49
  against a captured corpus), the shared sort-field and checksum derivation
  with the sync path corrected to use it, `note-wanted-ordinals` (`req` plus
  cloze markers), `note-update`, the `note_update` handler, and an interop
  test whose claim is that Anki's database check finds nothing to repair.
- ⚠️ **NOTE-EDIT-1-REVIEW** Three-lens review returned **REQUEST
  CHANGES** from all three lenses. CEO: two documentation drifts and a review
  gate that let the headline evidence skip. EM: five of the six in-tree
  callers could not use the feature, and the refusal misnamed the cause. RM:
  three criticals — a missing notetype emptied the note, an unchecked U+001F
  broke the field count, and `csum` was read off the sort field where Anki
  reads it off the first.
- ✅ **NOTE-EDIT-1-REMEDIATION** All findings fixed in `b9dab47`,
  `755304d` and `02dc174`, each reproduced by measurement against Anki
  26.08.1 before being fixed. Gate: **757 tests, 0 unexpected, 0 skipped**
  with both `EMACS_ANKI_REQUIRE_INTEROP=1` and
  `EMACS_ANKI_REQUIRE_LIVE_SYNC=1`; 10 live tests against Anki's own sync
  server on `127.0.0.1`; byte-compile of every changed file with
  warnings-as-errors at exit 0. The new interop test was checked by mutation:
  restoring the old checksum rule fails it while the original interop test
  still passes.
- ⚠️ **NOTE-EDIT-1-REREVIEW** Round two returned **REQUEST CHANGES**. An
  independent verifier re-ran every claimed number and confirmed all five
  (757/0/0, byte-compile, the checksum mutation, the Anki measurement). The
  code reviewer confirmed eight of the nine fixes by instrumenting Anki, and
  found the ninth incomplete: a tag's spelling must match the **collection's
  register**, not the first spelling in the call, and the register is what the
  upload sends -- so a second spelling of `marked` reached the server as a
  separate tag. Also missing: the `blank` filling of a nameless hierarchy
  step, and control-character removal wider than five whitespace characters.
- ✅ **NOTE-EDIT-1-REMEDIATION-2** Fixed in `3aa8ba6` and `4c53d95`, each rule
  measured a code point at a time first. The interop test had been blind to
  all of it because its tags were all new to the collection; it now uses
  registered tags in another capitalisation. **And its assertion was blind
  too** -- `case-fold-search` is t in batch Emacs, so a regexp match accepted
  ` MARKED ` where it meant ` marked `, and a mutation removing the whole rule
  still passed. Assertions now compare with `equal`, and all four mutations
  (register, blank, controls, checksum) are caught. Gate: **762 tests, 0
  unexpected, 0 skipped** with both variables forced; byte-compile exit 0.
- ✅ **NOTE-EDIT-1-REREVIEW-3** Round three (2026-09-15) returned REQUEST
  CHANGES, measured field by field against Anki 26.08.1. Fixed with the rules
  taken from rslib source (text.rs, template.rs, cloze.rs, cardgen.rs) and
  pinned by recorded corpora: `07e72fa` entities all-or-nothing (the CRITICAL
  invalid-UTF-8 write), HTML 4 names, emptiness, `{{c1,2::}}` tokenizer, field
  NFC; `3a65888` text read back byte for byte (CRLF was rewritten on edit and
  upload — found while fixing); `c10a1aa` tags within one call; `bafec63`
  card placement and no-op edits. Known gaps in the editing allium. Full
  gate after all of it, with interop, live sync and tesseract forced:
  955 tests, 0 unexpected, 0 skipped. Round four returned REQUEST CHANGES.
- ✅ **NOTE-EDIT-1-REREVIEW-4** Round four (2026-09-15) REQUEST CHANGES —
  C1 exponential media regex, M1 edit last deck from model `did`, M2 add not
  remembering lastDeck/lastNotetype/curModel, M3 control characters, M4 deck
  names, nine minors. All fixed, each measured against Anki 26.08.1 or read
  from rslib source, TDD with mutations: `074c363` (C1), `5fb6e68` (M3),
  `afc4c71` (M1, M2, curModel), `fb9e582` (M4, missing deck id), `13da318`
  (notetype name case, empty-first-field duplicate), `15655d4` (nested
  unclosed cloze; corpus 26→34), `e2fe67e` (tags compared as given, one grave
  per row), `2f4fa4a` (card editor/browser read fields as bytes), `07ef053`
  (collapsed and filtered-sibling pins). Kept on purpose, in the allium: a note
  with fewer fields than its notetype is padded (bridge raises); a re-removed
  id's grave is reset to unsent (Anki keeps the old usn). Full gate forced:
  1026 tests, 0 unexpected, 0 skipped. Round five (2026-09-15) REQUEST
  CHANGES: MAJOR-1 media scan still cubic (10KB 22s), MAJOR-2 ensure case-only
  rename/curModel (with NATIVE-NOTE-TYPE-ENSURE), minors. Fixed: `cf94048`
  media tags by reachability sweep (40,012 fuzzed fields equal to Anki,
  40KB malformed shapes under 0.5s, (?x) class, case folding), `446845b`
  padding pin and deck-parent difference recorded. MAJOR-2 in the
  note_type_ensure fix branch. Rounds six through nine continue under the
  top-level **NOTE-EDIT-1** entry above, which records the final approval.

## Slice: Absorbing four addon capabilities (2026-09-14)

> Plan: `docs/plans/2026-09-13-addon-absorption-plan.md` ·
> Allium: `docs/requirements/2026-09-13-addon-absorption.allium`

Run as four parallel packets, each on disjoint files, with the wiring held
back to the parent so "built but unreachable" could be checked in one place.

- ✅ **ABSORB-7** AnkiConnect-shaped endpoint (`lisp/emacs-anki-connect.el`).
  Serves `version`, `deckNames`, `findNotes`, `addNote` over loopback-only
  `make-network-process`; refuses an unimplemented action and one the active
  backend cannot serve, each by name and with `result` null. Loopback binding
  is proved by reading the address back off the socket, not off the option.
- ✅ **ABSORB-9** Look up the term at point while reading
  (`lisp/emacs-anki-ir.el`, `-ir-backend.el`). One generic method over the
  region reader the four backends already specialise, so there is one copy.
  Deliberately does not use `emacs-anki-ir--rpc`, which turns errors into nil
  — here nil already means "not in the collection", and a refusal is the
  opposite answer.
- ✅ **ABSORB-10** Incremental cloze reveal (`lisp/emacs-anki-ovcloze.el`).
  The interaction model without the field layout: the addon stored the whole
  text once per deletion, and so did this repository — measured at 11,233
  characters for a 480-character note with 20 deletions, now 643.
- ✅ **ABSORB-11** Memory palace (`lisp/emacs-anki-palace.el`). Ordered loci
  and one item per locus; binding onto an occupied locus names the locus and
  what is already there. Imagery and spatial overview declined rather than
  half-rendered.
- ✅ **ABSORB-WIRING** All four wired into the package by the parent. The
  cloze reveal was genuinely dead before this: the renderer decided
  visibility from a window and never read the reveal record. `emacs-anki-ir-lookup`
  was bound nowhere; palace and connect were not required at all. A
  reachability test names the five commands and the two study-path functions.
  **Not wired:** `emacs-anki-palace-note-type-spec` has no caller — there is
  no path to create a palace.
- ✅ **ABSORB-REVIEW** Re-review (2026-09-15) of the remediation: first-round
  findings resolved on real sockets, but REQUEST CHANGES on new ones — R1 a
  request re-entered while waiting on the RPC creates the note twice; R2 the
  idle timer drops a connection mid-request after the note is written; E1 a
  card that comes back (undo, relearn) shows its uncovered answer on the front;
  E2 `v` on the back disagrees with the screen; minors on docs, empty API key,
  connection cap. **Fixed:** R1–R6 in `8ad4be3` (merged `a7fdb87`; 29 connect
  tests, 5 mutations), E1/E2 in `a205c6d` (state keyed to the showing of a
  card; `v` uses the side on screen). Round three: REQUEST CHANGES on one
  regression (an interrupted answer leaked its connection) and test gaps —
  fixed in `16509ae` (unwind-protect close; whole second request; slots come
  back) and `d91372f` (showing-number key; back-side record test).
  Audited (2026-09-19): no further round was ever recorded, and no
  regression against R1/R2/E1/E2/the round-3 fix has landed since. Verified
  directly against current `main`, not just by reading commit messages:
  `emacs-anki-connect-test-two-connections-racing-addnote-create-only-one-
  note`, `emacs-anki-connect-test-an-interrupted-answer-closes-its-
  connection`, `emacs-anki-study-ovcloze-keeps-an-answered-deletion-
  revealed`, and `emacs-anki-study-answering-an-ovcloze-card-records-the-
  reveal` all still pass; removing `emacs-anki-connect--serving`'s set (the
  cross-connection serialization CONNECT-YOMITAN-1's own MAJOR-A later
  reinforced in the same function) reproduces the duplicate-note failure,
  confirming the protection is still load-bearing, not just present.
  Original round: three-lens review returned **REQUEST CHANGES** from all
  three. RM reproduced a web page writing a note into the collection through
  the AnkiConnect endpoint. EM reproduced an answered cloze deletion outside
  the render window never being drawn, found the reveal rule implemented
  twice, and thirteen surviving mutations. CEO found Memory Palace has no
  creation path and does not run on the pure Emacs backend, that the reveal
  is not the in-card interaction the research described, and that the docs
  overstated what shipped.
- ✅ **ABSORB-REMEDIATION-1** Fixed: the endpoint follows AnkiConnect's access
  rules read from its source — Origin allowlist, 403, CORS, API key, no
  non-loopback without a key, size limit, idle timeout, write reports
  (`ff5fdd2`); the cloze window defect and the duplicate reveal rule
  (`ab5d8a8`); lookup counting cards as notes; README and this ledger.
- ✅ **ABSORB-CLOZE-IN-CARD** User chose to add the in-card reveal and keep the
  cross-card record. `v`/`V` uncover inside one card; option
  `emacs-anki-study-enhanced-cloze` hides every deletion on the front
  (`2ec5526` contract, `9f7d4d8` implementation; 9 tests, 4 mutations caught).
- ✅ **ABSORB-PALACE-CREATE** Org `palace` style creates the note type and one
  ordered locus note per child heading (`df2c28a`). Review 1 REQUEST CHANGES
  (push duplicated every locus; inherited note id/type; buffer refusals
  swallowed) fixed: palaces are created by `emacs-anki-org-sync-buffer` only,
  a locus reads only its own note id, the note type is fixed, refusals stop the
  sync (`cab61b8`). Re-review REQUEST CHANGES on one blocker: import wrote
  palace notes as field headings, and syncing them back broke the palace.
  Fixed: import leaves palace notes in Anki and counts them; other styles
  refuse the palace note type; refusals stop a buffer only inside a real
  palace; a palace child with its own style is refused. 27 tests, 12
  mutations caught, gate 876/0/0 (`9c57863`). Third review **APPROVED**; its
  minors fixed: a misplaced palace note type stops the buffer by name, an
  empty child ANKI_STYLE stays a locus, README names the note-type clash.
  29 tests, gate 878/0/0.
- ✅ **ORG-IMPORT-UPSERT-1** Review of `112c7e0` (REQUEST CHANGES): the
  adjacent-note case is fixed, but inserting a new note at the start of an
  existing heading still drags that note's marker onto the new one, and
  replacing a parent whose subtree holds another indexed note now sends that
  child's marker to the next sibling. **Fixed** in `ac4acbe` (insert pushes
  markers forward; nested index entries forgotten before replacement; tests
  pinned to one batch). Round two: REQUEST CHANGES — narrowed buffers
  replaced the wrong note (CRITICAL, pre-existing), replacement deleted nested
  notes and user headings, mid-line target, sync id written onto another
  heading, point moved. Fixed in `3d713b0` (widen everywhere; refuse to delete
  headings import does not write; nested field headings at the right level;
  6 mutations caught). Awaiting review.
  Round three: REQUEST CHANGES — a chunk-boundary index marker could
  overwrite a different tracked note (CRITICAL, C1); a target mid a
  heading line or at bol in a body corrupted a drawer or split the body
  (CRITICAL, C2); a nested note named like a field heading was deleted
  (M1); an unescaped leading `*` in a field body read as a heading and
  accumulated on re-import (M2); a local unpushed edit was silently
  overwritten when Anki also changed (M3); a refusal's reason was
  swallowed into a bare failed count (M4); narrowing regressions and a
  same-titled sync neighbor (m1-m3). Fixed in `8f3431a` (C1: own
  ANKI_NOTE_ID check before replacing, stale entries import as new),
  `35a31ca` (C2: insert at the entry boundary, not the next line),
  `9208658` (M1: a heading owning its own ANKI_NOTE_ID is always foreign;
  `emacs-anki--org-import-forget-nested` removed as unreachable; m3's
  pointless `cdr` dropped), `eed07a7` (M2: escape/unescape a field body's
  leading `*`), `4c4b13e` (M3: refuse to replace a note whose current
  content hash does not match its stored one), `ee6880d` (M4: failure
  reasons collected and reported at import finish), `7dd45b2` (m1:
  narrowing regression tests for the sync property setters), `76d4996`
  (m2: sync entry identity also compares content hash, not just title and
  position). 37 org-import/org-sync/property-setter tests (16 new), full
  suite 356/0/0, byte-compiles clean with warnings as errors. Awaiting
  review.
  Pre-existing data loss found by the palace
  re-review and reproduced: re-importing replaced a note, then the next note's
  card overwrote it, because deleting the old subtree first dragged the next
  note's index marker onto the replacement. Fixed by inserting before
  deleting; regression test fails on the old code. Gate 879/0/0.
  Round four: REQUEST CHANGES — three criticals and four majors, all
  reproduced against a mutation harness before being fixed. CRITICAL-1: sync
  wrote ANKI_CONTENT_HASH from HTML-exported fields, import compared it
  against a raw-field hash, so the two never matched once a note had been
  synced even once — every later import of it was refused as "has local
  changes" forever. CRITICAL-2: pushing an already-imported field whose
  value began with `*` unescaped the comma before handing it to Org's HTML
  exporter, which then read the unescaped `*` as a real headline (`* a<br>*
  b'` pushed as two `<h2>`s), and the same blanket unescape mangled a
  `#+begin_src org` block's own, unrelated leading comma on every push.
  CRITICAL-3: `emacs-anki--org-sync-entry-still-there-p` re-derived its
  structural check from an HTML export; Org attaches a fresh random
  `id="org..."` to a block's anchor on every export call, so an untouched
  `#+begin_example' note's re-derived hash differed from the one taken at
  collection purely by chance, and its ANKI_NOTE_ID was never written —
  every later sync created it again. MAJOR-1/2: the local-edit check
  compared field-value hashes only, so it both false-positived (any Anki
  field-representation difference, not just a real edit) and
  false-negatived (a title, tag, TODO/SCHEDULED, or drawer-property edit
  went undetected and was silently discarded). MAJOR-3: a note moved
  between two chunks of the same import (cut/paste, demote, drag) was
  reimported as a duplicate instead of being found and updated. MAJOR-4:
  two foreign-heading regression tests were vacuous — their fixture's
  placeholder `ANKI_CONTENT_HASH: stale` made the (then-buggy) local-edit
  check refuse the import for its own, unrelated reason before the
  foreign-heading check the test meant to exercise was ever reached.
  Fixed in this round: a new `ANKI_ORG_FINGERPRINT` property (a
  deterministic hash of a note's own raw org text, excluding the property
  lines import/sync rewrite themselves) replaces ANKI_CONTENT_HASH for the
  local-edit check and for sync's still-there-p, decoupling both from
  Org's HTML-export pipeline and its nondeterminism; ANKI_CONTENT_HASH
  keeps its original meaning (push change detection) unchanged. The
  leading-`*` field-body escape now uses a zero-width space instead of a
  comma, so it can never collide with a user's or Org's own comma-quoted
  text, and pushing an escaped field re-escapes it (not unescapes) just
  for the HTML-export call, then strips the marker back out of the
  result. A note-id ownership mismatch now re-scans the widened buffer for
  the heading that actually owns that id before falling back to importing
  it as new. The two vacuous fixtures were given a matching content hash.
  Also fixed: a field value with an embedded newline (from `<br>`)
  corrupted a note's headline into two physical lines; import's finish
  message combined its summary and failure list into one `message` call
  (a second call had been overwriting the first in the echo area) and caps
  the failure list at 5 with a trailing count. 18 new/updated org-import
  and org-sync tests (some direct unit tests of internal functions);
  mutation-checked against 15 targeted mutants (13 caught; 2 equivalent —
  see below); full suite 1127/0/0, 15 skipped (pre-existing live/interop
  gate); byte-compiles clean with `byte-compile-error-on-warn`. Two
  reviewer-identified survivors from an unrelated earlier mutant
  (`ML`, dropping the note's own heading line from
  `emacs-anki--org-import-foreign-headings`'s "written" list) remain
  survivors: that line is never itself scanned as a foreign-heading
  candidate (the scan starts one line past it), so no buffer state makes
  the mutation observable — an apparent equivalent mutant, not a live
  defect; left undocumented-by-test rather than forcing an artificial
  check. Demoting an already-imported note under a new parent (changing
  its own heading's star count) is now also treated as a local edit and
  blocks a later replace; not called out by round four, but a direct
  consequence of comparing raw subtree text, and left as-is on the
  reasoning that silently undoing a user's manual reorganization would be
  worse.
  Round five: REQUEST CHANGES — three criticals, one major, one major
  fixed proactively, and three minors, all reproduced against the round-5
  reviewer scripts (`r5-loop.el`, `r5-loop2.el`, `r5-midsync.el`,
  `r5-zwsp.el`, `r5-adjust.el`, `r5-owner.el`, `r5-stuck.el`) before being
  fixed. State model recorded first as
  `docs/specs/2026-09-15-org-anki-sync-state-design.md` (what
  `ANKI_NOTE_ID`/`ANKI_CONTENT_HASH`/`ANKI_IMPORT_HASH`/`ANKI_ORG_FINGERPRINT`
  each mean, who writes them, and a decision table for skip/update/refuse),
  then pinned as a nine-scenario matrix
  (`emacs-anki-org-sync-state-matrix-1` through `-9`) before implementing.
  CRITICAL-A: import's skip check compared `ANKI_CONTENT_HASH` (push-space,
  overwritten by sync in whatever space it last pushed) against a
  freshly-computed import-space hash; once a note had ever been synced the
  two never matched, so org-authored → sync → (Anki unchanged) → import
  rewrote the note from Anki's own re-exported form every cycle and pushed
  that back, slowly drifting bold/links/src-blocks/tables/lists/comments
  away from what the user wrote (`r5-loop.el`). Fixed with a new
  `ANKI_IMPORT_HASH` property, written by both sync (from the exact value
  it just pushed, run through import's own normalization) and import
  itself; the skip check prefers it, falling back to the old comparison
  only when absent (no regression for an import-only note).
  CRITICAL-B: `emacs-anki--org-sync-apply-update-results` recomputed the
  fingerprint from the buffer's current state after an async chunk's RPC
  returned, silently adopting an edit made to a *different* chunk's note
  in the meantime as the new baseline (`r5-midsync.el` MS1), or — if that
  note had instead been deleted between chunks — stamping an unrelated
  neighbor's properties under the wrong `ANKI_NOTE_ID` (MS2). Fixed by
  stamping the fingerprint collected *before* the push instead of
  recomputing it, gated by a new
  `emacs-anki--org-sync-update-entry-owns-marker-p` ownership check
  mirroring the import side's existing one.
  MAJOR-C: a note synced before `ANKI_ORG_FINGERPRINT` existed had no
  baseline, fell back to the same cross-space comparison as CRITICAL-A,
  and — because a *skipped* push never reached the code that would
  otherwise stamp one — mismatched forever (`r5-midsync.el` LEG1). Fixed
  with a bootstrap that stamps a missing fingerprint whenever sync decides
  a push is unnecessary (safe specifically because nothing needed
  pushing), plus two new recovery commands for the cases bootstrap
  correctly leaves alone — a real edit sync never sees (a heading, a tag,
  an `:ID:`, `org-indent-region`, `r5-adjust.el`/`r5-stuck.el` STUCK1):
  `emacs-anki-org-accept-local-state` (keep the local text) and
  `emacs-anki-org-force-import-note-at-point` (take Anki's version,
  still refusing on a nested note). The local-edit refusal message now
  names both instead of unconditionally suggesting "push it".
  MAJOR-D (fixed proactively, not named by the round-5 review but found
  while reproducing STUCK1's HB1 case): a `heading-body` Front spanning
  more than one physical line (an Anki `<br>`) was collapsed into the
  note's own single-line heading, changing what the very first push sent
  back to Anki with no edit involved. Fixed by rendering such a note as
  `field-headings` instead, where the Front lives in a child heading's
  body and can keep both lines.
  MINOR-1: notes imported under round ≤4's comma-escape convention
  (`,*`) are not auto-migrated to the round-5 marker — recorded as a
  deliberate gap (the ambiguity a comma-based marker has is exactly why
  round 4 moved off it) rather than acted on (`r5-midsync.el` MIG1).
  MINOR-2: the leading-`*` escape marker (round 4's U+200B) collided with
  real zero-width-space content, over-stripped on HTML push, and leaked
  an orphaned marker when a user deleted only the visible `*`
  (`r5-zwsp.el`). Fixed: switched to a Private Use Area codepoint
  (U+E000, reserved by Unicode for exactly this kind of private marker),
  made the escape/unescape pair self-escaping (a leading marker doubles
  instead of being left alone, so exactly one layer always peels off
  cleanly), and anchored the HTML-push strip to a line start.
  Searchability is left as a known gap — a visible convention was already
  tried and rejected in round 4.
  MINOR-3: `emacs-anki--org-import-find-note-owner` rescanned the whole
  buffer per relocated note (O(N×M) for M relocations in an N-heading
  buffer); replaced with a lazily-built, once-per-batch relocation index,
  and the now-unreachable function removed.
  Also closes three mutation survivors the round-5 harness named (N11:
  the sync update path must stamp the collected, not recomputed,
  fingerprint; N16: import must restamp the fingerprint after replacing
  an existing note; N19: stamping a fingerprint must widen first) plus
  one it did not run (N13: fingerprint trailing-whitespace insensitivity,
  whose only prior coverage became incidental after this round's
  refactor) with direct regression tests, each confirmed by applying and
  reverting the exact mutation locally.
  25 new tests (9 scenario-matrix, 16 direct/mutation-catching unit
  tests); full `test/emacs-anki-test.el` suite 396/396 (0 unexpected);
  full ERT across all 46 `test/*-test.el` files 1167/1167 (0 unexpected,
  15 skipped — same pre-existing live/interop gate); byte-compiles clean
  with `byte-compile-error-on-warn`. Every round-5 and round-4 reviewer
  script re-run against the fixed tree confirms the fix and no
  regression (see the review response for per-script detail). One
  pre-existing, out-of-scope gap observed while re-running `r5-owner.el`
  OWN1 (copying a note via yank, then deleting the original between sync
  chunks, can update the wrong copy) — not part of this round's named
  findings, left for a future round. Awaiting review.
  Known gaps: deleting a locus heading leaves its note; org markup sent as text;
  names with `*`/`_` (fix in palace-open); pure-Emacs waits on NOTE-CREATE-1;
  legacy `,*`-escaped notes are not auto-migrated (MINOR-1); the escape
  marker is not human-searchable (MINOR-2); OWN1's copy/delete race
  (round 5).
  Round six: independent review (job `0c672f15-c069-4d7c-a740-bd94f01aac68`)
  of the round-5 diff (`e8bb332`) found five CRITICAL, seven MAJOR, and
  three MINOR issues — see `docs/specs/2026-09-15-org-anki-sync-state-design.md`'s
  "Round 6" section for the full account of each. Summary: CRITICAL-1
  sync predicted `ANKI_IMPORT_HASH` from the org-authored spec's own field
  set instead of what `browser_card` actually echoes back (field order/
  omitted `ANKI_NOTE_TYPE`/model fields the org heading never mentioned all
  diverged the prediction), so import's skip check missed and replaced the
  subtree from Anki's own HTML-exported echo, discarding org-only markup
  every cycle — fixed with a real post-push re-fetch, agreeing with import
  by construction. CRITICAL-2: import still wrote `ANKI_CONTENT_HASH`
  (push-space, sync-only) under its own import-space value despite round
  5's stated rule, so whether a phone edit between an import and the next
  sync survived depended by accident on the HTML-push toggle — fixed by
  dropping the parameter entirely. CRITICAL-3: the update path replaced a
  note's whole subtree, discarding every bit of org-only content around
  the fields (title, TODO, tags, `SCHEDULED`, `:ID:`, a private paragraph)
  — fixed with a field-by-field merge for `field-headings` (only a matched
  field heading's own body is touched) and a body-only replace for every
  other style. CRITICAL-4: `emacs-anki-org-accept-local-state` re-stamped
  only the fingerprint, so a later import still pulled Anki's differing
  value over the local edit it was supposed to protect — fixed by also
  re-fetching and freezing `ANKI_IMPORT_HASH` and clearing
  `ANKI_CONTENT_HASH`, but **only when the field content itself changed**:
  an early, unconditional version of this fix broke the heading-only-edit
  case (a genuinely outstanding Anki-side field change got silently
  pushed over), caught by re-running the reviewer's own R3 scenario end to
  end and fixed before landing. CRITICAL-5 (regression): the leading-star
  escape blanket-escaped any line-leading `*`, breaking Org's own inline
  bold emphasis (`*bold*`) on HTML push — fixed by requiring the
  heading-shape `^\*+[ \t]`. MAJOR-1: the marker leaked into pushed HTML
  when a heading-shaped line was a `#+begin_src` block's own first line
  (Org places such a block's content on the SAME line as the opening
  `<pre>` tag, unlike a paragraph) — fixed by also stripping there.
  MAJOR-2: round 4's legacy U+200B marker was never migrated on read —
  fixed by recognizing it alongside the current marker in unescape.
  MAJOR-3: `ANKI_IMPORT_HASH` didn't share MAJOR-D's style-downgrade
  decision with render, so a downgraded note looped update/skip forever —
  fixed by sharing the same check. MAJOR-4: a marker-ownership regression
  test asserted on the wrong heading, passing even with the guard removed
  entirely — fixed (no production change needed, the guard was already
  correct). MAJOR-5: `mutate6.py` survivors M09/M10/M20 (import/force-import
  must each stamp `ANKI_IMPORT_HASH`), M22 (raw-fingerprint widen), M23 (no
  inherited `ANKI_NOTE_ID` for sync's ownership check), M24 (spec-import-hash
  must use the given style), M25 (no premature fingerprint bootstrap) —
  each now has a discriminating test, re-confirmed CAUGHT; N17 documented
  as an equivalent mutation (reasoning in the design doc). MAJOR-6: sync
  had no row for "both sides edited" (silently pushed org over an Anki-side
  change, no warning) — fixed by a pre-push re-fetch + conflict refusal,
  symmetric with import's own. MAJOR-7: a nested `string-match` inside the
  src-block conversion loop clobbered the outer match data Emacs keeps in
  one global slot, corrupting `<pre><code class="language-...">` conversion
  and, with two blocks in one call, looping forever — fixed by capturing
  `match-beginning`/`match-end` as plain integers before any nested regex
  call runs. MINOR: force-import had no confirmation — added `yes-or-no-p`.
  MINOR: MINOR-2's own doc text overstated the marker's rarity ("no
  keyboard/IME produces it") — corrected to name Nerd Font icon insertion
  (Pomicons in particular) as a real source of PUA characters; not solved,
  documented honestly. MINOR (S1, documented not fixed): a batch import
  job's requested style can revert a note the user switched to a different
  `ANKI_STYLE`. MINOR (S2, resolved as a side effect of CRITICAL-1's real
  re-fetch): a deleted field heading is resurrected on the next touching
  import — the review's own reproduction showed this had been masked by
  CRITICAL-1's bug making it skip instead; now it is the update path's
  consistent behavior, matching a brand-new field, and is documented as
  such rather than solved.
  Twenty commits (`b5fac32`..`d3b744b` plus this entry's own commit),
  each with a RED test confirmed against the pre-fix code (or, for
  MAJOR-4, against the original test's own blind spot; or, for M04 and
  MAJOR-8, against a scratch/reverted copy since the review's own named
  findings did not cover them) and a mutation-reversion or direct
  re-reproduction check before landing. Round-6 reviewer scripts
  (`r6-scen1/2/3`, `r6-ae`, `r6-orgonly`, `r6-pua`/`r6-pua2`, `r6-style`,
  `r6-m11`) all re-run against the fixed tree; every named scenario now
  resolves as intended except the documented S1/N17 gaps (S2 resolves
  as noted above). One reviewer assertion (`:ID: kept` in r6-scen2.el
  R1/R3 and r6-style.el R1b) reads `nil` even though the property IS
  correctly preserved — confirmed by `org-entry-get` directly — because
  Org's own property-drawer alignment pads the value with extra spaces
  the reviewer's literal single-space string match does not allow for;
  not a data-loss bug.

  Two findings surfaced only by actually running this round's own
  completion gates, not named by the review: (1) the final `mutate6.py`
  re-run found `M04-spec-import-hash-no-normalize` SURVIVED — the only
  existing test for `emacs-anki--org-spec-import-hash` used plain-text
  fields for which its HTML-to-org normalization is a no-op, so it
  could not tell a normalized hash apart from an unnormalized one;
  fixed with a sibling test using a field value the transform actually
  changes. (2) MAJOR-8: `r6-fuzz.el` (`FZ_N=400`) hung indefinitely in
  both push modes — confirmed via `ps`/`strace` as a pure CPU spin, not
  a slow run. Bisected to `emacs-anki--org-import-field-heading-nested-headings`,
  first to a nested live-buffer regex search inside `org-map-entries`'s
  own callback (the same match-data-clobbering class of bug as MAJOR-7,
  fixed by scanning an extracted string instead); after that fix the
  gate *still* hung on the same seed, re-bisected to `org-map-entries`
  itself hanging on a stale Org element cache (the harness's heavy
  `with-temp-buffer` programmatic surgery — direct `org-entry-put`, raw
  `insert`, repeated cut/paste relocations — does not keep it consistent
  the way interactive editing does). Disabling the cache outright fixed
  the hang but silently broke 8 existing tests by changing
  `org-map-entries`'s own traversal for a nested-level note; replaced
  with `(org-element-cache-reset)` right before the call, which fixed
  the hang without changing behavior.

  Final verification, all against the fully fixed tree: `r6-fuzz.el`
  `FZ_N=400` — `html=t runs=400 distinct violation kinds=0`, `html=nil
  runs=400 distinct violation kinds=0`. `mutate6.py`'s full re-run: every
  named mutation CAUGHT except the documented N17 equivalent; six of the
  harness's own mutation definitions (M11–M15, M18) report `PATTERN
  COUNT 0` and one (M16) `PATTERN COUNT 2` because this round's own
  fixes changed the exact code shapes those mutations target — each
  checked by hand (manually applying the same mutation intent to a
  scratch copy and re-running the suite) and confirmed still caught by
  an existing test, not a coverage gap. Full suite, with
  `EMACS_ANKI_REQUIRE_INTEROP=1` against a bundled Anki (a local,
  gitignored `refs` symlink, not committed): 1250 tests, 0 unexpected,
  11 skipped. No `docs/requirements/*.allium` file exists yet for org
  import/sync — checked `note-editing.allium`, `sync-upload.allium`, and
  the full directory listing; none cover ANKI_IMPORT_HASH/accept-local-state/
  force-import. Not created this round given the volume of remediation
  already in flight; flagged here rather than silently left uncovered.
  README.md updated to match round-6 behavior. Awaiting review.
  Round seven: independent review (job `5725bea8-d45a-4f9b-9ed8-c7f164fbd06d`)
  of the round-6 diff found one CRITICAL, five MAJOR, and several MINOR
  issues — see `docs/specs/2026-09-15-org-anki-sync-state-design.md`'s
  "Round 7" section for the full account. Summary: CRITICAL-R7-1
  `emacs-anki--html-to-plain-text` (the shr-based HTML-from-Anki-to-org
  conversion) returned shr's rendered text WITH shr's own text properties
  still attached (`buffer-string`, not `buffer-substring-no-properties`),
  and the hash function serializes properties right alongside text, so any
  field whose HTML round-trips through shr — in practice most fields under
  the default HTML push — got an `ANKI_IMPORT_HASH` that could never again
  equal the org buffer's own always-property-free hash; `accept-local-state`'s
  field-edited check was therefore always true, so a heading-only edit
  always re-froze the baseline and let the next sync silently push stale
  org text over a phone edit it was supposed to protect (reviewer
  `guided.el`). Fixed at the source; existing on-disk `ANKI_IMPORT_HASH`
  values are migrated with a `"v2:"` version tag so a stale, untagged
  value is treated as absent (routing through this code's own existing
  "no baseline yet" paths) instead of comparing an old and new hash that
  were never computed the same way — one push/pull cycle to acquire a
  fresh baseline, not a permanent refusal loop, and no data loss.
  MAJOR-R7-2 (same root cause, resolved by the same fix plus binding
  `shr-use-fonts`/`shr-width` to fixed values): `ANKI_IMPORT_HASH` was
  also a function of the caller's shr rendering context (window width,
  `--batch` vs GUI, a user's own `shr-indentation` customization) —
  `probe-shr.el` confirmed identical text produced different hashes
  under different contexts; now stable. MAJOR-R7-3: the M6 conflict
  pre-check and the post-push `ANKI_IMPORT_HASH` stamp each made their
  own `browser_search`+`browser_card` round trip PER NOTE (201 RPCs for
  50 notes, `probe-rpc.el`) — fixed with one combined `browser_search`
  (`"OR"`-joined note ids) + one `notes_info` call (an existing bridge
  RPC, no bridge changes) per sync batch instead of per note; re-measured
  at 5 RPCs total for a 50-note update pass, 3 for a create pass,
  regardless of note count. MAJOR-R7-4: the `ANKI_CONTENT_HASH` delete
  inside `accept-local-state` had a test only under raw push (never the
  default HTML push) — worse, neither that test nor a same-shaped html=t
  version actually depended on the delete; added a test constructing the
  real precondition (a content-hash that already matches, no import-hash
  baseline yet) directly. MAJOR-R7-5: the completion gate's own
  `r6-fuzz.el` never called `accept-local-state`/`force-import-note-at-point`
  or put real HTML into a phone edit — extended with both.
  MAJOR-R7-6 and MAJOR-R7-7 were not named by the reviewer at all —
  found only by running the extended fuzz gate: R7-6, import's
  locally-edited check compared only the raw-text fingerprint, so an
  Anki-side change occurring AFTER `accept-local-state` froze a
  protective baseline (but BEFORE the protected local edit was ever
  actually pushed) let import silently overwrite it — fixed by also
  refusing when the org side's current field content no longer matches
  its own `ANKI_IMPORT_HASH` baseline. R7-7, the extended fuzz run hung
  at `FZ_N=60+` — the same Org element-cache staleness class MAJOR-8
  (round 6) already diagnosed, now reached through `org-map-entries`
  call sites round 6's fix did not cover (`emacs-anki--org-import-build-note-index`
  and four others) — fixed with `org-element-cache-reset` at each.
  Eight commits (`11af950`..`ebf651a`, including a docs commit and a
  follow-up test pinning the ANKI_IMPORT_HASH v2 migration's one-drift/
  no-loss guarantee), each with a RED test confirmed
  against a temporarily reverted copy of the fix (or, for R7-6/R7-7,
  against the pre-fix code directly, since neither was a reviewer-named
  finding) before landing. Reviewer reproduction scripts
  (`guided.el`, `probe-fix2.el`, `probe-shr.el`, `probe-ctx.el`,
  `probe-prop.el`, `probe-imported-html.el`, `probe-rpc.el`) all re-run
  against the fixed tree and resolve as intended. `r6-fuzz.el`
  (extended per R7-5), `FZ_N=400`, both push modes: `html=nil runs=400
  distinct violation kinds=0`, `html=t runs=400 distinct violation
  kinds=0`. Full suite (no `EMACS_ANKI_REQUIRE_INTEROP` — no
  credentials/AnkiWeb access used or available this round, so the
  real-Anki interop suite skips rather than runs, not directly
  comparable to round 6's 1250/11-skip count under that flag): 1297
  tests, 0 unexpected, 15 skipped; byte-compiles clean. `mutate6.py` +
  `mutate7.py` (the reviewer's refreshed patterns for mutants
  `mutate6.py` can no longer place) both re-run against this branch's
  head: the design doc's own round-6 claim that M13/M14/M15 are "no
  longer reachable code shapes" was itself inaccurate (their code shapes
  are still fully present; only `mutate6.py`'s hardcoded pattern text
  went stale) — corrected in place, confirmed CAUGHT via `mutate7.py`.
  One genuine mutation-coverage gap found and left unfixed (out of this
  round's named-findings scope, recorded rather than silently dropped):
  `M15b-strip-loses-pre-anchor` (the round-7 reviewer's own addition,
  the `<pre>`-anchor half of round 6's MAJOR-1 fix) SURVIVED. No new
  `docs/requirements/*.allium` file added — this round's fixes are
  internal correctness/performance repairs of contracts the design
  document and round-6 scenario matrix already state; no new externally
  observable behavior contract was introduced. `git rebase main`
  (main at `a8513b8`) completed with no conflicts before this round's
  work began. Awaiting review.
  Round eight: independent review (job `9681f65c-cce4-442c-86ca-
  48925cd1e955`) of the round-7 diff found two CRITICAL, one MAJOR, one
  MAJOR (mutation-coverage), and three MINOR issues — see
  `docs/specs/2026-09-15-org-anki-sync-state-design.md`'s "Round 8"
  section for the full account. Summary: CRITICAL-R8-1, a field-alist
  key-space mismatch — `browser_card`'s `fields` result is JSON parsed
  with SYMBOL keys (`json-parse-string`'s `:object-type 'alist` interns
  every object's keys, confirmed directly), while
  `emacs-anki--org-sync-notes-info-fields` (round 7's batch path)
  explicitly re-strings its own, and an org-buffer read is always
  string-keyed — so `browser_card` and `notes_info` computed DIFFERENT
  `ANKI_IMPORT_HASH` values for the identical note, permanently
  refusing every later import of a freshly imported, completely
  unedited note (round 7's own new M6 disjunct compared a `browser_card`-
  sourced baseline against an org-buffer-sourced current hash and never
  agreed). The existing r6 fake test backend could not have caught this
  — it builds `browser_card` from ELisp literals with hardcoded STRING
  keys, never a real JSON parse. Fixed at the single point every field
  alist passes through before hashing or rendering
  (`emacs-anki--org-import-normalize-fields`, now canonicalizing every
  key to a string via the new `emacs-anki--org-field-name-to-string`),
  verified with a new "real bridge" test fake that round-trips RPC
  results through actual `json-encode`/`json-parse-string`.
  CRITICAL-R8-2, `browser_search`'s `limit . (length ids)` undercounts a
  multi-card note (the bridge slices by CARD, not note), silently
  dropping a later note in the batch from the M6 prefetch table, which
  the conflict check then read as fail-open "no conflict" — fixed with a
  `total`-driven retry (the bridge always reports the true pre-slice
  card count) plus flipping `emacs-anki--org-sync-entry-anki-conflict-p`
  to fail SAFE: a checkable entry still missing from the prefetch table
  is now a conflict, not "no conflict". Verified against reviewer
  `probe-limit.el` and a dedicated fuzz harness (`scratchpad/r8-2-
  fuzz.el`, `FZ_N=1200`, both push modes): `distinct violation kinds=0`
  both times; reverting either half of the fix reproduces violations in
  ~200 runs, confirming the harness is meaningful.
  MAJOR-R8-3: the same "untagged baseline reads as absent" design
  CRITICAL-R7-1 introduced for import also silently disabled sync's own
  M6 check (`(when (and stored note-id) ...)` short-circuits on `stored`
  = nil for BOTH "no baseline ever" and "baseline present but
  unverifiable") — a note migrating through the v2 hash-version upgrade
  window, edited on both sides, then synced, lost its Anki-side edit
  silently instead of refusing. Fixed with a new predicate
  distinguishing the two cases; M6 now treats the untagged-but-present
  case as a conflict too (one manual accept/force-import resolution
  during the migration window, not a silent loss). Verified against all
  four of reviewer `probe-mig.el`'s scenarios (A/B/C/C'), scenario C
  (both sides edited, untagged baseline, sync) now correctly refuses.
  MAJOR-R8-4: round 7's own Verification section recorded M11/M18b as
  `PATTERN COUNT 0` and assumed "still covered, just stale pattern
  text" without re-measuring; round 8's reviewer re-placed both patterns
  against the current code and found them SURVIVING — no existing test
  asserted on `ANKI_IMPORT_HASH` strongly enough to notice either
  mutation being dropped. Two new targeted tests close the gap, each
  hand-confirmed against the exact mutation. Re-run: M11, M12, M18b,
  R8b, R8c, R8d all CAUGHT (R8a's exact pattern no longer applies after
  the CRITICAL-R8-2 rewrite; a hand-applied equivalent is now caught by
  four tests). General lesson recorded in the design doc: a mutation
  pattern that no longer matches the current code is not evidence the
  mutant is still caught — it is unmeasured, and each round must
  re-place the previous round's patterns against its OWN final shape.
  MINOR items: the batch prefetch's blanket `(error nil)` now logs
  before returning; a `cl-loop` pairing two lists that silently stopped
  at the shorter one on a length mismatch now logs that too; a per-note
  `org-element-cache-reset` inside `emacs-anki--org-subtree-fields-
  field-headings` was re-invalidating the cache an outer, pure-read
  `org-map-entries` scan (`emacs-anki--org-collect-entries`) itself
  relies on, forcing a rebuild every note instead of once — a new
  dynamic flag lets that specific outer scan claim the reset once for
  its own run (measured 17-26% faster at 100-400 notes); left unbound
  everywhere else, including the two per-note readers that DO mutate
  the buffer between notes, where a stale cache would be unsafe.
  Seven commits (`5ff566b`..`1e34a48`, plus this docs commit), each
  CRITICAL/MAJOR fix with a RED test confirmed against a temporarily
  reverted copy of the fix before landing. Reviewer probes (`probe-
  real.el`, `probe-parity.el`, `probe-limit.el`, `probe-mig.el`,
  `probe-r76.el` for round-7 regression, `probe-perf.el`) all re-run
  against the fixed tree and resolve as intended. Full
  `test/emacs-anki-test.el` suite 444/444, 0 unexpected. Full ERT
  across all 46 `test/*-test.el` files, WITH `EMACS_ANKI_REQUIRE_INTEROP=1`
  against a bundled Anki (a local, gitignored `refs` symlink to the main
  checkout's own bundled Anki, not committed; without the flag, same
  count): 1307 tests, 0 unexpected, 11 skipped — all 11 are
  `emacs-anki-elisp-sync-live-test-*`, which need a local Anki sync server
  (`probe:probe`, `EMACS_ANKI_TEST_SYNC_ENDPOINT`), not AnkiWeb; none was
  running this round, per this round's own constraint (not a gap this round introduced — the same live-sync
  tests skip under every prior round's evidence above too).
  `lisp/emacs-anki.el` byte-compiles clean with `byte-compile-error-on-
  warn` bound to `t` (a pre-existing, unrelated `Unused lexical
  argument` note in `test/emacs-anki-test.el:4213`, confirmed present
  against `main` at `8e7ad69` before any round-8 change, is untouched
  and out of scope). No new `docs/requirements/*.allium` file added —
  this round's fixes are internal correctness/performance repairs of
  contracts the design document and existing scenario matrix already
  state; no new externally observable behavior contract was introduced.
  `git rebase main` (main at `8e7ad69`) completed with no conflicts
  before this round's work began. Not merged — awaiting review. Not
  claimed lossless beyond what was actually measured: the CRITICAL-R8-1
  fix was verified with the exact reviewer probes plus a new parity
  test, not merely "tests pass"; the CRITICAL-R8-2 fix was verified
  with a purpose-built 2400-run fuzz harness confirmed to catch the
  reverted bug, not merely "the target scenario now resolves"; the
  MAJOR-R8-3 fix's one-cycle-cost tradeoff for untagged-baseline notes
  during the migration window is stated explicitly above, not glossed
  over as "no behavior change".
  Round nine: independent review (job `ea18cc8a-a392-4949-86e9-
  959f5f2db748`) of the round-8 diff found one CRITICAL, two MAJOR, and
  two MINOR issues — see `docs/specs/2026-09-15-org-anki-sync-state-
  design.md`'s "Round 9" section for the full account. Summary:
  CRITICAL-R9-1 — `emacs-anki-backend` = `'emacs-anki` (the pure Elisp
  backend) implemented neither `nid:`/`OR` search nor `notes_info` at
  all, so the M6 sync-conflict prefetch always failed and its round-8
  fail-safe design then refused EVERY update after a note's first sync,
  forever, under that backend. Fixed by teaching
  `emacs-anki-elisp--compile-query` the `nid:`/`OR` grammar the sync
  batch path needs and implementing `notes_info` by reusing the
  existing `study_next` field-read helpers, rather than adding a
  sync-side fallback — the smaller change, and it closes the gap for
  both single- and multi-note batches. New backend-parity test
  (`test/emacs-anki-elisp-org-sync-parity-test.el`) drives the REAL
  `emacs-anki-elisp-dispatch` against a real collection, the gate the
  review asked for: every other org-sync test in the suite mocks
  `notes_info`, which is why this gap survived two prior rounds.
  MAJOR-R9-2 — three different refusal causes (a confirmed Anki edit, an
  unconfirmable prefetch, an untagged legacy baseline) shared one
  message recommending the same recovery command regardless, which is
  actively dangerous for the unconfirmable case if it coincides with a
  real simultaneous Anki edit. Fixed with a new `emacs-anki--org-sync-
  entry-anki-conflict-reason` returning which cause applies, a
  per-cause message, and a new `:failure-reasons` field on the sync
  result — the shape the reviewer's own `probe-r9b.el` already expected.
  A note deleted in Anki (MINOR, scenario G) shares the same fix. MAJOR-
  R9-3 — the design doc's claim that an untagged-baseline refusal
  converges via plain sync alone was corrected against direct
  measurement (probe-r9.el scenario D and this codebase's own test
  harness: 4-6 consecutive refusals, no convergence without a manual
  recovery command). MINOR — a pre-existing unused-argument byte-compile
  warning at `test/emacs-anki-test.el` (present since round 8, named by
  this round's review) removed. Four commits (`acdff9f`..`f9c12ed`),
  each with a RED test confirmed failing before the fix and a mutation
  of the landed fix confirmed to fail that same test again. Full suite
  (all `test/*-test.el` files): 1318 tests, 0 unexpected, 15 skipped
  without `EMACS_ANKI_REQUIRE_INTEROP=1`; re-run WITH it against a
  local bundled Anki (gitignored symlink, no credentials/AnkiWeb access)
  gave the same 1318, 0 unexpected, 11 skipped (only the real-AnkiWeb
  live-sync tests). Both `lisp/emacs-anki.el` and `lisp/emacs-anki-
  elisp.el` byte-compile clean with `byte-compile-error-on-warn` bound
  to `t`. No new `docs/requirements/*.allium` file added — round 9's
  fixes are internal correctness/documentation repairs of contracts the
  design document already states; no new externally observable behavior
  contract was introduced. `git rebase main` (main at `17141d2`)
  completed with no conflicts before this round's work began. Not
  merged — awaiting review.
  Round ten: independent review (job `cfdb7bb6-41e2-4ce8-9f90-
  ca81e4a14ae3`) of the round-9 diff found one CRITICAL, three MAJOR,
  and several MINOR issues — see `docs/specs/2026-09-15-org-anki-sync-
  state-design.md`'s "Round 10" section for the full account. Summary:
  CRITICAL-R10-1 — `emacs-anki-org-accept-local-state`'s re-fetch of a
  note's current Anki-side value silently swallowed a failed RPC (the
  pure Emacs backend does not implement `browser_card` at all) and
  reported "Accepted..." success anyway, with `ANKI_IMPORT_HASH` never
  moving — the very next sync refused with the same conflict forever,
  with no working escape. Fixed with two changes: `emacs-anki--org-
  sync-fetch-import-hash` now falls back to the same `notes_info`-based
  re-fetch the CRITICAL-R9-1 batch prefetch already uses, when the
  backend serves `notes_info` but not `browser_card`; and `accept-
  local-state` now refuses by name (instead of reporting success) when
  a re-fetch it DID attempt still fails, writing nothing until it is
  known to have succeeded. MAJOR-R10-2 — the pure Emacs backend's
  search tokenizer stripped quote marks without remembering a token had
  been quoted, so a literal `"OR"` search read back identical to the
  bare `OR` combinator, and a leading/trailing/doubled `OR` compiled an
  empty group to unconditional-true SQL — both silently matched the
  WHOLE collection. Fixed by carrying a QUOTED-P flag through the
  tokenizer and refusing by name (this module's existing policy) when
  an actual `OR` split leaves any group empty. MAJOR-R10-3 — the native
  backend's `notes_info` never reported `cards`, and `notes_info` being
  registered as implemented already let AnkiConnect's `notesInfo` gate
  open against this backend, so the missing key surfaced as an empty
  card list, not a refusal. Fixed by filling `cards` from the cards
  table by note id. MAJOR-R10-4 — a sync batch above roughly 1000 notes
  compiled its `nid:A OR nid:B OR ...` prefetch into a SQL expression
  tree deeper than SQLite's own parser limit, failing the whole
  prefetch (and, combined with CRITICAL-R10-1's old bug, refusing every
  note in the batch forever). Fixed by compiling a pure `nid:` OR-chain
  as a flat `c.nid in (...)` clause instead. MINOR — the `unresolved`
  conflict message named "the note may have been deleted" as a cause
  and then unconditionally claimed a retry "usually clears" it, which
  is never true for a genuinely deleted note; the retry advice is now
  scoped to the transient-failure case. Two other MINOR items (`nid:`
  non-numeric input, `notes_info` argument validation parity with the
  bridge) were left as documented, deliberate round-9 behavior or
  out-of-scope future work respectively — see the design doc's MINOR
  items list for why. Five commits, each with a RED test confirmed
  failing before the fix and a mutation of the landed fix confirmed to
  fail that same test again. Full suite (all `test/*.el` files except
  the `emacs-anki-elisp-fixture.el` helper): 1329 tests, 0 unexpected,
  11 skipped, WITH `EMACS_ANKI_REQUIRE_INTEROP=1` against a local
  bundled Anki (gitignored symlink, re-created for this fresh worktree,
  no credentials/AnkiWeb access). `lisp/emacs-anki.el`, `lisp/emacs-
  anki-elisp.el`, and `lisp/emacs-anki-connect.el` byte-compile clean
  with `byte-compile-error-on-warn` bound to `t`. `git rebase main`
  (main at `43fa9df`) completed with no conflicts before this round's
  work began. Not merged — awaiting review.
  Round eleven: independent review (job `b743237d-5598-453c-8ba9-
  840474ab9ba7`) of the round-10 diff found zero CRITICAL and two
  MAJOR issues — the lightest verdict of the eleven rounds so far —
  see `docs/specs/2026-09-15-org-anki-sync-state-design.md`'s "Round
  11" section for the full account. MAJOR-R11-1 —
  `emacs-anki-org-accept-local-state`'s docstring still opened with
  "without contacting Anki" and called its field-edited re-fetch
  "best-effort; an RPC failure here does not fail the command", both
  true only before round 10; CRITICAL-R10-1 made a re-fetch this
  command DOES attempt fail the command outright (`user-error`) when
  it does not succeed, exactly what the docstring's own trailing
  CRITICAL-R10-1 paragraph already said, so the opening framing
  contradicted it. Fixed (docstring only, no code change, `c1c1bb0`):
  "without contacting Anki" scoped to the no-field-edit case; the
  "best-effort" framing removed and replaced with a pointer to
  CRITICAL-R10-1; that paragraph's own "the best-effort framing above"
  cross-reference reworded so it no longer points at removed text.
  MAJOR-R11-2 — the pure Emacs backend's search compiler
  (`emacs-anki-elisp--search-split-or`) recognized only the exact
  string `OR` as its combinator, so a lowercase `alpha or delta`
  silently compiled `or` as a third AND'd text term instead of
  splitting into two groups, returning fewer notes with no error; a
  bare `AND` (Anki's other, case-insensitive combinator) fell through
  the same way, silently searching for the literal text "AND" instead
  of refusing or honouring the conjunction — round 10's own MINOR list
  had named and deferred exactly this gap. Fixed (`df2fc18`): `OR` is
  now matched case-insensitively (any case splits a group, matching
  the existing behavior for quoted `"OR"`, dangling-OR refusal, and
  the `nid:` OR-chain fast path); a bare, unquoted `AND` (any case) is
  refused by name via the existing `emacs-anki-elisp--search-refuse`
  path rather than implemented as a second combinator, since `AND` is
  already this backend's implicit within-group join. Two commits, each
  with a RED test confirmed failing before the fix, GREEN after, and a
  manual revert of the fix confirmed to reproduce the RED failure
  again. Full suite (`test/*-test.el`, 46 files) WITH
  `EMACS_ANKI_REQUIRE_INTEROP=1` against a local bundled Anki
  (gitignored `refs` symlink, re-created for this fresh worktree, no
  credentials/AnkiWeb access): 1332 tests, 0 unexpected, 11 skipped
  (only the real-AnkiWeb live-sync tests). `lisp/emacs-anki.el` and
  `lisp/emacs-anki-elisp.el` (the only two files this round touched)
  byte-compile clean with `byte-compile-error-on-warn` bound to `t`.
  Seven MINOR items (cards sort order, an `IN`-list limit doc
  correction, a raw DB error on a large non-`nid:` OR chain, the style
  gate's own rationale left undocumented inline, offline
  `accept-local-state` coverage without a baseline, an
  under-distinguished deleted-vs-transient message, and an
  occasionally misattributed grammar-error message) left for a future
  round per the reviewer's own triage. `git rebase main` (main at
  `94d6b47`) completed with no conflicts before this round's work
  began. Not merged — awaiting review.
  Round twelve: independent review (job `fc3f84f9-2b73-4f1c-b354-
  88331c438423`) of the round-11 diff found zero CRITICAL, one MAJOR,
  and one MINOR issue. MAJOR-R12-1 — the round-11 regression test
  (`emacs-anki-org-sync-accept-local-state-docstring-does-not-
  contradict-critical-r10-1`) did not actually guard the contradiction
  it claimed to: reverting the docstring's opening paragraph wholesale
  to its pre-round-11 wording ("raw-text fingerprint, without
  contacting Anki, ..." stated unconditionally again) still passed the
  full suite, because the loose `"field.*content has not\|not itself
  changed\|no field"` regex matched an unrelated, always-present later
  sentence ("the field content has NOT changed") under batch Emacs's
  case-insensitive `string-match-p`. Fixed (`0c7abf8`, test-only): a
  direct exact-substring assertion against the forbidden unconditional
  phrase, plus narrowing the `CRITICAL-R10-1` assertion to that
  paragraph's own head. Confirmed RED against the reverted docstring
  with both the old and new assertions, then GREEN restored.
  MINOR-R12-1 — checkdoc flagged a column-0 open parenthesis before a
  backtick-quoted symbol reference in
  `emacs-anki-elisp--search-split-or`'s docstring, unescaped unlike the
  same pattern elsewhere in the file. Fixed (`79cd70f`): escaped to
  match; checkdoc warning count for `lisp/emacs-anki-elisp.el` drops
  from 20 to 19, no new warnings. Left for a future round per the
  reviewer's own triage: MAJOR-R12-2, the pure Emacs search compiler's
  `*` wildcard/parenthesis grouping silently returning zero results
  rather than compiling or refusing by name. Full suite (`test/*-
  test.el`, 46 files) WITH `EMACS_ANKI_REQUIRE_INTEROP=1` against a
  local bundled Anki (gitignored `refs` symlink, re-created for this
  fresh worktree, no credentials/AnkiWeb access): 1332 tests, 0
  unexpected, 11 skipped (only the real-AnkiWeb live-sync tests).
  `lisp/emacs-anki.el` and `lisp/emacs-anki-elisp.el` byte-compile
  clean with `byte-compile-error-on-warn` bound to `t`. `git rebase
  main` (main at `fd15ab0`) completed with no conflicts before this
  round's work began. Merged `8a892db`.
  Round thirteen: independent review (job `c5b2d58f-a9e0-4ae4-b3d6-
  8c37d12c1abe`) of the round-12 diff found zero CRITICAL and zero
  MAJOR issues — **APPROVED**, closing this task after rounds 6-13.
  Confirmed both round-12 fixes are load-bearing by mutation (reverting
  the docstring's opening paragraph fails the new `should-not`
  assertion; the same mutant passes against the pre-round-12 test
  file, reproducing the exact gap round 12 found). Full suite 1332/0
  unexpected/11 skipped, byte-compile clean, merge commit introduces
  no extra diff. Two non-blocking MINOR notes left for whoever next
  touches this code: the new exact-substring `should-not` could
  false-positive on a future correctly-scoped rewording, and the
  `CRITICAL-R10-1 (round 10)` label regex is fragile to docstring
  rewrapping — both fail loudly with a clear diagnostic if that
  happens, so not acted on. See **ELISP-SEARCH-WILDCARD-1** below for
  the one item carried forward.
- ✅ **ELISP-SEARCH-WILDCARD-1** Carried forward from ORG-IMPORT-UPSERT-1
  round 12 (MAJOR-R12-2, not blocking that task's closure): the pure
  Emacs search compiler (`emacs-anki-elisp--compile-query` and its
  helpers) silently returns zero results instead of compiling or
  refusing by name for a `*` wildcard (real Anki: substring match) or a
  parenthesized group (real Anki: explicit precedence) — confirmed
  against the bundled Anki's own parser as ground truth. Reachable from
  org import's free-text search prompt, the interactive browser search,
  and AnkiConnect's `findNotes`/`findCards` passthrough. Design:
  `docs/specs/2026-09-19-elisp-search-wildcard-design.md` · Allium:
  `docs/requirements/2026-09-19-elisp-search-wildcard.allium` · Plan:
  `docs/plans/2026-09-19-elisp-search-wildcard-plan.md`. Both planned
  tasks implemented via TDD, each its own commit: `e61a918` (`*`
  compiles as SQL `%` in the plain-text branch, scoped to that one
  catch-all `cond` clause; `deck:`/`tag:`/`is:`/`nid:` untouched) and
  `209c5fd` (a term containing `(` or `)` is refused by name instead of
  silently compiling to zero results — placed as the *first* `cond`
  clause in `emacs-anki-elisp--search-term`, ahead of `deck:` as well as
  the generic `:`-refusal clause, because `deck:(JP::Core)` matches
  `deck:`'s own prefix check first otherwise and still returns an empty
  result silently; confirmed by trying the plan draft's original
  placement — just ahead of the `:` clause — and reproducing that exact
  failure before moving it earlier). Each fix has a dedicated mutation
  check (revert → dedicated test fails → restore → passes again). Full
  suite with `EMACS_ANKI_REQUIRE_INTEROP=1`: 1336 run, 0 unexpected, 11
  skipped (only the real-AnkiWeb live-sync tests, same as every prior
  round). `lisp/emacs-anki-elisp.el` byte-compiles clean with
  `byte-compile-error-on-warn` bound to `t`. `git rebase main` (main at
  `00ffc1b`) completed with no conflicts before this round's work began.
  Every existing `emacs-anki-elisp-test-search-*` test (OR-split,
  dangling-OR refusal, case-insensitive OR, bare-AND refusal, `nid:`
  filtering and OR-chaining) still passes unchanged. The round-11/
  round-12 search probes the plan's verification step names
  (`scratchpad/import-r11/probe/p-search.el`,
  `scratchpad/import-r12/probe/p12-search.el`) are not present in this
  worktree, the sibling checkout, or git history, so nothing to re-run
  there; the full suite above covers the same OR/AND/`nid:` combinator
  behavior those rounds fixed. **Not done until independently
  reviewed** — kept 🏗, not flipped to ✅.
  **Round 1 remediation** (independent review job
  `12ac4d2c-4b26-4632-9bc3-d2b9555e1c59`): CRITICAL-1 (blocking) --
  the round-12 paren refusal above was a regression: it refused any
  term containing a paren ANYWHERE, including a QUOTED literal one, so
  `deck:"JP (Core 2k)"` -- exactly what `emacs-anki.el`/
  `emacs-anki-ir.el` build for a deck whose real name has parens --
  broke. Root cause: `emacs-anki-elisp--search-tokens` already computed
  a (TEXT . QUOTED-P) pair per token, but `--search-split-or` discarded
  QUOTED-P before `--compile-and-group` could pass it to
  `--search-term`. Fixed (`56164d0`) by threading QUOTED-P through both
  functions and across negation; `--search-term` now refuses only an
  UNQUOTED paren. MAJOR-3 (same root cause, same commit): a quoted
  text term or `tag:` value holding a literal paren
  (`"smile (happy)"`, `tag:"foo(bar)"`) was broken the same way, fixed
  the same way. MAJOR-1 (`74ec831`): `--compile-nid-or-chain`'s
  `nid:A OR nid:B OR ...` fast path (CRITICAL-R9-1/MAJOR-R10-4) ran
  ahead of the ordinary paren refusal, so `nid:(1) OR nid:(2))` --
  which a lone `nid:(1)` already refuses -- silently compiled to
  `c.nid in (0, 0)`; fixed by requiring the fast path's `nid:` term
  hold no paren. Each finding TDD per the harness's discipline: a
  dedicated failing test first, minimal fix, then a reverting variant
  re-failed the same test (`emacs-anki-elisp-test-search-quoted-
  parens-in-deck-name-are-literal`, `-quoted-text-and-tag-parens-are-
  literal`, `-negated-unquoted-parens-still-refused` regression guard,
  `-nid-or-chain-with-parens-is-refused`). `git rebase main` (main at
  `9d8751d`, this task's own prior merge) completed with no conflicts
  before this round's work began. Full suite (no
  `EMACS_ANKI_REQUIRE_INTEROP` -- no local `anki` Python package in
  this environment; no AnkiWeb credentials used): 1340 run, 0
  unexpected, 15 skipped (interop/live-sync only). Byte-compile clean
  with `byte-compile-error-on-warn` bound to `t`. Reviewer's
  `probe1.el`/`probe_deck.el`/`probe_e2e.el` re-run against this
  worktree's code confirm every scenario matches the design doc's
  round-1 remediation section. MINOR items also applied: design doc
  Non-goals now documents that an UNQUOTED mid-term paren (`note(1)`,
  `tag:foo(bar)`) remains a deliberately deferred divergence even after
  this fix, and the Allium `refusal-is-named` validation note's
  example message corrected to what `browser_search` actually signals
  (`emacs-anki-elisp--search-tokens` splits on whitespace before
  compiling, so `(alpha or delta)` refuses naming only its first
  token, `(alpha`, not the full original query text). Still **not
  done until independently reviewed** -- kept 🏗.
  **Round 2 remediation** (independent review job
  `f14e761d-e3b4-4630-84ea-407ed9840246`): MAJOR-R2-1 (`e83f05d`,
  blocking) -- `--search-tokens`'s QUOTED-P meant "this token had a
  quote character somewhere", not "this paren sat inside an active
  quote", so a closing quote followed with no space by an unquoted
  paren (`deck:"JP (Core 2k)"(alpha)`, a shape the browser can build
  combining a deck search with a parenthesized group) let that
  trailing, genuinely-unquoted paren ride along as quoted and skip the
  paren refusal, silently compiling `deck:`'s substring to a deck name
  nothing has. Measured against the bundled Anki: that query matches 3
  notes there; this module still has no representation for that split
  (documented Non-goal), so the fix refuses the whole token by name
  instead of returning 0. Fixed by having `--search-tokens` track, per
  token, whether a paren was consumed while not inside an active
  quote, and refusing at token-finalization when a token is both
  ever-quoted and holds one. Distinguished three fused shapes by
  measuring the bundled Anki directly rather than guessing: the fused
  `deck:"JP (Core 2k)"(alpha)`/`"alpha"(delta)` and the empty-quote
  `""(alpha)` (bundled Anki itself rejects this one outright, an
  invalid empty-quotes search, so refusing is no less correct, only no
  longer silent) all now refuse; the pure literal `"(alpha or delta)"`
  (every paren inside the quotes) has no unquoted paren and is
  unaffected. MINOR-R2-1: `--compile-and-group`'s docstring claims
  QUOTED-P travels with its term across a leading `-`, but nothing
  exercised that claim -- a mutation stripping QUOTED-P whenever the
  term is negated passed the full suite unnoticed. Closed by extending
  `emacs-anki-elisp-test-search-quoted-parens-in-deck-name-are-literal`
  (`72489c6`, test-only) with an assertion that `-deck:"JP (Core 2k)"`
  compiles without signalling; the described mutation now fails that
  assertion, reverting restores green with no production-code diff --
  this finding needed only the missing coverage, not a fix. MINOR-R2-2
  (`1f8bd8d`, docs-only): recorded that a QUOTED `nid:` term holding a
  paren (`nid:"(1)"`) is untouched by either refusal and still
  compiles to `c.nid = 0`, the same pre-existing `nid:abc`-class
  divergence, confirmed by direct probe rather than assumed. `git
  rebase main` (main at `0bc9f3d`) completed with no conflicts before
  this round's work began. Reviewer's `probe2.el`/`probe3.el` (round-2
  scratchpad) re-run against this worktree's code after all three
  commits confirm every case matches the design doc's round-2
  remediation section. Full suite with `EMACS_ANKI_REQUIRE_INTEROP=1`
  (bundled Anki linked in from the sibling checkout via a gitignored
  `refs` symlink): 1341 run, 0 unexpected, 11 skipped (only the
  real-AnkiWeb live-sync tests -- no network or credential access was
  made). `lisp/emacs-anki-elisp.el` byte-compiles clean with
  `byte-compile-error-on-warn` bound to `t`. Still **not done until
  independently reviewed** -- kept 🏗.
  **Round 3 remediation** (independent review job
  `913f1ff0-8907-449e-b68f-d9f119f42a11`): test-only + docs-only round,
  no change to `lisp/emacs-anki-elisp.el`. MAJOR-R3-1 (test-only,
  `e7faf32`): every round-2 test for the `quoted-token-loose-paren-
  refused` refusal put the fused token at the very end of the query, so
  `--search-tokens`'s whitespace-boundary (mid-query) finalization site
  was never exercised -- only the end-of-string site was, and deleting
  the whitespace-boundary check left the full suite green. Closed by
  `emacs-anki-elisp-test-search-quoted-token-with-trailing-unquoted-
  paren-is-refused-mid-query` (`deck:"JP (Core 2k)"(alpha) beta`, a
  non-terminal fused token). Confirmed by reverting each site
  independently: the whitespace-boundary site alone fails only the new
  test; the end-of-string site alone fails only the original test --
  both sites are now independently covered. The round-2 Allium note
  claiming a combined-revert mutation check (`fc79899`, docs-only)
  corrected in place, not removed, to record this distinction rather
  than overstate it. MAJOR-R3-2 (docs-only, `e0cde4b`, no code fix --
  accepted as a documented, deliberately deferred divergence): a fused
  quoted token with NO paren, followed with no space by more unquoted
  text (`deck:"JP (Core 2k)"alpha`, `tag:"foo"alpha`), has no loose
  paren to trip the refusal above and still silently returns 0 --
  measured against the bundled Anki (26.08.1): both examples match 2
  notes there, the same closing-quote split-and-AND behavior MAJOR-R2-1
  already documented for the paren case. `tag:"foo bar"alpha`, the
  shape named in the review, was not a usable example -- Anki does not
  support a literal tag with an embedded space at all (`tag:"foo bar"`
  alone matches 0 there even against a note whose raw `tags` field
  literally holds `foo bar`, confirmed by direct probe) -- so
  `tag:"foo"alpha` was measured instead. Reproduced identically with no
  production-code change this round, the same as at `0bc9f3d` and
  `8920a8e` -- confirmed pre-existing, not a regression. Recorded in
  the design doc's Non-goals and the Allium's `quoted-token-loose-
  paren-refused` entity, the same precedent MINOR-R2-2 set. `git rebase
  main` (main at `8920a8e`, this task's own prior merge) completed with
  no conflicts before this round's work began. Full suite with
  `EMACS_ANKI_REQUIRE_INTEROP=1` (bundled Anki linked in via a
  gitignored `refs` symlink, same arrangement as every prior round):
  1342 run, 0 unexpected, 11 skipped (only the real-AnkiWeb live-sync
  tests -- no network or credential access was made).
  `lisp/emacs-anki-elisp.el` byte-compiles clean with
  `byte-compile-error-on-warn` bound to `t`. Still **not done until
  independently reviewed** -- kept 🏗.
- ✅ **ABSORB-OPEN** Which AnkiConnect actions Yomitan needs — researched from
  Yomitan's source (`docs/research/2026-09-15-yomitan-ankiconnect-actions.md`):
  19 actions; the basic add + duplicate badge + media flow is blocked by
  `canAddNotes(WithErrorDetail)`, `notesInfo`, `storeMediaFile`,
  `modelNames`, `modelFieldNames`.
- ✅ **CONNECT-YOMITAN-1** Those five plus `addNotes`, `updateNoteFields`,
  `findCards` served; **not done** until reviewed. Design:
  `docs/specs/2026-09-15-connect-yomitan-design.md` · Allium:
  `docs/requirements/2026-09-15-connect-yomitan.allium` · Plan:
  `docs/plans/2026-09-15-connect-yomitan-plan.md`. Bridge
  (`scripts/emacs_anki_bridge.py`): five new RPCs —
  `note_types_list`/`note_type_fields` (`col.models.all_names`/
  `_model_field_names`), `notes_info` (skips a missing id rather than
  erroring), `notes_can_add` (duplicate/empty check for both `canAddNotes`
  and `canAddNotesWithErrorDetail`, ported from
  `FooSoft/anki-connect@1f7fc80`'s `isNoteDuplicateOrEmptyInScope` — default
  scope via `note.dupeOrEmpty()`, deck/`checkAllModels` scope via
  `anki.utils.field_checksum` + `col.db.list`, verified against
  `ankitects/anki` pylib source for the exact API), `media_write_file`
  (base64-or-utf8 single-file write via a new RPC, `media_write_batch`
  itself untouched). `lisp/emacs-anki-backend.el`: the five names added to
  `emacs-anki-backend--api-names`; not given handlers in
  `lisp/emacs-anki-elisp.el`, so the pure-Emacs backend refuses them
  through the same path `plugins_list` already goes through.
  `lisp/emacs-anki-connect.el`: nine new actions
  (`modelNames`/`modelFieldNames`/`canAddNotes`/
  `canAddNotesWithErrorDetail`/`notesInfo`/`storeMediaFile`/`addNotes`/
  `updateNoteFields`/`findCards`), all gated by
  `emacs-anki-backend-supports-p` the way `addNote` already was;
  `addNote`'s note-argument construction factored into
  `emacs-anki-connect--note-payload` and reused by `addNotes` without
  changing `addNote`'s own behaviour or tests. Gate: 967/0/13 skipped
  (same 13 pre-existing, unrelated: live-sync/interop needing a real
  AnkiWeb/Anki install), up from a 955/0/13 baseline — no regressions.
  Bridge suite: `python3 -m unittest test.test_bridge`, 106/109 (the same
  3 pre-existing `ModuleNotFoundError: anki` failures this environment has
  regardless of this task — no `anki` package or bundled Anki install was
  available here to test `notes_can_add` or anything else against a real
  collection; every new test uses the file's existing fake-collection
  pattern). Byte-compile clean, warnings as errors, on both changed `.el`
  files. Three mutations (duplicate-scope branch in `notes_can_add`,
  field order in `note_type_fields`, path-separator guard in
  `storeMediaFile`) each failed a test before being reverted.
  Known gaps: `addNotes` does not itself reject a duplicate the way real
  AnkiConnect's `addNote` does, because `notes_create_batch`/`note_create`'s
  existing behaviour must not change (documented in the README and the
  design doc); `canAddNotesWithErrorDetail`'s exact upstream implementation
  could not be found in `FooSoft/anki-connect@1f7fc80` (only `canAddNotes`
  and the singular `canAddNote` exist there) — its `{canAdd, error}` shape
  was instead confirmed directly against Yomitan's own client
  (`ext/js/comm/anki-connect.js`, `_normalizeCanAddNotesWithErrorDetailArray`),
  which is what this endpoint actually has to satisfy; AnkiConnect's own
  `createNote` also sets the ephemeral note's `did` before checking for a
  duplicate, which `notes_can_add` does not reproduce (the duplicate check
  itself does not appear to depend on it, and no add is ever performed by
  this RPC) — recorded as a simplification, not verified against upstream
  behaviour.
- ✅ **CONNECT-YOMITAN-1-REMEDIATION** All review findings fixed via TDD, one
  commit per finding, on top of the state above:
  C1 `b65a57b` version ≤4 (default when absent) answers the bare result, not
  the `{result,error}` envelope — Yomitan sends 2 and threw on any `error`
  member present, even `null`, so it could never connect;
  C2 `e0aeeef` `anki.lang.set_lang` now runs before a collection opens —
  `field_checksum`→`strip_html_media` read `anki.lang.current_i18n`, never
  initialized outside the desktop app, and crashed the deck-scope/
  `checkAllModels` duplicate-check path; caught only once a real bundled-Anki
  interop test (`BridgeRealCollectionDuplicateCheckInteropTests`) stopped
  faking `field_checksum`;
  M1 `7e4d46c` `multi` (maps its own per-request handler over `actions`, each
  answered by its own `key`/`version`) and `cardsInfo` (built from
  `browser_card`, answering at least `cardId`/`note`/`queue`/`flags`, which is
  what Yomitan's own normalizer requires) now served;
  M2 `6cc0ff8` `notesInfo` answers `{}` at a missing id's own position instead
  of omitting the slot, which shifted every id after it out of position;
  M3 `176415f` default request-size limit raised 1 MiB → 32 MiB — the old
  default 413'd an ordinary base64 screenshot before `storeMediaFile` was
  ever reached;
  M4 `0fd5ae0` `addNote`/`addNotes` now check `notes_can_add` first and answer
  its refusal (verbatim error / null per note) without ever reaching
  `note_create`, closing the gap recorded below where they silently wrote
  duplicates, empty-first-field notes, and notes naming an unknown deck —
  `note_create`/`notes_create_batch` themselves are unchanged;
  M5 `5d98781` end-to-end test added: the HTTP shim → a real bridge
  subprocess → the bundled Anki install → a real collection, `addNote` then
  read back through `notesInfo` on the same running endpoint;
  MINOR `6f669c2` `6eebf6a` `46cf127` `2d9f059` `21993c7` `934cf51` `1f6d2fb`
  `2ddac76`: a Cloze note with no `{{cN::...}}` marker now answers
  `canAdd:false` (`dupeOrEmpty()` answers 3 on the bundled package, not
  0/1/2); `storeMediaFile` deletes an existing file first by default
  (`deleteExisting`), accepts base64 with embedded newlines, and rejects
  empty `data`; `canAddNotes([])`/`addNotes([])` answer `[]` instead of
  erroring; `updateNoteFields` (not `note_update` itself) now drops a field
  name the note type does not have and turns a `null` value into `""` rather
  than the text `"None"`; `note_types_list` uses `all_names_and_ids`
  (`all_names` is deprecated on the bundled package); the header's stale
  "four of forty-seven" comment points at `emacs-anki-connect--actions`
  instead; the API key compare is constant-time and a request naming a real
  key is refused even with none configured, matching AnkiConnect's own
  `key != apiKey` (`None` default) rather than admitting anything when
  unconfigured; `--respond`'s `json-serialize` call is inside a
  `condition-case` so a payload it cannot encode still gets a readable reply
  instead of dropping the connection.
  Verification: full ERT (`test/*-test.el`, 45 files) 1070/1070 as expected
  (0 unexpected, 15 skipped — live-sync needing a local Anki sync server
  (never AnkiWeb) and interop needing a bundled Anki install, unchanged from
  before this round); bridge suite
  (`python3 -m unittest test.test_bridge`, bundled-Anki `python3` +
  `PYTHONPATH`) 119/119; byte-compile clean, warnings as errors, on every
  changed `.el` file. Every fix follows RED (failing test against the
  pre-fix code) → GREEN (minimal fix) → full-suite regression, evidenced in
  the session transcript; several RED tests reproduced the exact upstream
  crash/quirk directly against the bundled Anki package rather than a
  fake standing in for it (C2, the Cloze `canAdd` case, `all_names`'
  deprecation warning).
- ✅ **CONNECT-YOMITAN-1-REMEDIATION-2** Round 2 review (2026-09-15) REQUEST
  CHANGES, all findings fixed via TDD, one commit per finding, on top of the
  state above. `docs/specs/2026-09-15-connect-yomitan-design.md` has a full
  "Round 2 remediation" section; `docs/requirements/2026-09-15-connect-
  yomitan.allium` has a matching addendum.
  MAJOR-1 `b0edcba`: the receive loop rebuilt the whole request with
  `(concat input chunk)` on every chunk — O(n) copy work on every one of
  O(n) chunks a large body is split into — and re-parsed headers from
  scratch each time; the "idle" timer was set once at connection accept and
  never moved, so any transfer longer in total than `emacs-anki-connect-
  idle-seconds` was killed regardless of progress. Measured before the fix
  (reviewer's own `probe.py`): a 4 MiB `storeMediaFile` body took 7.3s,
  8/16/24 MiB reset with no reply — the documented 32 MiB limit was never
  reachable. Rewritten around a unibyte accumulator buffer (`insert`, not
  `concat`); headers parsed and cached exactly once
  (`emacs-anki-connect--parse-head`); the idle timer now extends on every
  chunk (`emacs-anki-connect--reset-idle-timer`), and a new
  `emacs-anki-connect-max-request-seconds` (180s default) bounds one
  connection's total lifetime regardless of progress. Measured after, real
  bridge + real collection: 1 MiB 0.41s, 4 MiB 1.49s, 8 MiB 2.93s, 16 MiB
  5.78s, 24 MiB 8.54s (linear); 32 MiB+1 still 413 immediately.
  MAJOR-2 `db6a610`: `addNotes` checked the whole batch against
  `notes_can_add` before creating any of it, so two duplicates of each
  other in the same batch both passed (neither was in the collection yet)
  and both got written. Now checks and creates one note at a time, via
  `note_create` directly, matching AnkiConnect's own per-note `addNote`
  loop; confirmed end to end through Yomitan's own `addNotes` client call
  submitting two identical notes in one batch (first created, second null).
  MAJOR-3 `6ca1f30`: `_ensure_lang_initialized` called `anki.lang.set_lang
  (anki.lang.get_def_lang()[1])`, which reads the process locale — under
  `ja_JP` this translated the bridge's default deck name, its stock note
  type names (`Basic` then not found), and every error message, breaking
  every caller written against the English names. Pinned to `set_lang
  ("en")`; regression test compares a fresh collection's default names and
  a not-found error's text between `en_US` and `ja_JP` runs (subprocess,
  since `anki.lang` state is module-global). A deck-scoped-duplicate
  end-to-end scenario (the exact `field_checksum` → `strip_html_media` →
  `anki.lang.current_i18n` path both this and round 1's C2 crashed on) was
  added against a real bridge subprocess.
  MINOR-1 `07d2ba7` `c34e8c6`: a non-integer `version` (including JSON
  `null`, found re-running `probe.py` after the first fix — `alist-get`'s
  default does not cover a key present with a `nil` value) let the action
  run before `emacs-anki-connect--envelope-p` crashed on it afterward; now
  validated (`emacs-anki-connect--invalid-version-p`, `assq`-based) before
  `--serve` runs anything.
  MINOR-2 `5416658`: `cardsInfo` caught every error per card as `{}`,
  matching AnkiConnect's own `cardsInfo` only for a `NotFoundError`; a
  string `cards` param (`"12"`) iterated as character codes 49/50 in Emacs
  Lisp. Now distinguishes not-found (matched by the bundled package's own
  wording) from a real error, and validates `cards` is an array.
  MINOR-3 `a907a50`: `multi`'s `actions` had the same string-iterates-as-
  character-codes gap, and no count bound (Emacs is single-threaded). Added
  `emacs-anki-connect-multi-max-actions` (1000 default) and array
  validation.
  MINOR-4 `cb248d0`: `notes_can_add`'s case-insensitive field matching and
  `note_create`'s exact-case check disagreed, so a note the precheck
  allowed for field-name casing alone could still fail creation — fixed via
  `emacs-anki-connect--normalize-note-fields`. The bridge's dispatch loop
  answered every error as a full Python traceback with absolute paths —
  now only the exception's own message, traceback still to stderr. A
  non-object element in `addNotes`' `notes` array escaped the whole
  function as `wrong-type-argument` — now `null` for just that slot.
  MINOR-5 `4393158`: `storeMediaFile`/`media_write_file` accepted `.` and
  `..` as a filename (neither carries a path separator); rejected on both
  the Lisp and Python sides.
  MINOR-6 `703a23f`: mutation testing (adapted from the reviewer's script)
  found four survivors — `browser_card`'s bridge `queue` field, `multi`'s
  per-sub-action key check, the constant-time compare's length term, and
  (found while writing this round's own MAJOR-1 test) the idle-timer
  reset's real gap in that same new test's pacing — each now has a test
  that kills it. A "constant-time compare replaced with plain `equal`"
  mutation still survives, undocumented as anything but a known limit: no
  behavioral test can catch a timing-only difference. The end-to-end
  test's Anki path was hardcoded to one machine's home directory; now
  computed from the project root, falling back to the main checkout via
  the repository's own worktree-aware common-dir lookup. Three more
  end-to-end scenarios added: `version:2` (what Yomitan actually sends),
  `multi`, and the deck-scoped duplicate check.
  Verification: full ERT (`test/*-test.el`, 45 files) 1141/1141 as expected
  (0 unexpected, 15 skipped, unchanged); bridge suite 124/124 under both
  `LANG=en_US.UTF-8` and `LANG=ja_JP.utf8`; byte-compile clean, warnings as
  errors; reviewer's own `probe.py` (version/multi/key/big/cards) and the
  Yomitan `sim.js` simulation (via `bun`, against a real seeded collection)
  both re-run clean against the fixed code — `sim.js`'s two remaining
  "FAIL" lines are its own explicitly-expected-to-throw cases
  (disallowed-duplicate `addNote`, `sync`), not bugs.
- ✅ **CONNECT-YOMITAN-1-REMEDIATION-3** Round 3 review (2026-09-15) REQUEST
  CHANGES, all findings fixed via TDD, one commit per finding, on top of the
  state above. `docs/specs/2026-09-15-connect-yomitan-design.md` has a full
  "Round 3 remediation" section; `docs/requirements/2026-09-15-connect-
  yomitan.allium` has a matching addendum.
  MAJOR-A `d871f3a`: `emacs-anki--rpc` pumps Emacs's own process I/O while
  waiting on the bridge, and that pump runs every accepted connection's
  filter — a second connection's request completing mid-wait used to be
  answered right then too, interleaved with the first: two identical
  `addNote`/`addNotes` calls each ran `notes_can_add` before either's
  `note_create` had landed, so both saw no duplicate and both wrote one.
  Reviewer's `probe_r6.py`: 6 concurrent `addNote`s → 6 notes, 4 concurrent
  `addNotes` → 4. Serialized behind `emacs-anki-connect--serving`; a
  completed request that arrives mid-answer queues
  (`emacs-anki-connect--queue`, drained by
  `emacs-anki-connect--drain-queue`) instead of dispatching, capped by new
  `emacs-anki-connect-max-queued-requests` (64, 503 past it). Confirmed
  against `probe_r6.py`: both races now create exactly one note each.
  MAJOR-B `acf32f8`: `emacs-anki-connect-multi-max-actions` bounds one
  `multi`'s own `actions` length, and each nested `multi` inside it checks
  the same cap independently — `multi` naming 1000 actions, each itself a
  `multi` naming 1000, ran a million actions while neither check saw more
  than 1000. Reviewer's `probe_r6.py`: 300x300 nested `deckNames` took
  46.7s. A `multi` naming another `multi` among its own actions is now
  refused outright (Yomitan's own `_invokeMulti` never nests); confirmed
  against the same probe, now 0.12s. Bundled with MINOR-6's `multi` part:
  `actions` as a JSON object (also `listp`/not `stringp`, so it passed the
  old check) used to leak Lisp's own `wrong-type-argument` text; now only a
  vector or absent is accepted, and every element must itself be an object.
  MINOR-1 `205fb0e`: a chunk arriving after the absolute cap had already
  elapsed closed its connection synchronously inside the filter (forgetting
  its buffer), but `--filter` still called `--maybe-answer` afterward,
  which recreated a buffer for the now-dead process — leaked forever.
  Reproduces reviewer's `leak.el`. Fixed with a `process-live-p` check
  between the two calls.
  MINOR-2 `efcfda5`: the header-incomplete phase shared
  `emacs-anki-connect-max-request-seconds` (180s, sized for a body already
  underway); reviewer's `slowloris.py` held 32 header-only connections open
  for the whole 180s, refusing legitimate requests with 503 throughout. New
  `emacs-anki-connect-max-header-seconds` (10s) bounds that phase
  specifically.
  MINOR-3 `7b9bc9b`: the header-incomplete phase also shared
  `emacs-anki-connect-max-request-bytes` (32 MiB); reviewer's `slowloris.py`
  and `memrecv.py` measured memory climbing with several such connections
  open. New `emacs-anki-connect-max-header-bytes` (64 KiB) bounds it,
  refused with 431 rather than 413. Confirmed: 8 connections attempting 31
  MiB of pending headers each now refused within a few KiB, RSS flat.
  MINOR-4 `66b8d07`: the bridge's dispatch loop answered `str(exc) or
  exc.__class__.__name__` — the class name only when the message was
  empty, so different exception types with the same message answered
  identically; mutation testing found this survives the whole suite. New
  `_error_text(exc)` prefixes the class name whenever there is a message
  (checked against every existing substring-matching caller first). The
  same round noted the bridge's stderr (where the full traceback still
  goes, by design) has no `:stderr` pipe of its own in `emacs-anki.el`'s
  `make-process` call, out of scope here (owned by concurrent work);
  confirmed on inspection and against a live bridge that this is cosmetic
  only — `emacs-anki--process-filter` already catches each non-JSON line
  per-line, so a traceback interleaved into the buffer does not corrupt
  the protocol or any adjacent reply. Documented in the design doc rather
  than fixed.
  MINOR-5 `de0ea0a`: four more round-3 mutation-testing survivors, all
  pure test-coverage gaps (behavior already correct) — the idle timer
  closing synchronously past the cap, the `(min idle-seconds remaining)`
  delay clamp, `--find-header-end` resuming from its cached position
  rather than rescanning, and `--normalize-note-fields` dropping an
  unmatched field name. Each new test verified against its mutation by
  hand (applied, confirmed FAILED, reverted, confirmed PASSED).
  MINOR-6 (remaining part) `8c4c3cb`: `addNotes`'s `notes` param had no
  type check at all (unlike `cardsInfo`/`multi`) — a string value
  iterated as character codes; now refused outright. Corrected
  `--note-payload`'s stale docstring, which still credited
  `notes_create_batch`'s `continueOnError` rather than `--add-notes`'s own
  per-note `condition-case` (moved off `notes_create_batch` entirely by
  round 2's MAJOR-2).
  Verification: full connect ERT (95/95, connect-test.el +
  connect-security-test.el) after every commit; full bridge unittest suite
  126/126 under both `en_US.UTF-8` and `ja_JP.UTF-8`; byte-compile clean,
  warnings as errors; reviewer's `probe_r6.py` (race, fanout) and
  `probe.py multi` re-run against a real bridge subprocess through this
  worktree's own `refs/anki-linux`, all clean; `memrecv_header_only`-style
  reproduction of MINOR-3 confirmed RSS-flat refusal.
- ✅ **CONNECT-YOMITAN-1-REMEDIATION-4** Round 4 review (2026-09-16) REQUEST
  CHANGES, all findings fixed via TDD, one commit per finding, on top of the
  state above. `docs/specs/2026-09-15-connect-yomitan-design.md` has a full
  "Round 4 remediation" section (and corrects round 3's stale "stderr
  merging is cosmetic" conclusion); `docs/requirements/2026-09-15-connect-
  yomitan.allium` has a matching addendum. `lisp/emacs-anki.el` was out of
  scope (owned by concurrent work); every fix holds regardless of that
  file's own behavior — see the design doc for the one place
  (CRITICAL-1) where a complete fix would also touch it, and what is
  deferred there for whoever next touches `emacs-anki-start`.
  CRITICAL-1 `5f6c6a9`: round 3's MINOR-4 concluded stderr merging into
  the bridge's response stream (no `:stderr` in `emacs-anki.el`'s
  `make-process`) was cosmetic, since `emacs-anki--process-filter` catches
  every non-JSON line. Wrong for a caller-controlled value: `modelName`
  reaching `note_type_fields`'s `f"Note type not found: {name}"` verbatim
  lets a caller embed a newline plus hand-built
  `{"id":N,"ok":true,"result":"FORGED"}` text, which *does* parse, forging
  a reply to whatever other request is waiting on id N. Reviewer's
  `inj3.el`: 40/40 forged. Fixed from the bridge side alone (out-of-scope
  `emacs-anki.el`): `_install_stdout_guard` duplicates fd 1 before
  anything else runs, then redirects fd 1 — and fd 2 only when found to
  already alias it (`_fds_share_the_same_pipe`) — to `os.devnull`; only
  the preserved duplicate, written by `_json_response`, still reaches the
  caller. A caller keeping stderr genuinely separate (this suite's own
  `capture_output=True` spawn) is untouched. Confirmed against `inj3.el`
  again: 0/40 forged.
  MAJOR-1 `447586b`: `multi[1000 x cardsInfo(30 ids)]` — within the
  existing action-count cap, no cap at all on `cardsInfo`'s own `cards` —
  made 30,000 `browser_card` calls in one request: reviewer's `queue.py`
  measured 65.9s to answer, a second concurrent request waiting 74.8s
  behind it. New `emacs-anki-connect-cards-info-max-ids` (200) bounds one
  `cardsInfo` call directly; new `emacs-anki-connect-multi-max-elements`
  (2000) bounds `multi`'s own actions' total cost
  (`emacs-anki-connect--action-element-cost`, computed without running
  them) — neither alone stops the reproduction, both are needed. Sized
  against reviewer's own `sim.js` (real Yomitan usage: a handful of ids
  per `cardsInfo`, two actions per `multi`). Confirmed against `queue.py`:
  the same request now refused in 0.0s.
  MINOR-1 `6ea0450`: a queued request's PROC dying before its turn was
  already skipped by `--serve-one` (round 3), but its body — up to
  `emacs-anki-connect-max-request-bytes` — stayed queued until then.
  Reviewer's `queue.py`: 20 abandoned 30 MiB bodies, RSS 804→2143 MiB.
  `--sentinel` now also drops the dead PROC's own queue entry immediately.
  MINOR-2 `b04e491`: `--filter` called `--reset-idle-timer` before parsing
  headers, so the chunk completing them found `header-end` still unset —
  applying the shorter header-phase cap's stale remaining time instead of
  the body-phase cap the request had just earned. Reviewer's `edge.py`: 8s
  headers, body 3s later, closed with no reply (well inside the 180s body
  cap). New `--ensure-header-parsed` extracted and called before
  `--reset-idle-timer`. Confirmed against `edge.py`: same case now 200 OK.
  MINOR-3 `eb3621c`: `--enqueue-or-serve`'s idle branch did `(setq queue
  (list new))`, overwriting rather than appending — harmless while the
  queue is always empty when idle, but a non-local exit out of
  `--drain-queue` can leave it non-empty with `--serving` already reset,
  and the next request would then drop everything queued. Both branches
  now `nconc`. Reviewer's own mutation script found four further gaps with
  no test catching their removal (queue cap, `serve-one`'s
  `process-live-p` skip, FIFO-vs-LIFO order, `stop`'s queue/flag reset);
  four new tests close them, each verified against its mutation by hand.
  MINOR-4 `201951a`: `cardsInfo`'s `cards` check, `(and (listp cards) (not
  (stringp cards)))`, also accepted a JSON object (an alist is `listp`
  too) — the same bug class round 3's MINOR-6 already fixed for
  `multi`/`addNotes`. Now only `nil` or `vectorp`, matching them exactly,
  plus a per-element `integerp` check (mirrors `multi`'s per-element
  `consp`) refusing a nested array/object/`null` element in this module's
  own wording. Confirmed against reviewer's `edge.py` probe: every
  malformed shape now refused by name.
  Verification: full ERT suite (all `test/*-test.el`, not just connect)
  1246/1246, 0 unexpected, 11 expected skips (AnkiWeb sync-live, no
  credentials used); bridge unittest 128/128 under both `en_US.utf8` and
  `ja_JP.utf8`; byte-compile clean, warnings as errors; this project's
  adaptation of reviewer's mutation script — every mutation (round 3's and
  round 4's) killed, against this worktree; reviewer's `inj3.el`, `inj.el`,
  `inj2.el`, `queue.py`, `edge.py` all re-run against a real
  `emacs-anki-connect` + bridge chain through this worktree's own
  `refs/anki-linux`; `yomi/sim.js` (via `bun`) re-run against the same
  chain, real usage unaffected by the new bounds. Not merged — reported
  back for review.
- ✅ **IO-OCR-1** Review (2026-09-15) REQUEST CHANGES: IOE draws the recognized
  word on its own mask (answer shown), JPEG size misread as 1x1 in a terminal
  (every mask zero-size), merge ignores distance, overlaps dropped instead of
  merged, overwrite confirmed before OCR, pipeline wiring untested. Fixed in
  `5c5ba8a` (merged `98117d6`): OCR text to `:ocr-text`, labels escaped, JPEG
  SOF size, distance-bounded merge, overlap union, OCR before confirm; 27
  mutations caught. Round three REQUEST CHANGES (BMP size read as its
  resolution, unguarded nil size in export, psm-12 merge never fired, padded
  overlap joined table cells, JPEG fill bytes). Fixed in `2535b54`, `969ba5d`,
  `cfa4936`, `d7a58a1`, `3d1e6e5`, `1a33a27`; real tesseract on round three's
  wrapped-label and table fixtures. Awaiting round four.
  Local tesseract bbox masking implemented; **not done**
  until reviewed. `lisp/emacs-anki-io-ocr.el`: tsv parse, confidence/height/
  leader-line filters, page/block/par/line grouping, continuation-line
  merge, margin, overlap merge, zero-area drop, `:type rect` mask emission
  — pure end to end except `--tesseract-available-p`/`--run`.
  `emacs-anki-io-ocr-fill-masks` runs OCR before deciding whether to
  write, confirming before it replaces existing masks only when OCR itself
  found something, needing no graphical frame. Design:
  `docs/specs/2026-09-15-io-ocr-masking-design.md` · Allium:
  `docs/requirements/2026-09-15-io-ocr-masking.allium` · Plan:
  `docs/plans/2026-09-15-io-ocr-masking-plan.md`. Merged `3bbd462`.

  **R2 review round (2026-09-15):** an independent review reproduced two
  CRITICAL and four MAJOR defects in the merged implementation via ERT
  fixture reproductions and mutation testing (scripts under
  `/tmp/.../scratchpad/ocr-review/`, not committed). Fixed, TDD (RED
  confirmed against the reproduction before each fix, then GREEN):
  - **C1** OCR text was written to `:label`, which
    `emacs-anki-io--mask-to-svg-element-with-label` draws as visible
    `<text>` on top of the mask in IOE's Question/Original SVGs — printing
    the answer on the occlusion meant to hide it; unescaped, it could also
    break the SVG's XML (`R&D`, `<T>`). Fixed: OCR text now goes to
    `:ocr-text`, a key nothing renders; `:label` (the user-facing field,
    unaffected otherwise) is now XML-escaped.
  - **C2** Terminal image-size detection read a JPEG's dimensions from the
    first `NxN`-shaped substring in `file -b`'s text output, which is
    typically a JFIF/EXIF density (e.g. "1x1") printed ahead of the real
    size — clamping every OCR mask to nothing while still reporting
    success; the `(800 . 600)` last-resort guess had the same clamp risk
    for a genuinely undetected size. Fixed: JPEG size now comes from its
    own SOF0/SOF2 marker, read directly; `emacs-anki-io--image-dimensions`
    returns nil (no clamp) rather than a guess when detection fails; a box
    that still ends up zero-area is dropped with a warning instead of kept
    silently.
  - **M1** A continuation-line merge required only that the next line's
    text start with a lowercase letter/`(`/`-`, with no distance check —
    a distant, unrelated lowercase-led label could merge into whatever box
    was kept most recently. Fixed: merging now also requires the same
    tesseract block, a vertical gap within
    `emacs-anki-io-ocr-merge-max-gap-ratio` (default 1.5) times the
    previous box's height, and a horizontal-span overlap.
  - **M2** An overlapping later box was dropped outright, which could
    leave its own word unmasked when two labels' margin-padded boxes
    touched. Fixed: overlapping boxes are now unioned instead of dropped.
  - **M3** The overwrite confirmation ran before OCR, based only on
    whether masks already existed — a zero-result run still replaced a
    real block with an empty one. Fixed: OCR runs first; a zero-result run
    leaves the existing block untouched and unasked-about; the
    confirmation, when it does fire, names how many OCR actually found.
  - **M4** Several of the above had no test that would have caught a
    mutation removing them (verified with an adapted mutation-testing
    script against the fixed code, kept under scratchpad, not committed):
    level-of-row check, image-size forwarding into the pipeline,
    `merge-multiline` customization being honored, the shared block-
    replace helper's `delete-region` (both its callers), and touching-
    edge boundary handling in the overlap check. Tests were added for
    each; all mutations attempted against the fixed code were caught.
  - Also fixed (MINOR, from the same review): tesseract's stderr is now
    captured to its own temp file instead of being mixed into the tsv
    stdout buffer, and a nonzero exit is a named `user-error` summarizing
    it; `ANKI_IO_IMAGE` is refused by name before OCR runs if it is not a
    recognized image extension; an existing `#+begin_io_masks` block that
    cannot be parsed now signals a clear, distinct `user-error` instead of
    a raw reader error or the unrelated "no block" message; `page_num` is
    now part of the line-grouping key, so two pages' identically-numbered
    blocks/pars/lines cannot be unioned together; `emacs-anki-io--replace-
    masks-block`, extracted from duplicated code in
    `emacs-anki-io-ocr-fill-masks` and `emacs-anki-image-occlusion-edit`,
    is now the one place that block-replacement happens.
    `emacs-anki-io-ocr--boxes-overlap-p`'s docstring is corrected: a
    zero-width/zero-height box positioned inside another box does
    register as overlapping it (none of the four disjoint-edge conditions
    become true for it), which is why `--drop-zero-area` is its own
    separate step rather than something the overlap check is relied on
    for. Documented, not changed: `emacs-anki-io-ocr--run` is synchronous
    (measured 1.82s against a 6000x6000 fixture); `emacs-anki-io-ocr-psm`
    defaults to 12 ("sparse text with OSD"), which needs
    `osd.traineddata` installed alongside the language pack or tesseract
    itself fails; `EMACS_ANKI_REQUIRE_TESSERACT` follows the same
    `getenv`-truthiness convention as `EMACS_ANKI_REQUIRE_INTEROP`
    elsewhere, so `=0` still counts as "required," not "off."

  Verification after the fixes: full suite 984 tests, 971 as expected, 0
  unexpected, 13 skipped (interop/live-sync only, unrelated to this file)
  — same shape as the pre-fix baseline (955/942/0/13) plus this round's 29
  new/strengthened `emacs-anki-io-ocr-test-*` cases. Byte-compile with
  warnings as errors: `lisp/emacs-anki-io-ocr.el` clean; `lisp/emacs-anki-
  image-occlusion.el` has two pre-existing warnings, both in functions
  this round did not touch (`emacs-anki-io--generate-builtin-cloze`,
  `emacs-anki-io--mask-fill-for`), confirmed present in the pre-fix
  baseline too, so not a regression from this round. The real-tesseract
  test still runs (not skipped) and passes under
  `EMACS_ANKI_REQUIRE_TESSERACT=1`. Known gaps, unchanged from before this
  round: only `eng` installed here, so no language beyond it is recognized
  regardless of configuration; rotated/vertical text undetected
  (tesseract's tsv is axis-aligned only); the `ocr+llm`/`llm` strategies
  from the ADR remain designed but not built; `--run` stays synchronous
  (documented above, not fixed).

**Concurrency hazard, recorded because it cost real work:** four agents
committing in one worktree reverted each other twice — each built its commit
from a tree read before the other's landed. Nothing was lost (files stayed on
disk, and the agents restored each other), but the fix is that concurrent
agents must commit with a pathspec (`git commit -- <paths>`) rather than
`git add` plus `git commit`, or use a private `GIT_INDEX_FILE`.

## Next slice: Making a note and removing one (2026-09-14)

> Design: `docs/specs/2026-09-14-note-creation-design.md` ·
> Allium: `docs/requirements/2026-09-14-note-creation.allium` ·
> Measurement: `docs/research/2026-09-14-creating-and-deleting-notes.md`

- ✅ **NOTE-CREATE-1-MEASURE** Anki's add and remove paths measured
  and recorded, including the two findings that shape the design: a note that
  earns no card is still given card 0, and `due` is a position taken from the
  collection once per note rather than once per card.
- ✅ **NOTE-CREATE-1-IMPLEMENT** `note_create` and `notes_delete` served by the
  pure Emacs backend (`d397bf2` guid, `5d3ba82` create/delete, `e6789c7`
  handlers, `0645d63` interop). Deck by name created with its parents in the
  row shape Anki 26.08.1 writes (measured and recorded); card 0 for a note
  earning none; one position per note; graves at usn -1. Anki's check finds
  nothing to repair; 5 unit and 4 interop mutations caught. Batches followed
  in `d0c38d8`. Folded into NOTE-EDIT-1 round five and carried through to
  that entry's final approval (round nine, `5197103`).
- ✅ **NATIVE-NOTE-TYPE-ENSURE** `note_type_ensure` served by the pure Emacs
  backend, and `noteTypeSpec` on `note_create`: `7b68e07` template parser and
  `req` (35 recorded cases), `826ef63`/`04b4cc7` create and text/css update
  without a schema change, `5ccccf5` handler, `7b0ac10` interop (Anki reads
  the note types, repairs nothing, regenerates no card; scm unchanged; 2
  mutations), `553162d` live sync (another client downloads the note type).
  The live test found `c7da4ad`: applyChanges could not send JSON null, so a
  note type made here -- or a changed deck Anki wrote -- failed to sync.
  Review round 2 (this pass), source-read against refs/anki-linux
  (Anki 26.08.1) rslib and scripts/emacs_anki_bridge.py, TDD per finding:
  `a72897a` Unicode-aware handle trimming and `is_cloze_conditional`'s
  u32 parse (template.rs `classify_handle`); `9e43e91` the cloze filter is
  required on the first card only (`ensure_cloze_if_cloze_notetype`);
  `e02a9a2` ported `NoteField::fix_name`/`CardTemplate::fix_name` instead of
  one shared trim, plus the bridge's `model_type` key and Python-falsy
  `type: 0` handling; `5fde20c` the schema-refusal message names a kind
  change only when it actually changed, plus mutation-testing-survivor
  coverage (kind change refused, afmt updates, invalid update writes
  nothing, `{{Card}}` duplicate-front exception, `col.mod` touched, default
  css/sortf/originalStockKind/id-range locked to measured values);
  `69db12c` a case-only spec match renames the stored note type (measured:
  neither `col.scm` nor `curModel` moves); `e1e7794` documented and locked
  in `note_create`'s implicit-creation css diverging from the bridge's own
  `updateCss:false` quirk; `e27e3ff` `updateTemplates`/`updateCss` read
  `:json-false` as false, not as a truthy keyword symbol; `c93855b` an
  exact-duplicate field name is dropped, not `+`-suffixed, matching the
  bridge's own set-based pre-filter.
  Gate: 1059 tests, 2 unexpected (`emacs-anki-io-ocr-test-real-tesseract-*`,
  pre-existing and unrelated -- no `tesseract` binary in this environment),
  0 skipped; interop (`EMACS_ANKI_REQUIRE_INTEROP=1`) 4/4 green; byte-compile
  clean with warnings as errors.
  Review round 3 (this pass), TDD per finding, each measured by calling the
  bridge's own `note_type_ensure`/`note_create` methods directly (not
  `update_dict`, which `_models_commit_note_type` never calls):
  `5d5f510` MAJOR-1, `curModel` moves on any written update (rename,
  template text or css alone), not only on create -- the round-2 note
  claiming it "only moves on create" was measured against the wrong
  bridge method; `21fe848` MAJOR-2, `--fix-notetype-name` trims whitespace
  the bridge's own way before lookup (refuses whitespace-only, reuses a
  padded match instead of duplicating), and `--parse-spec` dedupes fields
  on their raw name before Anki's own fixup runs, not after, fixing a
  `Front`/`Front:` and NFD/NFC collapse regression from `c93855b`;
  `c9dd7db` MINOR-1, a spec's repeated raw template name collapses to one
  card (gated by `updateTemplates`), not a distinct `+`-suffixed one;
  `38c1014` MINOR-2/3 documented as measured, accepted divergences (full
  Unicode case folding; the bridge's own quote/NFD name handling);
  `d17daf0` mutation-survivor test coverage (N04/N17/N05/N11/M32/M27/M41/
  M29), plus a pre-existing cross-test pollution bug found and fixed along
  the way (a shared spec constant mutated in place by an earlier test);
  `9ad3cef` M04/N15/N03 traced and recorded as equivalent mutants rather
  than guessed at; `40b9bce` a regression the MAJOR-2 fix introduced
  (a quote-only name silently became an empty stored name instead of
  being refused) caught by re-running the round-2 reviewer's own untried
  `scenarios.json` entries against the bridge, fixed, and two round-2
  measurements this pass's own new scenarios showed were wrong corrected
  (MINOR-3's "no duplicate either way" claim was only ever measured with
  padding; MINOR-2 also reaches `--unique`'s field folding).
  Gate: 1143 tests total across `test/*-test.el`, 0 unexpected, 0 skipped
  outside `emacs-anki-elisp-sync-live-test` (needs live sync credentials);
  interop (`EMACS_ANKI_REQUIRE_INTEROP=1`) green for notetype/template/
  study-api/interop/note/db; byte-compile clean with warnings as errors.
  All 81 of the round-2 reviewer's `scenarios.json` entries (53 previously
  recorded in `cmp_all.txt`, 28 unrecorded) re-run against the bridge and
  native directly; remaining diffs are the schema-change-refusal design
  boundary (already documented, out of scope), a `note_create`-shaped
  response probed by a `note_type_ensure`-shaped extractor in the
  comparison harness itself (pre-existing, not a product behavior), the
  already-tested note-type-rollback-on-refused-note strength, and the
  MINOR-2/3 divergences above.
  Review round 3 remediation (this pass), TDD per finding, each measured
  by calling the bridge's own `note_type_ensure`/`note_create` methods
  directly: `7646dc1` MAJOR-A, the update path judged a schema change by
  the spec's *fixed* field/template name against the existing note type's
  stored name instead of the bridge's own *raw*, only-`.strip()'d basis --
  a spec field `Front:' or template `"Card 1"' fixes to an existing name
  and was wrongly matched instead of refused; `--parse-spec' now carries
  each field's and template's raw name alongside its fixed one, and
  `--update' judges "missing" by the raw name; `790ad11` MAJOR-B (a
  pre-existing defect), `note_create`'s handler only read
  `noteTypeSpec'/`notetypeSpec', missing the bridge's own `spec' and
  `note_type_spec' keys, and its implicit-name fallback used the spec's
  raw name instead of the fixed name `note_type_ensure' actually stores it
  under; fixed by reading all four spec keys and a new
  `emacs-anki-elisp-notetype-name' (a pure wrapper on
  `--fix-notetype-name') for the fallback; `2fb5eea` MINOR-1, every
  bridge-`.strip()'-emulating trim used Rust's narrower whitespace set
  instead of Python's, which also treats U+001C-001F as whitespace --
  measured directly (`str(chr(0x1f)).isspace()' true in Python, Rust's
  `char::is_whitespace' false); fixed with a new
  `emacs-anki-elisp-notetype--python-whitespace'/`--python-trim' used at
  all five raw-trim call sites; `7320686` MINOR-2, the note type's own
  name resolution used plain Lisp `or', which treats an explicit `name:
  ""' as truthy and so never fell back to `noteType'/`notetype', unlike
  the bridge's own Python `or'; fixed via the existing `--py-or';
  `e7ae581` MINOR-3, three unvalidated input shapes: a `fields' value that
  is a JSON string exploded into one field per character code via
  `append'; a falsy fields-list item (`0', `false', `null') kept as a
  field literally named for that value instead of dropped like the
  bridge's own `or'; a `templates' row that is not an object at all
  crashed `alist-get' instead of being skipped like the bridge's own
  `isinstance' guard; `b9c161b` MINOR-4, documented (no code change) that
  the bridge's session-level cache can answer a stale, memoized result for
  a spec byte-identical to an earlier call, where this backend always
  re-consults the stored row and genuinely re-applies; `b80227c` MINOR-5,
  added the missing R10/R11/R13 mutant-killing test (a raw template name
  padded with U+001F, reached through MAJOR-A's raw-name comparison in the
  update path) and documented why the pre-existing
  `field-name-trims-unicode-whitespace' test cannot kill these; `707ce51`
  MINOR-6, strengthened `curModel' coverage: the existing case-only-rename
  test only ever created the one note type it renamed, so `curModel'
  already pointed at it before the rename and proved nothing about
  whether the rename moved it; added a test with a second, different
  current note type, and a `note_create'-path curModel test; `fffa933`
  MINOR-7, untangled a self-contradictory sentence in the design doc about
  `col.scm'/`curModel' on a case-only rename.
  Gate: 1193 tests total across `test/*-test.el`, 0 unexpected, 0 skipped
  outside `emacs-anki-elisp-sync-live-test` (needs live sync credentials);
  interop (`EMACS_ANKI_REQUIRE_INTEROP=1`) green for
  notetype/template/study-api/interop/note/db; byte-compile clean with
  warnings as errors on both touched files (five unrelated, pre-existing
  files elsewhere in `lisp/` still fail warnings-as-errors, untouched by
  this branch).  All 149 of the round-3 reviewer's `scenarios.json`
  entries re-run against the bridge and native directly (a stale symlink
  and a fresh comparison harness sync were needed first): 46 diverge, all
  accounted for -- 8 are this pass's own new schema-change refusals, 9 are
  the quote/NFD-name divergence, 3 the Unicode case-fold divergence, 1 the
  session-cache divergence documented above, 5 the documented CSS
  divergence on implicit creation -- `note_create' calls the bridge's own
  `note_type_ensure' with `updateCss: false', so a brand-new note type
  still gets `models.new()''s bare default CSS from the bridge, never the
  spec's own `css'; this backend deliberately applies the spec's css even
  on creation (see `note-create-applies-spec-css-on-creation' in
  test/emacs-anki-elisp-study-api-test.el) -- corrected in round 4 from an
  earlier, wrong classification as a comparison-harness fixture mismatch;
  measured directly against real feature note-type specs
  (`realnc_io_ioe'/`realnc_ir_meta'/`realnc_lpcg'/`realnc_mchoice'/
  `realnc_palace' in the round-4 reviewer's own scenarios: every one of
  the 5 diverges on `css' alone, nothing else), 1 the already-tested
  note-type-rollback-on-refused-note strength, and 19 both backends
  refusing for the same underlying reason with different message text
  (already true before this pass).
  Mutation testing re-run: all of the round-3 reviewer's own mutants
  killed except three pre-existing, already-documented equivalent mutants
  (M04, N15, and M30, the last unrelated to this file) -- nine of the
  reviewer's mutants' exact target text no longer matched after this
  pass's refactor (`--parse-spec'/`--raw-templates' restructured to carry
  raw names, the trim swap); re-run with the mutation text updated to
  match the current source, all killed except N03, already documented as
  no longer observable through the public API (unrelated to this pass).
  Review round 4 remediation (this pass; review job
  ed237714-dc80-48ae-beaa-972f579419aa), TDD per finding, each measured
  by calling the bridge's own `note_type_ensure'/`note_create' methods
  directly: `ac797ba' MAJOR-1, `note_create''s implicit-notetype-name
  fallback read a spec's `name'/`noteType'/`notetype' with plain Lisp
  `or', refusing an explicit `name: ""'/`false'/`0' instead of falling
  through -- the bridge's own `note_type_ensure' resolves it with Python
  `or'; extracted the existing `--py-or'-based resolution (already
  correct in `--parse-spec') into the public
  `emacs-anki-elisp-notetype-name', now shared by both callers;
  `dd42715' MINOR-1, `type-raw' trimmed with Rust's narrower whitespace
  set instead of Python's, so `type: "cloze\x1f"' came out kind 0 instead
  of 1 on create, and falsely tripped the schema-change refusal on update
  to an already-cloze note type; `abd44f1' MINOR-2, a `templates' value
  that is a JSON object crashed `alist-get' with `wrong-type-argument
  listp' instead of being ignored like the bridge's own `isinstance(...,
  list)' guard (fixed with a `vectorp' check, not `listp', which a JSON
  object also satisfies), and a template row's `qfmt'/`afmt' read with
  plain Lisp `or' turned a falsy `0'/`false' into the literal string
  `"0"' instead of `""'; `e1997a7' MINOR-3, `note_type_ensure''s handler
  was missing the bridge's own snake_case `note_type_spec' key, and
  `note_create''s spec resolution crashed on a non-dict `spec' (`spec:
  "x"') instead of the bridge's graceful `None'; extracted
  `emacs-anki-elisp--note-type-spec-from-args', shared by both handlers,
  matching the bridge's own `_note_type_spec_from_args' except for one
  measured, unclosable gap -- `spec: {}' cannot be told apart from `spec'
  absent or `null' under this codebase's own `:object-type
  \='alist'/`:null-object nil' JSON convention, all three parsing to the
  same nil; `ac93679' MINOR-7a, `emacs-anki-elisp--json-bool' read only
  `nil'/`:false'/`:json-false' as falsy, so `updateTemplates: 0' applied
  an update the bridge's own `bool(0)' would have skipped -- judged
  trivially fixable and fixed rather than only documented; `f09db68'
  MINOR-7, `note_create''s `noteType' argument trimmed with Emacs's
  narrower default whitespace instead of the bridge's Python set, so a
  name padded with U+001C-U+001F was refused instead of matched -- also
  judged fixable (one call site) and fixed; `4adccc8'/`7b27a87' MINOR-6,
  mutation-survivor coverage for the round-4 reviewer's own W1 (U+001C
  dropped) and W3 (U+001D dropped, corrected in the second commit after
  re-running the reviewer's own mutation against a misread target
  character) -- B3 and B2 were already killed by this pass's own MAJOR-1
  and MINOR-3 tests, confirmed by applying each mutation directly;
  `446d5fb' MINOR-5, corrected handoff/SPEC-TASKS.md's round-3
  classification of 5 diverging scenarios from "comparison-harness
  fixture mismatch" to the documented CSS-on-implicit-creation divergence
  (measured directly against the reviewer's own `realnc_*' scenarios,
  real feature note-type specs: every one diverges on `css' alone);
  `c8d2118' MINOR-4, corrected the allium's claim that the bridge's
  `ensured.get("name")' fallback is "the fixed name" -- measured, it is
  only Python-`.strip()'d, not NFCed or quote-stripped, which is exactly
  why a quoted or NFD spec name succeeds here and fails on the bridge --
  and recorded three further round-4-measured, not-fixed gaps in the
  design doc: the `spec: {}' ambiguity above, a field *key* padded with
  Python whitespace not trimmed before matching (`--build-fields' reaches
  more call sites than the single-site `noteType' argument fix, deferred
  as a larger change), and a non-string `name' (`true', an object)
  storing differently on each side (nothing in this codebase sends one).
  Gate: 1244 tests total across `test/*-test.el', 0 unexpected, 11
  skipped, all `emacs-anki-elisp-sync-live-test' (needs live sync
  credentials, pre-existing); byte-compile clean with warnings as errors
  on all three touched files (the same five unrelated, pre-existing files
  elsewhere in `lisp/' from round 3 still fail warnings-as-errors,
  untouched by this branch).  All 149 of the round-4 reviewer's
  `scenarios.json' entries, all 54 `edge.json' entries and all 4
  `keys.json' entries re-run against the bridge and native directly (the
  reviewer's read-only harness copied, with `lisp'/`test'/`scripts'
  pointed at this worktree instead of its own frozen snapshot, so every
  comparison reflects this branch's actual code): the 149-entry set's 46
  diverging scenarios (review round 5's recount; 44 was a miscount) are
  the same list as before this
  pass (no regression, no new divergence); of the 54-entry edge set, 20
  still diverge (down from 27) -- the fixed scenarios
  (`e_nc_empty_name_fallback'/`e_nc_zero_name_fallback',
  `e_nc_notetype_arg_x1f', `e_nc_spec_nondict_then_nts',
  `e_templates_dict', `e_tmpl_qfmt_number',
  `e_type_x1f_cloze'/`e_type_x1f_cloze_existing', `e_updtmpl_zero') are
  gone from the list; the remainder are message-text-only refusals, the
  three round-4-documented gaps above, the pre-existing schema-refusal
  and case-fold/quote-NFD-name boundaries, and two (`e_nc_other_deck',
  `e_nc_existing_other_deck_rename') confirmed non-deterministic: rerun
  three times against this same, unchanged code, each flipped between
  reporting a `conf' (last-used-deck-per-notetype bookkeeping) diff and
  none, so it is comparison-harness ID-mapping noise, not a product
  behavior difference, and not something this pass introduced or could
  fix; all 4 `keys.json' entries now match exactly.  The round-4
  reviewer's own `mut4.py' mutation set (adapted to run against this
  worktree) re-run: A1, A2, W1, W2, W3, T1, T4, T5, S1, S2, S3, B1, B2,
  B3, D1 all killed; A3, T2, T3 survived (pre-existing, unrelated to any
  of this pass's findings, not chased); O1 and B4's exact target text no
  longer matches after this pass's refactors (the same class of drift
  round 3 saw from its own predecessor's mutants).
  Review pending.

## Slice: Three remaining addons from the original absorption list (2026-09-19)

Named in the original mission request alongside Enhanced Cloze (done,
`ABSORB-CLOZE-IN-CARD`) and AnkiConnect (done, `CONNECT-YOMITAN-1`), these
three were never registered as tasks at the time of the original mission
request. **All three are now closed (2026-10-12):**
- CONTROLLER-INTEGRATION-1 — gamepad-driven review actions
  (Contanki-shaped, Linux helper + Elisp adapter, 20/20 ERT GREEN).
- LEARN-TEXTS-1 — Learn-with-Texts methodology (LWT) end-to-end
  (TSV/EDICT dict, lookup at point, push to `LWT-Term` note type,
  status sync, session id, e2e smoke against the bundled Anki).
- MINDMAP-1 — Org-native mindmap view over the collection
  (read-only, notes-only, terminal-first; 8 RED-first tests, 62/62
  verify gate GREEN).

The full brainstorm → Allium → plan → TDD → verify evidence for each
lives in the three ✅ entries below. No new code is pending in this
section.

- ✅ **CONTROLLER-INTEGRATION-1** Let a game controller/gamepad drive
  review actions (answer grades, show-answer, deck browser navigation)
  without keyboard or mouse. Reference addon identified and confirmed by
  fetching its AnkiWeb page: **Contanki — Controller Support for Anki**
  (`https://ankiweb.net/shared/info/1898790263`,
  `github.com/roxgib/anki-contanki`) — maps buttons to Anki actions with
  separate, reassignable bindings per context (reviewer, deck browser,
  global), popular for hands-free/no-mouse review. This repo already
  targets both a Python-bridge backend and a pure-Elisp backend with a
  terminal-first UX (`AGENTS.md`). **User direction (2026-10-11)**:
  prefer an **external helper process** that reads the OS-level input
  layer (Xbox/general gamepads) and feeds events into Emacs, since
  Emacs itself has no native gamepad reader in a terminal session and
  Anki's reference path is built on top of Python's `inputs`/SDL/WGI
  bindings, which we cannot use from pure Elisp. Concretely the
  helper would read `/dev/input/js*` (Linux) or `pygame.joystick`/
  `SDL_GameController` (cross-platform) and emit either lines to a
  subprocess filter or a small JSON stream that Emacs parses, then the
  Elisp layer maps the events to the same action vocabulary Contanki
  exposes (grade again/hard/good/easy, show answer, undo, deck browser
  up/down/select). Whether the helper ships as a small Python script
  under `scripts/` (consistent with the `anki-native` bridge) or a
  standalone binary the user installs, and whether the binding to
  Emacs is `make-process` + filter or a UNIX-domain socket, is the
  design-phase question. **Design + Allium shipped** in commit
  `4eadfb1` (`docs/specs/2026-10-12-controller-integration-design.md`
  + `docs/requirements/2026-10-12-controller-integration.allium`),
  IPC chosen by user as **subprocess filter** (recorded
  `decisions/emacs-anki-483b2109/...-8d2fecb9a68a20c0.org`),
  reference Contanki captured to wiki
  (`captures/urls/20261012T110849--contanki...org`),
  helper platform = Linux only for v1, stdlib-only Python, AGPL-3.0.
  **Plan shipped** at
  `docs/plans/2026-10-12-controller-integration-plan.md`:
  6 tasks (helper, parser, resolver, mode + filter, verify, README),
  9 unit tests, 2-atomic-commit (feat + docs). **Implementation
  shipped in commit `61731da` (helper) + `f96461c` (adapter + 20
  ERT tests) + this commit (verify + README gamepad section + SPEC-
  TASKS close-out)**: byte-compile clean (warnings-as-errors), 20/20
  ERT GREEN (9 parser + 5 resolver + 6 mode), helper smoke OK
  (`STATUS unavailable` on this build host), gate script at
  `scripts/verify-controller-helper.sh`. CONTROLLER-INTEGRATION-1
  closed: 2026-10-12.
- ✅ **LEARN-TEXTS-1** The original mission's "Learn Texts with Anki"
  label and the addon URL `907186589` (Yomisama) **disagreed**, and
  the user clarified on 2026-10-11 that the **label is ground
  truth**: LEARN-TEXTS-1 absorbs the **Learn-with-Texts (LWT)**
  methodology, not Yomisama. LWT is the in-Emacs equivalent of the
  already-shipped `CONNECT-YOMITAN-1`: read a foreign-language
  text, click an unknown word to look it up, mark a learning
  status, and push the term to the Anki collection as a
  `LWT-Term` note. Sister to the existing IR family
  (`lisp/emacs-anki-ir*.el`, completed under ABSORB-9): in the
  SuperMemo model, IR **prioritizes** documents and LWT
  **processes** them -- the two halves round-trip via
  `emacs-anki-ir-register-term`, which is a no-op stub in v1
  (IR-side queueing is a follow-up task, signature fixed here so
  LWT does not change). PAW (`chenyanming/paw`) is the closest
  in-Emacs prior art but is explicitly **excluded** as anything
  more than a concept reference: PAW's SQLite storage means no
  cross-device sync, which the Anki collection already provides;
  the implementation is built ground-up in `lisp/emacs-anki-lwt.el`
  and `lisp/emacs-anki-lwt-dict.el`, not on top of PAW or its
  store. Confirmed safe defaults (2026-10-11, do not silently
  override): storage in the Anki collection via `LWT-Term` note
  type with fields `Word`, `Reading`, `Translation`, `Context`,
  `Status` (1-5), `Session`; `Status` field is the source of
  truth and `LWT::status::N` tag is auto-derived by
  `emacs-anki-lwt-status-update`; dictionary backend is pluggable
  with `edict` (JMDict) and `tsv` shipped in v1, user supplies
  the file via `emacs-anki-lwt-dict-source`; no network calls
  in v1. Reference: `refs/emacs-lwot/` (32 modules, 38 ERT
  tests, all phases implemented in Doom Emacs) — same author's
  complete LWT implementation with a different storage
  architecture (org-mode SoT + SQLite cache + Anki push); it
  is a **study target** for v1, not a competing implementation
  or dependency. The design spec carries a `## Reference
  implementation: refs/emacs-lwot/` section that names the
  features LWOT has and v1 defers. **Progress (2026-10-11 → 2026-10-12)**:
  brainstorming + design + Allium + plan complete. Tasks 1-5
  shipped: TSV dict reader (3ac2e27), EDICT backend (358bd6a),
  pluggable dispatch + counter in `:around` (8c9f35d), IR hook
  stub `emacs-anki-ir-register-term` (ea93592), reader
  (`*LWT-Lookup*` mode + lookup-at-point, region priority,
  n/p/TAB navigation, inert push bindings for v1) (988eec0).
  Task 6 shipped: push to Anki via P and 1..5 keys
  (`3046a8c`) — the inert `ignore` bindings are replaced with
  `emacs-anki-lwt-push-term` and `emacs-anki-lwt-mark-status-N`
  (N ∈ {1..5}); all six commands share
  `emacs-anki-lwt--do-push` which calls `note_type_ensure`
  (first-use only, gated by
  `emacs-anki-lwt--notetype-registered`) and `note_create`
  directly via `emacs-anki--rpc`, then
  `emacs-anki-lwt-status-update` and
  `emacs-anki-ir-register-term`. The push path renders a
  `card #N created` line in the lookup buffer and is inert in
  the `no entry for SURFACE' state.
  Task 7 shipped: status sync (field + tag in one call)
  (`e0edeae`) — the stub `emacs-anki-lwt-status-update` is
  replaced with the real convergence impl. The new impl
  validates STATUS in 1..5 (the Allium `status-in-range`
  rule, `wrong-type-argument` signalled BEFORE any RPC),
  reads the note's current `Status` field and tags via
  `notes_info` (one round-trip), and converges the field
  and the `LWT::status::N` tag in a single Lisp call. The
  field write is conditional (no `note_update` when the
  field is already correct, keeps csum/mtime low) and the
  tag write is conditional (one `note_tags_remove` per
  stale `LWT::status::*` tag, one `note_tags_add` for the
  new tag, both no-ops when already correct). No
  half-state is observable between the field write and
  the tag writes (the Allium `status-update` rule).
  Task 8 shipped: reader region and minibuffer entry
  points (`9a3f1a4`) — adds
  `emacs-anki-lwt-lookup-region' and
  `emacs-anki-lwt-lookup-minibuffer' as alternative
  entry points to `emacs-anki-lwt-lookup-at-point'.
  The region function requires an active region
  (signals `user-error' when none, or when the region
  is empty/whitespace-only) and the minibuffer function
  reads a surface from the prompt (also signals
  `user-error' on empty input).  When the lookup is
  opened from a region, the renderer inserts a
  `Context hint: REGION' line between the header and
  the entries, sourced from the raw region text (the
  surface itself is the trimmed text, so a deliberate
  selection with surrounding whitespace is visible in
  the hint but does not pollute the lookup key).
  Both new entry points share the lookup buffer
  renderer with `emacs-anki-lwt-lookup-at-point', so
  the existing navigation (n/p/TAB) and push (P, 1..5)
  bindings work identically.  The dict fixture gains
  `machine' and `Schadenfreude' so the new tests have
  surfaces (the installer REPLACES the hash, so one
  call carries every entry the suite needs).
  Task 9 shipped: minor mode and session id (`2798e26`)
  — adds `emacs-anki-lwt-mode', a per-buffer minor mode
  built with `define-minor-mode' (`:global nil' is the
  default, so the mode stays buffer-local — enabling it
  in one source buffer does NOT enable it in another).
  The mode binds `C-c . l' to
  `emacs-anki-lwt-lookup-at-point' via
  `emacs-anki-lwt-mode-map'; the region and minibuffer
  entry points are reached via M-x so the prefix stays
  short and discoverable.  The mode's `define-minor-mode'
  body is empty — the keymap alone is the v1 contract
  (no lighter, no message, no hooks).  Also adds
  `emacs-anki-lwt-session-id', which returns
  `<source>@<timestamp>' where SOURCE is the basename
  of `buffer-file-name' (or `buffer-name' as a fallback
  for buffers without a file, e.g. `*scratch*') and
  TIMESTAMP is `format-time-string "%Y%m%d%H%M%S"'
  (no sub-second field, so two calls in the same
  second return equal ids — a session is stable during
  rapid lookups).  Wiring the id into the push path
  is recorded as follow-up (c) below.
  v1 has the round-trip seam: LWT can call
  `emacs-anki-ir-register-term` today; the IR-side
  priority-queue insert is a follow-up task. The underlying
  `emacs-anki-lwt-dict-lookup` returns a list of entry alists
  so the renderer iterates every sense of a surface (registry
  split: `emacs-anki-lwt-dict-{load,lookup}--{parse-fn,raw}`).
  Verification scripts `scripts/verify-lwt-task-{1..9}.sh`
  cover all shipped tasks; the latest
  `scripts/verify-lwt-task-9.sh` byte-compiles 6 files
  (warnings as errors) and runs 11 dict + 20 lwt = 31/31
  GREEN.
  Task 10 shipped: docs + e2e smoke (`5322a2d`) — the
  README "Learning with Texts (LWT)" section is in place
  under "Anki modes", this SPEC-TASKS entry is the close-out
  paragraph, and the new `test/emacs-anki-lwt-e2e-test.el`
  opens a real Anki collection via the pure-Elisp backend,
  drives the LWT push + status-update path end-to-end, and
  reads the result back through the bundled Anki Python
  (`refs/anki-linux/python/bin/python3`). The e2e test is
  skipped when the bundled Anki is not on disk (hermetic
  mode) and runs live whenever `refs/anki-linux/` is
  present (the current env has the bundle, so the regular
  `bash scripts/verify-lwt-task-10.sh` run includes the
  live e2e step — 11 dict + 20 lwt + 72 elisp + 1 e2e =
  104/104 GREEN in `Ran 104 tests, 0 unexpected`). The
  bundled Anki gate also accepts `EMACS_ANKI_REQUIRE_INTEROP=1`
  as an explicit opt-in. The verification script now
  byte-compiles 8 files (warnings as errors) and runs the
  104-test suite. The e2e smoke caught three
  contract bugs the unit tests did not surface: (a) the
  push path's `note_type_ensure` spec was a plist with
  `:name`/`:fields` keys, but the contract is an alist
  with a `noteTypeSpec` key whose fields is a vector —
  the LWT module now uses the contract shape; (b)
  `note_create` refused to write without `deck` (the
  elisp backend does not resolve a default deck), so
  the push path now sends `deck: "LWT"` explicitly;
  (c) the elisp backend had no `note_tags_add` /
  `note_tags_remove` RPCs, so the status-update tag
  write failed in the e2e — the new
  `emacs-anki-elisp--note-tags-add` and
  `emacs-anki-elisp--note-tags-remove` implement them
  via read-modify-write over `emacs-anki-elisp-note-update`,
  with a failing test first (`emacs-anki-elisp-test-note-tags-add-and-remove-roundtrip`,
  72 in the elisp suite). The round-trip is now
  demonstrable: TSV dict → LWT lookup → push
  (note_type_ensure + note_create) → status-update
  (note_update + note_tags_add) → on-disk read-back
  via the bundled Anki Python, asserting
  `FIELDS == ['Word', 'Reading', 'Translation',
  'Context', 'Status', 'Session']`,
  `STATUS == '3'`, and `TAGS == ' LWT::status::3 '`.
  Deferred to follow-up tasks: richer card templates
  (audio, hint, context-aware cloze — the LWOT
  reference has all of these, v1 keeps the two-card
  Recognition + Recall template); the
  `docs/requirements/2026-10-11-lwt-learning-with-texts.allium`
  contract should mention the `LWT` deck default (the
  e2e exposed this as an implicit contract — the
  LWT module writes a card to deck `LWT` but the
  Allium file does not name the deck). **LEARN-TEXTS-1
  v1 closed: 2026-10-12.**
  Follow-up (a) shipped: `lwt-deck` contract rule
  (`971b568`) — the `LWT` deck default is now explicit
  in the Allium file (`default lwt-deck`); the push
  path's `deck: "LWT"` is the contract, no longer an
  implicit e2e discovery.
  Follow-up (b) shipped: Recognition + Recall cards
  (`4608f19` feat + `dc1623a` docs) — the LWT-Term
  note type now declares two card templates:
  `Recognition` (qfmt `{{Word}}`, afmt `{{Translation}}`)
  and `Recall` (qfmt `{{Translation}}`, afmt `{{Word}}`).
  One note exercises both directions of the term; the
  new unit test `test-push-term-registers-notetype-with-two-cards`
  asserts the second template (afmt `{{Word}}`) is in
  the `note_type_ensure` spec, and the Allium file
  gains `default lwt-cards` naming the two cards. The
  follow-up is bounded: it touches `lisp/emacs-anki-lwt.el`,
  `test/emacs-anki-lwt-test.el`, the Allium file, and
  the verify script header (105→106 tests). The
  e2e test does not need a new assertion because it
  does not assert a per-card count today (it asserts
  fields, status, and tags); the unit test is the
  authoritative gate for the second card. Audio,
  hint, and context-aware cloze remain deferred.
  Follow-up (c) shipped: session id plumbed end-to-end
  (`333af3d`) — the deferred item from Task 9's
  close-out. `emacs-anki-lwt--do-push` now reads a
  buffer-local `emacs-anki-lwt-lookup--source-buffer`
  (captured at lookup open time in
  `emacs-anki-lwt--show-lookup`) and computes the
  session id against that source context, with a
  fallback to the lookup buffer's own context for the
  edge case of a lookup opened with no current buffer.
  The `Session` field of every pushed `LWT-Term` note
  is now `<source-basename>@<YYYYMMDDHHMMSS>` (e.g.
  `file.txt@20261012154500`); the e2e test's
  read-back now asserts a non-empty `Session` value
  and confirms the round-trip is real. **LEARN-TEXTS-1
  follow-ups (a)(b)(c) closed: 2026-10-12.**
- ✅ **LEARN-TEXTS-1B** IR priority-queue insert: the v1 stub
  `emacs-anki-ir-register-term` (returned nil, left no
  trace) is replaced with a real in-memory FIFO priority
  queue. Sister to LEARN-TEXTS-1 — the LWT push path now
  lands on a real queue on the IR side, closing the
  round-trip seam recorded in Task 10's close-out
  paragraph. Design:
  `docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md`
  · Allium:
  `docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium`
  · Plan:
  `docs/plans/2026-10-12-learn-texts-1b-ir-priority-queue-plan.md`.
  Four atomic tasks: Task 1 `d4784b2` feat(ir) real
  priority-queue insert for `emacs-anki-ir-register-term`
  (new file `lisp/emacs-anki-ir-register.el` + new test
  file `test/emacs-anki-ir-register-test.el` with 8
  RED-first tests covering the Allium rules: success,
  newest-at-head, idempotent, evicts-oldest,
  rejects-non-positive, no-rpc, queue-readonly-copy,
  reset-clears; `emacs-anki-ir.el` keeps its pre-existing
  byte-compile warnings untouched — out of scope, the
  gate lives in the test suite); Task 2 `c323974`
  refactor(ir) wire the new module into the IR family
  (`(require 'emacs-anki-ir-register)` after the existing
  IR family requires in `lisp/emacs-anki-ir.el`, the
  5-line stub at the old line 1728-1733 deleted; the
  `(require 'cl-lib)` added inside the new module for
  the clean `cl-subseq` call at byte-compile time); Task
  3 `ec5544f` test(ir) replace the two stub-asserting
  tests (`emacs-anki-ir-test-register-term-is-defined`,
  `-is-a-no-op`) with one delegation test
  (`emacs-anki-ir-test-register-term-delegates`) that
  asserts the symbol is bound through the IR family
  require chain and the body has the new behavior
  (returns note-id, queue length is 1); Task 4 (this
  commit) verify script + SPEC-TASKS close-out. The
  verify script `scripts/verify-ir-register.sh` is
  modeled on `scripts/verify-controller-helper.sh` and
  is the single command that gates LEARN-TEXTS-1B
  end-to-end: byte-compile clean (warnings as errors)
  on the new module + its test file, plus five ERT
  suites run in batch. The full gate result is `60/60`
  (8 register + 18 IR regression + 22 LWT regression
  + 11 LWT dict regression + 1 LWT e2e regression),
  exit 0; the IR and LWT regressions are the
  load-bearing evidence that the wire-up did not break
  the IR family (the LWT side still resolves
  `emacs-anki-ir-register-term` from its call site at
  `lisp/emacs-anki-lwt.el:477` after the stub was
  deleted). The Allium file's rules all pass:
  register-term-success, register-term-newest-at-head,
  register-term-idempotent, register-term-evicts-oldest,
  register-term-rejects-non-positive, register-term-no-rpc,
  register-queue-readonly, register-queue-reset. Pure
  Emacs Lisp — no Python dependency, no bridge call, no
  Anki RPC; the queue is a `defvar` holding a list, head
  is the most-recent insert, FIFO-evicted at
  `emacs-anki-ir-register-max-queue` (default 100).
  LEARN-TEXTS-1B closed: 2026-10-12.
- ⏳ **LEARN-TEXTS-1C** — IR dashboard surfaces the register queue.
  **Deferred 2026-10-24 and split out as an LWT-family feature
  (user decision: LWT usability is currently very low).** The
  `Freshly registered: N (latest: <title>)` stats line was
  implemented and reviewed (a crash and weak tests were fixed),
  then reverted from the IR dashboard (`cf8d064` and the two
  reverts after it); the history keeps `cca1d47`, `0f6d478`,
  `407f7d7`. The only producer of
  `emacs-anki-ir-register--queue` is the LWT push path, and LWT
  notes live in deck `LWT` with no `Title` field while the
  dashboard loads deck `IR`, so the headline could never resolve
  (R1). Re-open only together with LWT, with display text stored
  next to the queued id (a LEARN-TEXTS-1B queue-shape change) or
  a count-only line. Design (see its Errata)
  `docs/specs/2026-10-12-learn-texts-1c-ir-dashboard-queue-design.md`
  · Allium `docs/requirements/2026-10-12-learn-texts-1c-ir-dashboard-queue.allium`
  · Plan `docs/plans/2026-10-12-learn-texts-1c-ir-dashboard-queue-plan.md`.
  Separate ticket: `emacs-anki-ir-register-term` skips eviction
  when the cap is 0 or less, contradicting its docstring
  (LEARN-TEXTS-1B bug).
- ✅ **MINDMAP-1** Org-native mindmap view over the Anki
  collection (read-only, notes-only, terminal-first). New
  sibling module `lisp/emacs-anki-mindmap.el` exposes
  `emacs-anki-mindmap-build-tree` (RPC `browser_search` → outline),
  `emacs-anki-mindmap-render-dot` (outline → Graphviz dot source),
  `emacs-anki-mindmap-render` (outline → SVG file or text buffer
  fallback), and `emacs-anki-mindmap-open` (interactive, `shr`
  for SVG, buffer for text). Four atomic tasks: Task 1 `941f819`
  feat(mindmap) -- new module + new test file
  `test/emacs-anki-mindmap-test.el` with 8 RED-first tests
  covering the Allium rules: build-tree three levels, title
  truncation at 60 chars + ellipsis, deck-filter narrows,
  render-dot shape (begins with `digraph`, contains `->` and
  a node declaration), render falls back to text tree when
  `dot` is missing (no XML in the buffer), render uses
  `dot` when on PATH (writes an SVG file with `<?xml` /
  `<svg`), open without `dot` opens the `*mindmap*` text
  buffer, and no-rpc-mutation + no-card-nodes (the
  combined hard guard); Task 2 `da05e95` refactor(mindmap) --
  `(require 'emacs-anki-mindmap)` added to the family
  require chain in `lisp/emacs-anki.el` and a new
  `test/emacs-anki-mindmap-family-test.el` asserts the
  public surface is bound through `emacs-anki`; Task 3
  `aebc62b` test(mindmap) -- new
  `test/emacs-anki-mindmap-delegation-test.el` pins the
  delegation contract (4 functions + 2 defcustoms) and
  exercises the `emacs-anki` require chain end-to-end; Task 4
  this commit -- `scripts/verify-mindmap.sh` is the single
  command that gates MINDMAP-1. Gate: byte-compile (warnings
  as errors) on the new module + 3 test files, plus 7 ERT
  suites (8 mindmap + 1 family + 1 delegation + 18 IR + 22
  LWT + 11 LWT dict + 1 LWT e2e = 62/62 GREEN, exit 0).
  Allium rules all pass: reads-only, terminal-first,
  notes-only, deck-filter-empty, title-truncation,
  grouping-default, dot-fallback, dot-emit, svg-when-dot,
  no-card-nodes, no-rpc-mutation, plus the 5 entity rules
  (build-tree on-call, render-dot on-call, render on-call,
  open on-call, deck-filter on-customize). Pure Emacs
  Lisp -- no Python dependency, no bridge call beyond the
  read-only `browser_search` RPC, no Anki mutating RPC,
  no new note type, no new card template; `dot` is
  optional and gated by `executable-find`. Design:
  `docs/specs/2026-10-12-mindmap-1-design.md` · Allium:
  `docs/requirements/2026-10-12-mindmap-1.allium` · Plan:
  `docs/plans/2026-10-12-mindmap-1-plan.md`. MINDMAP-1
  closed: 2026-10-12.

## Review: REVIEW-2026-10-25 (2026-10-25)

Three independent reviews of the absorbed features (pure Emacs backend and
sync; incremental reading, LWT and mindmap; card add-ons) ran against the state
before the fixes below. Seven fix workstreams followed, each merged on `main`.
Range: `git log --oneline 7058ff9..main`.

- ✅ **REVIEW-2026-10-25** Completion review **approved** (2026-10-25, review
  job `cfd9ae0e-9459-4f82-9fc5-46ab3af80a09`, persisted through
  `omnia_task_review`). Reviewer: an independent code-reviewer agent, round-8
  scoped re-review of `2e798a6..b3fd2af`: CEO, Engineering Manager and Release
  Manager all APPROVED. Earlier rounds each returned REQUEST CHANGES and were
  fixed; every round reproduced the old symptom on the older tree. Scope of the
  approval: the code, tests and docs of fix rounds 1 to 8 (`7058ff9..b3fd2af`).
  `88cd607` (loopback guard gaps, test-only) came after the approval and was
  verified by the full gate, not by a separate reviewer pass. Not verified, and
  listed as open items below: real AnkiWeb, an interactive (non-batch) Emacs,
  a native-compiled Emacs, real pdf-tools, real controller hardware, Graphviz.
- ✅ **REVIEW-2026-10-25-GATE** Full-gate regression fixed in `7058ff9`: the
  IR register test clobbered `emacs-anki--rpc` at load time (the single-process
  suite lost the real dispatcher: 24 failures), and a hint test still assumed
  the pure backend refuses tag commands.
- ✅ **REVIEW-2026-10-25-FINDINGS** Headline findings of the three first
  reviews, all REQUEST CHANGES:
  - Backend and sync: AnkiConnect `addNote` broke and `addNotes` answered
    `[null]` on the pure backend (the tests stubbed the backend); tag commands
    refused `cardIds`; auto-sync never ran on the pure backend.
  - Incremental reading, LWT and mindmap: LWT push sent a note type key neither
    backend reads, so it failed after any other note was created; LWT needed
    hand-written init; the mindmap was always empty against real rows;
    PDF/EPUB import created no heading; priority changes were ignored by the
    next grade; reactivate, check-integrity, repair and split read fields no
    row carries; IR did not run on the pure backend.
  - Card add-ons and controller: the controller's default bindings named
    commands that do not exist and one press fired twice; LLM masking was not
    implemented (only OCR); LPCG made one note per poem, not per line;
    `palace-open` and the IOE format failed on the pure backend.
- ✅ **REVIEW-2026-10-25-FIXES** Fix workstreams, grouped by topic. Git history
  does not label them, so the grouping below is by merge and by commit subject:
  - Pure backend serving and sync (`f9bcea3`, from `63a4455` to `ee1d870`):
    card, note, media and search APIs; the AnkiConnect action table; login
    refusal; auto-sync capability check.
  - Incremental reading core (`2a32d0d`, from `387ca1f` to `8842217`): backend
    refusals by name, extract selection, meta card fields, orphaned cards,
    priority mid-session, PDF/EPUB import.
  - IR dashboard and integrity (`eb19c34`, from `c434b1e` to `6e96be8`): integrity
    check reads real rows, repair recreates extracts only, split refuses
    page and chapter backends, reactivate reads `IRStatus`, `isDue` in bridge
    rows, due-today count.
  - Card add-ons (`9b9cbeb`, from `786bf62` to `4568eee`): LPCG one note per
    line, heatmap legend, stats date labels, OCR drop count, image editor scale.
  - LWT and mindmap (`2ea6d5a`, from `156d083` to `145ceb3`): note type name,
    registration retry, status reads, dictionary autoload and reload, mindmap
    rows, dot escaping, reused text buffer.
  - LLM masking (`f941519`, from `1abc003` to `230f9c4`): design contract,
    reply parser, built-in https request with auth-source key, confirmed sends,
    mutation tests.
  - Controller (direct commits, `5b50113` to `01580db`): bindings bound to real
    commands, press-only dispatch, helper line buffering, abnormal exit
    handling, context tracking from mode hooks, D-pad from hat axes.
- ✅ **REVIEW-2026-10-25-GATE-RESULT** The first gate after the merged fixes was
  1647 tests, 0 unexpected, 0 skipped (live sync and interop forced). Each later
  round re-ran it on its final tree; the final figure is in ROUND-9.
- ✅ **REVIEW-2026-10-25-RE-REVIEW** An independent re-review verified every
  original finding above as FIXED. It returned REQUEST CHANGES with four new
  MAJOR defects:
  - io-llm sends the API key after a late redirect.
  - LPCG re-push deletes review history.
  - `deck:` ignores filtered decks (odid).
  - Pure card APIs diverge from Anki in filtered, position and buried states.
- ✅ **REVIEW-2026-10-25-RE-REVIEW-FIX** A third fix round closed those four
  defects (gate 1677 tests, 0 unexpected, 0 skipped on its final tree);
  rounds 4 to 8 below followed the later re-reviews.
- ✅ **REVIEW-2026-10-25-PURE-ISDUE** The pure backend's IR rows now carry
  `isDue` (`831f3fb`), so the due-today count matches the bridge. This closes
  the earlier open item of that name.
- ✅ **REVIEW-2026-10-25-ROUND-4** A fourth fix round, each measured against
  Anki 26.8.1 (`6ea027d..418d92c`):
  - `deck:` compares names in Anki's native form (`::` as one character, so
    `_` and `*` can match it; components trimmed, control characters dropped,
    empty ones `blank`), and `deck:current` is taken literally (`6ea027d`).
  - Due dates use Anki's exact grammar and 32-bit range: no white space, each
    number at most 4294967295, due wrapped and review-log intervals clamped as
    Anki writes them (`e4ac6de`). The `cards_set_due_date` handler still strips
    the ends first, as the bridge does.
  - Review-log ids come from one cursor per call, not a probe from the start
    for each card: 4,000 cards take 0.19 s, not 15.5 s (`283e56f`).
  - An LPCG re-push makes again the note of a line deleted in Anki and says
    which ids were gone (`caa5231`).
  - Nits: `emacs-anki-ir-repair` docstring wrapped, controller test counts
    corrected to 46 ERT and 19 helper tests (`5f685fc`, `b27ff53`). The
    LIKE-limit wording is corrected, and a field glob near it is answered or
    refused as Anki does; Emacs could not compile a glob over about 5,000
    characters, which is now matched without a regexp (`418d92c`).
- ✅ **REVIEW-2026-10-25-ROUND-5** A fifth fix round for the independent
  re-review of round four (`359125a..HEAD`).
  Each fix is judged against Anki 26.8.1, a stub server on loopback or a real
  `openssl s_server`, and each new test was mutation-checked:
  - Sync transport (`1b8f157`): the connection is opened without waiting, so a
    large body is written from url.el's sentinel and no timer's request sees
    the sync request's bindings (a 16 MB body leaked its credential to a timer's
    host before). A timer ends the request at the deadline even while the body
    is being written, and a TLS handshake gnutls refuses ends the wait at once.
    Connect time to an unroutable address with a 2 s deadline: 133.6 s before,
    2.03 s now.
  - Redirects (`f105ebf`, `bd20bc8`): url.el no longer follows; the transport
    follows a 307 or 308 at most five times, to https on the endpoint's host,
    a sibling shard, `*.ankiweb.net` or `emacs-anki-elisp-sync-redirect-hosts`
    only, and refuses any other host by name without connecting to it. The
    abandon of a request no longer deletes a connection another request took.
    Policy text is in the NativeSync contract.
  - io-llm (`d4aaa3b`, `4379dc5`): a loopback endpoint is also sent direct
    whatever `url-proxy-locator` and `url-gateway-method` say; the
    `Content-Encoding` check was already case-insensitive and is now tested.
  - Search and config (`d8daf44`, `07df02a`, `1fd297d`): white space inside a
    `deck:` pattern is one space, as Anki reads it; a deleted current deck is
    deck 1, in `deck:current` and `config_get`; a due date is stripped as
    Python strips it.
  - Media (`c7c3660`): the download asks again for the files an archive left
    out, until it has them all (Anki's server caps an archive near 3 MiB).
  - Tests only (`490df2a`, `82583e2`, `e48dd25`): the due date whose day sum is
    exactly 2^31, the LPCG message over a recorded 0, and a 5 MiB media upload.
  - Gate, run in this round on the final tree: 1792 tests, 0 unexpected,
    0 skipped, in one Emacs process with `EMACS_ANKI_REQUIRE_LIVE_SYNC` and
    `EMACS_ANKI_REQUIRE_INTEROP` set, against a sync server started for the
    run.
  - Noted, not fixed: `config_get` still answers an empty `currentModel` for a
    dangling `curModel` where Anki answers a notetype; card ids are not read
    with all of Python's `int()` (underscores, other scripts' digits).
- ✅ **REVIEW-2026-10-25-ROUND-6** A sixth fix round for the independent
  re-review of the sync transport (`700242b..HEAD`). Each fix was shown on the wire; the new tests were mutation-checked
  one mutant at a time, but not every one was also run against the code before
  its fix (see ROUND-8 for the ones that passed there):
  - Certificate check (`39046a9`): `gnutls-verify-error` was decided by a
    case-sensitive test of the URL's spelling, so `HTTPS://` on a redirect hop
    or as the configured endpoint ran unverified (an untrusted `openssl
    s_server` received the body). It is now decided from `url-type`; wire tests
    use a positive control that the server prints what it is sent. io-llm's
    check was already case-insensitive and is now tested.
  - Redirects (`ecd3e3e`): `url-max-redirections` 0 is set in the request's own
    buffer, not bound for the whole wait, so other url.el requests follow
    redirects during a sync. It is also bound around `url-retrieve`: on a kept
    connection a 307 answered mid-body was read inside the call and followed
    (the new wire test fails when only the buffer-local value is set). io-llm
    had the same global binding.
  - Deadline (`9e16f44`): ending a request while url.el's sentinel writes the
    body made the write signal inside the sentinel (batch Emacs: backtrace
    with the credential, exit 255). The sentinel is wrapped and drops only an
    error raised after the request ended; the wait also reads the clock.
    io-llm had no deadline timer at all: a 1 s timeout against a server that
    never reads a 16 MB body was still blocked after 40 s, now 1.03 s.
  - Tests only (`97b0ba8`): percent-escaped, NUL, bracketed, user-name,
    backslash, fragment and query hosts in a Location. The note written then,
    "No defect: the policy judges the host `url-generic-parse-url` reads, which
    url.el connects to", was wrong: it is not the host url.el connects to when
    the host holds `%23`, `%40` or `%00`, and the table tested the NUL only in
    the safe direction. See ROUND-7.
  - Gate, run in this round on the final tree: 1809 tests, 0 unexpected,
    0 skipped, in one Emacs process with `EMACS_ANKI_REQUIRE_LIVE_SYNC` and
    `EMACS_ANKI_REQUIRE_INTEROP` set, against a sync server started for the
    run.
  - Kept connection (follow-up commit): on a connection url.el kept from the
    last request the body is written inside `url-retrieve`, before the
    deadline timer existed, so a 1 s deadline against a server that stopped
    reading was still blocked after 12 s. The timer is now armed before the
    call and finds the request buffer, not yet returned, by the body string it
    holds in `url-http-data`; sync and io-llm. io-llm also ends the wait at
    once after a refused handshake, as sync does. Gate on the final tree: 1811
    tests, 0 unexpected, 0 skipped.
  - Noted, not fixed: a docstring in `test/emacs-anki-elisp-cards-test.el`
    and two warnings in `test/emacs-anki-io-llm-test.el` remain. io-llm opens a
    fresh connection per request, so its in-call write is covered by a test
    that stands the write in with advice on `url-retrieve`, not by a real
    blocked write.
- ✅ **REVIEW-2026-10-25-ROUND-7** A seventh round, for the scoped re-review of
  `fc4ca33` (which returned REQUEST CHANGES: two MAJOR, three MINOR). Each fix was shown on the wire or by a fresh
  process. The claim written here, that each new test was mutation-checked, was
  too strong: the slow-write test passed on `fc4ca33` (its stub stalled only
  connections opened after the first answer, so the old reused connection was
  never slow) and caught the removal of the fresh-pool binding only because the
  stub crashed writing a reply into a reset connection. ROUND-8 fixes it:
  - Connection per request (`bdc7e48`): on a connection url.el kept, the body
    was written inside `url-retrieve` with the request's bindings in force while
    timers ran; a timer's request to 127.0.0.3 received a POST with the
    credential (its 302 was followed in some runs and not in others, which depends
    on timing), and a closed kept connection was
    retried from an unguarded sentinel (batch Emacs: backtrace with the
    credential, exit 255). The ROUND-6 timer fix (`fc4ca33`) cut a stalled write
    off at the deadline but did not stop that leak, and its docstring and the
    Allium rule claimed it did. Each request now has `url-http-open-connections`
    bound to an empty table, as io-llm's has, and its connection is deleted with
    its buffer. 22 MiB media sync (22 files of 1 MiB, Anki's server on
    loopback), before and after: 5.04 and 5.53 s versus 5.46 and 5.53 s down,
    5.21 and 5.52 s versus 5.46 and 5.48 s up. That "no visible cost" was
    wrong for small requests, see ROUND-8. `url-http` is required, because compiled without it the binding is lexical and does
    nothing.
  - Quit or error inside `url-retrieve` (`bdc7e48`): the request stayed alive
    and url.el resent it in the background. The unwind now ends every buffer
    holding the body, in sync and io-llm.
  - Redirect host (`0e52bc0`): the verdict was judged on a host different from
    the one connected to (`evil.test%23.ankiweb.net`, `%40`, `%00`). The policy
    parses the URL as `url-retrieve` encodes it and refuses a host that is not
    plainly one. The reviewer's `(url-encode-url (url-expand-file-name ...))`
    target was not adopted: `url-retrieve` encodes it again and
    `url-encode-url` is not idempotent, so the encoded form of the requested
    string is what is judged. The note written here, that the mutant which
    parses the target without encoding survives, was wrong: I had run only the
    pure table, and the `%40` user-name spelling in the wire test kills it.
  - TLS fixture (`8f48c28`): `nsm` and `gnutls` are required; a fresh-process
    run of its positive control failed without them.
  - Gate, run in this round on the final tree: 1818 tests, 0 unexpected,
    0 skipped, in one Emacs process with `EMACS_ANKI_REQUIRE_LIVE_SYNC` and
    `EMACS_ANKI_REQUIRE_INTEROP` set, against a sync server started for the
    run.
  - Noted, not fixed: a docstring in `test/emacs-anki-elisp-cards-test.el` and
    two warnings in `test/emacs-anki-io-llm-test.el` remain. The
    `url-max-redirections` binding around the call is a precaution for a
    connection that opens while the call waits; no test makes one. A server
    that closes a connection mid-write kills a batch Emacs with SIGPIPE
    (batch mode keeps the default); not reproduced interactively.
- ✅ **REVIEW-2026-10-25-ROUND-8** An eighth round, for the scoped re-review of
  `2e798a6` (all code fixes verified; REQUEST CHANGES for the tests, five
  minors and two nits). Each fix was run
  against the code before it (RED) and against a mutant:
  - Slow-write test: the stub now stops reading for 1 s after EVERY answer,
    reused connection included, and drops a reply into a reset connection. It
    fails on `fc4ca33` and under the mutant that removes the fresh-pool binding
    through its own assertions (the timer's request arrives as `POST`), not
    through a crash.
  - Pool (MINOR-a): url.el lists a finished connection as free in the pool
    current at the reply, the global one, and `--abandon` silenced the sentinel
    that would have removed it: two dead entries per answered request (5 per 5
    requests in the new test). `--abandon` now calls `url-http-idle-sentinel`
    first, in sync and io-llm; another caller's live pool entry is untouched.
  - Latency (MINOR-b): a 0.05 s poll added 40 ms to every request on a new
    connection. Loopback median: `fc4ca33` 11.5 ms, `2e798a6` 51.5 ms, now
    5.5 to 6.2 ms (poll 0.005). The 22 MiB media sync (22 files of 1 MiB),
    seconds down/up: `fc4ca33` 5.04, 5.53, 5.69, 5.59 / 5.21, 5.52, 5.59, 5.34;
    `2e798a6` 5.46, 5.53, 6.01, 5.12 / 5.46, 5.48, 5.37, 5.27; now 5.03, 5.23 /
    5.43, 5.26: run-to-run noise (about 0.5 s) is larger than any difference.
    The per-request TLS handshake to AnkiWeb is unmeasured.
  - Trailing dot (MINOR-c): `http://127.0.0.1.:P/` was judged equal to the
    `127.0.0.1` endpoint, but the resolver takes it for a name. A redirect host
    with a trailing dot is refused, so a redirect to `sync2.ankiweb.net.` is
    now refused too (the table row was flipped; AnkiWeb names no host that
    way). `ankiweb-p` still reads a trailing dot away, so the unverified-server
    gate stays shut for the dotted name.
  - Closed connection (MINOR-d): the test now reads every request after the
    first whole and closes, and asserts the server saw it once; on `fc4ca33`
    the server saw it twice.
  - IPv6 class (MINOR-e): `https://[sync2.ankiweb.net]/` is a refused row; the
    `\\[.+\\]` mutant is killed.
  - Quit and error inside `url-retrieve` now assert the server was sent
    nothing (zero), where `fc4ca33` sent one background request.
  - Loopback guard: `test/emacs-anki-loopback-guard.el` makes Emacs refuse,
    while the suite runs, any client connection or name lookup beyond loopback
    and records it; the wire macros and the live test fail their test on a
    refusal. All 9 files that call the sync library or the io-llm request were
    audited by running the whole suite under the guard: no refusal outside the
    guard's own tests. Its tests use `.invalid` names, so a broken guard would
    send nothing anywhere.
  - Gate, run in this round on the final tree: 1827 tests, 0 unexpected,
    0 skipped, in one Emacs process with `EMACS_ANKI_REQUIRE_LIVE_SYNC` and
    `EMACS_ANKI_REQUIRE_INTEROP` set, against a sync server started for the
    run.
- ✅ **REVIEW-2026-10-25-ROUND-9** After the round-8 approval (`88cd607`, test
  only): the loopback guard (`test/emacs-anki-loopback-guard.el`) judged
  `127.0.0.256`, `127.0.0.08` and `127.0.0.1.` as loopback although the
  resolver reads them as names, let `make-network-process :remote` through,
  needed `subr-x` to load alone, and flagged a refusal only inside the wire and
  live macros. Now: canonical octets only, no trailing dot, `:remote` vectors
  judged, `subr-x` required, any ERT test during which something was refused
  is marked failed (advice on `ert-run-test`), and the live sync test refuses an
  endpoint that is not this machine (Anki's client is a child process the guard
  cannot see). Final gate on `88cd607`: 1830 tests, 0 unexpected, 0 skipped, in
  one Emacs process with `EMACS_ANKI_REQUIRE_LIVE_SYNC` and
  `EMACS_ANKI_REQUIRE_INTEROP` set, against a fresh local Anki 26.8.1 sync
  server; `verify-ir-register.sh`, `verify-mindmap.sh` and
  `verify-controller-helper.sh` exit 0; Python tests 149 OK. The only refusals
  in the run were the guard's own tests.
  Disclosure: during round seven a reviewer's probe called
  `emacs-anki-elisp-sync-login` outside the live test's endpoint macro and sent
  two throwaway `probe:probe` login requests to `https://sync.ankiweb.net/`
  (HTTP 403 each; no real account or credential was involved). The guard exists
  to prevent a repeat. Emacs 29.4 itself can hang at 100% CPU in tight loops
  that create and delete loopback servers and url.el connections (reproduced
  without project code); bound a gate run with `timeout -s KILL`.
- ⏳ **IO-LLM-SECURITY** `lisp/emacs-anki-io-llm.el` is new and sends images to
  a third-party endpoint when enabled. It needs a security review before
  release. Off by default.
- ⏳ **LPCG-SYNC-MULTILINE** Org sync for multi-line LPCG headings is not
  implemented. Sync refuses them by name (`emacs-anki-lpcg-sync-unsupported`).
  Use `emacs-anki-org-push-subtree`.
- ⏳ **PDF-TOOLS-VERIFY** Real pdf-tools verification has not been done.
- ⏳ **CONTROLLER-HARDWARE** The controller has not been checked on real
  hardware.
- ⏳ **ANKIWEB-PROD** Production AnkiWeb is unverified. Sync has been tested
  against a local Anki sync server only; the per-request TLS cost to AnkiWeb is
  unmeasured.
- ⏳ **INTERACTIVE-EMACS** The sync and io-llm transport was verified in batch
  Emacs 29.4 only (not interactive, not native-compiled).
- ⏳ **PURE-BACKEND-LEFTOVERS** Known and accepted differences: `deck:""` returns
  empty where Anki errors; Anki rewrites a card's `data` on any write while the
  pure backend keeps unknown keys; `config_get` answers an empty `currentModel`
  for a dangling `curModel`; card ids are not read with all of Python's `int()`
  forms; the search tokenizer is quadratic on 50,000-character terms; a `deck:`
  pattern over about 5,000 characters hits the regexp limit; auto-sync runs
  synchronously inside a timer on the pure backend; the notes-create batch id
  allocation may be quadratic.
- ⏳ **LWT-DASHBOARD** The LWT dashboard line that would read the IR register
  queue (LEARN-TEXTS-1C) is deferred.