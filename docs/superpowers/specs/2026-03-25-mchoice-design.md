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
| 4 | Settings | Configuration string: `shuffle` | "shuffle" or "noshuffle" |
| 5 | Sources | Reference/source material | optional |
| 6 | Remarks | Explanation/notes | optional |
| 7 | Extra | Additional information | optional |

**Choice text encoding:** Choices are plain text (not HTML). Each choice is joined with `<br>` as a delimiter. Choices must not contain `<br>` tags internally. The org-to-field extraction strips HTML from choice text to prevent delimiter collision.

**Settings field format:** Simple keyword string. Currently only `shuffle` or `noshuffle`. Extensible for future settings (pipe-delimited, e.g., `shuffle|future-option`).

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
4. Parse Settings field: read shuffle preference (`"shuffle"` or `"noshuffle"`)
5. Create indexed pairs: `[{text, correct, originalIndex}]`
6. If shuffle enabled (Settings = `"shuffle"`): Fisher-Yates shuffle the pairs
7. Count how many entries have `correct` set to 1. If exactly 1 is correct -> SC mode (radio buttons). If 2+ are correct -> MC mode (checkboxes)
   - SC: render `<input type="radio" name="mc">`
   - MC: render `<input type="checkbox">`
8. Save selections and shuffled order to Persistence BEFORE any card flip (critical: DOM is destroyed on flip)
9. SC interaction: on radio click -> save to Persistence -> trigger `pycmd('ans')` (desktop) or `showAnswer()` (AnkiDroid) for auto-flip
10. MC interaction: user selects checkboxes, manually flips card. Persistence is saved on each checkbox toggle

### Back Template

**Logic flow:**

1. Attempt to restore from Persistence: shuffled order, user selections, mode
2. **Persistence fallback:** If restoration fails (sessionStorage cleared, platform incompatibility), render all choices in original (unshuffled) order with correct answers highlighted. Display "(Selection state unavailable)" instead of user-selection feedback. This ensures the back template always shows meaningful content.
3. Display Question field
4. Render choices with feedback coloring:
   - Correct + selected -> green (`mchoice-correct` class)
   - Wrong + selected -> red (`mchoice-wrong` class)
   - Correct + not selected -> green dashed border (`mchoice-missed` class, highlight missed answer)
   - Wrong + not selected -> no special styling
5. Result text:
   - SC: "Correct!" or "Wrong."
   - MC: "Correct: X%" where formula = `(correct_selected + wrong_not_selected) / total_choices * 100`. Example: 5 choices (3 correct, 2 wrong), user selects 2 correct + 1 wrong. correct_selected=2, wrong_not_selected=1 (2 total wrong - 1 wrong selected). Score: (2+1)/5 = 60%
6. Conditionally display Sources, Remarks, Extra fields (only if non-empty)
7. Clear Persistence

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
2. Narrow to subtree body (after `org-end-of-meta-data` to `org-end-of-subtree`), then parse with `org-element-parse-buffer`
3. Find `plain-list` element containing `item` elements with checkboxes
4. For each item:
   - Read checkbox state via `(org-element-property :checkbox item)`: `on` (`[x]`) or `off` (`[ ]`)
   - Extract item text content as **plain text** (not HTML -- to prevent `<br>` delimiter collision)
   - Append to choices list and answers bitmap
5. Join choices with `<br>` -> `Choices` field
6. Join answers with space -> `Answers` field (e.g., "1 0 0 0")
7. Read properties and build Settings:
   - `ANKI_MCHOICE_SHUFFLE` -> normalize to `"shuffle"` (default) or `"noshuffle"` -> `Settings` field
   - `ANKI_SOURCES` -> `Sources` field
   - `ANKI_REMARKS` -> `Remarks` field

**`export-html` handling:** mchoice manages its own field formatting (like ovcloze), so `export-html` should be `nil` for mchoice style. The gate is in `emacs-anki--org-subtree-note-spec` where the current check `(not (eq style 'ovcloze))` must become `(not (memq style '(ovcloze mchoice)))`. The Question field is exported to HTML explicitly within the mchoice extraction function.

**Output:** Alist of `(field-name . value)` pairs

### Validation

- At least 2 choices required (error: `user-error` blocks push)
- At least 1 `[x]` (correct answer) required (error: `user-error` blocks push)
- All choices marked correct: `display-warning` with `:warning` level (non-blocking, but alerts user)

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
| `C-c C-c` | MC: confirm selections and reveal answers |

