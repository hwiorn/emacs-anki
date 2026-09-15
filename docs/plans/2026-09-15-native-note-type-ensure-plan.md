# Native note_type_ensure Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or this skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** The pure Emacs backend serves `note_type_ensure` for creation and text updates, and refuses schema changes.
**Architecture:** `emacs-anki-elisp-template.el` ports Anki's template parser and `requirements`; `emacs-anki-elisp-notetype.el` builds and updates the schema 11 row; `emacs-anki-elisp.el` serves it and `note_create` uses it for `noteTypeSpec`.
**Tech Stack:** Emacs Lisp, SQLite, ERT, bundled Anki 26.08.1 for corpora.
**Spec:** docs/specs/2026-09-15-native-note-type-ensure-design.md
**Allium:** docs/requirements/2026-09-15-native-note-type-ensure.allium

## File Map
- Create `scripts/capture-anki-template-requirements.py` → `test/data/anki-template-requirements.json`.
- Create `lisp/emacs-anki-elisp-template.el`, `test/emacs-anki-elisp-template-test.el`.
- Create `lisp/emacs-anki-elisp-notetype.el`, `test/emacs-anki-elisp-notetype-test.el`.
- Modify `lisp/emacs-anki-elisp.el`, `test/emacs-anki-elisp-study-api-test.el`, `test/emacs-anki-elisp-interop-test.el`.
- Modify `README.md`, `docs/architecture.md`, `handoff/SPEC-TASKS.md`.

## Tasks
- [x] Task 1: capture req corpus from Anki (conditionals, negation, nesting, comments, alt syntax, unknown fields, special fields, FrontSide, filters).
- [x] Task 2 RED/GREEN: template parser + requirements against the corpus; mutations.
- [x] Task 3 RED/GREEN: create note type row (measured shape), update text/css, refuse schema change, answer shape.
- [ ] Task 4 RED/GREEN: serve note_type_ensure; note_create with noteTypeSpec creates it; batch path.
- [ ] Task 5: interop — Anki opens a collection with a note type and notes created here, fix_integrity finds nothing, sync upload collector carries the model.
- [ ] Task 6: docs, counts, ledger; full gate; review.
