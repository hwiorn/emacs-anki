# IR v2 Architecture Design Spec

## Overview

Redesign the Incremental Reading module around a 2-layer architecture:
- **Content layer**: Org headings synced to Anki via existing emacs-anki push/pull
- **Scheduling layer**: Anki IR Meta cards (invisible to user, SRS + tree structure only)

This eliminates the 15 `ANKI_IR_*` org properties, stops duplicating SRS state in org, and reuses the existing emacs-anki content sync pipeline.

## Goals

1. Zero `ANKI_IR_*` org properties — extract/cloze headings look like normal emacs-anki notes
2. Anki as single source of truth for IR scheduling metadata
3. Reuse existing emacs-anki push/pull for content sync
4. Support nested extracts (extract from extract, unlimited depth)
5. Support multiple source formats: PDF, Org, EPUB, HTML
6. PDF annotations stored in the PDF file itself (pdf-tools)
7. One file per article (no monolithic inbox.org)
8. Backward-compatible migration path from v1

## Architecture

### 2-Layer Model

```
Layer 1: Content (Org <-> Anki)
  Org heading <--push/pull--> Anki Card (Basic/Cloze)
  Managed by: existing emacs-anki
  User sees:  org text + standard ANKI_* properties

Layer 2: IR Scheduling (Anki only)
  Anki IR Meta Card
  Managed by: emacs-anki-ir module
  User sees:  nothing (dashboard shows it)
```

### Relationship Diagram

```
                     Anki
                 ┌───────────────────────────┐
                 │                           │
  Org heading ──push──▶ Content Card         │
  (ID: uuid-1)         (Basic/Cloze)        │
       │                  noteId: 67890      │
       │                                     │
       └──referenced by──▶ IR Meta Card      │
                           OrgID: uuid-1     │
                           ParentOrgID: ...  │
                           IRPriority: 45    │
                           IRStatus: active  │
                           SourcePath: ...   │
                 └───────────────────────────┘
```

Each extract/article has:
- **1 org heading** with content text + `ID` + standard `ANKI_*` properties (4-5 props)
- **1 Anki content card** (synced via emacs-anki push)
- **1 Anki IR Meta card** (scheduling wrapper, links to org heading via OrgID)

Cloze cards do NOT get IR Meta cards — they are reviewed through normal Anki study.

## File Organization

### Per-article file structure

```
~/org/ir/
  index.org                           # Optional index/TOC
  spaced-repetition-review.org        # One file per article
  ebbinghaus-memory.org
  supermemo-history.org
```

Each article file:

```org
#+TITLE: Spaced Repetition: A Review
#+SOURCE: ~/papers/spaced-repetition.pdf
#+IR_ARTICLE_ID: uuid-article

* Extract: The spacing effect
:PROPERTIES:
:ID:             uuid-ext-1
:ANKI_NOTE_ID:   67890
:ANKI_DECK:      IR
:ANKI_NOTE_TYPE: Basic
:END:
Spaced repetition is based on the spacing effect,
first noted by Ebbinghaus in 1885.

My personal notes about this...

** Extract: Ebbinghaus discovery
:PROPERTIES:
:ID:             uuid-ext-2
:ANKI_NOTE_ID:   67891
:ANKI_DECK:      IR
:ANKI_NOTE_TYPE: Basic
:END:
First noted by Ebbinghaus in 1885.

*** Cloze: Ebbinghaus year
:PROPERTIES:
:ID:             uuid-cloze-1
:ANKI_NOTE_ID:   67892
:ANKI_DECK:      IR
:ANKI_NOTE_TYPE: Cloze
:END:
{{c1::Ebbinghaus}} first noted the spacing effect in {{c2::1885}}.

** Extract: Optimal scheduling
:PROPERTIES:
:ID:             uuid-ext-3
:ANKI_NOTE_ID:   67893
:ANKI_DECK:      IR
:ANKI_NOTE_TYPE: Basic
:END:
The optimal schedule follows expanding intervals.
```

Key points:
- **No `ANKI_IR_*` properties** — only standard `ANKI_*` from emacs-anki
- **Org heading hierarchy = extract hierarchy** (nested headings = nested extracts)
- **`#+SOURCE:`** file keyword links to the original document
- **`#+IR_ARTICLE_ID:`** is the org-id of the article-level IR Meta card (optional, for fast lookup)
- Cloze headings are regular emacs-anki cloze notes
- Personal notes are free-form text below headings (not synced to Anki)

