# Enhanced Cloze in-card reveal — implementation plan

**Goal:** hide every deletion on an ovcloze front and uncover them one at a time.
**Spec:** `docs/specs/2026-09-15-enhanced-cloze-in-card-design.md`
**Allium:** `docs/requirements/2026-09-15-enhanced-cloze-in-card.allium`
**Commit with a pathspec** (`git commit -- <paths>`).

| File | Change |
|---|---|
| `lisp/emacs-anki.el` | option; renderer takes uncovered + mask-all; `v`/`V` commands; per-card state |
| `test/emacs-anki-enhanced-cloze-test.el` | **new** |
| `README.md` | section |

- [ ] Task 1 RED/GREEN: renderer — mask-all hides context; uncovered numbers show; window unchanged.
- [ ] Task 2 RED/GREEN: `v`/`V` — next in reading order skipping the card's own; own; nothing left is reported; refusal on a plain card.
- [ ] Task 3 RED/GREEN: state keyed to the card — a different card id reads as nothing uncovered.
- [ ] Task 4: option off leaves the overlapping context and the cross-card record as before (regression).
- [ ] Task 5: README; mutation checks; full gate; commit.
