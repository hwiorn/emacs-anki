# OCR-proposed Image Occlusion masks

**ADR:** `docs/research/2026-09-13-image-occlusion-llm-design.md`, section
"폴백 — LLM 없는 자동 마스킹"
**Task it starts:** `IO-OCR-1` in `handoff/SPEC-TASKS.md` — "precedes the LLM
strategy"
**Contract:** `docs/requirements/2026-09-15-io-ocr-masking.allium`

## Why now

Image Occlusion has exactly one way to make a mask: drag a rectangle with a
mouse. The ADR above designed a three-strategy LLM system (`ocr+llm` / `llm`
/ `ocr`) and judged, unprompted, that unreviewed auto-generated masks should
never reach Anki — silent 3% misalignment produces a card that looks fine
and studies wrong for months. The `ocr` strategy alone needs no network, no
model and no user API key, so it does not wait on that judgment or on the
LLM work at all. It is also, on its own, the first way to author an
occlusion in a terminal without writing s-expressions by hand.

This mirrors what the AnkiWeb add-on "Auto Image Occlusion" does — tesseract
TSV, grouped by block/par/line, filtered by confidence and height, adjacent
continuation lines merged, boxes padded and de-overlapped — reimplemented
against this project's own data model rather than read from that add-on's
source.

## What was measured

| check | value |
|---|---|
| `tesseract --version` | 5.3.4 |
| `tesseract --list-langs` | `eng` only |
| `magick` / `convert` (ImageMagick) | not installed |
| `rsvg-convert` | installed |
| `python3` with Pillow | installed (12.3.0) |

No language pack beyond `eng` is here, so this feature ships with an English
default and a customizable language, not a bundled Korean path.
`emacs-anki-io-ocr-lang` and the availability guard exist because of this
gap, not despite it.

## Scope

**In:**

1. Run `tesseract IMAGE stdout -l LANG --psm PSM tsv` and parse its TSV.
2. Turn word-level rows into line-level candidate boxes: group by
   `(block_num, par_num, line_num)`, union the surviving words' boxes.
3. Filter before grouping: drop a word below
   `emacs-anki-io-ocr-min-confidence`, below `emacs-anki-io-ocr-min-height`,
   or matching `emacs-anki-io-ocr-leader-line-regexp` (a word with no
   alphanumeric character at all — the way a leader line or a rule tesseract
   mis-reads as text shows up).
4. Merge a continuation line into the previous box when its text starts
   with a lowercase letter, `(`, or `-` — the same three-way rule the ADR's
   source add-on uses for a wrapped label.
5. Pad every finished box by `emacs-anki-io-ocr-margin` pixels, clamped to
   the image.
6. Drop a later box that overlaps an already-kept one.
7. Emit `:type rect` masks in this project's own coordinate convention —
   absolute image pixels, the same numbers `emacs-anki-io--mask-bounding-box`
   and `emacs-anki-io--generate-builtin-cloze` already expect — with `:label`
   set to the recognized text, so a reviewer sees what each box covers
   without opening the image.
8. One interactive command, `emacs-anki-io-ocr-fill-masks`, run at an
   Image Occlusion org heading: OCR the heading's `ANKI_IO_IMAGE`, confirm
   before replacing a non-empty `#+begin_io_masks` block, write the result
   in the same s-expression format the block already reads. No image needs
   to be shown to run it.
9. `emacs-anki-io-ocr-fill-masks` refuses by name — not an internal error —
   when tesseract or the configured language is missing.

**Out:** the LLM strategies (`ocr+llm`, `llm`) from the ADR — those need the
provider backend, the review buffer and the opt-in/confirm machinery the ADR
designed and this task does not build. Sending any image to an external
service. Rotated or vertical text — tesseract's TSV output is axis-aligned
boxes only, and this task does not add a rotation model. A GUI review step —
the org masks block, already read by the exporter, is the review surface;
editing it is editing plain text.

## The pipeline is pure except two edges

Every step in "In" above 2-7 is a function from data to data — TSV string in,
mask plists out — with no I/O, so ERT drives it directly with fixture TSV
text and no tesseract process. The two edges that do touch the outside world
are isolated to their own functions:

```elisp
emacs-anki-io-ocr--tesseract-available-p ()   ; executable-find, no process started
emacs-anki-io-ocr--run (image-path lang psm)  ; the one call-process
```

`emacs-anki-io-ocr-fill-masks` (the org-facing command) is the only caller
of `--run`; every parsing/filtering/grouping/merging/margin/overlap function
downstream of it is unit-tested without a binary on `PATH` at all.

## Coordinates need no conversion

Tesseract's TSV `left top width height` are already absolute pixels in the
source image — the same convention this project's internal mask model uses
(`docs/research/2026-09-13-image-occlusion-llm-design.md`, "마스크 데이터
모델"). Unlike the LLM design's wire format, which normalizes to 0.0-1.0
because it has to survive a downscale before it reaches a model, OCR reads
the on-disk image directly, so there is no normalize/denormalize round trip
and nothing to invert.

## Error handling

`emacs-anki-io-ocr--tesseract-available-p` and the language check run
*before* `call-process`, the same "ask before touching the API" shape the
terminal-design ADR used for `image-size` — so a missing binary or language
pack is a named `user-error`, not a raw process failure surfacing as the
user's answer. `emacs-anki-io-ocr-fill-masks` signals `user-error` (not
`error`) for both: caller code and tests can tell "you need to install
something" apart from a real bug by the error type.

## Testing

Fixture TSV strings (tesseract's own column layout, built by hand) drive
every pure function — no tesseract process, no image file, no display. The
one integration test that runs real tesseract needs an actual image with
readable text; ImageMagick is not installed here, so the fixture is built by
handing Emacs-generated SVG markup with `<text>` to `rsvg-convert` (also
measured present above) and reading the PNG back. That test is skipped when
either `tesseract` or `rsvg-convert` is missing, and fails instead of
skipping when `EMACS_ANKI_REQUIRE_TESSERACT=1` — the same pattern
`EMACS_ANKI_REQUIRE_INTEROP` already uses, so the review gate cannot pass by
skipping the one test that proves the OCR call itself works.
