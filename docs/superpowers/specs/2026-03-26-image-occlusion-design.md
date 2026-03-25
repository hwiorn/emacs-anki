# Image Occlusion Design Spec

## Overview

Image Occlusion for emacs-anki: SVG-based mask overlay system that creates cloze-like cards from images. Supports both Anki built-in IO format (default) and Image Occlusion Enhanced (IOE) plugin format. Includes a custom mask editor inspired by el-easydraw's SVG rendering approach and IOE's editor UX.

## Architecture

Two new modules following existing style-module pattern (ovcloze, overlapper, lpcg):

- `emacs-anki-image-occlusion.el` — Note type specs, format conversion, card generation, org integration, study rendering
- `emacs-anki-io-editor.el` — Interactive mask editor (SVG canvas, mouse interaction, drawing tools)

## Data Model

### Internal Mask Representation

All masks use a unified internal structure regardless of source format:

```elisp
'(:uuid "a1b2c3d4..."
  :image-file "/path/to/image.png"
  :image-width 1449
  :image-height 674
  :mode "ao"  ; "ao" (hide-all) or "oa" (hide-one)
  :masks ((:id 1 :type rect :x 240.8 :y 14.2 :width 217.6 :height 123.5 :label nil)
          (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40 :label "hint")
          (:id 3 :type path :d "M10,20 L30,40 L50,20 Z" :label nil)
          (:id 4 :type group :children ((:type rect ...) (:type ellipse ...)) :label nil)))
```

### Format Conversion

**IOE format:**
- Internal -> IOE: Generate 3 SVG files per mask (Original `_O.svg`, Question `_Q.svg`, Answer `_A.svg`). Insert `<img src="...">` tags into note fields.
- IOE -> Internal: Parse Original SVG's last `<g>` (Masks layer), extract `<rect>`, `<ellipse>`, `<path>`. Parse ID pattern (`uuid-ao-N`) for mode and ordinal.

**Built-in IO format:**
- Internal -> Built-in: Convert masks to cloze text: `{{c1::image-occlusion:rect:left=240.8:top=14.2:width=217.6:height=123.5:fill=#ffeba2}}`
- Built-in -> Internal: Parse cloze text with regex to extract shape parameters.

### Note Type Specs

**IOE (11 fields):** ID (hidden), Header, Image, Question Mask, Footer, Remarks, Sources, Extra 1, Extra 2, Answer Mask, Original Mask

**Built-in IO (5 fields):** Occlusion, Image, Header, Back Extra, Comments

## Mask Editor (`emacs-anki-io-editor.el`)

### Architecture

Implementation approach from el-easydraw: Emacs overlay with SVG image display, keymap-based mouse event capture, `create-image` for real-time rendering.

Feature set from IOE editor: background image with mask shapes, mask colors/stroke settings, mode selection (ao/oa), shape grouping.

### Canvas Structure

```
+- emacs-anki-io-editor-mode -----------------------+
| +- Toolbar (header-line) -----------------------+  |
| | [Rect] [Ellipse] [Path] [Select] | ao/oa      |  |
| +-----------------------------------------------+  |
|                                                     |
| +- SVG Canvas (Emacs overlay) ------------------+  |
| |  <svg>                                         |  |
| |    <image href="original.png"/>                |  |
| |    <g id="masks">                              |  |
| |      <rect fill="#FFEBA2" stroke="#2D2D2D"/>   |  |
| |    </g>                                         |  |
| |    <g id="ui">  (selection handles, removed     |  |
| |                  on save)                       |  |
| |    </g>                                         |  |
| |  </svg>                                         |  |
| +------------------------------------------------+  |
| +- Status (mode-line) --------------------------+  |
| | Tool: Rect | Masks: 5 | Mode: Hide All (ao)   |  |
| +-----------------------------------------------+  |
+-----------------------------------------------------+
```

### Tools and Keybindings

