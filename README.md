# emacs-anki

Terminal-first Emacs frontend for Anki with optional GUI enhancements.

## Goals

- Use core Anki workflows from Emacs.
- Preserve terminal usability first, while supporting GUI enhancements.
- Reuse official Anki Python APIs through a persistent bridge.
- Work where Anki cannot be installed: a second backend, written entirely in
  Emacs Lisp, that needs no Python and no Anki. It reads a collection and
  fetches one from a sync server; studying and editing still need the bridge.
  See Backends.

## Feature Flow

- Entry screen (deck-first): `M-x emacs-anki`
- Dashboard/home: `M-x emacs-anki-home`
- Deck table: `M-x emacs-anki-decks`
  - `RET`/`r`/`d` opens deck detail (Anki-like pre-study screen); `P` creates query-based custom filtered study; `C` create deck; `i/I` import/default+advanced; `x/X` export/default+advanced; `R` rebuild filtered deck, `E` empty filtered deck, `O` show filtered order labels.
  - Deck detail: `RET` starts study, `P` custom study, `B` browse deck query, `R/E/O` filtered deck actions, `d` back to deck list.
  - **Hierarchy-Aware Sorting**: Sorting by any column (name, new, learn, review, total) preserves the deck tree structure, keeping parent and child subtrees contiguous.
- Study: `M-x emacs-anki-study` (`SPC` reveal, `t` typed-input entry for type-answer templates, answer keys `1..4` or `A/H/G/E`, `TAB`/`S-TAB`/`RET` for action buttons, `L` layout menu, `f` set user flag (0-7), `m` toggle marked tag, `z` toggle leech tag (info only), `j/J` add/remove tags; layouts: auto/fullscreen/horizontal-left-right/vertical-top-bottom. In `auto`, layout switches with window size across fullscreen/horizontal/vertical, question/answer audio auto-play on card show/reveal, deck/remaining header hidden by default, and markers line shows `Marked`, `Leech`, and full Anki flag colors when present.)
  - Leech note: `z` edits the note tag directly. Scheduler lapse logic can add/remove `leech` again later.
  - Script-template note: JavaScript-heavy templates (for example Memrise-style templates) render as simplified fallback in terminal; in GUI, xwidget auto-opens by default (`emacs-anki-auto-webview-for-script-templates`).
- Cloze: question heading shows cloze index (`Question (Cloze N)`) and marks typed cloze cards as `Question (Cloze N, Type)`; cloze answer rendering keeps full answer HTML (no forced `<hr>` split), and cards with type-answer markers (for example MemCloze `[[type:cloze:Text]]`) prompt typed input before reveal.
- Browser: `M-x emacs-anki-browser` opens browser results; use `/` for Anki query search, `Q` for search-cards style entry, `h` for query examples, and `P` to create a filtered study deck from selected rows/current row.
  - Status edits in browser: `S/U/B/M/N/F` (suspend/unsuspend/bury/bury-note/unbury/forget), `f` flag, `m` toggle marked tag, `z` toggle leech tag (info only), `t/T` add/remove tags, `K` reschedule, `D` set due.
  - Leech note: this toggles only the `leech` tag on the note. It does not clear lapse history.
  - Scheduler: `D` set due date string, `K` reschedule interval range (`min-max` days)
  - Example queries: `tag:*foo*`, `tag:leech`, `deck:foo::bar`, `note:Cloze`, `prop:lapses>7`, `(tag:foo or tag:bar) -is:buried`
- Browser entry behavior for `[b]` is configurable via `emacs-anki-browser-entry-behavior`:
  - `search-first` (default): opens the search prompt first.
  - `open`: immediately shows all browser results.
- Card Editing: open a card detail (`RET` in browser) then press `e`
  - Hybrid session workflow: overview buffer + per-field editor (`e` in overview)
  - **Discoverability**: `C-c C-c` (Save), `C-c C-k` (Cancel), and per-field media insert `C-c C-m`
- Media v1:
  - Supports adding media files, importing media, and field reference insertion.
  - **Constraint**: No physical deletion from the collection's media storage to ensure data safety in this phase.