### PDF source files

```
~/papers/
  spaced-repetition.pdf    # Original with pdf-tools annotations
```

PDF annotations (highlights, notes) are stored IN the PDF by pdf-tools. The Anki IR Meta card's `SourcePath` + `SourcePage` points back to the exact location.

## Data Model

### IR Meta Card Fields (v2)

Unchanged from v1, but now this is the ONLY place SRS state lives:

| Field | Purpose |
|-------|---------|
| `IRType` | "article" or "extract" |
| `Title` | Display title |
| `OrgID` | Links to org heading (by org-id) |
| `SourcePath` | Original file path (PDF, org, etc.) |
| `SourcePage` | Location in source (page:offset for PDF, heading for org) |
| `SourceHash` | Hash for change detection |
| `ParentOrgID` | Parent article/extract OrgID (tree link) |
| `RefTitle` | Source reference title |
| `RefAuthor` | Source author |
| `RefSource` | Source URL/citation |
| `Content` | Snapshot of extracted text (for dashboard display without org access) |
| `IRPriority` | 1-100 scheduling priority |
| `IRInterval` | Days until next review |
| `IRAFactor` | Easiness factor |
| `IRReviewCount` | Total reviews |
| `IRStatus` | "active", "done", "dismissed" |
| `IRReadPoint` | Read position in source |
| `IRCreated` | Creation date |

### Org Heading Properties (v2)

Only standard emacs-anki properties:

