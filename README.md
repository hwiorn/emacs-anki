# emacs-anki

An **Emacs-native Anki frontend** designed for **terminal (`emacs -nw`) and GUI** workflows — working out of the box on Emacs 29+ with **no Python or desktop Anki installation required**.

![emacs-anki live terminal workflow demo](docs/images/demo.gif)

## Highlights

- **Zero-Dependency Default Backend (`'emacs-anki`)**: Pure Emacs Lisp over Emacs 29+ built-in SQLite + FSRS scheduling (`38 / 52` APIs), auto-initializing `~/.emacs.d/emacs-anki/collection.anki2` on first launch.
- **Sync v11 + `zstd` & Credential Security**: Supports modern Anki Sync **v11** (Direct POST, `anki-sync` header, `zstd`) and legacy **v10**, with `auth-source` integration, `hkey`/password redaction, and `clear-string` payload wiping.
- **Optional Python Bridge (`'anki-native`)**: Drop-in official `anki` Python package bridge (`52 / 52` APIs) for desktop Anki schema-18 collections and `.apkg`/`.colpkg` import/export.
- **Terminal-First & Evil-Ready**: Responsive study layouts, native `shr` stats with heatmaps, `tabulated-list-mode` Evil bindings, and rich context actions (`a` / `context-menu-mode`).
- **Full Study Ecosystem**: Org ↔ Anki sync & status check (`emacs-anki-org-sync-check`), Image Occlusion (GUI/Org/OCR/LLM), Incremental Reading, LWT, Memory Palace, Mindmap, AnkiConnect endpoint, and audio playback (`mpv` / `ffplay` / macOS `afplay`).

---

## Screenshots

| Deck List (`M-x emacs-anki`) | Study Session (`M-x emacs-anki-study`) |
|:---:|:---:|
| ![Deck List](docs/images/decks.png) | ![Study Session](docs/images/study.png) |

| Card Browser (`M-x emacs-anki-browser`) | Native Statistics (`M-x emacs-anki-stats`) |
|:---:|:---:|
| ![Card Browser](docs/images/browser.png) | ![Native Statistics](docs/images/stats.png) |

| Dashboard Home (`M-x emacs-anki-home`) | Deck & Note Mindmap (`M-x emacs-anki-mindmap-open`) |
|:---:|:---:|
| ![Dashboard Home](docs/images/home.png) | ![Deck Mindmap](docs/images/mindmap.png) |

| Sync Status (`M-x emacs-anki-sync`) | Settings (`M-x emacs-anki-settings`) |
|:---:|:---:|
| ![Sync Status](docs/images/sync.png) | ![Settings](docs/images/settings.png) |

---

## Quick Start

### Requirements
- **Emacs 29+** with built-in SQLite support (no Python or desktop Anki needed for the default backend)
- **Optional**: `zstd` (compressed Sync v11), `dot` (Graphviz SVG mindmaps), `tesseract` (Image Occlusion OCR), `mpv`/`ffplay`/`afplay` (audio playback), or Python 3 + `anki` (for `'anki-native` bridge)

### Setup

```elisp
(add-to-list 'load-path "/path/to/emacs-anki/lisp")
(add-to-list 'load-path "/path/to/emacs-anki/lisp/vendor")
(require 'emacs-anki)
```

Then run `M-x emacs-anki` to open the Deck List (or `M-x emacs-anki-home` for the dashboard).

To use an existing desktop Anki schema-18 collection via the Python bridge instead:

```elisp
(setq emacs-anki-backend 'anki-native)
(setq emacs-anki-collection-path "/path/to/collection.anki2")
```

---

## Core Commands & Keybindings

| Command | Description | Key Highlights |
|---------|-------------|----------------|
| `M-x emacs-anki` | Deck List (`tabulated-list-mode`) | `RET` study, `TAB` collapse, `B` browse deck, `s` stats, `y` sync, `a` context actions |
| `M-x emacs-anki-study` | Study Session | `SPC`/`RET` show answer, `1`–`4` rate, `u` undo, `r` replay audio, `e` edit, `C-c .` context actions |
| `M-x emacs-anki-browser` | Card Browser (`tabulated-list-mode`) | `RET` open, `e` edit, `t`/`T` tags, `S`/`U` suspend, `B` bury, `F` forget, `K` reschedule, `a` context actions |
| `M-x emacs-anki-org-sync-check` | Check Org buffer sync status | Classifies headings into `SYNCED` / `UNPUSHED` / `MISSING-REMOTE` with jump links |
| `M-x emacs-anki-stats` | Native Statistics & Heatmap | Rendered via `shr` in terminal/GUI (optional `xwidget-webkit` in GUI) |
| `M-x emacs-anki-sync` | Sync Collection & Media | Sync v11 (`Direct POST` + `zstd`) / v10 with `auth-source` & secret redaction |
| `M-x emacs-anki-context-actions` | Context-Aware Action Menu | Keyboard (`a` / `C-c .`) and mouse right-click (`context-menu-mode`) |