- Card scheduler actions in study/browser/card views: `S` suspend, `U` unsuspend, `B` bury card, `M` bury note, `N` unbury, `F` forget, `f` set flag, `D` set due, `K` interval-range reschedule
- Browser/card quick tag actions: `t` add tags, `T` remove tags
- Stats: `M-x emacs-anki-stats` (`shr` default, optional xwidget)
- Sync: `M-x emacs-anki-sync`
- Import: `M-x emacs-anki-import-file` (`.apkg/.colpkg` package import and CSV/text import)
- Org -> Anki create:
  - `M-x emacs-anki-org-push-subtree`: create one note from current subtree.
  - `M-x emacs-anki-org-push-buffer`: create all note-like subtrees in buffer.
  - `M-x emacs-anki-org-set-style`: set subtree `ANKI_STYLE` quickly (`field-headings`, `heading-body`, `ovcloze`, `overlapper`, `lpcg`, `mchoice`, or `palace`).
  - Use `C-u` prefix for async chunked creation (`notes_create_batch`) to keep UI responsive on large imports.
  - Upsert sync (`ANKI_NOTE_ID` aware):
    - `M-x emacs-anki-org-sync-subtree`
    - `M-x emacs-anki-org-sync-buffer`
    - `M-x emacs-anki-org-sync-buffer-async`
    - If subtree has `ANKI_NOTE_ID`, note is updated; otherwise note is created and `ANKI_NOTE_ID` is written back.
    - Changed-only sync: when `ANKI_CONTENT_HASH` matches current normalized content, update is skipped (`emacs-anki-org-sync-update-changed-only`)
    - Conflict refusal: when the note's field content has diverged both org-side (unpushed edit) and Anki-side (a change import would otherwise pull) at once, sync refuses that note rather than silently overwriting the Anki-side edit with the org side, and points at `emacs-anki-org-accept-local-state`/import for manual resolution
  - Anki -> Org import (style selectable, async):
    - `M-x emacs-anki-org-import-notes-async`
    - Prompts: browser query + style (`field-headings` / `heading-body` / `remnote` / `ovcloze` / `overlapper` / `lpcg`) + max cards
    - Default style: `emacs-anki-org-import-note-style`
    - Imports unique notes by `noteId` (dedupes multiple cards from same note)
    - Re-import upsert: existing `ANKI_NOTE_ID` subtree is merged field-by-field in place -- org-only content (title, TODO state, tags, `SCHEDULED`, `:ID:`, other properties, and any body paragraph before the fields) is preserved, not overwritten; unchanged notes are skipped via `ANKI_IMPORT_HASH` (falls back to `ANKI_CONTENT_HASH` for a note never touched by this property) (`emacs-anki-org-import-upsert-existing`)
    - HTML-aware import: keeps code blocks as Org src/example blocks, rewrites media to `[[file:...]]`, and optionally copies media from Anki collection (`emacs-anki-org-import-download-media`)
    - A `heading-body` note whose Front spans more than one physical line (an Anki `<br>`) is imported as `field-headings` instead, so the line break survives instead of being collapsed into the heading
  - Sync/import state model (see `docs/specs/2026-09-15-org-anki-sync-state-design.md` for the full decision table):
    - `ANKI_CONTENT_HASH`: sync's own push-space hash, used only by sync's changed-only skip check
    - `ANKI_IMPORT_HASH`: import's own hash space, written by both sync (after a push, via a real re-fetch of the note rather than a prediction from what was sent) and import (after a pull) so import's skip check never has to compare across the two spaces
    - `ANKI_ORG_FINGERPRINT`: a raw-text snapshot of the heading's own org text, used to detect a local edit unrelated to the tracked fields (a title, tag, `:ID:`, or `org-indent-region`)
    - `M-x emacs-anki-org-accept-local-state`: on the subtree at point, accepts the current org text as the agreed baseline (re-stamps the fingerprint) without contacting Anki -- resolves a local-edit refusal caused by an edit Anki was never going to see. When the note's FIELD content has itself diverged from the last agreed baseline, also re-fetches Anki's current value and stamps it as `ANKI_IMPORT_HASH` (clearing `ANKI_CONTENT_HASH` so the next sync still pushes the accepted local edit); a heading-only edit leaves both untouched, so a genuinely outstanding Anki-side field change stays detectable by a later import
    - `M-x emacs-anki-org-force-import-note-at-point`: asks for confirmation, then re-fetches the note from Anki and overwrites the subtree at point, bypassing only the local-edit refusal (still refuses on a nested note it would otherwise delete)
  - Subtree contract:
    - Properties: `ANKI_DECK`, optional `ANKI_NOTE_TYPE`, optional `ANKI_TAGS`, optional `ANKI_STYLE`, optional `ANKI_FORMAT`
    - Tag parsing: `ANKI_TAGS` accepts space/comma/newline separated tags; `:` and `::` are normalized to Anki hierarchy delimiter `::`
    - Card -> Org jump: press `o` in card/study/browser to asynchronously locate `ANKI_NOTE_ID`/`ATTR_ID` in org files and open the matching subtree
      - Search roots: `emacs-anki-org-note-search-paths` (when nil, uses `org-agenda-files`)
      - Search order: `ripgrep` -> `grep` -> direct file scan fallback
    - Style resolution: subtree `ANKI_STYLE` -> `emacs-anki-org-note-style`
    - `field-headings` (anki-editor style): direct child headings named by Anki field (`Front`, `Back`, `Text`, ...)
    - `heading-body` (anki-helper style): heading title -> `Front`, subtree body -> `Back`; for Cloze, body -> `Text` and heading -> `Back Extra`
    - `ovcloze`: subtree body is segmented and exported to dedicated ovcloze model fields (`Title`, `Front`, `Original`, `Sequence`, `Full`, `Sources`, `Remarks`, `Settings`, `Extra`); the text is stored once, in `Original` — earlier versions also copied it into `Q1..Qn`, and those fields remain on existing note types but are no longer written
      - `Original` uses native `{{cN::...}}` cloze stream (unbounded card generation).
- Display behavior: cards use a +1 sliding window (up to 20 visible rows); `[Beginning]` appears when the original start is visible, and `[End]` appears when the original end is visible.
      - `paragraph` + `line_end=paragraph` renders paragraph blocks.
      - `line` renders per-line units (whitespace-only lines are skipped as segments, but blank-line gaps are preserved visually).
      - Segmentation/options: `ANKI_OVERLAP_MODE` (`auto` / `list` / `line` / `unordered` / `paragraph`), `ANKI_OVERLAP_LINE_END` (`line` / `punctuation` / `paragraph`), `ANKI_OVERLAP_CONTEXT`, `ANKI_OVERLAP_TEMPLATE_STYLE` (`anki` / `emacs-anki` / `overlapper`)
      - OVCloze-specific property mirrors: `ANKI_OVCLOZE_SOURCE`, `ANKI_OVCLOZE_LINE_END`, `ANKI_OVCLOZE_CONTEXT`, `ANKI_OVCLOZE_TEMPLATE_STYLE`
    - `overlapper`: dedicated Cloze Overlapper export/import model (`Original`, `Settings`, `TextN`, `Full`, optional `Back Extra`)
      - Uses the same segmentation/options keys (`ANKI_OVERLAP_*`) for source splitting and overlap context
    - `lpcg`: dedicated LPCG export/import model (`Line`, `Context`, `Title`, `Author`, `Sequence`, `Prompt`)
      - Uses the same segmentation/options keys (`ANKI_OVERLAP_*`) for source splitting and context window
    - Note-type provisioning: ovcloze / overlapper / lpcg model templates are auto-provisioned from Emacs when creating notes.
    - HTML conversion: enabled by default (`emacs-anki-org-export-note-fields-on-push`); set `ANKI_FORMAT: nil` on a subtree to send raw text
    - BEGIN_SRC fontifying in HTML export: when `emacs-anki-org-fontify-src-blocks` is non-nil and `htmlize` is available, source blocks are colorized using `emacs-anki-org-src-htmlize-output-type` (default `inline-css`)
    - If `htmlize` is outside current load-path (common in `-Q`/vanilla sessions), emacs-anki probes common ELPA/straight roots plus `emacs-anki-org-htmlize-search-paths`
    - Local media links in exported HTML are imported via bridge media API and rewritten to Anki tokens (`<img src="...">`, `[sound:...]`)
    - Org attachment links are supported in media rewrite (`attachment:foo.png`, `attachment:voice.mp3`)
    - Cloze authoring:
      - Native mode (`emacs-anki-org-cloze-syntax-style=native`): write `{{c1::...}}` directly
      - Native shorthand is also accepted and normalized: `{{term}}`, `{{term::hint}}`, `{{1::term::hint}}`, `{{c1::term::hint}}`
      - Emphasis mode (`...=emphasis`): configured emphasis markers (default `*text*`) are converted to incremental cloze in Cloze `Text` field
      - Cloze hints are preserved/supported: use native `{{c1::text::hint}}` or emphasis form `*text::hint*`
    - Inline Basic-card delimiters in `Front` text are supported when `emacs-anki-org-enable-inline-card-syntax` is non-nil:
      - Single-line: `>>`, `<<`, `<>`, `==`
      - Multi-line: `>>>`, `<<<`, `<><`
      - List/multiple-choice markers preserved for import-like authoring: `>>1.`, `<<1.`, `<>1.`, `>>A)`
