---
name: emacs-anki-org
description: "Author, structure, and validate Org-mode flashcard files for emacs-anki across all supported ANKI_STYLE formats (heading-body, field-headings, Cloze, ovcloze, overlap, lpcg, mchoice, image-occlusion, palace, Incremental Reading) and build 2-stage diagnostic level tests with adaptive follow-up decks. Use when creating or editing Anki Org decks, converting notes/docs/poems/diagrams into emacs-anki Org cards, generating multiple-choice or image-occlusion cards, or creating a placement/level test deck."
---

# emacs-anki Org Authoring Skill

Generate valid, push-ready Org-mode files for `emacs-anki` (`M-x emacs-anki-org-push-buffer` / `emacs-anki-org-push-subtree`).

## 1. Choose the Right `ANKI_STYLE`

Select the style that matches the learning material before writing headings:

| Material / Goal | `ANKI_STYLE` | `ANKI_NOTE_TYPE` | Best For |
|---|---|---|---|
| Simple Q&A | `heading-body` (default) | `Basic` / `Basic (and reversed card)` | Fast terminology, definitions, Q→A pairs |
| Multi-field / custom note | `field-headings` | Any (`Basic`, custom) | Explicit `** Front` / `** Back` / `** Extra` subheadings |
| Single-fact recall in context | `heading-body` or `field-headings` | `Cloze` | `{{c1::term::hint}}` active recall |
| Ordered list / process / sequence | `ovcloze` or `overlap` | Cloze / Overlapper (auto-ensured) | Sliding-window sequential recall (`ANKI_OVERLAP_MODE`) |
| Poem, lyrics, speech, code block | `lpcg` | `LPCG 1.0` (auto-ensured) | Line-by-line sequential recall (`ANKI_AUTHOR`) |
| Multiple choice / quiz / exam | `mchoice` | `emacs-anki-mchoice` (auto-ensured) | Single/multi-select `- [x]` / `- [ ]` options |
| Diagram, anatomy, UI, map | `image-occlusion` | `Image Occlusion` or `Image Occlusion Enhanced` | `ANKI_IO_IMAGE` + `#+begin_io_masks` (`ao` / `oa`) |
| Spatial / ordered loci list | `palace` | Palace (auto-ensured) | Parent `:ANKI_STYLE: palace` + child loci with `:ANKI_SYMBOL:` |
| Reading extract / IR queue | `heading-body` | `Basic` | Standard `ID`, `ANKI_DECK`, `ANKI_NOTE_TYPE`, `ANKI_TAGS` |

Read [references/org-styles-catalog.md](references/org-styles-catalog.md) for full copy-pasteable Org templates and exact property names for every style.

## 2. Core Org Authoring Rules

Apply these rules to every generated `.org` file:

