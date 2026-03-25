# Incremental Reading Design Spec

**Module**: `emacs-anki-incremental-reading.el` (alias: `emacs-anki-ir`)
**Date**: 2026-03-26
**Status**: Approved

## 1. Overview

SuperMemo-grade incremental reading for emacs-anki. Articles, extracts, and items flow through an SRS-scheduled pipeline entirely within Emacs, with Anki serving as an invisible scheduling engine.

**Core principle**: Anki handles "when to review next" (interval/due calculation). Emacs handles everything else — reading, extracting, grading UI, priority ordering, metadata, and content storage.

### Key Design Decisions

| Decision | Choice |
|---|---|
| Content storage | Org (extracts) + original files (PDF/EPUB/org), Anki is scheduler only |
| Reading environment | Emacs-native, extensible backend plugin architecture |
| Session model | Emacs-first IR session; Anki existence invisible to user |
| Extract hierarchy | Hybrid — article as file, extracts as subtrees, org-noter integration |
| Grading model | Reading phase: IR-specific actions; Memory phase: Anki-style (Again/Hard/Good/Easy) |
| Deck structure | Single `IR` deck containing both meta cards and content cards |
| Priority ordering | Emacs-side sorting by `ANKI_IR_PRIORITY`; Anki for interval computation |
| File identification | org-id UUID (primary) + relative path + SHA-256 hash (fallback) |

## 2. Architecture

```
┌─────────────────────────────────────────────────────────┐
│                    User (Emacs)                         │
│                                                         │
│  ┌─────────────────┐  ┌──────────────────────────────┐  │
│  │ IR Reading       │  │ emacs-anki Study             │  │
│  │ Session          │  │ (existing, cloze/QA review)  │  │
│  │                  │  │                              │  │
│  │ IR-specific      │  │ Again/Hard/Good/Easy         │  │
│  │ actions          │  │                              │  │
│  └────────┬─────────┘  └──────────────┬───────────────┘  │
│           │                           │                  │
│  ┌────────▼───────────────────────────▼───────────────┐  │
│  │         emacs-anki-ir.el (IR Engine)               │  │
│  │                                                     │  │
│  │  Queue Builder ─── Session Controller ─── Actions   │  │
│  │       │                    │                 │      │  │
│  │  ┌────▼────┐  ┌───────────▼──────┐  ┌──────▼────┐ │  │
│  │  │ Priority │  │ Backend Registry │  │ Org State  │ │  │
│  │  │ Sorter   │  │ (org/pdf/epub/   │  │ Manager    │ │  │
│  │  │          │  │  eww/...)        │  │            │ │  │
│  │  └──────────┘  └─────────────────┘  └────────────┘ │  │
│  └────────────────────────┬───────────────────────────┘  │
│                           │                              │
│  ┌────────────────────────▼───────────────────────────┐  │
│  │              emacs-anki.el (existing Bridge)        │  │
│  │              RPC: study_next, study_answer,         │  │
│  │              set_due_date, notes_create, ...        │  │
│  └────────────────────────┬───────────────────────────┘  │
└───────────────────────────┼─────────────────────────────┘
                            │ JSON-RPC
                ┌───────────▼───────────┐
                │  emacs_anki_bridge.py  │
                │  + Anki Python API     │
                └───────────┬───────────┘
                            │
                ┌───────────▼───────────┐
                │   Anki Collection     │
                │                       │
                │   IR:: deck (single)  │
                │   ├── meta cards      │
                │   │   (article/extract)│
                │   └── content cards   │
                │       (cloze/QA)      │
                └───────────────────────┘
```

### Core Modules

| Module | Role |
|---|---|
| **Queue Builder** | Fetch due cards from IR deck via bridge, sort by `ANKI_IR_PRIORITY` from org properties |
| **Session Controller** | Queue traversal, card type detection (meta vs content), mode switching (Reading vs Study) |
| **Backend Registry** | Per-format read backend registration/dispatch (`org-mode`, `pdf-tools`, `nov.el`, `eww`) |
| **Org State Manager** | IR property CRUD, extract hierarchy, read-point, highlight, reference propagation |

### Data Flow

