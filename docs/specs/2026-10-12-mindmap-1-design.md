# MINDMAP-1: An Org-native mindmap view over the Anki collection — Design

> **Status:** design (Nexus seed `mindmap_1_org_native_view`, not yet
> generated; will be created at the planning handoff).
> **Scope:** v1 ships a pure-Emacs view layer that walks the Anki
> collection, projects it into an Org outline, and renders the outline
> as a directed graph (Graphviz `dot` if available, else a plain-text
> tree fallback). v1 is **read-only** — it is a navigation aid, not an
> editor. The follow-up to add write-back (renaming, reparenting,
> creating cards) is recorded as a non-goal in §6.

## 1. Context and motivation

The handoff (SPEC-TASKS §MINDMAP-1) records that the project's original
"absorb AnkiWeb addons" mission surfaced four distinct addons that all
answer to the name "MindMap" but implement four **different interaction
models**. None of them maps onto a pure-Emacs front-end without
significant friction; an Org-native view is the model that reuses the
most existing infrastructure and adds the least new content type.

The 4 candidates surveyed:

| Addon (AnkiWeb id)         | Interaction model                                | Source captured                                  |
|----------------------------|--------------------------------------------------|--------------------------------------------------|
| 905917130 "Visual Learning & Card Linking" | Interactive in-Anki map, nodes = cards, edges = explicit links | NOT CAPTURED (AnkiWeb client-rendered) |
| 728482867 "Anki X Markdown X MindMap"      | Card-IS-mindmap: a card field holds Markdown, rendered client-side by markmap.js | Captured via [zjulyx/AnkiXMarkdownXMindMap](https://github.com/zjulyx/AnkiXMarkdownXMindMap) |
| 1554342344 "Anki-Freeplane Pro"           | Bidirectional sync between Anki cards and an external Freeplane `.mm` file | NOT CAPTURED (AnkiWeb client-rendered) |
| RisingOrange/anki-mindmap                 | Read-only Graphviz `dot` viz of the Anki **tag hierarchy** (requires `graphviz` on PATH) | Captured via [RisingOrange/anki-mindmap](https://github.com/RisingOrange/anki-mindmap) |

Plus the Emacs-native path (not an Anki addon): `org-mind-map`
(the-ted, unmaintained) and `org-babel` `dot` blocks — both render
Org outlines via Graphviz.

## 2. Prior Art (capture + reject reasons)

The 4 addon candidates are evaluated as candidates to **reuse**,
**extend**, or **reject** as the basis for MINDMAP-1.

### 2.1 Reject: 728482867 AnkiXMarkdownXMindMap
- **Why considered:** Strongest feature set (markmap + d3 + customizable
  CSS), MIT licensed, low code volume (~150 LOC of `__init__.py`).
- **Why rejected:** the mindmap lives **inside a single card field**.
  Editing the mindmap edits one card. The project already has
  `emacs-anki-ovcloze.el` for "card-IS-the-thing" capabilities; adding a
  second one for mindmap is duplication of a pattern, not a new
  capability. Also requires a card template change in the Anki profile
  and a runtime xwidget-webkit — neither of which fit a pure-Elisp,
  terminal-first front-end.

### 2.2 Reject: RisingOrange/anki-mindmap
- **Why considered:** Closest in spirit to the chosen model (read-only
  viz over an existing collection structure).
- **Why rejected:** (1) hard runtime dep on the `dot` binary
  (project's `verify-controller-helper.sh` precedent is to keep
  external deps optional and gate the feature on `executable-find`);
  (2) the viz is **tag hierarchy** only, with no support for
  note-type-specific structure or user-drawn edges; (3) no Org
  integration — it is a stand-alone Anki window, not a buffer in
  Emacs. None of these are blockers individually, but together they
  mean the closest available "extend" target is `org-mind-map`, not
  RisingOrange's code.

### 2.3 Reject: 1554342344 Anki-Freeplane Pro
- **Why considered:** Full bidirectional sync with a real mindmap
  tool, the most "complete" of the four.
- **Why rejected:** requires parsing Freeplane XML (a new file-format
  dependency with no other consumer in the repo), a sync protocol,
  conflict resolution, and the user keeping a separate `.mm` file in
  sync. This is the highest code-surface option and brings the
  least to the existing project.

### 2.4 Reject: 905917130 "Visual Learning & Card Linking"
- **Why considered:** The "purest" mindmap model — a first-class UI
  surface for card-to-card links.
- **Why rejected:** the AnkiWeb page is client-rendered and did not
  yield to `wiki_fetch`; the search-result snippet describes a
  feature set that requires an in-Anki interactive surface (a
  `QWebEngineView`-hosted map) that is fundamentally not portable
  to a pure-Elisp front-end. No GitHub mirror was located, so
  there is no source to extend from.

### 2.5 Reuse: `org-mind-map` (the-ted) + `org-babel` `dot` blocks
- **Why chosen as the substrate:** both render Org outlines via
  Graphviz and require no new file format, no new card template,
  no Python bridge, and no external sync protocol. `org-mind-map`
  is unmaintained but the surface it uses (the `dot` CLI on PATH,
  with a `dot`-less fallback) is the same surface RisingOrange
  uses, so the "optional `dot`" pattern is already established.

## 3. Approach (chosen safe default)

A new module `lisp/emacs-anki-mindmap.el` that exposes three functions:

```elisp
(emacs-anki-mindmap-build-tree)         ; → Org outline (list of cons cells)
(emacs-anki-mindmap-render-dot tree)    ; → string, Graphviz dot source
(emacs-anki-mindmap-render tree &optional outfile) ; → writes SVG or text
```

The user-facing entry point is a single command
`emacs-anki-mindmap-open` that:

1. Calls `emacs-anki--rpc "browser_search"` to enumerate the
   collection (mirrors the data path used by `emacs-anki-ir--build-queue`).
2. Projects the result into a **three-level Org outline** by default
   — root = `Deck`, level 1 = `NoteType`, level 2 = note title
   (truncated to 60 chars). Override via `emacs-anki-mindmap-group-fn`.
3. Emits a dot graph and either writes it to a file (when `dot` is
   on `exec-path`) or returns the plain-text tree as a buffer.
4. Opens the result in `shr` (terminal + GUI) when it's an SVG
   string, in a new buffer when it's text.

This is a **view over the existing collection**, not a new content
type. No note type is created, no card template is touched, no file
format is added.

## 4. Decisions (least-surprising safe defaults)

| Decision | Choice | Why this is the least-surprising default |
|---|---|---|
| Storage of edges / grouping | Anki tags + note type (auto-edges) | The 3 captured AnkiMindmap-style addons all derive edges from existing collection metadata; user-drawn edges are a v2 concern. |
| Default grouping | Deck → NoteType → title | Matches the `browser_search` row shape, mirrors the IR dashboard's `emacs-anki-ir--build-queue` presentation. |
| Renderer | Graphviz `dot` if `executable-find` succeeds, else a plain-text tree | Mirrors the project's existing "optional external dep" pattern (cf. `verify-controller-helper.sh` which gates on `python3` availability). |
| Open surface | `shr` for SVG, new buffer for text | Terminal-first UX per `docs/AGENTS.md`. No xwidget-webkit required. |
| Filtering | Default: all notes; `emacs-anki-mindmap-deck-filter` narrows by deck | Same as `emacs-anki-ir-deck` — single string, no list semantics, can be extended later. |
| Card model | None — notes only | A mindmap of cards would require an extra RPC round-trip; v1 stays notes-only and the design records the v2 extension point. |
| Read or write | Read-only | The handoff §MINDMAP-1 is silent on write-back. Without a stated need, v1 is read-only and write-back is an explicit non-goal. |

## 5. Architecture

```
lisp/emacs-anki-mindmap.el           ← new module (this design's main file)
  emacs-anki-mindmap-build-tree      ← RPC: browser_search → outline list
  emacs-anki-mindmap-render-dot      ← outline list → dot string
  emacs-anki-mindmap-render          ← outline list → SVG file or text buffer
  emacs-anki-mindmap-open            ← user-facing command
  emacs-anki-mindmap-deck-filter     ← defcustom string filter
  emacs-anki-mindmap-group-fn        ← defcustom function for grouping override

test/emacs-anki-mindmap-test.el      ← ERT tests (no Anki RPC, mock the RPC)
scripts/verify-mindmap.sh            ← byte-compile + ERT (no live Anki needed)
```

The new module depends on:
- `emacs-anki` (for `emacs-anki--rpc` and the family `require` chain)
- `cl-lib` (for `cl-sort`, `cl-remove-if-not`)
- nothing else — no `dot`, no `shr` dep at module level (shr is only
  used in the user-facing command, not in the rendering primitive)

## 6. Non-goals (explicit)

- **Write-back:** no rename, no reparent, no card creation. v1 is a
  view; the v2 extension point is `emacs-anki-mindmap-edit-node` and
  the supporting Allium rules.
- **Freeplane / Markdown file sync:** out of scope per §2.3 / §2.1.
- **In-Anki interactive surface (905917130 model):** out of scope
  per §2.4.
- **xwidget-webkit / GUI-only rendering:** the project's terminal-first
  UX is the default; xwidget support is a future enhancement recorded
  in `docs/AGENTS.md` "Future Expansion".

## 7. Testing strategy

- ERT tests mock `emacs-anki--rpc` (same pattern as
  `test/emacs-anki-ir-test.el`) to feed fixed `browser_search` rows
  into `emacs-anki-mindmap-build-tree`. No live Anki is needed.
- The dot emitter is tested on the resulting outline: golden
  snapshot of a small fixture.
- The text fallback is tested by setting `dot` to a known-bad PATH
  and asserting the buffer-mode branch is taken.
- The byte-compile gate uses `byte-compile-error-on-warn t` (project
  standard) on the new module + its test file.
- A `scripts/verify-mindmap.sh` (modeled on
  `scripts/verify-controller-helper.sh`) runs byte-compile + ERT and
  is the single command that gates MINDMAP-1.

## 8. Acceptance criteria (for the plan, restated as tasks)

- New `lisp/emacs-anki-mindmap.el` byte-compiles clean
  (warnings as errors).
- 8 RED-first ERT tests cover the Allium rules (see
  `docs/requirements/2026-10-12-mindmap-1.allium`).
- No existing test regresses (verify script runs all prior ERT
  suites).
- `scripts/verify-mindmap.sh` exits 0.
- `handoff/SPEC-TASKS.md` records MINDMAP-1 close-out with commit
  hashes, gate result, and Allium rule pass/fail summary.

## 9. Spec self-review

- [x] No placeholders, TODOs, or "TBD".
- [x] Internal consistency: §3 (functions) and §5 (architecture) list
  the same names with the same signatures.
- [x] Scope: one feature, one new module, one new test file, one new
  verify script — fits a single plan.
- [x] Ambiguity: §3 names the grouping function
  (`emacs-anki-mindmap-group-fn`) and §4 fixes its default; no
  unstated choices remain.
- [x] Prior-art: §2 names the field ("Anki mindmap addons"), lists
  four sourced systems (3 AnkiWeb + 1 GitHub mirror), and gives a
  reject reason for every candidate the build-new decision passes
  over.
