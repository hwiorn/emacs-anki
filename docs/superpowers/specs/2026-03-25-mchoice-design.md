# emacs-anki-mchoice: Multiple Choice Module Design

## Overview

A new `mchoice` note type module for emacs-anki that supports single-choice (SC) and multiple-choice (MC) questions. Implemented via Anki card templates with JavaScript (no plugin required). Supports org-mode checkbox syntax for authoring and interactive rendering in Emacs study mode.

## Org-mode Authoring Format

```org
* What is the capital of France?
:PROPERTIES:
:ANKI_DECK: Geography
:ANKI_STYLE: mchoice
:ANKI_MCHOICE_SHUFFLE: t
:END:
- [x] Paris
- [ ] London
- [ ] Berlin
- [ ] Madrid
```

- Heading = Question text
- Body = Plain list with checkboxes
- `[x]` = correct answer, `[ ]` = wrong answer
- SC/MC auto-detected: 1 `[x]` = SC (radio buttons), 2+ `[x]` = MC (checkboxes)
- `ANKI_MCHOICE_SHUFFLE` property: `t` (default) or `nil` to control shuffle

### Multi-answer example

```org
* Select all prime numbers:
:PROPERTIES:
:ANKI_STYLE: mchoice
:END:
- [x] 2
- [x] 3
- [ ] 4
- [x] 5
- [ ] 6
```

## Anki Note Type

### Name

`emacs-anki-mchoice` (customizable via `emacs-anki-org-mchoice-note-type`)

### Base type

`basic` (not cloze -- all logic handled by templates)

### Fields

| # | Field | Purpose | Example |
|---|-------|---------|---------|
| 1 | Question | Question text (HTML) | "What is the capital of France?" |
| 2 | Choices | All choices separated by `<br>` | "Paris\<br>London\<br>Berlin\<br>Madrid" |
| 3 | Answers | Correct answer bitmap, space-separated | "1 0 0 0" |
| 4 | Sources | Reference/source material | optional |
| 5 | Remarks | Explanation/notes | optional |
| 6 | Extra | Additional information | optional |

### Template

Single template "Card 1" with front and back.

## Card Template Design

### anki-persistence

Inlined in `<script>` tags within templates (~2KB). Provides state persistence from front to back card. Fallback chain: `sessionStorage` -> `window.py` -> `window.qt`.

### Front Template

**Logic flow:**

1. Display Question field as HTML
2. Parse Choices field: `split('<br>')` -> filter empty -> array of choice strings
3. Parse Answers field: `split(' ')` -> map to numbers -> bitmap array
4. Create indexed pairs: `[{text, correct, originalIndex}]`
5. If shuffle enabled: Fisher-Yates shuffle the pairs
6. Detect mode: count of `correct === 1` entries
   - 1 correct = SC mode -> render `<input type="radio">`
   - 2+ correct = MC mode -> render `<input type="checkbox">`
7. SC interaction: clicking a radio button triggers `pycmd('ans')` (desktop) or `showAnswer()` (AnkiDroid) for auto-flip
8. MC interaction: user selects checkboxes, manually flips card
9. Save to Persistence: shuffled order, user selections, mode

### Back Template

**Logic flow:**

1. Restore from Persistence: shuffled order, user selections, mode
2. Display Question field
3. Render choices with feedback coloring:
   - Correct + selected -> green (`correct` class)
   - Wrong + selected -> red (`wrong` class)
   - Correct + not selected -> green highlight (missed answer)
   - Wrong + not selected -> no special styling
4. Result text:
   - SC: "Correct!" or "Wrong."
   - MC: "Correct answers: X%" (percentage)
5. Conditionally display Sources, Remarks, Extra fields (only if non-empty)
6. Clear Persistence

### CSS

```css
.mchoice-container { margin: 10px 0; }
.mchoice-option { padding: 8px 12px; margin: 4px 0; border-radius: 6px; cursor: pointer; }
.mchoice-option:hover { background-color: #f0f0f0; }
.mchoice-correct { background-color: #90EE90; }  /* lime green */
.nightMode .mchoice-correct { background-color: #006600; }
.mchoice-wrong { background-color: #FFB6C1; }  /* light red */
.nightMode .mchoice-wrong { background-color: #8B0000; }
.mchoice-missed { background-color: #90EE90; border: 2px dashed #006600; }
.mchoice-result { margin-top: 12px; font-weight: bold; font-size: 1.1em; }
.mchoice-meta { margin-top: 16px; font-size: 0.9em; color: #666; }
```

