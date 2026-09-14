# SPEC-TASKS

Task status for `emacs-anki`. This is the status source of truth; the plans in
`docs/plans/` say what the work is, and this says where it stands.

## Active slice: Note editing in the pure Emacs backend (2026-09-14)

> Design: `docs/specs/2026-09-14-note-editing-design.md` ·
> Allium: `docs/requirements/2026-09-14-note-editing.allium` ·
> Plan: `docs/plans/2026-09-14-note-editing-plan.md` ·
> Measurement: `docs/research/2026-09-14-editing-a-note.md`

- 🏗 **NOTE-EDIT-1** Implementation complete and remediated; **not done** until
  re-reviewed. Six planned tasks delivered across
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
- ⏳ **NOTE-EDIT-1-REREVIEW** Pending. The remediation has not been seen by an
  independent reviewer; approving it here would be self-approval.

## Next slice: Making a note and removing one (2026-09-14)

> Design: `docs/specs/2026-09-14-note-creation-design.md` ·
> Allium: `docs/requirements/2026-09-14-note-creation.allium` ·
> Measurement: `docs/research/2026-09-14-creating-and-deleting-notes.md`

- ✅ **NOTE-CREATE-1-MEASURE** Anki's add and remove paths measured
  and recorded, including the two findings that shape the design: a note that
  earns no card is still given card 0, and `due` is a position taken from the
  collection once per note rather than once per card.
- ⏳ **NOTE-CREATE-1-IMPLEMENT** Not started. Needs a plan under
  `docs/plans/` before implementation.
