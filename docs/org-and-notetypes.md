# Org Mode Sync, Note Types, and Image Occlusion

## Org ↔ Anki Sync

`emacs-anki` turns standard Org headings into Anki notes using properties (`ANKI_DECK`, `ANKI_NOTE_TYPE`, `ANKI_NOTE_ID`, `ANKI_TAGS`):

- **Document sync check**: `M-x emacs-anki-org-sync-check` scans the current Org buffer, fetches remote state in a single batched `notes_info` call, and displays a clickable summary buffer (`*emacs-anki-org-sync-check*`) classifying each heading as `SYNCED`, `UNPUSHED`, or `MISSING-REMOTE`.
- **Push Org → Anki**:
  - `M-x emacs-anki-org-push-buffer` / `M-x emacs-anki-org-push-subtree` / `M-x emacs-anki-org-push-dir`
  - Supports Basic, Cloze, Enhanced Cloze, Overlapping Cloze (`ovcloze`), LPCG, Multiple Choice, and Image Occlusion.
  - Conflict detection (`emacs-anki-org-sync-conflict-policy`) compares remote fields against `ANKI_IMPORT_HASH` before overwriting.
- **Pull Anki → Org**:
  - `M-x emacs-anki-org-pull-buffer` / `M-x emacs-anki-org-pull-deck`
  - Converts HTML back into Org markup, downloads media references into local assets, and tracks sync hashes.

## Specialized Note Types

### Enhanced & Overlapping Cloze (`lisp/emacs-anki-ovcloze.el`, `lisp/emacs-anki-cloze-overlapper.el`)
- **`ovcloze`**: Window-shifted overlapping cloze note type (`Text`, `Original`, `Settings`, `Prompts`, `Sources`, `Extra`) with configurable context window (`emacs-anki-ovcloze-context-before`, `emacs-anki-ovcloze-context-after`, `emacs-anki-ovcloze-window-size`).
- **`cloze-overlapper`**: Sliding-window cloze generation compatible with Anki's Cloze Overlapper workflow (`[Beginning]` / `[End]` markers).

### LPCG — Lyrics/Poetry Cloze Generator (`lisp/emacs-anki-lpcg.el`)
- Generates sequential context-prompted recall cards from multi-line verse or prose directly from Org headings.

### Multiple Choice (`lisp/emacs-anki-mchoice.el`)
- Interactive terminal & GUI multiple-choice rendering during study sessions with shuffled options and keyboard selection.

## Image Occlusion (`lisp/emacs-anki-image-occlusion.el`, `lisp/emacs-anki-io-*.el`)

Supports both Anki's built-in **Image Occlusion** (`{{cN::image-occlusion:...}}`) and **Image Occlusion Enhanced (IOE)** notes:

- **Study rendering**: Composites SVG masks directly onto the base image in GUI Emacs, and renders a clean structured text fallback in terminal Emacs (`-nw`).
- **Authoring**:
  - GUI mouse editor (`lisp/emacs-anki-io-editor.el`) for drawing, moving, resizing, grouping, and toggling `hide-all-guess-one` / `hide-one-guess-one` masks.
  - Terminal-friendly Org authoring via `ANKI_IO_IMAGE` and `#+begin_io_masks ... #+end_io_masks` blocks.
- **OCR auto-masking (`lisp/emacs-anki-io-ocr.el`)**:
  - Uses local `tesseract` (`emacs-anki-io-ocr-language`, `emacs-anki-io-ocr-min-confidence`, `emacs-anki-io-ocr-psm`) to detect label bounding boxes and populate `#+begin_io_masks`.
- **Opt-in LLM auto-masking (`lisp/emacs-anki-io-llm.el`)**:
  - Disabled by default (`emacs-anki-io-llm-enabled` is `nil`); reads API keys from `auth-source`, enforces HTTPS or loopback-only endpoints, caps image/response sizes, and validates JSON-only mask outputs.