- Export (async): `M-x emacs-anki-export-file` (formats: `apkg`, `colpkg`, `notes_txt`, `cards_txt`)
- Export (advanced, async): `M-x emacs-anki-export-file-advanced`
- Advanced import: `M-x emacs-anki-import-file-advanced` (update policy, scheduling/deck-config toggles, CSV delimiter/dupe/deck/tags)
- CSV metadata preview: `M-x emacs-anki-import-csv-preview` (column labels, parsed preview rows, detected delimiter enum)
- Advanced export: `M-x emacs-anki-export-file-advanced` (format-specific media/scheduling/legacy and text-column toggles)
  - Format selection guide:
    - Import: `emacs-anki-import-file` prompts format (`auto`, `package`, `csv/text`); `auto` resolves by extension (`.apkg/.colpkg/.zip` => package, others => CSV/text)
    - Export: `emacs-anki-export-file` always prompts format (`apkg`, `colpkg`, `notes_txt`, `cards_txt`)
    - Use advanced commands when you need explicit scheduling/media/deck-config or CSV delimiter/duplicate handling options
- Custom study/scheduling status:
  - Implemented: deck custom-study (`P` in deck view), browser selected-card custom-study (`P` in browser), filtered deck rebuild/empty/order-labels (`R/E/O`), card due-date override (`D`), interval-range reschedule (`K`), forget/reset (`F`), suspend/bury/unbury actions
- Plugins list: `M-x emacs-anki-plugins`
- Settings: `M-x emacs-anki-settings`

UI notes:
- Deck list is the first screen (Anki-like start flow).
- Each screen prints a one-line key guide in buffer body.
- `?` opens transient command menu, and right-click (`mouse-3`) opens mouse popup menu.
- Tag-edit key split is intentional: study uses `j/J`, while browser/card views use `t/T`.
- Leech toggles are informational tag edits; they do not reset lapse history.
- Script-template cards may include helper markup that is hidden in Anki WebView; terminal rendering now strips common helper blocks for cleaner fallback output.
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
  - `emacs-anki-auto-sync-quiet-seconds` (debounce bursty local edits/reviews before triggering sync)
  - `emacs-anki-auto-sync-on-exit`
- Dirty-state tracking is currently tied to review actions (answering/undo) to trigger periodic auto-sync when content changes.

## Architecture

- `lisp/emacs-anki.el` - Emacs UI, process client, flow orchestration
- `lisp/emacs-anki-ovcloze.el` - ovcloze segmentation, window-shift rendering, ovcloze note-type template spec
- `lisp/emacs-anki-cloze-overlapper.el` - overlapper export helpers and overlapper note-type template spec
- `lisp/emacs-anki-lpcg.el` - lpcg export helpers and lpcg note-type template spec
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
python3 -m unittest discover -s test -p "test_bridge.py" -q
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

## Incremental Reading

Read a long source, pull the parts worth keeping into extracts, and turn those
into cards, with everything scheduled by Anki.

- Start a session: `M-x emacs-anki-ir-read` (or `-read-articles`,
  `-read-extracts` to filter the queue)
- Sources: Org buffers, PDF (`pdf-view-mode`), EPUB (`nov-mode`), and web pages
  (`eww-mode`); each backend supplies its own region, read-point and split
  handling
- During a session: `C-c i e` extract, `C-c i c` cloze, `C-c i q` QA,
  `C-c i h` highlight, `C-c i x` ignore, `C-c i s` split
- Grading: `C-c g` good, `C-c a` again, `C-c l` later today
- Priority: `C-c i +` more important, `C-c i -` less important (0-100, lower is
  more important)
