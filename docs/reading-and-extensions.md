# Reading Workflows, Extensions, Evil Mode, and Context Actions

## Evil-Mode Compatibility (`lisp/emacs-anki-ux.el`)

Evil integration activates automatically via `(with-eval-after-load 'evil ...)` with zero configuration:

- **`tabulated-list-mode` buffers** (`*emacs-anki-decks*`, `*emacs-anki-browser*`): Enter `normal` state while preserving Vim navigation (`j`, `k`, `gg`, `G`, `/`, `n`, `N`) and exposing all Anki actions (`RET`, `TAB`, `gr`, `a`, `b`, `B`, `e`, `t`, `T`, `S`, `U`, `F`, `K`, `D`, `s`, `y`, `l`, `c`, `q`).
- **Study & utility buffers** (`*emacs-anki-study*`, `*emacs-anki-home*`, `*emacs-anki-stats*`, `*emacs-anki-sync*`, `*emacs-anki-ir-dashboard*`): Full Evil `normal`/`motion` bindings (`SPC`/`RET` show answer, `1`–`4` rate, `u` undo, `r` replay audio, `e` edit, `a` context actions, `q` quit).

## Context Actions (`lisp/emacs-anki-ux.el`)

Context-aware actions are available via **both** keyboard (`a` in Decks/Browser, `C-c .` in Study, or `M-x emacs-anki-context-actions`) and **Emacs `context-menu-mode`** (mouse right-click):

- **Decks**: Study Deck, Browse Deck, Toggle Collapse, Create Deck/Subdeck, Refresh, Stats, Sync, Mindmap, Dashboard Home, Settings.
- **Browser**: Open Card Detail, Edit Note, Copy Card ID, Set Flag (0–7), Add/Remove Tags, Suspend/Unsuspend, Bury/Unbury, Forget/Reset, Reschedule, Delete Note, Refresh.
- **Study**: Show Answer / Rate (Again, Hard, Good, Easy), Undo, Replay/Stop Audio, Edit Note, Bury, Suspend, Switch Layout, Back to Decks.
- **Org**: Check Org Sync Status (`emacs-anki-org-sync-check`), Push Buffer/Subtree, Pull Notes, Open Decks/Browser.

## Audio Playback (`lisp/emacs-anki.el`)

- Automatic player detection: custom `emacs-anki-audio-player-command` → `mpv` (with `--` argument separator) → `ffplay` → macOS built-in `afplay` → Emacs `play-sound-file`.
- Automatically stops the previous audio process before playing the next clip (`M-x emacs-anki-stop-audio` to stop manually).
- Rejects media paths escaping `collection.media/` (path traversal protection).

## Incremental Reading (`lisp/emacs-anki-ir*.el`)

SuperMemo-style 2-layer Incremental Reading:
- **Content layer**: Standard Org headings synced via `emacs-anki` push/pull (plus PDF via `pdf-tools`, EPUB via `nov.el`, and web via `eww`).
- **Scheduling layer**: Hidden Anki IR Meta cards manage spaced-repetition intervals and priority queues.
- **Dashboard**: `M-x emacs-anki-ir-dashboard` provides an interactive reading queue and tree overview.

## Learning With Texts — LWT (`lisp/emacs-anki-lwt*.el`)

- Color-coded vocabulary familiarity levels (unknown → learning → familiar → known) in Emacs reading buffers.
- Dictionary lookup panel (`*LWT-Lookup*`) and one-key Anki card capture from highlighted terms.

## Mindmap, Memory Palace, AnkiConnect & Gamepad

- **Mindmap (`M-x emacs-anki-mindmap-open`)**: Renders an interactive Org text tree in terminal Emacs (`-nw`) and a Graphviz SVG graph in GUI Emacs when `dot` is installed.
- **Memory Palace (`lisp/emacs-anki-palace*.el`)**: Spatial loci-based recall sessions linked to Anki cards.
- **AnkiConnect endpoint (`lisp/emacs-anki-connect.el`)**: Localhost HTTP endpoint compatible with external AnkiConnect clients (Yomitan, browser extensions, scripts).
- **Gamepad Controller (`lisp/emacs-anki-controller.el`, `scripts/emacs-anki-controller-helper.py`)**: Linux evdev/joystick review controls for hands-free study.
