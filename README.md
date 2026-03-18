# emacs-anki

Terminal-first Emacs frontend for Anki with optional GUI enhancements.

## Goals

- Use core Anki workflows from Emacs.
- Preserve terminal usability first, while supporting GUI enhancements.
- Reuse official Anki Python APIs through a persistent bridge.

## Feature Flow

- Entry screen (deck-first): `M-x emacs-anki`
- Dashboard/home: `M-x emacs-anki-home`
- Deck table: `M-x emacs-anki-decks` (`RET` starts study on selected deck)
- Study: `M-x emacs-anki-study` (`SPC` reveal, answer keys `1..4` or `A/H/G/E`, `TAB`/`S-TAB`/`RET` for action buttons, `L` layout menu: auto/fullscreen/horizontal-left-right/vertical-top-bottom; in `auto`, layout switches with window size across fullscreen/horizontal/vertical, question/answer audio auto-play on card show/reveal, deck/remaining header hidden by default, and markers line shows `Marked` plus full Anki flag colors when present)
- Browser: `M-x emacs-anki-browser`
- Stats: `M-x emacs-anki-stats` (`shr` default, optional xwidget)
- Sync: `M-x emacs-anki-sync`
- Plugins list: `M-x emacs-anki-plugins`
- Settings: `M-x emacs-anki-settings`

UI notes:
- Deck list is the first screen (Anki-like start flow).
- Each screen prints a one-line key guide in buffer body.
- `?` opens transient command menu, and right-click (`mouse-3`) opens mouse popup menu.
- `g` refreshes the current emacs-anki screen while keeping key hints intact.
- `c` opens settings from all emacs-anki screens.
- Stats opens immediately with default period; press `p` in stats buffer to change period.

## Sync Behavior

- `M-x emacs-anki-sync` starts sync asynchronously and writes progress to `*emacs-anki-sync*`.
- Sync progress also updates in mode-line (`AnkiSync:*`).
- Manual login validates credentials via `sync_login`; password is not persisted by default.
- `auth-source` integration is enabled by default (`emacs-anki-use-auth-source`):
  - successful login can store credentials (`emacs-anki-auth-source-save-on-login`)
  - auto-sync can reuse auth-source credentials without prompting
- Optional plain-text automation password remains available via `emacs-anki-sync-password` (takes precedence when set).
- Auto-sync knobs:
  - `emacs-anki-auto-sync-on-startup`
  - `emacs-anki-auto-sync-interval`
  - `emacs-anki-auto-sync-idle-seconds`
  - `emacs-anki-auto-sync-on-exit`
- Dirty-state tracking is currently tied to review actions (answering/undo) to trigger periodic auto-sync when content changes.

## Architecture

- `lisp/emacs-anki.el` - Emacs UI, process client, flow orchestration
- `scripts/emacs_anki_bridge.py` - persistent Python JSON bridge
- `docs/research.md` - research notes
- `docs/architecture.md` - architecture and flow design

## Requirements

- Emacs 29+
- Python 3
- Python package: `anki`

Install dependency:

```bash
python3 -m pip install anki
```

## Setup

```elisp
(add-to-list 'load-path "/path/to/emacs-anki/lisp")
(require 'emacs-anki)

;; optional
(setq emacs-anki-python-command "python3")
(setq emacs-anki-bridge-script "/path/to/emacs-anki/scripts/emacs_anki_bridge.py")
(setq emacs-anki-collection-path "/path/to/collection.anki2")
```

If `emacs-anki-collection-path` is empty, the bridge auto-discovers common Anki profile locations.

## Verification

Run checks:

```bash
python3 -m py_compile scripts/emacs_anki_bridge.py
emacs -Q --batch -L lisp -f batch-byte-compile lisp/emacs-anki.el test/emacs-anki-test.el
emacs -Q --batch -L lisp -L test -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit
```

Vanilla server/client validation (for MCP/emacsclient workflows):

```bash
scripts/run_vanilla.sh            # default: open vanilla Emacs UI and start server
scripts/run_vanilla.sh start
scripts/run_vanilla.sh status
scripts/run_vanilla.sh verify
scripts/run_vanilla.sh client
scripts/run_vanilla.sh stop
```

`scripts/run_vanilla.sh` with no args launches a real vanilla Emacs UI process and runs `server-start` inside that instance, so external MCP/emacsclient can attach to the socket.

`run_vanilla.sh` uses an isolated runtime collection at `.run/vanilla-home/collection.anki2` by default. Override with `EMACS_ANKI_COLLECTION_PATH` when you want a specific profile collection.

If auth credentials are in a non-standard authinfo file, set:

```bash
EMACS_ANKI_AUTHINFO_FILE=/absolute/path/to/.authinfo.gpg ./scripts/run_vanilla.sh
```
