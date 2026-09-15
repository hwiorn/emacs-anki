# OCR-proposed Image Occlusion masks — implementation plan

> **For agentic workers:** use the `planning` skill's EXECUTE mode. Steps use
> `- [ ]` for tracking. Commit with a pathspec (`git commit -- <paths>`):
> other agents may share this worktree.

**Goal:** an org Image Occlusion heading gets its masks block filled from
tesseract's own OCR boxes, locally, with no network and no LLM — the first
way to make an occlusion mask that is neither a mouse drag nor hand-written
s-expressions.
**Architecture:** one new module, pure end to end except the two functions
that touch `executable-find` and `call-process`; one interactive command
wired at the existing org masks block.
**Tech Stack:** Emacs Lisp, ERT, tesseract (external, already installed).
**Spec:** `docs/specs/2026-09-15-io-ocr-masking-design.md`
**Allium:** `docs/requirements/2026-09-15-io-ocr-masking.allium`

---

## File Map

| File | Change |
|---|---|
| `lisp/emacs-anki-io-ocr.el` | **new** — TSV parsing, filters, line grouping, continuation-line merge, margin, overlap removal, mask emission, tesseract invocation, `emacs-anki-io-ocr-fill-masks` |
| `lisp/emacs-anki.el` | one `require` line, alongside the other IO modules |
| `test/emacs-anki-io-ocr-test.el` | **new** — every allium rule, pure-function fixtures plus a gated real-tesseract test |
| `README.md` | Image Occlusion section: OCR masking usage and limits |
| `handoff/SPEC-TASKS.md` | IO-OCR-1 line |

---

## Task 1: Parse tesseract TSV into word rows

- [ ] RED: a fixture TSV string with header row plus rows at levels 1-5
      parses to only the level-5 rows, each a plist with numeric
      `:left :top :width :height :conf` and string `:block :par :line
      :word :text`.
- [ ] RED: a word with empty text after trimming is not returned.
- [ ] GREEN: `emacs-anki-io-ocr--parse-tsv`.
- [ ] Commit `feat(io-ocr): parse tesseract's own tsv column layout`

## Task 2: Filters, then line grouping

- [ ] RED: a word below `emacs-anki-io-ocr-min-confidence` is excluded from
      its line's box.
- [ ] RED: a word below `emacs-anki-io-ocr-min-height` is excluded.
- [ ] RED: a word with no alphanumeric character (`----`, `···`, a bare
      arrow) is excluded; a real word starting with a hyphen (`-continued`)
      is not.
- [ ] RED: two words sharing `(block, par, line)` become one box, their
      bounds unioned and their text joined by a space in word order; a word
      in a different line stays its own box.
- [ ] GREEN: `emacs-anki-io-ocr--filter-words`,
      `emacs-anki-io-ocr--group-lines`.
- [ ] Commit `feat(io-ocr): filter noise and group words into line boxes`

## Task 3: Continuation-line merge, margin, overlap, mask emission

- [ ] RED: a line whose text starts with a lowercase letter merges into the
      previous line's box, text appended; one starting with `(` merges; one
      starting with `-` merges; one starting with an uppercase letter or a
      digit starts a new box.
- [ ] RED: `emacs-anki-io-ocr-merge-multiline` set to nil turns every line
      into its own box, merge or not.
- [ ] RED: a box padded by `emacs-anki-io-ocr-margin` grows on all four
      sides; given image bounds, a box against an edge does not cross it.
- [ ] RED: two padded boxes that intersect keep only the earlier one in
      reading order; two that do not intersect both survive.
- [ ] RED: a surviving box becomes `(:id N :type rect :x :y :width :height
      :label TEXT)`, ids assigned in order starting at 1.
- [ ] GREEN: `emacs-anki-io-ocr--merge-multiline`,
      `emacs-anki-io-ocr--add-margin`, `emacs-anki-io-ocr--remove-overlaps`,
      `emacs-anki-io-ocr--boxes-to-masks`, and the pipeline function
      `emacs-anki-io-ocr--tsv-to-masks` that composes Tasks 1-3 in order.