| Key | Tool | Description |
|-----|------|-------------|
| `r` | Rect | Drag to create rectangle |
| `e` | Ellipse | Drag to create ellipse |
| `p` | Path | Click to add vertices, `RET`/double-click to close |
| `s` | Select | Click to select, drag to move, handle drag to resize |
| `d` / `DEL` | Delete | Delete selected shape |
| `g` | Group | Group selected shapes into `<g>` (IOE group mask) |
| `l` | Label | Add hint `<text>` to selected shape |
| `m` | Mode | Toggle ao <-> oa |
| `C-z` | Undo | Undo last action |
| `C-S-z` | Redo | Redo |
| `C-c C-c` | Finish | Confirm masks, proceed to card creation |
| `C-c C-k` | Cancel | Cancel editor |

### Mouse Interaction (el-easydraw pattern)

1. **Coordinate transform**: `posn-x-y` -> apply image scale ratio -> SVG coordinates
2. **Shape creation**: `down-mouse-1` start -> `mouse-movement` preview -> `mouse-1` up confirm
3. **Hit test**: Click coordinate against shapes in reverse order (topmost first)
4. **Move/Resize**: Selected shape drag -> delta calculation -> property update
5. **Render loop**: On change -> update SVG DOM -> `create-image 'svg` -> refresh overlay display

### Undo/Redo

State snapshot stacks:
- `emacs-anki-io-editor--undo-stack`: previous mask state list
- `emacs-anki-io-editor--redo-stack`: redo stack
- Push current state to undo stack before each operation

### SVG Layer Structure (IOE compatible)

```xml
<svg xmlns="http://www.w3.org/2000/svg" width="1449" height="674">
  <g><title>Labels</title>
    <!-- hint text (optional) -->
  </g>
  <g><title>Masks</title>
    <rect id="uuid-ao-1" x="..." y="..." width="..." height="..."
          fill="#FFEBA2" stroke="#2D2D2D"/>
  </g>
</svg>
```

Editor-only UI elements (`<g id="ui">`) are stripped on save, following el-easydraw's pattern.

Note: The editor uses a 2-group internal structure (Labels + Masks). IOE export/import handles the full IOE layer structure during format conversion, ensuring round-trip compatibility with the IOE plugin.

### Error Handling

- **Zero masks on finish** (`C-c C-c`): Warn "No masks drawn. Create at least one mask." and stay in editor.
- **Image load failure**: Display error message, abort editor opening.
- **Unsupported image format**: Check via `image-type-available-p` before opening; error if SVG rendering unavailable.
- **Undo on empty stack**: No-op, display "Nothing to undo" in minibuffer.
- **Redo on empty stack**: No-op, display "Nothing to redo" in minibuffer.
- **Image too large**: Scale down for editor display using `emacs-anki-image-max-width-ratio`, preserving original coordinates in mask data.

## Card Generation Modes (IOE behavior)

### Hide All, Guess One (`ao`)

For N masks, generates N cards. For card targeting mask k:

| | Question (front) | Answer (back) |
|---|---|---|
| Mask k | `fill="#FF7E7E"` (red) + `class="qshape"` | Removed (area revealed) |
| Other masks | `fill="#FFEBA2"` (yellow), retained | `fill="#FFEBA2"`, retained |

### Hide One, Guess One (`oa`)

For N masks, generates N cards. For card targeting mask k:

| | Question (front) | Answer (back) |
|---|---|---|
| Mask k | `fill="#FF7E7E"` (red) + `class="qshape"` | Removed |
| Other masks | All removed (areas revealed) | All removed |

### SVG Generation Logic (IOE plugin reproduction)

- Original SVG (`_O.svg`): All masks with assigned IDs. One file shared across all notes.
- Question SVG (`_Q.svg`): Mode-specific mask visibility (see table above).
- Answer SVG (`_A.svg`): Mode-specific mask removal (see table above).

Additional IOE behaviors:
- Recursively strip `opacity`, `fill-opacity`, `stroke-opacity` from mask nodes
- Filter shapes with area <= 0.01% of canvas
- Do not change `fill` on `<text>` elements (preserve hint text)
- Recursively apply color changes inside `<g>` groups