1. `emacs-anki-ir-read` starts session
2. Bridge fetches all due cards from IR deck
3. Queue Builder resolves org-ids and sorts by priority
4. Session Controller presents first card:
   - Meta card (article/extract) → opens source in Reading mode with IR actions
   - Content card (cloze/QA) → opens in emacs-anki Study mode with SRS grading
5. User actions update org properties (immediately) and Anki state (via bridge)
6. Session advances to next card until queue is exhausted

## 3. Data Model

### 3.1 Anki — IR Meta Card Note Type

```
Note Type: "IR Meta"
Type: Basic

Fields:
  IRType       — "article" | "extract"
  Title        — Display title
  OrgID        — org-id UUID (primary key for resolve)
  SourcePath   — Relative path from base directory
  SourceHash   — SHA-256 (non-org file integrity check)
  ParentOrgID  — Parent article/extract org-id
  RefTitle     — Source title (reference propagation)
  RefAuthor    — Source author
  RefSource    — Source URL/path

Card Template:
  Front: [{{IRType}}] {{Title}}
         Source: {{RefTitle}}
         <a href="org-protocol://ir-open?id={{OrgID}}">Open in Emacs</a>
  Back:  OrgID: {{OrgID}}
```

Content cards (Cloze/QA) use existing emacs-anki note types. IR origin tracked via:
- Tag: `ir`
- Property: `ANKI_IR_FROM` (parent extract UUID)
- Back Extra or Sources field: reference info injected on creation

### 3.2 Org — IR Property Schema

```org
* Article: Self-supervised Speech Representations
:PROPERTIES:
:ID:                 550e8400-e29b-41d4-a716-446655440000
:ANKI_IR_ID:         1234567890123
:ANKI_IR_TYPE:       article
:ANKI_IR_STATUS:     active
:ANKI_IR_PRIORITY:   30
:ANKI_IR_READ_POINT: 245
:ANKI_IR_SOURCE:     papers/ssl-speech-2024.pdf
:ANKI_IR_SOURCE_HASH: a3f2b8c9d...
:ANKI_IR_REF_TITLE:  Self-supervised Speech Representations for Emotion Recognition
:ANKI_IR_REF_AUTHOR: Kim et al.
:ANKI_IR_REF_SOURCE: https://arxiv.org/abs/2024.xxxxx
:ANKI_IR_CREATED:    2026-03-26
:ANKI_IR_HIGHLIGHTS: 100-150,200-280
:ANKI_IR_IGNORES:    500-600
:NOTER_DOCUMENT:     papers/ssl-speech-2024.pdf
:END:

** Extract: SSL low-resource robustness
:PROPERTIES:
:ID:                 660e8400-e29b-41d4-a716-446655440001
:ANKI_IR_ID:         1234567890124
:ANKI_IR_TYPE:       extract
:ANKI_IR_STATUS:     active
:ANKI_IR_PRIORITY:   25
:ANKI_IR_PARENT:     550e8400-e29b-41d4-a716-446655440000
:NOTER_PAGE:         (5 . 0.35)
:END:

#+BEGIN_QUOTE
SSL representations improved robustness especially
in low-resource emotion recognition settings.
#+END_QUOTE

*** Extract: core sentence
:PROPERTIES:
:ID:                 770e8400-e29b-41d4-a716-446655440002
:ANKI_IR_ID:         1234567890125
:ANKI_IR_TYPE:       extract
:ANKI_IR_PRIORITY:   20
:ANKI_IR_PARENT:     660e8400-e29b-41d4-a716-446655440001
:END:

SSL representations -> emotion recognition robustness in low-resource

**** Cloze conversion
:PROPERTIES:
:ANKI_NOTE_ID:       1234567890200
:ANKI_DECK:          IR
:ANKI_NOTE_TYPE:     Cloze
:ANKI_TAGS:          ir
:ANKI_IR_FROM:       770e8400-e29b-41d4-a716-446655440002
:END:
{{c1::SSL representations}} improve emotion recognition
robustness in {{c2::low-resource}} settings.
```

### 3.3 Property Field Reference