- [ ] Commit `feat(io-ocr): merge continuation lines and emit padded, de-overlapped masks`

## Task 4: Running tesseract itself

- [ ] RED: `emacs-anki-io-ocr--tesseract-available-p` is nil when
      `executable-find` is stubbed to return nil for the configured command.
- [ ] RED: `emacs-anki-io-ocr--lang-available-p` reads a stubbed
      `--list-langs` output and answers correctly for a present and an
      absent language.
- [ ] RED: `emacs-anki-io-ocr-fill-masks` signals `user-error` naming
      tesseract when it is not found, and signals `user-error` naming the
      language when the language is not installed — in both cases before
      any process that would OCR the image is started.
- [ ] GREEN: implement the two predicates and the guarded
      `emacs-anki-io-ocr--run` that calls tesseract via `call-process`.
- [ ] Commit `feat(io-ocr): refuse a missing tesseract or language by name`

## Task 5: The org-facing command

- [ ] RED: run in an org buffer at an Image Occlusion heading whose masks
      block is empty, `emacs-anki-io-ocr-fill-masks` (with
      `emacs-anki-io-ocr--run` stubbed to return fixture TSV) fills the
      block with masks that `emacs-anki-io--read-org-masks-block` /
      `emacs-anki-io--parse-org-masks-block` read back correctly.
- [ ] RED: with an existing non-empty masks block and `yes-or-no-p` stubbed
      to return nil, the block is untouched; stubbed to return t, it is
      replaced.
- [ ] RED: the command completes with `display-graphic-p` stubbed to nil —
      no image is shown or required.
- [ ] GREEN: implement `emacs-anki-io-ocr-fill-masks`, reusing
      `emacs-anki-io--read-org-masks-block` and the same block-replace shape
      `emacs-anki-image-occlusion-edit` already uses.
- [ ] Commit `feat(io-ocr): fill an org heading's masks block from OCR, with a confirm gate`

## Task 6: One real tesseract run

- [ ] Build a small PNG with readable text inside the test (SVG with
      `<text>`, rasterized by `rsvg-convert` — ImageMagick is not installed
      on this machine; see the design doc's measurement table).
- [ ] RED/GREEN together (this test only proves the wiring, it adds no new
      production code): run `emacs-anki-io-ocr--tsv-to-masks` against real
      `emacs-anki-io-ocr--run` output for that image; assert at least one
      mask with a non-empty `:label`.
- [ ] Skip the test when `tesseract` or `rsvg-convert` is missing; fail
      instead of skip when `EMACS_ANKI_REQUIRE_TESSERACT=1` — mirrors
      `EMACS_ANKI_REQUIRE_INTEROP`.
- [ ] Commit `test(io-ocr): prove the tesseract call against a real image`

## Task 7: Wiring, README, SPEC-TASKS

- [ ] `(require 'emacs-anki-io-ocr)` in `lisp/emacs-anki.el` next to the
      other IO modules.
- [ ] README: OCR masking usage under Image Occlusion, and its limits
      (language packs, vertical/rotated text, leader lines).
- [ ] `handoff/SPEC-TASKS.md`: IO-OCR-1 to 🏗 with a result summary.
- [ ] Commit `docs(io-ocr): wire the module in, and say how OCR masking works`

## Review gate

Byte-compile `lisp/emacs-anki-io-ocr.el` (and any other touched lisp file)
with `byte-compile-error-on-warn` at t, exit 0. Full ERT suite, 0 unexpected.
Three mutations against the pure pipeline (margin removed, overlap check
removed, confidence filter removed), each one must turn a passing assertion
red, then be reverted.

## Known gaps

- No language pack beyond `eng` is installed here, so Korean/Japanese text
  in an image is not recognized regardless of `emacs-anki-io-ocr-lang`;
  installing the pack is the user's step, matching the ADR's own finding.
- Vertical and rotated text are not detected — tesseract's TSV is
  axis-aligned boxes only.
- This task builds `ocr` alone. The `ocr+llm` and `llm` strategies from
  `docs/research/2026-09-13-image-occlusion-llm-design.md` remain designed
  but not built, and still need the opt-in/confirm/review-buffer machinery
  that document specifies.