| Property | Purpose |
|----------|---------|
| `ID` | org-id UUID (links to IR Meta card's OrgID) |
| `ANKI_NOTE_ID` | Anki content card note ID (from emacs-anki push) |
| `ANKI_DECK` | "IR" |
| `ANKI_NOTE_TYPE` | "Basic" or "Cloze" |
| `ANKI_TAGS` | "ir" + any user tags |

### Tree Structure

The parent-child tree exists in TWO consistent places:
1. **Org heading hierarchy**: `* Article > ** Extract L1 > *** Extract L2 > **** Cloze`
2. **Anki IR Meta cards**: `ParentOrgID` chain

Org hierarchy is the primary structure for editing. Anki `ParentOrgID` chain is used by the dashboard when org files are not available.

## Workflows

### Import Article

#### From PDF

```
1. M-x emacs-anki-ir-import-file → select PDF
2. System:
   a. Creates org notes file: ~/org/ir/{title-slug}.org
      #+TITLE: {title}
      #+SOURCE: {pdf-path}
   b. Creates Anki IR Meta card:
      IRType=article, SourcePath={pdf-path}, Title={title}
   c. Opens PDF in pdf-tools + org notes file side by side
```

#### From Org (in-place)

```
1. Open an org file, M-x emacs-anki-ir-import-buffer
2. System:
   a. Adds #+IR_ARTICLE_ID to current file
   b. Creates Anki IR Meta card:
      IRType=article, SourcePath={org-file}, Title={buffer-title}
   c. File IS the notes file (no separate copy)
```

#### From URL

```
1. M-x emacs-anki-ir-import-url → enter URL
2. System:
   a. Fetches content via eww/shr
   b. Creates org notes file with converted content
   c. Creates Anki IR Meta card
```

### Extract (during reading)

#### From PDF

```
1. In pdf-tools, select text region
2. M-x emacs-anki-ir-extract (or keybinding)
3. System:
   a. Adds highlight annotation to PDF
   b. In the org notes file, creates new heading:
      ** {truncated extract text}
      :PROPERTIES:
      :ID: {new-uuid}
      :ANKI_DECK: IR
      :ANKI_NOTE_TYPE: Basic
      :END:
      {full extracted text}
   c. emacs-anki push → creates Anki Basic card
   d. Creates IR Meta card:
      IRType=extract, OrgID={new-uuid},
      ParentOrgID={article-org-id},
      SourcePage={page:offset},
      Content={text snapshot}
```

#### From Org (during IR session)

```
1. In org buffer, select text region
2. M-x emacs-anki-ir-extract
3. System:
   a. Creates child heading under current heading:
      ** {truncated text}
      :ID: {new-uuid}
      :ANKI_DECK: IR
      :ANKI_NOTE_TYPE: Basic
      {selected text}
   b. emacs-anki push → Anki Basic card
   c. Creates IR Meta card (ParentOrgID = current heading)
```

#### Sub-extract (extract from extract)

Same as above — the selected text comes from an extract heading, and the new extract becomes a child heading. `ParentOrgID` points to the parent extract's OrgID.

### Create Cloze

```
1. During reading/review, select text in an extract
2. M-x emacs-anki-ir-cloze
3. Prompt for keyword(s)
4. System:
   a. Creates child heading under current extract:
      *** Cloze: {keyword}
      :ID: {uuid}
      :ANKI_DECK: IR
      :ANKI_NOTE_TYPE: Cloze
      {{c1::{keyword}}} in context text
   b. emacs-anki push → Anki Cloze card
   c. NO IR Meta card (clozes reviewed via normal Anki study)
```

### Edit Extract

```
1. IR session or dashboard → navigate to extract
2. Jump to org heading (org-id-find)
3. Edit text normally in org
4. emacs-anki push to update Anki content card
5. (Optional) IR Meta Content field updated as snapshot
```

### IR Session (reading/review)

```
1. M-x emacs-anki-ir-read
2. System fetches due IR Meta cards from Anki (ir_due_cards)
3. For each card:
   a. Look up OrgID → find org heading
   b. Open source (PDF at SourcePage, or org heading)
   c. Display sidebar with queue + tree
   d. User reads, extracts, creates clozes
   e. Grade (Good/Again/Later) → update IR Meta card scheduling
```

## Source Backends

### Backend Interface

Each source format implements:

```elisp
(cl-defgeneric emacs-anki-ir-backend-open (backend source-path position)
  "Open SOURCE-PATH at POSITION for reading.")

(cl-defgeneric emacs-anki-ir-backend-get-region-text (backend)
  "Return selected text in current source view.")

(cl-defgeneric emacs-anki-ir-backend-get-source-ref (backend)
  "Return plist with :path :page :offset for current position.")

(cl-defgeneric emacs-anki-ir-backend-add-highlight (backend beg end)
  "Add highlight annotation from BEG to END in source.")

(cl-defgeneric emacs-anki-ir-backend-get-read-point (backend)
  "Return current read position as string.")

(cl-defgeneric emacs-anki-ir-backend-set-read-point (backend position)
  "Set read position.")
```

### Implementations

| Backend | File | Open | Highlight | Read-point |
|---------|------|------|-----------|------------|
| `org` | `emacs-anki-ir-backend-org.el` | org buffer, goto heading | org overlays (existing) | heading + offset |
| `pdf` | `emacs-anki-ir-backend-pdf.el` | pdf-tools, goto page | pdf-annot-add-highlight-markup-annotation | page:char-offset |
| `epub` | `emacs-anki-ir-backend-epub.el` | nov.el, goto position | text properties | position |
| `eww` | `emacs-anki-ir-backend-eww.el` | eww/shr render | text properties | scroll position |

The `org` backend already exists. `pdf` is the highest priority new backend.

## Migration from v1

### What Changes

| Component | v1 | v2 |
|-----------|----|----|
| Org properties | 15 ANKI_IR_* | 0 (standard ANKI_* only) |
| SRS state storage | Org + Anki (dual) | Anki only |
| Content sync | Custom (ir--push-state-to-anki) | Existing emacs-anki push/pull |
| File organization | Single inbox.org | One file per article |
| Extract heading | Has ANKI_IR_TYPE etc. | Standard emacs-anki note |
| Cloze heading | Has ANKI_IR_FROM | Standard emacs-anki note |
| Tree structure | ANKI_IR_PARENT property | Org heading hierarchy + Anki ParentOrgID |

### Migration Steps

1. **For each existing article heading in inbox.org**:
   a. Create separate org file in `~/org/ir/`
   b. Move heading content to new file
   c. Strip `ANKI_IR_*` properties, keep only ID + ANKI_NOTE_ID + ANKI_DECK + ANKI_NOTE_TYPE
   d. Ensure IR Meta card exists in Anki with correct OrgID
   e. Push org heading to Anki (creates/updates content card)

2. **For each extract/cloze**:
   a. Move to correct position in the new article file (as child heading)
   b. Strip `ANKI_IR_*` properties
   c. Add standard `ANKI_DECK`, `ANKI_NOTE_TYPE` if missing
   d. Push to Anki

3. **Provide `M-x emacs-anki-ir-migrate`** command that automates the above.

### Compatibility

- v1 org files with `ANKI_IR_*` properties continue to work (read but not written)
- Dashboard reads from Anki (works with both v1 and v2 data)
- IR session detects format and handles both

## Modules

### File Structure (v2)

```
lisp/
  emacs-anki-ir.el              # Core: session, grading, commands (refactored)
  emacs-anki-ir-state.el        # REMOVED or minimal (Anki-only state)
  emacs-anki-ir-backend.el      # Backend generic interface (existing)
  emacs-anki-ir-backend-org.el  # Org backend (existing, updated)
  emacs-anki-ir-backend-pdf.el  # NEW: PDF backend (pdf-tools)
  emacs-anki-ir-backend-epub.el # Future: EPUB backend
  emacs-anki-ir-backend-eww.el  # Existing, updated
  emacs-anki-ir-dashboard.el    # Dashboard (existing, no changes needed)
  emacs-anki-ir-migrate.el      # NEW: v1 → v2 migration tool
```

### What Changes in Each Module

**emacs-anki-ir.el** (major refactor):
- Remove all `emacs-anki-ir-state--get-prop` / `set-prop` calls
- Grading (good/again) → update Anki IR Meta card directly via RPC
- Extract → create org heading + emacs-anki push + IR Meta card
- Cloze → create org heading + emacs-anki push (no IR Meta)
- Import → create per-article file + IR Meta card

**emacs-anki-ir-state.el** (remove or minimize):
- No more org property management for IR
- Maybe keep utility functions for reading org heading text

**emacs-anki-ir-backend-pdf.el** (new):
- Uses pdf-tools API
- `pdf-annot-add-highlight-markup-annotation` for highlights
- `pdf-info-gettext` for text extraction
- Read-point = page number + scroll position

**emacs-anki-ir-dashboard.el** (no changes):
- Already reads from Anki only
- Tree assembly via ParentOrgID already works

## PDF Backend Detail

### Dependencies

- `pdf-tools` (optional, loaded on demand)
- `pdf-view-mode` for viewing
- `pdf-annot` for annotations

### Key Operations

**Open PDF at position:**
```elisp
(find-file source-path)
(pdf-view-goto-page page-number)
```

**Get selected text:**
```elisp
(pdf-view-active-region-text)
```

**Add highlight:**
```elisp
(pdf-annot-add-highlight-markup-annotation
 (pdf-view-active-region) "yellow")
```

**Get source reference:**
```elisp
(list :path (buffer-file-name)
      :page (pdf-view-current-page)
      :offset (point))
```

### PDF + Org Side-by-Side Layout

```
┌──────────────┬────────────────────┬─────────────────────┐
│ IR Sidebar   │ PDF (pdf-tools)    │ Org Notes           │
│              │                    │                     │
│ Queue (3/5)  │ [highlighted text] │ * Extract: ...      │
│ → ● Article  │                    │   extracted text    │
│   ◐ Extract  │                    │                     │
│              │                    │ ** Cloze: ...       │
│ Current Tree │                    │   {{c1::...}}       │
│ ...          │                    │                     │
└──────────────┴────────────────────┴─────────────────────┘
```

Three-window layout: sidebar (left) + PDF (center) + org notes (right).

## Scope and Phasing

### Phase 1: Core Refactor
- Anki-only SRS state (remove org property writes)
- Per-article file organization
- Extract/Cloze as standard emacs-anki notes
- Migration tool
- Update existing org backend

### Phase 2: PDF Backend
- pdf-tools integration
- PDF highlight → extract flow
- Side-by-side PDF + org layout
- Read-point as page number

### Phase 3: Dashboard Sidebar Enhancement
- Three-pane layout during PDF sessions
- Real-time tree updates
- Source-aware navigation (jump to PDF page from dashboard)

### Phase 4: Additional Backends
- EPUB (nov.el)
- HTML/URL (eww) improvements