1. **File-level inheritance**: Set shared defaults at the top of the file with `#+PROPERTY: ANKI_DECK <Deck::Subdeck>` (or on a parent heading's `:PROPERTIES:` drawer) so child headings inherit `ANKI_DECK` cleanly.
2. **Valid `ANKI_STYLE` values only**: Use only canonical values recognized by `emacs-anki--org-style-from-entry`: `heading-body`, `field-headings`, `ovcloze`, `overlap`, `lpcg`, `mchoice`, `image-occlusion`, `palace`.
3. **Preserve sync metadata**: Leave `:ANKI_NOTE_ID:`, `:ANKI_IO_NOTE_IDS:`, `:ANKI_LPCG_NOTE_IDS:`, `:ANKI_CONTENT_HASH:`, `:ANKI_IMPORT_HASH:`, and `:ANKI_ORG_FINGERPRINT:` untouched on existing headings; omit them on brand-new notes so `emacs-anki` assigns IDs on push.
4. **Atomic cards**: Keep each Basic/Cloze card focused on one atomic fact; split compound explanations into separate sibling headings or use `ovcloze`/`lpcg`/`palace` when order matters.
5. **Tags**: Write space-separated tags in `:ANKI_TAGS:` (e.g., `:ANKI_TAGS: topic::network level::B1`). Use hierarchical `::` namespaces consistently.
6. **Palace hierarchy constraint**: Place `:ANKI_STYLE: palace` in the parent heading's own drawer and ensure direct child headings (loci) do **not** define their own `ANKI_STYLE` (otherwise `emacs-anki-palace.el` raises `user-error`).
7. **Image Occlusion masks**: Always specify `:ANKI_IO_IMAGE:`, `:ANKI_IO_MODE:` (`ao` = hide all, guess one; `oa` = hide one, guess one), `:ANKI_IO_FORMAT:` (`builtin` or `ioe`), and a `#+begin_io_masks ... #+end_io_masks` block with `(:id N :type rect :x X :y Y :width W :height H)` or `(:id N :type ellipse :cx CX :cy CY :rx RX :ry RY)`. If coordinates are unknown, leave `#+begin_io_masks` empty and instruct the user to run `M-x emacs-anki-io-edit`, `M-x emacs-anki-io-ocr-fill-masks`, or `M-x emacs-anki-io-llm-fill-masks`.
8. **Multiple Choice (`mchoice`)**: Write options as Org checkboxes (`- [x]` correct, `- [ ]` distractor). Include 4 options by default (1 correct for single choice, 2+ for multi-select). Set `:ANKI_MCHOICE_SHUFFLE: nil` only when option order is meaningful (e.g., "All of the above" or ordered scales).

## 3. Two-Stage Level Test Workflow

When the user asks for a **level test / placement quiz / diagnostic deck**, run this 2-stage workflow (full rubric in [references/level-test-blueprint.md](references/level-test-blueprint.md)):

### Stage 1 — Generate the Diagnostic Org Deck
1. Confirm or infer the **domain** (e.g., English grammar, Rust, Linux networking), **level scale** (`CEFR A1..C2` for languages, or `level::1..5` for technical subjects), and **target length** (default: 15–20 items, 3–4 per tier).
2. Create `<topic>-level-test.org` with deck `<Domain>::LevelTest` and structured tags on every heading:
   - `:ANKI_TAGS: type::diagnostic level::<tier> topic::<subtopic>`
3. Mix **70% `mchoice`** (fast objective discrimination, 4 plausible options, no obvious giveaways) and **30% `Cloze`** (active production check at key transition tiers).
4. Order questions from foundational to advanced, or group under tier subheadings (`* Tier 1: Foundations`, etc.) so the user can review either sequentially or by tag.
5. Append a compact scoring guide comment block (`#+BEGIN_COMMENT ... #+END_COMMENT`) explaining how to report missed card titles/tags back for Stage 2.

### Stage 2 — Generate the Adaptive Remediation Deck
When the user provides level-test results (score, missed questions, or `topic::*` / `level::*` breakdown):
1. Classify each weakness by **knowledge type** and map it to the optimal `emacs-anki` style:
   - Confused concepts / near-synonyms → `mchoice` (contrastive distractors) + `Basic`
   - Missing recall / syntax / vocabulary → `Cloze` (`{{c1::...::hint}}`)
   - Ordered steps / pipelines / protocols → `ovcloze` or `overlap`
   - Verbatim text / formulas / idioms → `lpcg`
   - Spatial / categorical sets → `palace`
   - Visual architecture / anatomy / UI → `image-occlusion`
2. Output `<topic>-remediation-<level>.org` targeting `<Domain>::Study::<Level>` with `:ANKI_TAGS: type::remediation level::<target> topic::<weak-topic>`.
3. Include a brief diagnostic summary header (estimated current level, top 3 weak topics, recommended daily new-card cap).

## 4. Pre-Push Verification Checklist

Before handing an `.org` file to the user, verify:
- Every card heading inherits or declares `:ANKI_DECK:`.
- Every `:ANKI_STYLE:` matches the exact 8 canonical values.
- Every `Cloze` note contains at least one valid `{{c1::...}}` deletion.
- Every `mchoice` note has at least one `- [x]` and at least one `- [ ]` item.
- Every `image-occlusion` note has `:ANKI_IO_IMAGE:`, `:ANKI_IO_MODE:`, `:ANKI_IO_FORMAT:`, and `#+begin_io_masks`.
- Every `palace` child heading omits `:ANKI_STYLE:`.
- Remind the user to run `M-x emacs-anki-org-sync-check` and `M-x emacs-anki-org-push-buffer` in Emacs (or delegate to `emacs-anki-control` if direct push is requested).