**Keybinding conflict resolution:** The `1`-`9` keys conflict with study mode's answer rating keys (`1`=Again, `2`=Hard, `3`=Good, `4`=Easy). Resolution: mchoice uses a **temporary overlay keymap** (`emacs-anki--mchoice-front-map`) that is active only during front-side display (when `emacs-anki--study-show-back` is nil). On answer reveal (SC auto-flip or MC confirm), the overlay keymap is removed, restoring the standard `1`-`4` rating key bindings. The overlay keymap is set via `(set-transient-map)` or by setting a buffer-local `overriding-local-map` that is cleared on answer reveal.

**SC behavior:**
- `○` -> `●` (only one selected at a time, previous deselected)
- Selection triggers answer reveal, overlay keymap removed

**MC behavior:**
- `☐` -> `☑` (multiple toggleable)
- `C-c C-c` to confirm selections and reveal answers, overlay keymap removed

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

- **`emacs-anki--mchoice-state`**: buffer-local variable storing selection state.
  - Structure: `(:shuffled-indices [2 0 3 1] :selections [nil nil nil nil] :mode sc :choices ["Paris" "London" ...] :answers [1 0 0 0])`
  - Initialized: on render (when mchoice card is displayed in front mode)
  - Cleared: on card advance (`emacs-anki--study-next`) -- must be added to the cleanup path alongside typed-input state
- text-properties: `mchoice-index` (choice number), `keymap` (click events)
- `emacs-anki--study-mchoice-family-p`: family detection function
- `emacs-anki--study-render-mchoice-from-fields`: main render function
- **`emacs-anki--study-answer-only-p` handling**: mchoice cards use `basic` type but need front/back separation for interactive mode. mchoice should return `nil` from `answer-only-p` (which it does naturally as a basic type), and the study renderer must ensure the front is shown first with interactive choices, then the back is shown only after answer reveal. This aligns with how basic cards already work in the study flow.
- Integration with existing `emacs-anki--study-answer` flow

## Integration Points in emacs-anki.el

### Registration

1. `(require 'emacs-anki-mchoice)` + `declare-function`
2. Add `"mchoice"` case to `emacs-anki--org-style-from-entry` returning `'mchoice` symbol (entry point that maps `ANKI_STYLE` property string to internal symbol)
3. Add `"mchoice"` case to `emacs-anki--org-note-type-spec-for-style`
4. Add `"mchoice"` case to field extraction dispatch in `emacs-anki--org-subtree-note-spec`
5. Add `emacs-anki-org-mchoice-note-type` customization variable (default: `"emacs-anki-mchoice"`)
6. Add `"mchoice"` to `emacs-anki--org-default-note-type-for-style`

### noteTypeSpec Provisioning

mchoice uses `basic` type (not `cloze`). The existing `emacs-anki--org-subtree-note-spec` has a cloze-type guard for noteTypeSpec provisioning (used by ovcloze/overlapper). mchoice needs a parallel path:

- Add `mchoice` to the `memq` check that gates `noteTypeSpec` inclusion (alongside `ovcloze` and `overlapper`)
- Skip the `cloze-p` guard for mchoice since it uses `basic` type
- The noteTypeSpec provisioning call (`emacs-anki--org-note-type-spec-for-style`) is already style-agnostic and will work for mchoice

### Rendering Registration

1. `emacs-anki--study-mchoice-family-p` for note type detection
2. Register in `emacs-anki--study-render-known-template-html` dispatch
3. Add mchoice-specific keybindings to study mode keymap (contextual)

## Module File Structure

Single file: `lisp/emacs-anki-mchoice.el`

**Cross-module API** (called from emacs-anki.el):
- `emacs-anki-mchoice-note-type-spec` -- returns note type specification alist
- `emacs-anki--org-subtree-fields-mchoice` -- org field extraction
- `emacs-anki--study-render-mchoice-from-fields` -- Emacs study mode rendering
- `emacs-anki--study-mchoice-family-p` -- note type family detection

**Internal:**
- Template constants (front HTML/JS, back HTML/JS, CSS)
- Choice parsing helpers
- Settings normalization (`emacs-anki--org-mchoice-shuffle-normalize`)
- Emacs interactive rendering (selection state, keybindings, toggle logic)