### Built-in IO Mode Mapping

```
;; ao mode: default behavior (all inactive shapes hidden)
{{c1::image-occlusion:rect:left=240:top=14:width=217:height=123:fill=#ffeba2}}

;; oa mode: hideinactive=0 per cloze
{{c1::image-occlusion:rect:left=240:top=14:width=217:height=123:fill=#ffeba2:hideinactive=0}}
```

## Study Rendering

### SVG Compositing

At study time, composite original image + mask into a single SVG via `create-image`:

Uses `file://` URI referencing the image in `collection.media/` (not base64 data URI, which causes librsvg rendering issues with large images).

**Question (front):**
```xml
<svg xmlns="http://www.w3.org/2000/svg"
     width="1449" height="674">
  <image href="file:///path/to/collection.media/image.png" width="1449" height="674"/>
  <g>
    <rect x="240.8" y="14.2" width="217.6" height="123.5"
          fill="#FF7E7E" stroke="#2D2D2D" stroke-width="3"/>  <!-- target -->
    <rect x="490.8" y="20.1" width="135.3" height="114.7"
          fill="#FFEBA2" stroke="#2D2D2D" stroke-width="3"/>  <!-- other -->
  </g>
</svg>
```

**Answer (back):** Same structure but with mode-appropriate mask element removal. "Removed" means the entire SVG element (`<rect>`, `<ellipse>`, `<path>`, or `<g>`) is deleted from the DOM, not just fill changed.

### Format Detection and Routing

```
Card data received
  +- IOE note type detected -> Load Question Mask SVG -> parse masks
  |                            + extract image path from Image field
  |                            -> SVG compositing render
  |
  +- Built-in IO detected -> Parse Occlusion field cloze text
                              + extract image path from Image field
                              -> SVG compositing render (same pipeline)
```

Both formats convert to internal mask representation, then use the same SVG compositing function.

### Image Scaling

Respect `emacs-anki-image-max-width-ratio` for window-sized rendering. SVG viewBox adjusts while maintaining aspect ratio.

## Card Creation Flow

### Interactive Flow

```
M-x emacs-anki-image-occlusion-create
  |
  +- Select image file (read-file-name)
  |
  +- Mask editor opens (emacs-anki-io-editor-mode)
  |   +- Draw masks -> C-c C-c finish
  |
  +- Context branch:
  |   +- Called from org-mode buffer?
  |   |   +- Generate org heading with metadata
  |   |       -> Later sync via org-push
  |   |
  |   +- Other (browser, standalone)?
  |       +- Select deck -> immediate card creation (bridge RPC)
  |
  +- Format branch (emacs-anki-io-default-format):
      +- 'builtin (default) -> cloze text generation, 1 note -> N cards
      +- 'ioe -> SVG file generation + media save, N notes via notes_create_batch
```

### Org Heading Structure

```org
* Image Occlusion: Screenshot_20260325_231202
:PROPERTIES:
:ANKI_NOTE_TYPE: Image Occlusion
:ANKI_DECK: TestImageOcclusion
:ANKI_STYLE: image-occlusion
:ANKI_IO_MODE: ao
:ANKI_IO_FORMAT: builtin
:ANKI_IO_IMAGE: ~/images/Screenshot_20260325_231202.png
:ANKI_NOTE_ID:
:ANKI_IO_NOTE_IDS:
:END:

#+begin_io_masks
((:id 1 :type rect :x 240.8 :y 14.2 :width 217.6 :height 123.5)
 (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40 :label "hint")
 (:id 3 :type path :d "M10,20 L30,40 L50,20 Z")
 (:id 4 :type group :label "grouped"
  :children ((:type rect :x 50 :y 400 :width 100 :height 50)
             (:type ellipse :cx 100 :cy 425 :rx 30 :ry 20))))
#+end_io_masks

** Header
Optional header text

** Back Extra
Optional extra info
```

### Org Properties

