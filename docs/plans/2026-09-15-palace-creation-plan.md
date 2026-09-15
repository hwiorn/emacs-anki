# Palace Creation from Org Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or this skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Push an org palace heading and get the note type plus one ordered locus note per child.
**Architecture:** A `palace` org style. Field extraction lives in `emacs-anki-palace.el`
(`emacs-anki-palace--org-subtree-fields`); `emacs-anki.el` only dispatches to it, like mchoice.
**Tech Stack:** Emacs Lisp, org, ERT.
**Spec:** docs/specs/2026-09-15-palace-creation-design.md
**Allium:** docs/requirements/2026-09-15-palace-creation.allium

## File Map

- Modify `lisp/emacs-anki-palace.el` — org field extraction and refusals.
- Modify `lisp/emacs-anki.el` — `ANKI_STYLE` parse, style name, default note type,
  note-type spec dispatch, field dispatch, no HTML export, `org-set-style` choices.
- Modify `lisp/emacs-anki-ovcloze.el` — `emacs-anki--org-style-name` gains `palace`.
- Create `test/emacs-anki-palace-org-test.el`.
- Modify `README.md` — Memory Palace section.

## Tasks

- [ ] Task 1 RED: tests for mapping, indices, omission, noteTypeSpec, style parse, whole-buffer collection.
- [ ] Task 2 GREEN: dispatch + extraction.
- [ ] Task 3 RED/GREEN: the five refusals.
- [ ] Task 4: mutation checks (index from property, empty Concept sent, palace heading emitted).
- [ ] Task 5: README, byte-compile, full suite, commit with pathspec, ledger.