| Property | Type | Required | Description |
|---|---|---|---|
| `ID` | UUID | Yes | org-id, system-wide primary key |
| `ANKI_IR_ID` | integer | Yes | Anki meta card note ID |
| `ANKI_IR_TYPE` | string | Yes | `article` or `extract` |
| `ANKI_IR_STATUS` | string | Yes | `active`, `done`, `dismissed` |
| `ANKI_IR_PRIORITY` | 0-100 | Yes | Lower = higher priority (SuperMemo convention) |
| `ANKI_IR_READ_POINT` | integer | | Reading position (char offset) |
| `ANKI_IR_PARENT` | UUID | | Parent article/extract org-id |
| `ANKI_IR_SOURCE` | path | | Source file relative path |
| `ANKI_IR_SOURCE_HASH` | string | | Source file SHA-256 |
| `ANKI_IR_REF_TITLE` | string | | Source title (auto-inherited by children) |
| `ANKI_IR_REF_AUTHOR` | string | | Source author (auto-inherited) |
| `ANKI_IR_REF_SOURCE` | string | | Source URL/path (auto-inherited) |
| `ANKI_IR_CREATED` | date | | Creation date |
| `ANKI_IR_HIGHLIGHTS` | string | | Highlight ranges "beg-end,beg-end,..." |
| `ANKI_IR_IGNORES` | string | | Ignore ranges |
| `NOTER_DOCUMENT` | path | | org-noter document link |
| `NOTER_PAGE` | cons | | org-noter position |

### 3.4 Reference Propagation Rules

On extract creation:
- `ANKI_IR_REF_TITLE` inherited from parent if not set
- `ANKI_IR_REF_AUTHOR` inherited from parent if not set
- `ANKI_IR_REF_SOURCE` inherited from parent if not set
- `ANKI_IR_PARENT` set to parent's `ID`

On cloze/QA creation:
- Reference info injected into Back Extra or Sources field
- Tag `ir` added to Anki note

### 3.5 File Resolve Order

1. `org-id-find(UUID)` — direct heading location
2. `ANKI_IR_SOURCE` + `emacs-anki-ir-base-directories` — relative path search
3. `ANKI_IR_SOURCE_HASH` — SHA-256 hash matching fallback
4. Failure — prompt user for manual relocation

## 4. Backend Registry

### 4.1 Generic Interface

```elisp
(cl-defgeneric emacs-anki-ir-backend-open (backend source position))
(cl-defgeneric emacs-anki-ir-backend-get-region-text (backend))
(cl-defgeneric emacs-anki-ir-backend-get-position (backend))
(cl-defgeneric emacs-anki-ir-backend-get-source-ref (backend))
(cl-defgeneric emacs-anki-ir-backend-highlight-region (backend beg end))
(cl-defgeneric emacs-anki-ir-backend-ignore-region (backend beg end))
(cl-defgeneric emacs-anki-ir-backend-get-read-point (backend))
(cl-defgeneric emacs-anki-ir-backend-set-read-point (backend position))
(cl-defgeneric emacs-anki-ir-backend-split-points (backend))
```

### 4.2 Backend Registration

```elisp
(defvar emacs-anki-ir-backend-alist
  '((org-mode       . emacs-anki-ir-backend-org)
    (pdf-view-mode  . emacs-anki-ir-backend-pdf)
    (nov-mode       . emacs-anki-ir-backend-epub)
    (eww-mode       . emacs-anki-ir-backend-eww)))
```

Backend resolved by detecting buffer's `major-mode`. New backends registered via `add-to-list`.

### 4.3 Initial Backends

| Backend | Mode | Position Format | Highlight | Notes |
|---|---|---|---|---|
| **org** | `org-mode` | char offset | overlay | read-point via org marker, split by heading |
| **pdf** | `pdf-view-mode` | `(page . y-ratio)` | pdf-tools annotation | org-noter integration |
| **epub** | `nov-mode` | `(chapter . char-pos)` | overlay | org-noter integration |
| **eww** | `eww-mode` | char offset | overlay | `eww-current-url` for source ref |

Optional backends (pdf, epub) only activate when their dependencies are installed.

## 5. IR Action Set

### 5.1 Reading Phase Actions (Articles & Extracts)

#### Core Reading
| Key | Action | Description |
|---|---|---|
| `e` | **Extract** | Create child extract from selected region (auto scheduling) |
| `E` | **Extract (scheduled)** | Extract with explicit priority/interval input |
| `c` | **Cloze** | Create cloze card from selection (becomes Item) |
| `q` | **QA** | Create Q/A card from selection (becomes Item) |
| `h` | **Highlight** | Highlight selection + auto-update read-point |
| `x` | **Ignore** | Visually de-emphasize selection |

