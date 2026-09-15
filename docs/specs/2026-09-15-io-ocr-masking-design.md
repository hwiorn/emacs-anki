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
continuation lines merged where tesseract grouped them, overlapping boxes
unioned, boxes padded without reaching their neighbours — reimplemented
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
   `(page_num, block_num, par_num, line_num)`, union the surviving words'
   boxes.  `page_num` is part of the key (not just `block_num, par_num,
   line_num`) so a multi-page run's numbering, which tesseract restarts on
   every page, cannot union two different pages' unrelated boxes together.
3. Filter before grouping: drop a word below
   `emacs-anki-io-ocr-min-confidence`, below `emacs-anki-io-ocr-min-height`,
   or matching `emacs-anki-io-ocr-leader-line-regexp` (a word with no
   alphanumeric character at all — the way a leader line or a rule tesseract
   mis-reads as text shows up).
4. Merge a continuation line into the previous box when tesseract put
   both in one block **and** its text starts with a lowercase letter, `(`,
   or `-` — the same three-way rule the ADR's source add-on uses for a
   wrapped label — its top edge is no farther below that box's bottom edge
   than `emacs-anki-io-ocr-merge-max-gap-ratio` times the height of that
   box's last line, its left/right span overlaps that box's, and its height
   is within 1.5 times that last line's.  At the default sparse `--psm 12`
   (and 11) tesseract gives every line its own block, so nothing merges
   there; at `--psm 6` wrapped labels merge, and so does anything tesseract
   reads as one paragraph.  Round three asked for merging at the default
   and got it from geometry alone; round four then measured stacked diagram
   labels with leader lines, a one-column table and a title over its
   caption joined into single masks, indistinguishable by gap, overlap or
   height.  A wrong merge silently loses a card, a wrong split leaves two
   masks to join by hand, so the default splits.
5. Merge boxes whose recognized text overlaps, repeating until the union
   overlaps nothing kept earlier.
6. Pad every box by up to `emacs-anki-io-ocr-margin` pixels, clamped to the
   image when its size is known (never clamped to a guessed size when it is
   not — see "Image size" below).  A side whose padding would reach a
   neighbour's is padded only to the middle of the gap, so nearby labels
   stay separate masks that meet at most, each covering its own text.  A
   box with zero width or height afterward — from a wrong or unknown image
   size clamping it down to nothing — is dropped, with a warning naming how
   many were dropped, rather than kept and reported as a success.
7. Emit `:type rect` masks in this project's own coordinate convention —
   absolute image pixels, the same numbers `emacs-anki-io--mask-bounding-box`
   and `emacs-anki-io--generate-builtin-cloze` already expect — with
   `:ocr-text` (not `:label`) set to the recognized text, so a reviewer
   sees what each box covers without opening the image.  This is
   deliberately not `:label`: that key is drawn as visible `<text>` on top
   of a mask in the IOE SVG renderer (Question and Original images
   included), so writing OCR's own recognized text there would print the
   answer directly onto the occlusion meant to hide it.
8. One interactive command, `emacs-anki-io-ocr-fill-masks`, run at an
   Image Occlusion org heading: OCR the heading's `ANKI_IO_IMAGE` *first*,
   then decide whether to write. If OCR finds nothing, the existing block
   is left exactly as it was and nothing is written — running the
   overwrite confirmation before OCR, based only on whether masks already
   existed, could replace a real block with an empty one when a run found
   nothing. If OCR does find masks and the block already holds one or
   more, asks before replacing them, naming how many OCR found. Writes the
   result in the same s-expression format the block already reads,
   through a `#+begin_io_masks` block-replace helper shared with
   `emacs-anki-image-occlusion-edit`. No image needs to be shown to run it.
9. `emacs-anki-io-ocr-fill-masks` refuses by name — not an internal error —
   when tesseract or the configured language is missing, when
   `ANKI_IO_IMAGE` does not have a recognized image extension, or when an
   existing `#+begin_io_masks` block cannot be read as masks (a distinct
   refusal from "no block at all").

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

