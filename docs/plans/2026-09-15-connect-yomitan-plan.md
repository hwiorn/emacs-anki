# CONNECT-YOMITAN-1: serve Yomitan's basic add flow

**Spec:** docs/specs/2026-09-15-connect-yomitan-design.md
**Allium:** docs/requirements/2026-09-15-connect-yomitan.allium
**Research:** docs/research/2026-09-15-yomitan-ankiconnect-actions.md

## Task 1 — bridge RPCs: `note_types_list`, `note_type_fields`, `notes_info`

TDD in `test/test_bridge.py`, following the existing `Bridge.__new__` +
`_col_obj` fake-collection pattern (see `BridgeNoteCreateTests`).

1. RED: `test_note_types_list_returns_all_names`,
   `test_note_type_fields_returns_ordered_names`,
   `test_note_type_fields_rejects_unknown_note_type`,
   `test_notes_info_returns_fields_tags_cards_and_skips_missing`,
   plus `test_dispatch_routes_*` for each of the three.
2. GREEN: add `note_types_list`, `note_type_fields`, `notes_info` methods to
   `Bridge` and three `if api ==` branches in `dispatch`.

## Task 2 — bridge RPC: `notes_can_add`

TDD in `test/test_bridge.py`.

1. RED, one test per `.allium` entity under `CanAddNotes`/
   `CanAddNotesWithErrorDetail`: unknown model, unknown deck, empty first
   field, global duplicate rejected/allowed, deck-scoped duplicate
   rejected/allowed (including `checkChildren` and a duplicate whose cards
   are all in a different deck), `checkAllModels`, and a malformed note in
   an otherwise-good batch not aborting the others.
2. GREEN: port `isNoteDuplicateOrEmptyInScope` from
   `FooSoft/anki-connect@1f7fc80` as designed, plus the dispatch branch.

## Task 3 — bridge RPC: `media_write_file`

TDD in `test/test_bridge.py`.

1. RED: `test_media_write_file_writes_base64`,
   `test_media_write_file_defaults_to_utf8`,
   `test_media_write_file_rejects_path_separator`,
   `test_media_write_batch_unchanged_for_existing_callers` (regression: no
   `encoding` member, still writes the given text as UTF-8 — pins Task 3
   against changing Task-unrelated behaviour).
2. GREEN: add `media_write_file` and its dispatch branch. Leave
   `media_write_batch` untouched.

## Task 4 — `emacs-anki-backend--api-names`

1. RED: extend
   `emacs-anki-backend-test-capability-covers-the-contract` in
   `test/emacs-anki-backend-test.el` with the four new names.
2. GREEN: add `"note_types_list" "note_type_fields" "notes_info"
   "notes_can_add" "media_write_file"` to
   `emacs-anki-backend--api-names` in `lisp/emacs-anki-backend.el`.

## Task 5 — `emacs-anki-connect.el`: read-only actions

`modelNames`, `modelFieldNames`, `notesInfo`, `findCards`.

1. RED in `test/emacs-anki-connect-test.el` (socket tests, following
   `emacs-anki-connect-test-answers-known-action` /
   `-find-notes-folds-cards-onto-notes`): one test per action, plus a
   refusal test confirming each is gated by
   `emacs-anki-backend-supports-p` the way `addNote` already is.
2. GREEN: four entries in `emacs-anki-connect--actions` and their handler
   functions.

## Task 6 — `emacs-anki-connect.el`: `canAddNotes` / `canAddNotesWithErrorDetail`

1. RED: a test confirming `canAddNotes` strips `error` from the shared
   `notes_can_add` reply and answers booleans; a test confirming
   `canAddNotesWithErrorDetail` passes the reply through unchanged.
2. GREEN: two entries sharing one RPC and two thin handler functions.

## Task 7 — `emacs-anki-connect.el`: `storeMediaFile`

1. RED: a test posting base64 `data` and asserting the filename comes
   back; a test asserting a `../`-containing filename is refused without
   reaching the backend (mirrors
   `emacs-anki-connect-test-refuses-what-the-backend-cannot-serve`'s shape
   for "never asked").
2. GREEN: one entry and handler mapping to `media_write_file` with
   `encoding: "base64"`.

## Task 8 — `emacs-anki-connect.el`: `addNotes` / `updateNoteFields`

1. RED: `addNotes` test asserting per-note id-or-null in request order
   against a `notes_create_batch`-shaped fake reply (mixed success/
   failure); `updateNoteFields` test asserting `note.id`→`noteId` mapping
   and that `tags` is never sent to the backend even when the request
   carries one.
2. GREEN: extract `emacs-anki-connect--note-args` from `addNote`'s
   existing inline construction (behaviour-preserving — `addNote`'s own
   tests must keep passing unchanged), reuse it from `addNotes`; add
   `updateNoteFields`'s handler.

## Task 9 — security pass-through check

1. Extend `test/emacs-anki-connect-security-test.el` with one raw-HTTP
   test: a `storeMediaFile` request from a disallowed Origin is refused
   403 before the backend is asked (picks `storeMediaFile` because it is
   the new write action with the largest body).

## Task 10 — docs

- `README.md` AnkiConnect section: list all thirteen served actions.
- `handoff/SPEC-TASKS.md`: mark CONNECT-YOMITAN-1 🏗 with what shipped, the
  `addNotes` duplicate-check gap, and what could not be verified against a
  real Anki collection in this environment (no `anki` package, no bundled
  Anki install available here — tests run against the existing fake-
  collection harness, matching every other `Bridge` method's test
  coverage in this file already).

## Verification

- `python3 -m unittest test.test_bridge -v` (no `pytest` installed in this
  environment; `anki` package not installed either — three pre-existing
  `import_csv_metadata` failures from that are unrelated to this task and
  are not to be fixed here).
- `emacs -Q --batch -L lisp -L test -l ert <every test/*-test.el> --eval
  '(ert-run-tests-batch-and-exit)'` — baseline before this work: 955 run,
  942 as expected, 0 unexpected, 13 skipped (pre-existing, unrelated to
  this task: live-sync and interop tests needing a real AnkiWeb/Anki
  install). Report the same shape after.
- `emacs -Q --batch -L lisp -l lisp/emacs-anki-connect.el -l
  lisp/emacs-anki-backend.el --eval '(byte-compile-file ...)'` per changed
  `.el` file, warnings treated as failures, `.elc` removed after.
- At least three mutations (one in `notes_can_add`'s duplicate-scope
  branch, one in `modelFieldNames`'s field-order read, one in
  `storeMediaFile`'s path-separator guard), each reverted after confirming
  it fails a test.