#### Navigation & Grading
| Key | Action | Description |
|---|---|---|
| `g` | **Good -> Next** | Normal progression, advance to next due item |
| `a` | **Again** | Short interval, reappears soon |
| `l` | **Later today** | Re-queue to end of current session |
| `n` / `N` | **Next / Previous** | Manual queue navigation |

#### Article Lifecycle
| Key | Action | Description |
|---|---|---|
| `D` | **Done** | Processing complete — suspends meta card, preserves child extracts/clozes |
| `d` | **Dismiss** | No further value — suspends meta card |
| `p` | **Postpone** | Push to far future (date selection or auto) |
| `s` | **Split** | Split article at delimiter points into multiple child topics |

#### Priority & Scheduling
| Key | Action | Description |
|---|---|---|
| `+` / `-` | **Priority Up/Down** | Adjust priority via due date manipulation |

#### Context & Metadata
| Key | Action | Description |
|---|---|---|
| `r` | **Read-point set/go** | Toggle: set bookmark at cursor / jump to bookmark |
| `R` | **Read-point clear** | Remove bookmark |
| `o` | **Open source** | Open original file (PDF/org etc.) |
| `t` | **Locate children** | Show tree of all extracts/clozes from current article |
| `i` | **Info** | Display metadata + reference information |

#### Automatic Behavior
- Reference propagation: extract/cloze creation auto-inherits parent's source metadata
- Read-point auto-update: highlighting auto-advances read-point

### 5.2 Memory Phase Actions (Cloze/QA — in Study Mode)

Standard emacs-anki study grading: `1`/Again, `2`/Hard, `3`/Good, `4`/Easy.
Additional: `o` to jump to source extract/article via `ANKI_IR_FROM`.

## 6. IR Reading Session

### 6.1 Entry Points

```elisp
(emacs-anki-ir-read)            ;; All due items (article + extract + cloze mixed)
(emacs-anki-ir-read-articles)   ;; Articles only
(emacs-anki-ir-read-extracts)   ;; Extracts only

;; Article import
(emacs-anki-ir-import-file)     ;; Local file (org/pdf/epub)
(emacs-anki-ir-import-url)      ;; Web page (saved via eww)
(emacs-anki-ir-import-region)   ;; Current selection as article
(emacs-anki-ir-import-buffer)   ;; Current buffer as article
(emacs-anki-ir-import-noter)    ;; Register existing org-noter document
```

### 6.2 Session Lifecycle

1. **Queue Build**: Bridge fetches IR deck due cards → resolve org-ids → sort by `ANKI_IR_PRIORITY` → classify card types
2. **Session Active**: Traverse queue, dispatch to Reading mode (meta cards) or Study mode (content cards)
3. **Session End**: Queue exhausted or user quit → display statistics → save incomplete state

### 6.3 Reading Mode UI

Minimal overlay on top of native source buffer:

```
┌─────────────────────────────────────────────────┐
│ [IR] Article 3/17 | P:30 | *** | Read #2        │  <- header-line-format
├─────────────────────────────────────────────────┤
│                                                 │
│  (Source content — org/pdf/epub/eww native)      │
│                                                 │
│  Highlighted text here                           │
│  ~~Ignored text here~~                          │
│                                                 │
│  > read-point                                    │
│                                                 │
├─────────────────────────────────────────────────┤
│ [e]xtract [c]loze [h]ighlight [g]ood [a]gain    │  <- transient keymap
│ [p]ostpone [d]ismiss [D]one [l]ater [+/-]pri    │
└─────────────────────────────────────────────────┘
```

- **Header line**: Progress, priority, read count
- **Action bar**: `emacs-anki-ir-reading-mode` minor mode keymap + transient menu via `?`
- **Overlays**: highlight face, ignore (dim/strikethrough) face, read-point fringe indicator

### 6.4 Study Mode UI (Cloze/QA in IR Session)

Reuses existing `emacs-anki-study` screen with IR context header:

```
┌─────────────────────────────────────────────────┐
│ [IR] Cloze 12/17 | from: SSL Speech Paper       │
├─────────────────────────────────────────────────┤
│  {{c1::SSL representations}} improve emotion    │
│  recognition robustness in low-resource settings│
├─────────────────────────────────────────────────┤
│ [1]Again [2]Hard [3]Good [4]Easy                │
│ [o] Jump to source                              │
└─────────────────────────────────────────────────┘
```

