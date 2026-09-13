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
                  └─ 'emacs-anki  → emacs-anki-native-dispatch (pure Emacs Lisp)
```

A request the chosen backend cannot serve is refused by name and never handed
to the other one: a fallback would put a Python process and an Emacs SQLite
handle on one collection, and two writers lose data without reporting it.
Changing the backend releases whatever the previous one held, and the bridge
process starts only when the bridge is selected.

The native backend keeps an Anki **schema 11** collection in Emacs's built-in
SQLite. It serves 5 of the 47 API names the bridge dispatches -- `bridge_ping`,
`config_get`, `deck_tree_flat`, `stats_report` and `browser_search` -- and
refuses the rest by name; `emacs-anki-backend-supports-p` answers about what works today, not what
is planned, so the dashboard only offers what will succeed. Sync is still to
come, over the legacy multipart path, which needs neither zstd nor protobuf.
Rationale, evidence and phasing are in
`docs/plans/2026-09-13-backend-split-plan.md`; the protocol and feasibility
evidence is under `docs/research/`.

One fact is unresolved and gates the sync phase: whether the production AnkiWeb
server still accepts the legacy protocol. `scripts/verify-ankiweb-legacy-sync.el`
answers it against a real account, read-only.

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