| Property | Purpose | Default |
|----------|---------|---------|
| `ANKI_STYLE` | Fixed `image-occlusion` | - |
| `ANKI_IO_MODE` | `ao` / `oa` (overrides editor setting) | `ao` |
| `ANKI_IO_FORMAT` | `builtin` / `ioe` (overrides default) | `builtin` |
| `ANKI_IO_IMAGE` | Original image path | - |
| `ANKI_IO_NOTE_IDS` | Comma-separated note IDs (IOE format, N notes) | - |

### Mask Re-editing

`M-x emacs-anki-image-occlusion-edit` — cursor on org heading -> load `io_masks` block + image -> reopen editor. On finish, update block.

## Bridge Communication

### New Bridge RPC

```python
def media_write_batch(self, files):
    """Write files directly to collection.media/.
    files: [{"name": "uuid-ao-1-Q.svg", "data": "<svg>...</svg>"}, ...]
    Filenames are sanitized (no path separators, no '..')."""
```

This avoids temp file round-trips for bulk SVG writes. Follows existing `media_import`/`media_export` naming convention.

### Card Creation Sequences

**Built-in IO:** `note_create` once -> 1 note with cloze -> N cards auto-generated by Anki. `ANKI_NOTE_ID` stores the single note ID.

**IOE:** `media_write_batch` (SVG files) -> `notes_create_batch` once -> N notes auto-generated. `ANKI_IO_NOTE_IDS` stores comma-separated note IDs (e.g., `"1234,1235,1236,1237,1238"`). On re-sync/update, all tracked note IDs are updated or deleted as a group. `ANKI_NOTE_ID` stores the first note ID for compatibility with existing emacs-anki workflows.

### Image Media Handling

Both formats copy original image to `collection.media/` via existing `emacs-anki--media-dir`.

## Module Integration

### Changes to `emacs-anki.el`

1. Add `(require 'emacs-anki-image-occlusion)`
2. `emacs-anki--org-style-from-entry`: Add `"image-occlusion"` -> `'image-occlusion` branch
3. `emacs-anki--org-default-note-type-for-style`: Add `'image-occlusion` -> format-dependent note type name
4. `emacs-anki--org-note-type-spec-for-style`: Add `'image-occlusion` -> `(emacs-anki-io-note-type-spec ...)`
5. `emacs-anki--org-subtree-note-spec` (`style-result` pcase and `fields` pcase): Add `'image-occlusion` branches
6. `emacs-anki--org-collect-entry`: Add `'image-occlusion` -> `(emacs-anki-io--org-subtree-fields ...)`
7. `emacs-anki--study-detect-template-type`: Detect "Image Occlusion" -> `'image-occlusion`, "Image Occlusion Enhanced" -> `'image-occlusion-enhanced`
8. `emacs-anki--study-render-known-template-html`: Add `'image-occlusion` and `'image-occlusion-enhanced` -> `(emacs-anki-io--render-card ...)`

### Note Type Templates and CSS

**Built-in IO**: Uses Anki's native "Image Occlusion" note type (already exists in Anki 23.10+). No provisioning needed — the note type is built-in. If missing (older Anki), `emacs-anki-io-note-type-spec` returns a spec that provisions it with the standard Anki IO templates.

**IOE**: Provisions "Image Occlusion Enhanced" note type with templates matching the IOE plugin:

Front template (qfmt):
```html
{{#Image}}
<div id="io-header">{{Header}}</div>
<div id="io-wrapper">
  <div id="io-overlay">{{Question Mask}}</div>
  <div id="io-original">{{Image}}</div>
</div>
<div id="io-footer">{{Footer}}</div>
{{/Image}}
```