### 6.5 Anki Redirect (org-protocol)

When IR meta card appears in Anki's study queue, the card template contains an org-protocol link that opens the content in Emacs:

```elisp
(add-to-list 'org-protocol-protocol-alist
  '("ir-open"
    :protocol "ir-open"
    :function emacs-anki-ir-open-by-id))
```

### 6.6 Session State

```elisp
(cl-defstruct emacs-anki-ir-session
  queue              ;; Sorted card list
  current-index      ;; Current position
  current-card       ;; Current card data
  current-backend    ;; Active backend
  current-buffer     ;; Source buffer
  started-at         ;; Session start time
  stats              ;; (articles-read extracts-made clozes-made ...)
  later-queue)       ;; "Later today" cards (re-traversed at session end)
```

### 6.7 Session Statistics

```
-- IR Session Complete -------------------------
  Duration:     23 min
  Processed:    12 / 17 items
  Articles:     3 read, 1 done, 1 postponed
  Extracts:     5 created, 2 reviewed
  Clozes:       4 created, 3 reviewed
  Remaining:    5 (queued for next session)
------------------------------------------------
```

## 7. Article Import

### 7.1 Import Types

**File import** (`emacs-anki-ir-import-file`):
- Detects type by extension: `.org` (register in-place), `.pdf`/`.epub` (org-noter heading), `.html` (eww or preserve)
- Prompts: Title (inferred from filename), Priority (default 50), Tags

**URL import** (`emacs-anki-ir-import-url`):
- Fetches HTML, extracts title from `<title>` tag
- Options: eww render to text, save HTML file, or shr clean extract
- Sets `ANKI_IR_REF_SOURCE` to original URL

**Region import** (`emacs-anki-ir-import-region`):
- Selected text becomes article body
- Current file info becomes `ANKI_IR_SOURCE`

**org-noter import** (`emacs-anki-ir-import-noter`):
- Adds IR properties to existing org-noter heading
- No file creation — existing annotation document enters IR pipeline

### 7.2 IR Org File Structure

```elisp
(defcustom emacs-anki-ir-inbox-file "~/org/ir/inbox.org"
  "Default article import target file.")

(defcustom emacs-anki-ir-directory "~/org/ir/"
  "IR files base directory.")

(defcustom emacs-anki-ir-import-target 'inbox
  "Import target strategy: inbox | classify | in-place.
   inbox    — always append to inbox file
   classify — auto-sort by source type (papers.org, web.org, books.org)
   in-place — add IR properties to original org file")
```

## 8. Bridge API Extensions

### 8.1 New IR-specific APIs

```python
"ir_due_cards"
  args: {"deck": "IR"}
  returns: [{"cardId", "noteId", "fields", "due", "queue", "type"}, ...]

"ir_create_meta"
  args: {"deck": "IR", "model": "IR Meta", "fields": {...}}
  returns: {"noteId": 12345}

"ir_update_meta"
  args: {"noteId": 12345, "fields": {...}}
  returns: {"ok": true}

"ir_set_due"
  args: {"cardIds": [101, 102], "due": "+30d"}
  returns: {"ok": true}

"ir_suspend"
  args: {"cardIds": [101]}
  returns: {"ok": true}

"ir_unsuspend"
  args: {"cardIds": [101]}
  returns: {"ok": true}

"ir_ensure_model"
  args: {}
  returns: {"ok": true, "model": "IR Meta"}
```

### 8.2 Existing API Reuse

| IR Operation | Existing Bridge API |
|---|---|
| Cloze/QA creation | `notes_create_batch` (via org-push) |
| SRS grading | `study_answer` |
| Card search | `browser_search` |
| Tag management | `note_update` |
| Sync | `sync_run` |

## 9. Error Handling