## Image size

`emacs-anki-io--image-dimensions` (in `emacs-anki-image-occlusion.el`,
shared with the builtin/IOE exporters) asks a frame that can show images,
and otherwise reads the file's own header, recognised by its signature
rather than its name: PNG IHDR, JPEG SOF (fill bytes skipped), GIF, BMP
(top-down included) and the three WebP forms. No program's text summary is
consulted: `file -b` prints a JPEG's density before its size and a BMP's
resolution (`3780 x 3780 px/m`) after it, so any "first" or "last `NxN`"
rule reads the wrong pair for one of them — round three reproduced the
"last" rule shrinking BMP masks about twelvefold. A zero size, a frame cut
off, a side over 65535 (no JPEG, GIF or WebP can be, and tesseract refuses
one), or a format without a reader gives nil -- an export names an oversized
image's declared size rather than calling it unreadable.  A frame that shows
images is asked for the size at `:scale 1`: Emacs 29's `create-image` otherwise
scales by `image-scaling-factor` and reports the enlarged size.  Nil is rather than a guessed fallback — a wrong guess (this function used to
return 800x600 unconditionally as a last resort) would silently clamp
every OCR mask on the image to a size that has nothing to do with the real
one; `emacs-anki-io-ocr--tsv-to-masks` does not clamp the margin step at
all when it is not given a size. A box that still ends up with zero width
or height (a wrong-but-plausible size, or a value already at the image's
edge before padding) is dropped, with a warning, rather than kept and
counted toward "OCR proposed N mask(s)".

## Error handling

`emacs-anki-io-ocr--tesseract-available-p` and the language check run
*before* `call-process`, the same "ask before touching the API" shape the
terminal-design ADR used for `image-size` — so a missing binary or language
pack is a named `user-error`, not a raw process failure surfacing as the
user's answer. `ANKI_IO_IMAGE` is also checked against the project's
existing image-extension list before OCR runs, refusing a file that could
never be an image by name rather than by tesseract's own opaque failure.
An existing `#+begin_io_masks` block that cannot be read as masks (a
malformed s-expression, for instance) is caught and re-signaled as a named
`user-error`, distinct from "no block at all" — the two are different
problems and should not share a message. `emacs-anki-io-ocr--run` redirects
tesseract's stderr to its own temp file rather than mixing it into the tsv
stdout buffer (`call-process` only accepts a file name, not a buffer, as
the error-destination element of its `DESTINATION` list); a nonzero exit
signals a `user-error` naming a summary of what tesseract wrote to stderr.
`emacs-anki-io-ocr-fill-masks` signals `user-error` (not `error`) in every
one of these cases: caller code and tests can tell "you need to install or
fix something" apart from a real bug by the error type.

`emacs-anki-io-ocr--run` is synchronous — `call-process` blocks Emacs for
however long tesseract takes.  Measured against a large (6000x6000, the
review's own fixture) synthetic image on this machine: 1.82s, not fast
enough to treat as free.  This is accepted for now, not fixed: an async
rewrite (`make-process` plus a callback) is optional future work, not
required by this task's scope.

`EMACS_ANKI_REQUIRE_TESSERACT` is checked the same way
`EMACS_ANKI_REQUIRE_INTEROP` is elsewhere in this project: with `getenv`,
so any non-nil string value -- including the string `"0"` -- counts as
"required" and fails the one real-tesseract test instead of skipping it
when `tesseract`/`rsvg-convert` are missing. This is a known quirk of the
existing pattern, not something this task changes; setting the variable to
turn the gate off means unsetting it, not setting it to `0`.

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

`emacs-anki-io-ocr-psm` defaults to `12`, "sparse text with OSD"
(orientation and script detection) — tesseract needs `osd.traineddata`
installed alongside the language pack for this mode; without it, tesseract
itself fails at run time (a `user-error` naming tesseract's own stderr, per
"Error handling" above), not this project's own code.