## Org Parsing & Field Extraction

### Function: `emacs-anki--org-subtree-fields-mchoice`

**Input:** Org subtree with `ANKI_STYLE: mchoice`

**Process:**

1. Extract heading text -> `Question` field (export to HTML)
2. Parse body with `org-element-parse-buffer`
3. Find `plain-list` element containing `item` elements with checkboxes
4. For each item:
   - Read checkbox state: `on` (`[x]`) or `off` (`[ ]`)
   - Extract item text content (export to HTML)
   - Append to choices list and answers bitmap
5. Join choices with `<br>` -> `Choices` field
6. Join answers with space -> `Answers` field (e.g., "1 0 0 0")
7. Read properties:
   - `ANKI_MCHOICE_SHUFFLE` -> included in note metadata
   - `ANKI_SOURCES` -> `Sources` field
   - `ANKI_REMARKS` -> `Remarks` field

**Output:** Alist of `(field-name . value)` pairs

### Validation

- At least 2 choices required
- At least 1 `[x]` (correct answer) required
- Warn if all choices are marked correct

## Emacs Interactive Rendering

### Study Mode Front

```
What is the capital of France?

  [○] London
  [○] Paris
  [○] Berlin
  [○] Madrid
```

- SC mode: `○` (empty circle) markers
- MC mode: `☐` (empty checkbox) markers
- Choices displayed in shuffled order (if enabled)
- Each choice is a clickable text-property region

### User Interaction

| Key | Action |
|-----|--------|
| `RET` / mouse click | Toggle choice at cursor position |
| `1`-`9` | Toggle choice by number |
| SC select | Auto-show answer (like Anki auto-flip) |
| MC confirm | `RET` on empty area or dedicated key to submit |

**SC behavior:**
- `○` -> `●` (only one selected at a time, previous deselected)
- Selection triggers answer reveal

**MC behavior:**
- `☐` -> `☑` (multiple toggleable)
- Explicit confirm action to reveal answers

### Study Mode Back

```
What is the capital of France?

  [○] London
  [●] Paris  ✓ correct
  [○] Berlin
  [○] Madrid

Result: Correct!
```

- Correct + selected: green face + `✓`
- Wrong + selected: red face + `✗`
- Correct + not selected: green face (highlight missed answer)
- MC: percentage display (e.g., "Correct: 75%")

### Implementation Details

- `emacs-anki--mchoice-state`: buffer-local variable storing selection state
- text-properties: `mchoice-index` (choice number), `keymap` (click events)
- `emacs-anki--study-mchoice-family-p`: family detection function
- `emacs-anki--study-render-mchoice-from-fields`: main render function
- Integration with existing `emacs-anki--study-answer` flow

## Integration Points in emacs-anki.el

### Registration

1. `(require 'emacs-anki-mchoice)` + `declare-function`
2. Add `"mchoice"` case to `emacs-anki--org-note-type-spec-for-style`
3. Add `"mchoice"` case to field extraction dispatch in `emacs-anki--org-subtree-note-spec`
4. Add `emacs-anki-org-mchoice-note-type` customization variable (default: `"emacs-anki-mchoice"`)
5. Add `"mchoice"` to `emacs-anki--org-default-note-type-for-style`

### Rendering Registration

1. `emacs-anki--study-mchoice-family-p` for note type detection
2. Register in `emacs-anki--study-render-known-template-html` dispatch
3. Add mchoice-specific keybindings to study mode keymap (contextual)

## Module File Structure

Single file: `lisp/emacs-anki-mchoice.el`

**Public API:**
- `emacs-anki-mchoice-note-type-spec` -- returns note type specification alist
- `emacs-anki--org-subtree-fields-mchoice` -- org field extraction

**Internal:**
- Template constants (front HTML/JS, back HTML/JS, CSS)
- Choice parsing helpers
- Settings normalization
- Emacs rendering functions and keybindings