| Scenario | Response |
|---|---|
| Bridge not running | Auto-start attempt, fallback to manual `emacs-anki-start` |
| Org file resolve failure | org-id → relative path → hash → prompt user to relocate |
| Meta card missing in Anki | Auto-recreate via `ensure-meta-card` |
| Org heading has IR props but no meta card | Integrity check detects, offers repair |
| No due cards | Offer import or force-review (pull nearest due cards to today) |
| Priority tie | Secondary sort by `ANKI_IR_CREATED` (oldest first), tertiary by type (article > extract) |
| Session crash | Org properties already saved (immediate write); Anki grading may be lost but card reappears as due |
| Multi-device sync conflict | Meta cards are Emacs→Anki unidirectional; org properties independent of Anki; content cards follow existing Anki sync |

### Integrity Check

```elisp
(emacs-anki-ir-check-integrity)  ;; Scan + report mismatches
(emacs-anki-ir-repair)           ;; Check + auto-fix
```

Detects: orphaned meta cards, missing meta cards, field mismatches. Offers batch repair with user approval.

## 10. Module Structure

### 10.1 File Layout

```
lisp/
├── emacs-anki.el                      <- existing (minimal changes)
├── emacs-anki-ir.el                   <- IR core engine (new)
├── emacs-anki-ir-state.el             <- Org State Manager (new)
├── emacs-anki-ir-backend.el           <- Backend Registry + interface (new)
├── emacs-anki-ir-backend-org.el       <- Org backend (new)
├── emacs-anki-ir-backend-pdf.el       <- PDF backend (new)
├── emacs-anki-ir-backend-epub.el      <- EPUB backend (new)
├── emacs-anki-ir-backend-eww.el       <- EWW backend (new)

test/
├── emacs-anki-ir-test.el              <- IR core tests (new)
├── emacs-anki-ir-state-test.el        <- State Manager tests (new)
└── emacs-anki-ir-backend-test.el      <- Backend tests (new)
```

### 10.2 Dependency Graph

```
emacs-anki-ir.el
  ├── emacs-anki.el           (Bridge RPC, study screen)
  ├── emacs-anki-ir-state.el  (org property management)
  ├── emacs-anki-ir-backend.el (format-specific reading)
  └── org-id                   (UUID resolve)

emacs-anki-ir-state.el
  ├── org                      (org-element, properties)
  ├── org-id                   (UUID creation/lookup)
  └── emacs-anki.el            (Bridge RPC for meta card CRUD)

emacs-anki-ir-backend-pdf.el
  ├── pdf-tools                (optional)
  └── org-noter                (optional)

emacs-anki-ir-backend-epub.el
  ├── nov                      (optional)
  └── org-noter                (optional)
```

### 10.3 Changes to Existing emacs-anki.el

Minimal changes:

1. **Bridge API additions**: `ir_*` handlers in `emacs_anki_bridge.py`
2. **Study screen IR context**: Conditional IR source display + `o` key for source jump
3. **Home/Deck screen**: "Incremental Reading" menu entry + IR deck stats
4. **IR Meta model provisioning**: Reuses existing ovcloze/overlapper pattern

### 10.4 Lazy Loading

```elisp
;;;###autoload
(defun emacs-anki-ir-read ()
  (interactive)
  (require 'emacs-anki-ir)
  (emacs-anki-ir--start-session))
```

Backends loaded on demand. PDF/EPUB backends silently skip when dependencies absent.

## 11. Configuration Variables

```elisp
;; Core
(defcustom emacs-anki-ir-deck "IR")
(defcustom emacs-anki-ir-default-priority 50)
(defcustom emacs-anki-ir-extract-priority-boost 5)
(defcustom emacs-anki-ir-priority-step 10)

;; File paths
(defcustom emacs-anki-ir-inbox-file "~/org/ir/inbox.org")
(defcustom emacs-anki-ir-directory "~/org/ir/")
(defcustom emacs-anki-ir-base-directories '("~/org/" "~/papers/" "~/books/"))
(defcustom emacs-anki-ir-import-target 'inbox)

;; Session behavior
(defcustom emacs-anki-ir-session-max-items nil)
(defcustom emacs-anki-ir-auto-read-point t)
(defcustom emacs-anki-ir-show-statistics t)

;; Backend
(defcustom emacs-anki-ir-backend-alist
  '((org-mode . emacs-anki-ir-backend-org)
    (pdf-view-mode . emacs-anki-ir-backend-pdf)
    (nov-mode . emacs-anki-ir-backend-epub)
    (eww-mode . emacs-anki-ir-backend-eww)))
```