Back template (afmt):
```html
{{#Image}}
<div id="io-header">{{Header}}</div>
<div id="io-wrapper">
  <div id="io-overlay">{{Answer Mask}}</div>
  <div id="io-original">{{Image}}</div>
</div>
{{#Footer}}<div id="io-footer">{{Footer}}</div>{{/Footer}}
<button id="io-revl-btn" onclick="toggle();">Toggle Masks</button>
<div id="io-extra-wrapper">
  {{#Remarks}}<div class="io-extra-entry"><div class="io-field-descr">Remarks</div>{{Remarks}}</div>{{/Remarks}}
  {{#Sources}}<div class="io-extra-entry"><div class="io-field-descr">Sources</div>{{Sources}}</div>{{/Sources}}
  {{#Extra 1}}<div class="io-extra-entry"><div class="io-field-descr">Extra 1</div>{{Extra 1}}</div>{{/Extra 1}}
  {{#Extra 2}}<div class="io-extra-entry"><div class="io-field-descr">Extra 2</div>{{Extra 2}}</div>{{/Extra 2}}
</div>
{{/Image}}
```

CSS: IOE's standard CSS with `#io-wrapper { position: relative; }`, `#io-overlay { position: absolute; z-index: 3; }`, `#io-original { position: relative; z-index: 2; visibility: hidden; }`.

### Org-to-Fields Conversion Logic

`emacs-anki-io--org-subtree-fields` reads the org heading and converts to bridge-ready fields:

**Built-in IO path:**
1. Read `ANKI_IO_IMAGE` -> copy to media dir -> `Image` field: `<img src="filename">`
2. Read `#+begin_io_masks` block -> parse s-expressions -> convert to cloze text -> `Occlusion` field
3. Read `** Header` sub-heading -> `Header` field
4. Read `** Back Extra` sub-heading -> `Back Extra` field
5. Return `(:fields ((Occlusion . "{{c1::...}}{{c2::...}}") (Image . "<img ...>") ...) :noteTypeSpec (...))`

**IOE path:**
1. Read `ANKI_IO_IMAGE` -> copy to media dir -> base `Image` field for all notes
2. Read `#+begin_io_masks` block -> parse s-expressions -> generate O/Q/A SVGs via `emacs-anki-io--generate-mask-svgs`
3. Write SVG files to media via `media_write_batch`
4. For each mask k, build field alist: `((ID . "uuid-ao-k") (Image . "<img ...>") (Question\ Mask . "<img ...>") (Answer\ Mask . "<img ...>") (Original\ Mask . "<img ...>") ...)`
5. Return list of N field alists + shared noteTypeSpec

### Public Interface (`emacs-anki-image-occlusion.el`)

```elisp
(emacs-anki-io-note-type-spec &optional format name)
(emacs-anki-image-occlusion-create)
(emacs-anki-image-occlusion-edit)
(emacs-anki-io--render-card card is-back)
(emacs-anki-io--org-subtree-fields &optional settings)
(emacs-anki-io--detect-format card)
(emacs-anki-io--parse-ioe-svg svg-string)
(emacs-anki-io--parse-builtin-cloze cloze-string)
(emacs-anki-io--generate-mask-svgs masks mode uuid width height)
(emacs-anki-io--generate-builtin-cloze masks mode)
```

### Public Interface (`emacs-anki-io-editor.el`)

```elisp
(emacs-anki-io-editor-open image-path &optional masks mode callback)
;; callback: (lambda (masks mode) ...) called on C-c C-c
```

## Configuration

```elisp
(defcustom emacs-anki-io-default-format 'builtin
  "IO card creation format."
  :type '(choice (const builtin) (const ioe))
  :group 'emacs-anki)

(defcustom emacs-anki-io-default-mode "ao"
  "IO card generation mode."
  :type '(choice (const "ao") (const "oa"))
  :group 'emacs-anki)

(defcustom emacs-anki-io-mask-fill "#FFEBA2"
  "Default mask fill color."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-question-fill "#FF7E7E"
  "Question target mask fill color."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-stroke-color "#2D2D2D"
  "Mask stroke color."
  :type 'string :group 'emacs-anki)

(defcustom emacs-anki-io-stroke-width 3
  "Mask stroke width in pixels."
  :type 'integer :group 'emacs-anki)
```