Evil-mode users automatically get `normal`/`motion` bindings across Decks, Browser, Study, Home, Stats, Sync, and IR Dashboard while preserving `j`/`k`/`gg`/`G`/`/` navigation.

---

## Documentation

Detailed guides live under `docs/`:

- **[Backends, Sync v11/v10 & Secret Security](docs/backends-and-sync.md)** — Pure-Elisp vs Python bridge matrix, Sync v11 (`anki-sync` + `zstd`), `auth-source`, `hkey` redaction, and `clear-string` memory wiping.
- **[Org Mode Sync, Note Types & Image Occlusion](docs/org-and-notetypes.md)** — `emacs-anki-org-sync-check`, Org push/pull, Enhanced/Overlapping Cloze, LPCG, Multiple Choice, and Image Occlusion (GUI/Org/OCR/LLM).
- **[Reading Workflows, Evil Mode & Context Actions](docs/reading-and-extensions.md)** — Evil bindings, context menus, audio playback, Incremental Reading (IR), LWT, Mindmap, Memory Palace, AnkiConnect, and Gamepad support.
- **[Architecture](docs/architecture.md)** — Layered design, RPC protocol, and module boundaries.
- **[Research Notes](docs/research.md)** — Background research and design notes.

---

## Agent Skills

This repository ships two Agent Skills under [`skills/`](skills/) compatible with Claude Code, Gemini CLI / Antigravity, Codex, and other tools following the Agent Skills (`SKILL.md`) specification:

| Skill | Path | Purpose |
|---|---|---|
| `emacs-anki-org` | [`skills/emacs-anki-org/SKILL.md`](skills/emacs-anki-org/SKILL.md) | Author Org-mode flashcard files for all supported `ANKI_STYLE` formats (`heading-body`, `field-headings`, `Cloze`, `ovcloze`, `overlap`, `lpcg`, `mchoice`, `image-occlusion`, `palace`, Incremental Reading) and 2-stage diagnostic level tests + adaptive remediation decks |
| `emacs-anki-control` | [`skills/emacs-anki-control/SKILL.md`](skills/emacs-anki-control/SKILL.md) | Directly inspect, search, edit, push/pull, and sync live `emacs-anki` collections via **Emacs MCP**, **`emacsclient --eval`**, **AnkiConnect HTTP v6** (`127.0.0.1:8765`), or the **Python Bridge** (`scripts/emacs_anki_bridge.py`) |

### Install via `skills` CLI (Recommended)

```bash
# Install both skills from GitHub
npx skills add hwiorn/emacs-anki

# Or install a single skill
npx skills add hwiorn/emacs-anki --skill emacs-anki-org
npx skills add hwiorn/emacs-anki --skill emacs-anki-control
```

### Manual Installation (Symlink or Copy)

Clone the repository and symlink (or copy) each skill directory into your agent's global skills folder:

```bash
# Replace /path/to/emacs-anki with your local clone path

# Claude Code
mkdir -p ~/.claude/skills
ln -s /path/to/emacs-anki/skills/emacs-anki-org ~/.claude/skills/emacs-anki-org
ln -s /path/to/emacs-anki/skills/emacs-anki-control ~/.claude/skills/emacs-anki-control

# Gemini CLI / Antigravity
mkdir -p ~/.gemini/skills
ln -s /path/to/emacs-anki/skills/emacs-anki-org ~/.gemini/skills/emacs-anki-org
ln -s /path/to/emacs-anki/skills/emacs-anki-control ~/.gemini/skills/emacs-anki-control

# Codex
mkdir -p ~/.codex/skills
ln -s /path/to/emacs-anki/skills/emacs-anki-org ~/.codex/skills/emacs-anki-org
ln -s /path/to/emacs-anki/skills/emacs-anki-control ~/.codex/skills/emacs-anki-control

# Generic Agent Skills directory
mkdir -p ~/.agents/skills
ln -s /path/to/emacs-anki/skills/emacs-anki-org ~/.agents/skills/emacs-anki-org
ln -s /path/to/emacs-anki/skills/emacs-anki-control ~/.agents/skills/emacs-anki-control
```

To install per-project instead of globally, symlink into `.claude/skills/`, `.gemini/skills/`, or `.agents/skills/` inside your target repository.

---

## Verification

```bash
# Byte-compile all Emacs Lisp modules (zero warnings)
emacs -Q --batch -L lisp -L lisp/vendor -f batch-byte-compile lisp/*.el

# Run Elisp ERT test suite
emacs -Q --batch -L lisp -L lisp/vendor -L test \
  $(for f in test/*-test.el; do printf -- "-l %s " "$f"; done) \
  -f ert-run-tests-batch-and-exit

# Run Python bridge unit tests
python3 -m unittest discover -s test -p 'test_*.py'

# Launch an isolated vanilla Emacs session
./scripts/run_vanilla.sh
```

---

## License

`emacs-anki` is licensed under **GNU AGPL-3.0-or-later** (see [LICENSE](LICENSE)). Vendored libraries under `lisp/vendor/` retain their upstream licenses.