- Dashboard sidebar and `` ` `` for the session menu
- Look up the word at point, or the region, in the collection: `C-c i l` (or
  `L` in the session menu). Matching notes open in another window so the
  reading position is kept; a term no note holds is reported as such. Works on
  both backends.

**Splitting** (`C-c i s`) asks the active backend where the source divides — for
Org that is the child headings — and makes one extract per segment. Sources
whose backend reports no split points, and buffers with no IR backend at all,
say so rather than doing nothing.

**Priority drives review frequency**, not just today's ordering. Grading Good
grows the interval by a multiplier derived from the item's current priority, so
important material comes back sooner and background reading spreads out. The
multiplier spans `emacs-anki-ir-a-factor-min` to `emacs-anki-ir-a-factor-max`
(1.2 to 6.9 by default); that range is the empirical one mir.el and org-inc
both arrived at, not a published SuperMemo formula.

## Learning with Texts (LWT)

Look up an unknown word while reading, mark a learning status (1 = learning ...
5 = well-known), and push the term to the Anki collection as a `LWT-Term` note.
Sister to the Incremental Reading family: IR **prioritizes** documents and LWT
**processes** them — the two halves round-trip via
`emacs-anki-ir-register-term`, which is a no-op stub in v1 (the IR-side
priority-queue insert is a follow-up task; the signature is fixed here so LWT
does not have to change when the IR side lands).

- Enable the minor mode in any buffer: `M-x emacs-anki-lwt-mode` (buffer-local
  by default; enabling it in one buffer does NOT enable it in another)
- Look up the word at point: `C-c . l` (the only key the mode binds; region
  and minibuffer entry points are reached via `M-x`)
- Look up the active region: `M-x emacs-anki-lwt-lookup-region` (signals
  `user-error` when there is no region, or when the region is empty /
  whitespace-only)
- Look up a surface from the minibuffer: `M-x emacs-anki-lwt-lookup-minibuffer`
- The `*LWT-Lookup*` buffer is read-only: `n` / `p` (or `TAB` / `S-TAB`) move
  between entries, `l` returns to the source buffer, `q` quits
- Push the entry under point as a `LWT-Term` note: `p` (no status yet) or
  `1` ... `5` (mark the status AND push in one keypress; the field + tag
  converge in a single call to `emacs-anki-lwt-status-update`)

The push path uses the existing `emacs-anki-note-create` (no new RPC, no
separate code path) and registers the `LWT-Term` note type on first use via
the existing `emacs-anki-elisp-notetype-ensure`. Every `LWT-Term` note
syncs to AnkiWeb exactly like every other Anki card; there is no sidecar
SQLite, no sidecar session file, no extra `defcustom` blob.

**Note type** (`LWT-Term`, fields all overridable via the
`emacs-anki-lwt-notetype-fields` defcustom):

| Field | Source |
|---|---|
| `Word` | the looked-up surface |
| `Reading` | the entry's reading (EDICT / TSV `reading` column; blank when the backend does not supply one) |
| `Translation` | the entry's translation (the first gloss for EDICT; the `translation` column for TSV) |
| `Context` | the optional `Context hint: REGION` line shown in `*LWT-Lookup*` when the lookup came from a region (preserved when a follow-up `p` creates the card) |
| `Status` | `1` ... `5` when the push used a status key, empty when it used `p` (the field is the source of truth; the `LWT::status::N` tag is auto-derived) |
| `Session` | the buffer's `*LWT-Lookup*` session id (`<source>@<timestamp>`, computed from the source buffer's `buffer-file-name` basename or `buffer-name` as a fallback) — **plumbed but not yet written in v1**: a follow-up task wires the value into the push path; today the field is empty |

**Dictionary backends** are pluggable: v1 ships `edict` (JMDict line format)
and `tsv` (`word<TAB>reading<TAB>translation<TAB>context`); a user with a
different format adds a `cl-defmethod` for
`emacs-anki-lwt-dict-{load,lookup}` and selects their backend via
`emacs-anki-lwt-dict-backend`.

| Defcustom | Default | Purpose |
|---|---|---|
| `emacs-anki-lwt-dict-source` | `nil` | path to the user-supplied dictionary file (no dict is bundled; set this to your own EDICT or TSV file) |
| `emacs-anki-lwt-dict-backend` | `'edict` | selects the parser (`edict` or `tsv`, plus any `cl-defmethod` the user adds) |
| `emacs-anki-lwt-lookup-buffer-name` | `"*LWT-Lookup*"` | name of the lookup buffer |
| `emacs-anki-lwt-notetype` | `"LWT-Term"` | name of the note type the push path ensures and uses |
| `emacs-anki-lwt-notetype-fields` | `["Word" "Reading" "Translation" "Context" "Status" "Session"]` | field set in note-type registration order |

**No network calls** in v1 — audio, online definitions, and "fetch a word we
did not find" are deliberately out of scope until an explicit opt-in path is
added. A surface not in the dictionary shows "no entry for X" and the push
keypresses are inert (no note created, no error). A missing or invalid
`emacs-anki-lwt-dict-source` signals `emacs-anki-unsupported` naming the
variable to set, never a silent empty lookup.

**Reference implementation.** `refs/emacs-lwot/` is the same author's complete
LWT (32 modules, 38 ERT tests, all phases verified in Doom Emacs) with a
different storage architecture (org-mode SoT + SQLite cache + Anki push). It
is a **study target** for v1, not a competing implementation. v1 deliberately
defers the features that depend on the LWOT architecture:

- multi-word terms (2-9 tokens), parent / child term relationships, term tags
- per-language dict / note-type / deck config (v1 has a single backend symbol;
  the same shape is reachable today via `emacs-anki-lwt-dict-source` overrides)
- book tracking with reading position (`lwot-book.el` /
  `lwot-connection.el` for non-LWT-mode buffers)
- more dict backends (ecdict, goldendict, sdcv, web, + user `cl-defmethod`) —
  v1 ships `edict` + `tsv`
- TTS and translation backends — v1 stays offline
- vtable dashboard, transient menus, posframe popups, LUTE color palette
  (`lwot-faces.el`) — v1 has the `*LWT-Lookup*` buffer only
- the 30+ reading-mode keybindings LWOT ships (h/l word navigation, {/}
  sentence navigation, m multi-word, P parent, . transient, mouse-1/3,
  RET edit, a push, d dict, t TTS, T translate, M mark rest well-known) —
  v1 ships `C-c . l` in source buffers and `p` / `1`-`5` / `n` / `TAB` /
  `l` in `*LWT-Lookup*`

**Verification.** `scripts/verify-lwt-task-{1..9}.sh` covers the shipped
tasks; the latest `scripts/verify-lwt-task-9.sh` byte-compiles 6 files
(warnings as errors) and runs 11 dict + 20 lwt = 31/31 GREEN. A separate
end-to-end smoke test (`test/emacs-anki-lwt-e2e-test.el`, opt-in via
`EMACS_ANKI_REQUIRE_INTEROP=1`) is skipped by default so the regular
`emacs -batch` run stays fast and hermetic — it runs the full lookup →
push → status-update flow against a real Anki collection when the env var
is set.

## Gamepad input (Linux)

