# IR Dashboard Design Spec

## Overview

SuperMemo-style dashboard for emacs-anki Incremental Reading. Provides three modes: standalone browser, session sidebar, and outstanding queue. Data sourced from Anki with lazy org file access.

## Modes

### Standalone Mode
- Entry: `M-x emacs-anki-ir-dashboard`
- Full-window buffer `*IR Dashboard*` for browsing/managing the entire IR collection
- Four views switchable by keys: Contents, Outstanding, Pending, Dismissed
- Statistics toggle overlays summary at top of any view

### Sidebar Mode
- Automatically opens as `side-window` when an IR session starts
- Shows: current queue position, queue preview, current article's child tree
- Updates in real-time as user navigates cards and creates extracts/clozes
- Closes when IR session ends

### Outstanding View (within Standalone)
- Shows only today's due items in priority order
- `RET` starts an IR session beginning at the selected item
- Session end returns to dashboard with auto-refresh

## Architecture

### File Structure
```
lisp/emacs-anki-ir-dashboard.el   # Single file, all dashboard logic
```

Loaded via `(require 'emacs-anki-ir-dashboard)` from `emacs-anki-ir.el`.

### Data Layer

#### New Bridge API: `ir_all_cards`
Same as `ir_due_cards` but without the due-date filter. Returns all IR Meta cards including suspended (done/dismissed). Single RPC call fetches the complete dataset.

Returns per card:
- `cardId`, `noteId`, `modelName`, `fields` (all IR Meta fields), `due`, `queue`, `type`, `tags`

IR Meta fields include: `IRType`, `Title`, `OrgID`, `ParentOrgID`, `SourcePath`, `RefTitle`, `RefAuthor`, `RefSource`, `IRPriority`, `IRInterval`, `IRAFactor`, `IRReviewCount`, `IRStatus`, `IRReadPoint`, `IRCreated`, `Content`.

#### Item Struct

```elisp
(cl-defstruct emacs-anki-ir-dashboard-item
  card-id note-id
  ir-type          ;; "article" | "extract" | "cloze" | "qa"
  title org-id parent-org-id
  priority status interval a-factor
  review-count created
  ref-title ref-author ref-source
  due queue tags
  children         ;; list of child items
  expanded-p)      ;; tree fold state
```

#### Data Flow
1. `ir_all_cards` RPC → all IR Meta cards (1 call)
2. Build hash-table by OrgID
3. Link children via `ParentOrgID` → parent's `children` slot
4. Root items (no ParentOrgID) = Articles
5. Cloze/QA children: lazy-loaded from org files when node expanded (via `ANKI_IR_FROM` property)

#### Cache
- `emacs-anki-ir-dashboard--cache`: fetched items
- `emacs-anki-ir-dashboard--cache-time`: timestamp
- Reuse if < 60 seconds old
- `g` key forces re-fetch

### Rendering (ewoc)

Single ewoc instance manages the buffer. Each node's data is a `emacs-anki-ir-dashboard-item`.

#### Pretty-printer: `emacs-anki-ir-dashboard--pp`

Type-specific multi-line rendering:

```
;; Article (depth 0)
▼ ● Spaced Repetition History              P:30  ↻8.0d  ★3
    Piotr Wozniak · supermemo.com
    #srs #memory

;; Extract (depth 1, indented 2 spaces)
  ▼ ◐ Wozniak invented SuperMemo...        P:45  ↻2.0d  ★0

;; Cloze/QA (depth 2, indented 4 spaces)
    ◻ Cloze: SM-2 algorithm
    ◻ QA: When was SuperMemo created?
```

Outstanding view uses flat numbered list:
```
  1. ● Spaced Repetition History            P:30  ↻8.0d  due:today
  2. ◐ Wozniak invented SuperMemo...        P:45  ↻2.0d  due:today
```

Statistics section (toggled):
```
╭─ Statistics ─────────────────────────────────╮
│ Articles: 12 (8 active, 3 done, 1 dismissed) │
│ Extracts: 8  (6 active, 2 done)              │
│ Clozes:   15   QAs: 4                        │
│ Due today: 5   Avg interval: 4.2d            │
│ Total reviews: 47                            │
╰──────────────────────────────────────────────╯
```

#### Icons

| Symbol | Meaning |
|--------|---------|
| `●` | Article |
| `◐` | Extract |
| `◻` | Cloze / QA |
| `▼` | Expanded (has children) |
| `▶` | Collapsed (has children) |
| `✓` | Done |
| `✗` | Dismissed |

#### Faces

