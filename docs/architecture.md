# Architecture

## Overview

`emacs-anki` has two layers:

1. Emacs Lisp frontend (`lisp/emacs-anki.el`)
2. Persistent Python bridge (`scripts/emacs_anki_bridge.py`)

The bridge uses official `anki` Python APIs and communicates with Emacs over JSON lines.

## Bridge Protocol

- Request: `{"id": <n>, "api": "<name>", "args": {...}}`
- Response success: `{"id": <n>, "ok": true, "result": ...}`
- Response error: `{"id": <n>, "ok": false, "error": ...}`

## Bridge API Surface

- health/config/decks:
  - `bridge_ping`
  - `config_get`
  - `deck_set_current`
  - `deck_tree_flat`
- study:
  - `study_next`
  - `study_answer`
  - `study_undo`
- browser/editor:
  - `browser_search`
  - `browser_card`
  - `note_update`
- sync/plugins/stats:
  - `sync_login`
  - `sync_start`
  - `sync_poll`
  - `sync_run`
  - `plugins_list`
  - `stats_report`

## UI Flow

- Entry (`emacs-anki`)
  - opens deck list first (Anki-like start flow)
- Dashboard (`emacs-anki-home`)
  - shows status-oriented overview screen
- Decks (`emacs-anki-decks`)
  - tabulated due counts by deck
  - `RET` enters study for selected deck
  - **Hierarchy-aware sorting**: sorting by any column (name, new, learn, review, total) preserves the deck hierarchy, keeping parent and child subtrees contiguous.
- Study (`emacs-anki-study`)
  - card question/answer view
  - ease rating keys `1..4`
  - undo and next navigation
- Browser (`emacs-anki-browser`)
  - query-based card list
  - `RET` opens detailed card screen
  - **Entry Behavior**: configurable via `emacs-anki-browser-entry-behavior` to `search-first` (default, prompt for query) or `open` (show all results immediately).
- Card Editing
  - **Intent**: hybrid session workflow with an overview buffer and per-field text editing.
  - **Discoverability**: uses `C-c C-c` for save, `C-c C-k` for cancel/discard, and `C-c C-m` for media insertion in field buffers.
- Media v1
  - **Scope**: limited to media file addition, import, and field reference insertion.
  - **Boundaries**: physical deletion from the collection's media storage is not supported in this phase to prevent accidental data loss.
- Stats (`emacs-anki-stats`)
  - `shr` renderer by default
  - optional `xwidget-webkit` renderer in GUI
- Sync (`emacs-anki-sync`)
  - starts async sync job
  - polls status in `*emacs-anki-sync*`
  - supports startup/interval/exit auto-sync policies
  - integrates with `auth-source` for credential lookup/storage
- Plugins (`emacs-anki-plugins`)
  - enumerates profile `addons21` directories

## Menu & Input Model

- One-line key guide is rendered inside each screen body.
- `?` opens a transient command menu.
- Menu-bar entries are attached to emacs-anki mode maps.
- `mouse-3` opens a popup menu for pointer-driven navigation.

## Terminal/GUI Behavior

- Terminal-first by default (`special-mode`, `tabulated-list-mode`, `shr`).
- GUI enhancement via xwidget only when available and explicitly selected.

## Verification Strategy

- ERT unit tests with RPC boundary mocking for deterministic UI-flow tests.
- Emacs batch execution for byte-compile and ERT run.
- Python `py_compile` and bridge smoke execution for backend validation.

## Backend Selection

Every call reaches `emacs-anki--rpc`, the single dispatch boundary; 55 call
sites name an API literally, and `emacs-anki--request` beneath it is the only
place the bridge process is touched. The backend choice went in there and no
call site changed.

```
emacs-anki--rpc  ─┬─ 'anki-native → emacs-anki--request       (Python bridge, default)
                  └─ 'emacs-anki  → emacs-anki-elisp-dispatch (pure Emacs Lisp)
```

A request the chosen backend cannot serve is refused by name and never handed
to the other one: a fallback would put a Python process and an Emacs SQLite
handle on one collection, and two writers lose data without reporting it.
Changing the backend releases whatever the previous one held, and the bridge
process starts only when the bridge is selected.

The native backend keeps an Anki **schema 11** collection in Emacs's built-in
SQLite. It serves 30 of the 52 API names the bridge dispatches -- `bridge_ping`,
`browser_card`, `browser_search`, `cards_set_due_date`, `cards_suspend`,
`cards_unsuspend`, `config_get`, `deck_tree_flat`, `ir_all_cards`, `ir_due_cards`,
`media_write_batch`, `media_write_file`, `note_create`, `note_tags_add`,
`note_tags_remove`, `note_type_ensure`, `note_type_fields`, `note_types_list`,
`note_update`, `notes_can_add`, `notes_create_batch`, `notes_delete`,
`notes_info`, `notes_update_batch`, `stats_report`, `study_answer`,
`study_next`, `sync_login`, `sync_run` and `sync_start` -- and refuses the rest by name; `emacs-anki-backend-supports-p`
answers about what works today, not what is planned, so the dashboard only
offers what will succeed. It syncs that collection over the uncompressed
multipart path (sync version 10), which needs neither zstd nor protobuf:
`lisp/emacs-anki-elisp-sync.el` holds the transport, the protocol steps and
the gate that keeps AnkiWeb unreachable until the probe script has been run
against a real account. Download, incremental sync, upload and media all
work, both ways. Notes are created and removed as Anki creates and removes
them (`lisp/emacs-anki-elisp-note.el`, judged by Anki's own check in
`test/emacs-anki-elisp-interop-test.el`), singly or in the batches org push
and sync send. `note_type_ensure` creates a note type that does not exist yet;
a schema change to an existing one is refused by name.
Rationale, evidence and phasing are in
`docs/plans/2026-09-13-backend-split-plan.md`; the protocol and feasibility
evidence is under `docs/research/`.

One fact is unresolved and gates AnkiWeb specifically: whether the production
server still accepts that older request shape. Anki's own sync server does --
measured 2026-09-13, end to end, including a download that this backend then
opened. `scripts/verify-ankiweb-sync-path.el` answers it for AnkiWeb against
a real account, read-only, and through the production transport so a pass
means the code that will sync works.

## Incremental Reading

`emacs-anki-ir.el` drives sessions; SRS state lives in Anki "IR Meta" cards
rather than Org properties. Sources are handled by `cl-defgeneric` backends
(`emacs-anki-ir-backend.el`) with implementations for Org, PDF, EPUB and EWW,
each supplying region text, source reference, read point and split points.
`emacs-anki-ir-dashboard.el` renders the queue and tree.

## Image Occlusion

`emacs-anki-image-occlusion.el` parses and generates both Anki's built-in
`Occlusion` cloze format (geometry normalised 0.0-1.0, `oi=1` marking hide-all)
and Image Occlusion Enhanced SVG masks. `emacs-anki-io-editor.el` provides mask
editing. Cards are composited to SVG for review.