A wired Xbox / general gamepad can drive the same Anki review actions
keyboard does — grade again / hard / good / easy, show answer, undo,
deck browser up / down / select. The adapter lives in
`lisp/emacs-anki-controller.el` and reads events from a small stdlib
Python helper (`scripts/emacs-anki-controller-helper.py`) that opens
`/dev/input/js0..jsN` directly. No `pip install` is required and no
third-party Python dependency ships. The architecture and the
behavioral contract are documented in
[`docs/specs/2026-10-12-controller-integration-design.md`](docs/specs/2026-10-12-controller-integration-design.md)
and
[`docs/requirements/2026-10-12-controller-integration.allium`](docs/requirements/2026-10-12-controller-integration.allium);
the reference is the [Contanki](https://ankiweb.net/shared/info/1898790263)
addon (AGPL-3.0).

Enable with:

```elisp
(require 'emacs-anki-controller)
(setq emacs-anki-controller-helper-program
      (expand-file-name "scripts/emacs-anki-controller-helper.py"
                        (file-name-directory
                         (locate-library "emacs-anki-controller"))))
M-x emacs-anki-controller-mode
```

The default binding table routes A / B / X / Y / LB / UP in the
reviewer to the existing `emacs-anki-review-*` actions, A / UP / DOWN
in the deck browser to the existing `emacs-anki-browser-*` actions,
and START / SELECT to mode-toggle / bindings-help globally. Override
the table by setting `emacs-anki-controller-bindings` from your init
file — it is a defcustom alist of `(CONTEXT . ((EVENT . SYMBOL) ...))`
with per-context lookup and global fallback.

macOS / Windows are out of scope for v1: the helper emits
`STATUS unsupported` and the adapter shows a one-shot "controller not
supported on this platform" message. The mode stays on so a future
port can replace the helper without touching the Elisp side.

Verify locally with:

```sh
bash scripts/verify-controller-helper.sh
```

20 ERT tests + helper smoke (the smoke runs the helper for 1 s and
expects `STATUS unavailable` on a host without a gamepad).

## Memory Palace

`M-x emacs-anki-palace-open` walks a palace's loci in their defined order, and
`b` binds an item to the locus at point; binding onto an occupied locus names
what is already there and asks before replacing it.

Create one from org. A heading whose own drawer says `ANKI_STYLE: palace` is
the palace; its body is the setting, and its direct children are the loci in
walk order. A locus body is the item placed there, and `ANKI_SYMBOL` its
mnemonic. Run `M-x emacs-anki-org-sync-buffer`: it creates the "Memory Palace"
note type if it is missing, one note per locus, and records each note's id on
its heading so running it again updates rather than duplicates.

```org
* Childhood home
:PROPERTIES:
:ANKI_STYLE: palace
:ANKI_DECK: Palaces
:END:
The house on Elm Street.
** Front gate
** Hallway
Mitochondria
```

`emacs-anki-org-push-buffer` refuses a palace: it records no note ids, so a
second push would create every locus again and the palace could no longer be
opened. A palace always uses the "Memory Palace" note type, whatever
`ANKI_NOTE_TYPE` says around it, and a heading in any other style that names
that note type is refused. Anki -> Org import leaves palace notes in Anki and
says how many: it has no palace layout, and a locus written in another style
would come back with its position wrapped in HTML. If you already use a note
type called "Memory Palace" for something else, set
`emacs-anki-palace-note-type` to another name before creating a palace.

Reordering the headings and syncing again renumbers the walk. A locus with an
empty body sends no item, so syncing never erases one bound with `b`; a locus
whose body says something is rewritten from the file whenever its palace
changes, replacing what `b` put there. A palace with no loci, an untitled
palace or locus, two loci of the same name, a locus with headings under it, or
a palace name containing `"` stops the sync by name, before anything is
written. Inside a palace, every child is a locus: one that sets its own
`ANKI_STYLE` is refused too. Outside palaces, headings that cannot become
notes are still passed over as before.

Limits, stated plainly: it needs the Python bridge backend (`anki-native`) —
the pure Emacs backend cannot yet create notes, run the note-type query or
fetch the card it uses. Deleting a locus heading does not delete its note:
delete it in Anki too, or opening reports two loci on one position. Bodies and
titles are sent as written in org, so comment lines and link markup arrive as
text. A palace name containing `*` or `_` opens together with any palace those
wildcards match.

## Enhanced Cloze: uncover deletions one at a time

On an overlapping-cloze card, `v` uncovers the next hidden deletion on screen
and `V` uncovers the card's own, without turning the card or grading it. Set
`emacs-anki-study-enhanced-cloze` to start every front fully hidden — the
deletions just before the active one included — so no deletion answers another
before you have recalled it. This is the interaction of the Enhanced Cloze
addon; unlike that addon, the note's text is stored once. What you uncover
belongs to that showing of the card: a card that comes back after undo or in
relearning starts hidden again.

## Overlapping cloze: answered deletions stay visible

While studying an overlapping-cloze note, a deletion you have answered stays
shown on the note's later cards, even once the context window has moved past
it. The record is kept for the Emacs session only, so it starts fresh after a
restart. With Enhanced Cloze on, fronts start fully hidden regardless.

## AnkiConnect-compatible endpoint

`M-x emacs-anki-connect-start` answers AnkiConnect requests on
`127.0.0.1:8765` from the active backend, so tools that speak AnkiConnect can
use your collection without the Anki desktop app. It serves `version`,
`deckNames`, `findNotes`, `findCards`, `addNote`, `addNotes`,
`updateNoteFields`, `modelNames`, `modelFieldNames`, `notesInfo`,
`canAddNotes`, `canAddNotesWithErrorDetail`, `storeMediaFile`, `cardsInfo`,
and `multi` — enough for Yomitan's popup to add a card with its duplicate
badge and its media, which is what the last eleven of those were added for
(see `docs/research/2026-09-15-yomitan-ankiconnect-actions.md` and
`docs/specs/2026-09-15-connect-yomitan-design.md`). Every action but
`version` needs the Python bridge. Anything else — `guiBrowse`,
`guiEditNote`, `sync`, `apiReflect`, and the rest of AnkiConnect's surface —
is refused by name.

A request whose own `version` is four or below (AnkiConnect's default when
a request carries none) gets the bare result on success, not the
`{result, error}` envelope higher versions get — Yomitan sends two, and
treats any `error` member present, even `null`, as a failure. A refusal is
always the enveloped `{result: null, error}` shape, regardless of version.
`multi` runs each of its own `actions` the same way a top-level request
would be, so each one's own `key` and `version` — not the outer request's —
decide its key check and reply shape.

`addNote` and `addNotes` both check `notes_can_add` before writing anything,
matching AnkiConnect's own `addNote`/`createNote`, which raises before
`collection.addNote` runs on exactly the same reasons (unknown note type or
deck, an empty first field, a duplicate without `options.allowDuplicate`).
`addNote` signals that refusal's own error text; `addNotes` checks and
creates each note in request order, one at a time — not the whole batch
checked before any of it is created — so two duplicates of each other in the
same batch are not both written; a refused note answers null without ever
reaching `note_create`, leaving the rest of the batch unaffected. A note
whose field name matches its note type only case-insensitively (`front` for
`Front`) is remapped onto the real name before `note_create` sees it, so a
note the precheck allowed does not then fail creation over letter case.
`note_create` and `notes_create_batch` themselves are unchanged -- their own
existing callers still see the same behaviour; only this endpoint's path to
them now asks first. A request whose `version` member is present and is not
a JSON integer is refused before any action runs, rather than after.

It follows AnkiConnect's own access rules: requests without an `Origin`
(local programs) are served; web pages are refused unless their origin is in
`emacs-anki-connect-cors-origins`, which by default admits localhost and
browser extensions — and, while `http://localhost` is in it, also
`http://127.0.0.1` on any port and `https://127.0.0.1`, since that is what a local page one tab over
is often served from; `emacs-anki-connect-api-key` can require a key (an
empty string does not count as one); listening on a non-loopback address is
refused unless a key is set. This is not a defence against DNS rebinding: a
request's `Host` header is never checked against `emacs-anki-connect-host`,
so it relies entirely on the Origin allowlist above and on a browser always
attaching an Origin header to a cross-origin request.
`emacs-anki-connect-max-connections` bounds how many connections may be open
at once (503 past it); every note added through it is reported in the echo
area. `emacs-anki-connect-max-request-bytes` (32 MiB by default) bounds one
request's size (413 past it) once its headers are complete — a large
`storeMediaFile` body arrives in many chunks, accumulated without
re-copying what has already arrived on each one, so this limit is actually
reachable rather than the connection resetting partway through.
`emacs-anki-connect-max-header-bytes` (64 KiB by default) separately bounds
the header-only phase before that (431 past it), far smaller than the
whole-request limit, since a connection sending nothing but header-shaped
bytes should never need anywhere near that much room.
`emacs-anki-connect-idle-seconds` (10s default) resets on every chunk
received, so it bounds how long a connection may go *without* sending more
of its request, not the whole transfer, while
`emacs-anki-connect-max-request-seconds` (180s default) separately bounds
one connection's total lifetime once its headers are complete, regardless
of how often it keeps making progress; `emacs-anki-connect-max-header-
seconds` (10s default) bounds the same thing for the header-receiving phase
specifically, well below the whole-request cap, so a connection trickling
only header bytes cannot hold a slot for anywhere near as long as one
already sending a large body. `emacs-anki-connect-multi-max-actions` (1000
default) bounds how many actions one `multi` request may name, since Emacs
is single-threaded and would otherwise block on running an unbounded number
of them; a `multi` naming another `multi` among its own actions is refused
outright, since that cap otherwise checks each nesting level independently
and never sees the true total. `emacs-anki-connect-cards-info-max-ids` (200
default) separately bounds one `cardsInfo` call's own `cards` array, since
each id named is one backend RPC that renders both sides' HTML; and
`emacs-anki-connect-multi-max-elements` (2000 default) bounds the total
cost `multi`'s own actions would use if they ran (a `cardsInfo`/`addNotes`
action costs its own array's length, everything else costs 1) — neither
the action-count cap nor the per-`cardsInfo`-call cap alone stops many
actions each just under its own limit from adding up to tens of thousands
of backend calls in one request. Every connection's action runs one at a
time, across the whole endpoint — a second connection's request completing
while an earlier one is still being answered is queued rather than run
immediately, up to `emacs-anki-connect-max-queued-requests` (64 default,
503 past it) — so two callers racing an identical `addNote` or `addNotes`
cannot both see no duplicate yet and both write one. A connection that
hangs up while its request is still waiting its turn in that queue has its
entry dropped immediately, rather than held until the drain reaches and
skips it. It is never started automatically — `M-x emacs-anki-connect-stop`
stops it.

The Python bridge process (`scripts/emacs_anki_bridge.py`) guarantees that
the only thing it ever writes to the stream `emacs-anki-start` reads as its
JSON-lines reply protocol is its own serialized reply, one line per
request — even when the process that spawns it merges the bridge's stderr
into the same stream (as happens today, since that `make-process` call
carries no `:stderr`): the bridge detects that at startup and severs its
own stderr from it, so a value that reaches an exception message verbatim
(an unknown `modelName`, say) can never forge a reply to a different,
concurrently in-flight request by embedding what looks like one.

The bridge's own collection language is always English, independent of the
host process's locale (`LANG`/`LC_ALL`), since every RPC and every caller of
this endpoint is written against the English deck/note-type names and error
text; a fresh collection's default deck is `"Default"`, never a translated
name, regardless of where Emacs itself is running.

## Image Occlusion

Two note formats are supported:

- **Anki's built-in Image Occlusion** (`Occlusion` field). Geometry is stored
  normalised to 0.0-1.0 against the image, and `oi=1` on every shape means
  "hide the other masks too"; the key is absent for "hide only this one". Both
  conventions follow Anki's own encoder, so notes round-trip in either
  direction.
- **Image Occlusion Enhanced** (SVG mask files), kept for compatibility.

Notes written by earlier emacs-anki versions used a non-standard marker for
hide-one and are still read as the mode they meant, so no re-creation is
needed. New notes use Anki's encoding.

In a graphical frame, masks are composited onto the image for review, and
`M-x emacs-anki-image-occlusion-create` opens a mask editor (rectangles,
ellipses and freehand paths drawn with the mouse; `#` sets cloze order, `g`
groups, `?` lists the keys).

In a terminal — including `emacs -nw` on a build that could draw images — the
same card is shown as text: the image's name, which card of how many, the
mode, and on the back the Remarks, Sources and Back Extra. You are asked about
a region by its card number rather than by seeing it.

Authoring in a terminal goes through org. Run
`emacs-anki-image-occlusion-create` from an org buffer and it inserts a
heading for the chosen image with an empty masks block. Write one mask per
line, in image pixels, and export the heading as usual:

```org
#+begin_io_masks
(:id 1 :type rect :x 240 :y 14 :width 217 :height 123)
(:id 2 :type ellipse :cx 1142 :cy 70 :rx 66 :ry 67)
#+end_io_masks
```

Outside org the command refuses and says so, rather than opening an editor
that cannot draw.

**Auto-masking from OCR.** `M-x emacs-anki-io-ocr-fill-masks`, run at an
Image Occlusion heading, reads `ANKI_IO_IMAGE`, runs local `tesseract` on it
*first*, and only then decides whether to write: if OCR finds nothing, the
existing `#+begin_io_masks` block (if any) is left exactly as it was and
nothing is written. If OCR does find masks and the block already holds one
or more, you are asked before they are replaced, told how many OCR found.
Each mask's recognized text goes into `:ocr-text`, not `:label` — `:label`
is rendered as visible text on top of the mask in IOE's exported image, so
putting OCR's own recognized text there would print the answer directly
onto the occlusion meant to hide it; `:ocr-text` stays in the org source for
a reviewer to read without opening the image, and is never drawn. It needs
no graphical frame and sends nothing anywhere: the image never leaves this
machine.

```elisp
(setq emacs-anki-io-ocr-lang "eng")               ; must be installed: tesseract --list-langs
(setq emacs-anki-io-ocr-min-confidence 60)        ; tesseract's own 0-100 scale
(setq emacs-anki-io-ocr-margin 4)                 ; pixels of padding per side
(setq emacs-anki-io-ocr-psm 12)                   ; page segmentation mode; needs osd.traineddata
(setq emacs-anki-io-ocr-merge-max-gap-ratio 1.5)  ; only at a page mode such as 6: how far below a wrapped label's continuation may sit
```

The command refuses by name, before OCR runs, if `tesseract` or the
configured language is missing (`tesseract --list-langs` lists what is
installed), if `ANKI_IO_IMAGE` is not a recognized image file extension, or
if an existing `#+begin_io_masks` block exists but cannot be read as masks
At the default page segmentation mode (12) every recognized line is its own
mask, so a label that wraps onto two lines gives two masks; join them by
writing one `rect` covering both in the block.  Mode 6 merges wrapped labels
but also joins table rows, captions and stacked labels into one mask.
(a distinct refusal from there being no block at all). `emacs-anki-io-ocr-psm`
defaults to `12`, "sparse text with OSD" — this needs `osd.traineddata`
installed alongside your language pack, or tesseract itself fails at run
time. Limits: only the language packs you install are recognized — this
project ships none; rotated or vertical text is not detected, since
tesseract's box output is axis-aligned only; a leader line or ruled line
that tesseract misreads as a word is filtered by having no letter or digit
in it, which also drops a genuinely symbol-only label if one exists; the
underlying `call-process` is synchronous, so a large image blocks Emacs for
a couple of seconds rather than running in the background.

Proposing masks with an LLM's judgment on top of OCR's boxes, so a mask can
cover something OCR alone would miss, is designed
(`docs/research/2026-09-13-image-occlusion-llm-design.md`) but not built: it
sends images to an external model, and its first step is a measurement you
run with your own key.

## Backends

`emacs-anki` can reach a collection two ways.

```elisp
(setq emacs-anki-backend 'anki-native)  ; default: Python bridge, official anki package
(setq emacs-anki-backend 'emacs-anki)   ; pure Emacs Lisp, no Python at all
```

The default is unchanged and needs the Python bridge described under
Requirements.

The pure Emacs backend needs no Python and no Anki installation. It reads a
collection with Emacs 29's built-in SQLite, and it owns **schema 11** -- the
format a sync server hands back over the uncompressed request path (see
Syncing without Anki; the server is current AnkiWeb, only the request shape
is the older one).

**It can fetch its own collection.** `sync_login`, `sync_start` and
`sync_run` are served, so an install with no collection can download one --
from a self-hosted server straight away, or from AnkiWeb once you have run
the probe described under Syncing without Anki. Until then AnkiWeb is not
contacted at all, which is deliberate: see that section for why.

Set `emacs-anki-collection-path` for it: unlike the bridge, it cannot discover
a collection on its own, because discovery means reading Anki's own profile
database. **Set `emacs-anki-backend` first.** The default backend is the
bridge, and pointing the bridge at a schema-11 file upgrades that file to
schema 18 permanently -- destroying the one thing this backend can read.

Two limits worth knowing before switching:

- **A collection made by desktop Anki is schema 18 and is refused**, by version
  number, naming the backend that can serve it.
- **Opening a schema-11 collection with desktop Anki or the bridge upgrades it
  to schema 18 permanently**, and the Emacs backend then refuses it. There is no
  way back for that file.

**It can be studied from.** `study_next` and `study_answer` are served, so a
collection can be reviewed with no Anki installed at all. Scheduling is FSRS,
from the reference implementation vendored at `lisp/vendor/fsrs.el`, and it
agrees with Anki 26.8.1 to four decimal places on every button -- the
comparison is in `docs/research/2026-09-14-fsrs-in-anki-schema.md`. The state
it writes is the state Anki keeps: the memory state in `cards.data`, the day
number or epoch second in `cards.due` that the card's queue calls for, and a
row in `revlog` for every answer.

One difference on purpose: Anki spreads each interval by a random few percent
so that cards learned together do not return together, and this does not. The
interval given is the centre of what Anki would draw.

Cards are rendered from the notetype's own templates, and the six constructs
the default notetypes use -- `{{Field}}`, `{{FrontSide}}`, both conditionals,
`{{cloze:}}` and `{{type:}}` -- come out byte for byte as Anki renders them.
A template asking for anything else, `{{furigana:}}` among them, is refused by
name rather than shown with a hole where the filter was.

**It can be edited.** `note_update` changes a note's fields and tags, refiles
it under the text Anki would sort it by, and generates the cards its new
contents call for -- a cloze deletion added, a conditional field filled. It
removes none: a card whose reason to exist an edit took away stays, because
Anki keeps it too and deleting it is something a user asks for through a
separate tool.

Verified by letting Anki judge. Its database check is what notices a sort
field derived the wrong way, a checksum that matches nothing, or a card that
should exist and does not; a collection edited here gives it nothing to
repair.

It currently serves 16 of the 47 API names the bridge dispatches:
`bridge_ping`, `config_get`, `deck_tree_flat`, `stats_report`,
`browser_search`, `study_next`, `study_answer`, `note_create`, `note_update`,
`notes_create_batch`, `notes_update_batch`, `notes_delete`,
`note_type_ensure`, `sync_login`, `sync_start` and `sync_run`. Every other
operation is refused by name rather than answered with something empty.

Making a note writes what Anki writes: a card for every ordinal its content
earns, sharing one new-card position, and card 0 for a note that earns none.
A deck named but missing is created with its parents. A removal leaves a
grave per row so the next sync tells the server. A note type named by a spec
(`note_type_ensure`, or `noteTypeSpec` on `note_create`) is created with the
`req` Anki would compute from its templates, and an existing one has its
template text and css updated; a change that would need a full sync --
adding or removing a field, template or cloze kind -- is refused, so Memory
Palace creation and org push work without the bridge.

Search compiles the subset it can answer honestly -- `deck:`, `tag:`, `is:`,
`-` negation, quoted phrases and bare text -- and refuses the rest, `prop:`
among them, by naming the term. A term it cannot compile is never dropped: a
dropped term answers a different question and reports it as success.

**It syncs in both directions.** Cards, notes, reviews, deletions, and the
notetypes, decks, deck configurations and tags changed here all go up; a
collection studied in Emacs stays in step with its server and with every
other device on it. Verified against Anki 26.8.1's own sync server: a card
answered here is on the server afterwards, and a second client downloading
the collection finds the review with the same button and the same ease
factor Anki would have written.

**Media travels both ways.** Images and sounds are fetched into
`collection.media` beside the collection, which is where the frontend already
looks, so a card that references a picture shows one -- and a file you copy
into that folder yourself is uploaded on the next sync, which is how media
gets into a collection when there is no editor. Verified against Anki 26.8.1's
own sync server in both directions: an image another client uploaded is on
disk here afterwards, and one put here reaches Anki's own client, compared by
its bytes rather than by its name.

Anki's media archives are stored rather than compressed, which is what makes
this possible at all -- `.apkg` import and export stay impossible, because
those are deflated and Emacs can decompress gzip and compress nothing.

Three limits remain, stated rather than discovered:

- **Media is matched by name and content, not by reference.** A file nothing
  references still syncs, and a reference with no file is still a broken
  image. Anki's "check media" is a separate job this does not do.
- **A full download still refuses while anything is waiting.** Taking the
  server's copy replaces the file, and rows that have reached nobody go with
  it. Sync incrementally first -- that is what sends them.
- **A media file is read whole.** Anki caps a file at 100 MiB and an archive
  at 2.5 MB, so an archive stays small; one enormous file would not.

Deck counts match Anki's in one way and differ in another, and both matter when
reading the table:

- A parent deck's counts **include** what is due in its children, as Anki's do.
- They are **not capped** at each deck's configured daily limit, which Anki's
  deck list does apply. A deck holding more than its limit therefore shows the
  larger, true number. The deck table says so in its header line while this
  backend is active.

The backend that holds the collection is enforced on every request, not when
the option is assigned, so `setq`, `let` and Customize all behave the same way.
Selecting the Emacs backend while the Python bridge is running is refused with
a message naming `emacs-anki-stop`: the bridge may be midway through a sync,
and killing it from inside a deck list would be the worse surprise. Selecting
the bridge releases the Emacs backend's handle automatically, since it only
reads.

## Syncing without Anki

The pure Emacs backend syncs by asking the server in an older way.

Anki's current protocol compresses every request and response with zstd.
Emacs decompresses gzip and compresses nothing at all, so that path is closed
to it. The server still answers a request sent as `multipart/form-data` with
the field `c` set to `0`, which means "not compressed" -- and because that
shape predates the current collection format, the collection it hands back is
**schema 11**, the one this backend owns. Avoiding compression and avoiding
protobuf turn out to be the same decision.

To be clear about what is old: the server is AnkiWeb, current and live. Only
the shape of the request is the older one.

**AnkiWeb is not contacted until you say it works.** Anki's own sync server
answers this path -- measured -- but sync.ankiweb.net is closed source and
free to have dropped older clients. Sending your password to find out is the
wrong way round, so the backend refuses first:

```bash
emacs -Q --batch -l scripts/verify-ankiweb-sync-path.el
```

The probe asks for a host key and then for metadata. It uploads nothing,
downloads no collection, and changes nothing on the server or on disk. Your
password is taken from `auth-source` or an unechoed prompt, never written to
disk, never printed, and cleared as soon as the login is done. If it passes:

```elisp
(setq emacs-anki-sync-ankiweb-verified t)
```

A server that is not AnkiWeb needs none of this -- choosing it already
answered the question. Anki ships one you can run yourself:

```bash
SYNC_USER1=me:secret SYNC_BASE=~/ankisync SYNC_HOST=127.0.0.1 SYNC_PORT=27701 \
  python -c 'from anki.syncserver import run_sync_server; run_sync_server()'
```

```elisp
(setq emacs-anki-sync-endpoint "http://127.0.0.1:27701/")
```

### What syncing does, and does not, do

- **Downloads.** With no collection, or when the server's copy is the one to
  take, it fetches. The file is verified before it replaces anything, and
  written beside the target and renamed, so an interrupted transfer cannot
  leave half a collection where a whole one was.
- **Does not upload.** A collection edited in Emacs cannot be sent back yet.
  Nothing here can lose data on the server, because there is no path that
  writes to it -- not because uploading is disabled somewhere.
- **Does not sync incrementally.** When both sides have changed it says so
  and stops. It will not stand in a full download for an incremental sync:
  that would discard what you changed here.
- **Does not sync media.** Images and audio resolve only if the files are
  already present.

## License

emacs-anki is licensed under the **GNU Affero General Public License, version 3
or later** (`LICENSE`).

Anki itself is AGPL-3.0-or-later, and the pure-Emacs backend follows
Anki's collection schema and sync protocol, so the project adopts the same
licence rather than a weaker one. Any code derived from Anki or from a
third-party Anki implementation must keep its original copyright and licence
notices alongside the derived work.

Vendored third-party files under `lisp/vendor/` keep the licence they shipped
with; see each file's own header.