| Face | Purpose |
|------|---------|
| `emacs-anki-ir-dashboard-title` | Title (bold) |
| `emacs-anki-ir-dashboard-meta` | Reference info (dim) |
| `emacs-anki-ir-dashboard-tag` | Tags |
| `emacs-anki-ir-dashboard-priority` | Priority number |
| `emacs-anki-ir-dashboard-due` | Due today highlight |

#### Tree Fold
- `expanded-p` slot controls state
- TAB toggles: children ewoc nodes get `invisible` text property
- Collapsing an Article hides all descendants (Extract + Cloze/QA)

## Views

| Key | View | Data | Sort |
|-----|------|------|------|
| `1` | Contents | All items (tree hierarchy) | Priority → Created |
| `2` | Outstanding | Due today only (flat) | Priority |
| `3` | Pending | active & review-count=0 | Created |
| `4` | Dismissed | done/dismissed | Created desc |
| `s` | Statistics | Toggle stats at top | — |

View switching replaces ewoc contents; fold states reset.

## Keybindings

### Navigation
| Key | Action |
|-----|--------|
| `n` / `p` | Next/previous visible item |
| `TAB` | Toggle fold |
| `S-TAB` | Toggle all folds |
| `RET` | Contents → jump to org heading; Outstanding → start IR session |

### View Switching
| Key | Action |
|-----|--------|
| `1`-`4` | Switch view |
| `s` | Toggle statistics |
| `g` | Refresh from Anki |

### Item Actions
| Key | Action |
|-----|--------|
| `o` | Jump to org heading (any view) |
| `L` | Start IR session from outstanding queue |
| `+` / `-` | Priority up/down |
| `D` | Mark done |
| `d` | Dismiss |
| `R` | Reactivate |
| `q` | Quit dashboard |
| `?` | Show help |

## Sidebar Mode

### Layout
```
┌──────────────┬─────────────────────────────────┐
│ IR Sidebar   │ * Article Heading               │
│              │ :PROPERTIES: ...                 │
│ Queue (3/5)  │                                  │
│  → ● SR Hist │ Article body text...             │
│    ◐ Extract │                                  │
│    ● IR Guide│ [region selection for Extract]    │
│              │                                  │
│ Current Tree │                                  │
│ ▼ ● SR Hist │                                  │
│   ◐ Wozniak  │                                  │
│   ◻ Cloze:SM2│                                  │
├──────────────┤                                  │
│ Stats: 3 due │                                  │
│ P:30 ↻8.0d   │                                  │
└──────────────┴─────────────────────────────────┘
```

### Behavior
- Buffer: `*IR Sidebar*`, displayed via `display-buffer-in-side-window` (left, width 30)
- Opens automatically when `emacs-anki-ir-read` starts a session
- Two sections:
  1. **Queue preview**: remaining items in session queue, current item marked with `→`
  2. **Current tree**: children of current article/extract (extracts, clozes, QAs)
- Updates on: card advance, extract creation, cloze creation, grading
- Hooks into `emacs-anki-ir--advance` and `emacs-anki-ir-extract`/`-cloze`/`-qa` to trigger refresh
- Closes on session end (`emacs-anki-ir--end-session`)

### Sidebar Rendering
Uses same ewoc/pp infrastructure as standalone. Compact variant: single-line per item, no ref/tag lines.

## Org Integration (Lazy-Load)

Dashboard fetches all metadata from Anki. Org files accessed only when:

| Action | Org access |
|--------|-----------|
| `RET` / `o` (jump) | `org-id-find` for heading location |
| Expand Cloze/QA children | Scan `ANKI_IR_FROM` headings under parent |
| Sidebar current tree | Same as above |

Cloze/QA children are cached in the item's `children` slot after first load.

## Integration Points

### Entry
- `M-x emacs-anki-ir-dashboard` — standalone
- Decks buffer: `I` on IR deck → dashboard
- Sidebar: automatic during IR sessions

### Refresh Triggers
- IR session end → dashboard buffer refresh (if exists)
- `emacs-anki-ir-import-*` → dashboard buffer refresh (if exists)
- Priority/status change from dashboard → local ewoc update + Anki RPC

### Session Start from Dashboard
Outstanding view `RET`:
1. Record selected item's card-id
2. Call `emacs-anki-ir-read` (builds normal queue)
3. Session starts; sidebar opens alongside
4. Session end → return to dashboard + refresh

## New Bridge API

### `ir_all_cards`

Add to `emacs_anki_bridge.py` dispatch:

```python
if api == "ir_all_cards":
    return self._ir_all_cards(args)
```

Implementation: same as `_ir_due_cards` but queries all cards in the IR deck (including suspended/buried), not just due cards. Returns same field structure.
