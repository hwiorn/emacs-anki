# LEARN-TEXTS-1C Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or this skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Surface the LEARN-TEXTS-1B register queue in the IR dashboard as a one-line freshness signal (count + latest title) inside the existing stats panel.

**Architecture:** One new private function `emacs-anki-ir-dashboard--register-stats` in `lisp/emacs-anki-ir-dashboard.el` joins `emacs-anki-ir-register--queue` against the already-cached `ir_all_cards` result, looks up the `Title` field of the most-recent note-id, and emits a single line truncated to 40 chars + `…`. One edit to `--stats-string` inserts the line just above "Due today". No new RPC, no new file, no new keybinding, no new defcustom, no new accessor on the register module.

**Tech Stack:** Pure Emacs Lisp, AGPL-3.0-or-later, ERT, `cl-letf`, `seq-find`, `seq`, existing dashboard test fixture (`emacs-anki-ir-dashboard-test--make-card`).

**Spec:** `docs/specs/2026-10-12-learn-texts-1c-ir-dashboard-queue-design.md`
**Allium:** `docs/requirements/2026-10-12-learn-texts-1c-ir-dashboard-queue.allium`

---

## File Map

| File                                            | Responsibility                                       | Action   |
|-------------------------------------------------|------------------------------------------------------|----------|
| `lisp/emacs-anki-ir-dashboard.el`               | New private fn `--register-stats`; one-line edit in `--stats-string` | Modify   |
| `test/emacs-anki-ir-dashboard-test.el`          | 4 new RED-first tests covering the Allium rules     | Modify   |
| `scripts/verify-ir-register.sh`                 | Extend test-file list to include the dashboard suite | Modify   |
| `handoff/SPEC-TASKS.md`                         | LEARN-TEXTS-1C close-out entry between LEARN-TEXTS-1B and the next slice | Modify   |

No new files. No edits to `lisp/emacs-anki-ir-register.el` (the data plane is unchanged; the join uses the existing `emacs-anki-ir-register--queue` accessor).

## Task cadence

3 atomic commits, matching the LEARN-TEXTS-1B TDD rhythm:

1. **feat(dashboard)**: new `--register-stats` function + one-line edit in `--stats-string`
2. **test(dashboard)**: 4 RED-first tests covering the Allium rules
3. **docs(ir-register)**: extend `verify-ir-register.sh` to gate the dashboard test + SPEC-TASKS close-out

(The "refactor" commit from LEARN-TEXTS-1B does not apply here — there is no separate wire-up step. The new function IS the wire-up; the tests land in their own commit so the red→green cycle is visible in the history.)

---

### Task 1: feat — `emacs-anki-ir-dashboard--register-stats` and stats-line insertion

**Files:**
- Modify: `lisp/emacs-anki-ir-dashboard.el`
  - Add a new private function `emacs-anki-ir-dashboard--register-stats` just before `emacs-anki-ir-dashboard--stats-string` (line 369).
  - Edit `emacs-anki-ir-dashboard--stats-string` to accept the cached `cards` list and call `--register-stats` to produce the new line, inserted just above the "Due today" line.
- Modify: `lisp/emacs-anki-ir-dashboard.el` callers of `--stats-string` (line 417 in `--refresh`): pass the cached cards (already available as `emacs-anki-ir-dashboard--cache`).

- [ ] **Step 1: Add the new private function**

Insert immediately before `(defun emacs-anki-ir-dashboard--stats-string`:

```elisp
(defun emacs-anki-ir-dashboard--register-stats (cards)
  "Return the \"Freshly registered\" stats line for the IR dashboard.

Joins the LEARN-TEXTS-1B register queue
(`emacs-anki-ir-register--queue') against the cached CARDS list
(the dashboard's own `ir_all_cards' result, no new RPC) and emits
a line of the form:

  \"│ Freshly registered: N  (latest: <title>)│\"

N is the queue length. The title is the `Title' field of the card
whose `noteId' matches `(car queue)' (newest first). If the
queue is empty, or the most-recent noteId is not in CARDS, or
the Title field is missing, the title is \"—\". Titles longer
than 40 characters are truncated to 40 chars + \"…\", matching
the dashboard pretty-printer's line-1 width.

The line is emitted unconditionally; the count is always shown."
  (let* ((queue      (emacs-anki-ir-register--queue))
         (count      (length queue))
         (latest-id  (car queue))
         (card       (and latest-id
                         (seq-find (lambda (c)
                                     (= (alist-get 'noteId c) latest-id))
                                   cards)))
         (fields     (and card (alist-get 'fields card)))
         (raw-title  (or (and fields (alist-get 'Title fields)) "—"))
         (title      (if (> (length raw-title) 40)
                         (concat (substring raw-title 0 40) "…")
                       raw-title)))
    (format "│ Freshly registered: %-3d  (latest: %-40s)│\n"
            count title)))
```

- [ ] **Step 2: Edit `--stats-string` to emit the new line**

Replace the current signature and `concat` block in `emacs-anki-ir-dashboard--stats-string`:

```elisp
(defun emacs-anki-ir-dashboard--stats-string (roots cards)
  "Generate statistics string from ROOTS and the cached CARDS list.
CARDS is the raw `ir_all_cards' result, used by
`emacs-anki-ir-dashboard--register-stats' to join the LEARN-TEXTS-1B
register queue against the collection (no new RPC)."
  ;; ... existing let* bindings ...
    (concat
     "┌─────────────────────────────────┐\n"
     (format "│ Articles: %-22s│\n"
             (format "%d  (active:%d done:%d dismissed:%d)"
                     (length articles) art-active art-done art-dismissed))
     (format "│ Extracts: %-22s│\n"
             (format "%d  (active:%d done:%d)"
                     (length extracts) ext-active ext-done))
     (emacs-anki-ir-dashboard--register-stats cards)   ; NEW
     (format "│ Due today:    %-18d│\n" due-today)
     (format "│ Avg interval: %-18s│\n" (format "%.1fd" avg-interval))
     (format "│ Total reviews:%-18d│\n" total-reviews)
     "└─────────────────────────────────┘\n\n")))
```

- [ ] **Step 3: Update the call site in `--refresh`**

Edit the call at `lisp/emacs-anki-ir-dashboard.el:417` from:

```elisp
(insert (emacs-anki-ir-dashboard--stats-string emacs-anki-ir-dashboard--roots))
```

to:

```elisp
(insert (emacs-anki-ir-dashboard--stats-string
         emacs-anki-ir-dashboard--roots
         emacs-anki-ir-dashboard--cache))
```

- [ ] **Step 4: Byte-compile clean (warnings as errors)**

Run: `bash scripts/verify-ir-register.sh 2>&1 | head -20`

The first four phases of the existing verify script gate byte-compile on `lisp/emacs-anki-ir-register.el` and `test/emacs-anki-ir-register-test.el` only — neither is touched by this task, so the byte-compile phases should still pass. The dashboard test file is currently not in the verify script; that gate is added in Task 3.

Expected: byte-compile phases exit 0; ERT phases may fail because the new tests are not yet written (Task 2) — that is fine, this is RED-prep.

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-dashboard.el
git commit -m "feat(dashboard): surface LEARN-TEXTS-1B register queue in stats panel

emacs-anki-ir-dashboard--register-stats joins the register queue
against the cached ir_all_cards result and emits a one-line
freshness signal: 'Freshly registered: N  (latest: <title>)'.
The line is inserted just above 'Due today' in
emacs-anki-ir-dashboard--stats-string; --refresh now passes
emacs-anki-ir-dashboard--cache as the second argument so the
title lookup is a no-RPC join against already-fetched data.

No new file, no new defcustom, no new keybinding. The join
point is the existing emacs-anki-ir-register--queue accessor
from LEARN-TEXTS-1B. Title truncated to 40 chars + '…' when
longer, matching the dashboard pretty-printer's line-1 width.

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 2: test — 4 RED-first tests covering the Allium rules

**Files:**
- Modify: `test/emacs-anki-ir-dashboard-test.el`
  - Add a `require 'emacs-anki-ir-register` to the existing top-of-file requires.
  - Add a helper `emacs-anki-ir-dashboard-test--make-roots` that produces a minimal list of items (so `--stats-string` has something to render — it iterates over `roots`).
  - Add 4 new tests at the end of the file.

- [ ] **Step 1: Add the new tests**

```elisp
(require 'emacs-anki-ir-register)

(defun emacs-anki-ir-dashboard-test--make-roots (&rest overrides)
  "Return a minimal list of root items for stats-string tests.
OVERRIDES is a plist of `:status' or `:review-count' applied to a
single default article; the test only needs a non-empty list
so `--stats-string' can iterate."
  (let* ((status   (or (plist-get overrides :status)   "active"))
         (rev-count (or (plist-get overrides :review-count) 0))
         (card     (emacs-anki-ir-dashboard-test--make-card
                    :status status :review-count rev-count)))
    (list (emacs-anki-ir-dashboard--card-to-item card))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-shows-register-queue ()
  "stats-string: emits the 'Freshly registered' line when queue is non-empty.
Allium: register-stats-line-emitted, register-stats-headline-resolved."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 99999)   ; one entry, newest at head
        (let* ((card (emacs-anki-ir-dashboard-test--make-card
                      :note-id 99999 :title "Pushed by LWT"))
               (roots (emacs-anki-ir-dashboard-test--make-roots))
               (out (emacs-anki-ir-dashboard--stats-string roots (list card))))
          (should (string-match-p "Freshly registered: 1" out))
          (should (string-match-p "latest: Pushed by LWT" out))
          ;; And the line is positioned above "Due today" in the output.
          (let* ((lines (split-string out "\n"))
                 (i-reg (seq-position lines
                                      (lambda (l)
                                        (string-match-p "Freshly registered" l))))
                 (i-due (seq-position lines
                                      (lambda (l)
                                        (string-match-p "Due today" l)))))
            (should (and i-reg i-due (< i-reg i-due))))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-dashboard-test-stats-handles-empty-register-queue ()
  "stats-string: emits the line with N=0 and latest='-' when queue is empty.
Allium: register-stats-line-unconditional."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (let* ((roots (emacs-anki-ir-dashboard-test--make-roots))
             (out (emacs-anki-ir-dashboard--stats-string roots nil)))
        (should (string-match-p "Freshly registered: 0" out))
        (should (string-match-p "latest: —" out)))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-dashboard-test-stats-headline-missing ()
  "stats-string: latest is '—' when the queue's noteId is not in CARDS.
Allium: register-stats-headline-missing."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 88888)
        ;; Pass an unrelated card -- noteId 77777, not 88888.
        (let* ((card (emacs-anki-ir-dashboard-test--make-card
                      :note-id 77777 :title "Unrelated"))
               (roots (emacs-anki-ir-dashboard-test--make-roots))
               (out (emacs-anki-ir-dashboard--stats-string roots (list card))))
          (should (string-match-p "Freshly registered: 1" out))
          (should (string-match-p "latest: —" out))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-dashboard-test-stats-truncates-headline ()
  "stats-string: 200-char title is truncated to 40 chars + '…'.
Allium: register-stats-headline-truncation."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (let* ((long-title (make-string 200 ?x))
             (expected (concat (substring long-title 0 40) "…"))
             (card (emacs-anki-ir-dashboard-test--make-card
                    :note-id 55555 :title long-title)))
        (emacs-anki-ir-register-term 55555)
        (let* ((roots (emacs-anki-ir-dashboard-test--make-roots))
               (out (emacs-anki-ir-dashboard--stats-string roots (list card))))
          (should (string-match-p (regexp-quote expected) out))))
    (emacs-anki-ir-register--reset)))
```

- [ ] **Step 2: Run the new tests — all four must FAIL (RED)**

Run: `emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert -l test/emacs-anki-ir-dashboard-test.el -f ert-run-tests-batch-and-exit 2>&1 | tail -30`

Expected: the four new tests FAIL with "void function" or "wrong number of arguments" because Task 1 has not yet been committed. (The existing 10 tests should still pass.)

If the tests pass instead of fail, the test is wrong — fix the test, not the implementation.

- [ ] **Step 3: Confirm Task 1's commit is in place**

Run: `git log --oneline -2`

Expected: top of the log is the Task 1 `feat(dashboard)` commit. If not, the tests would be testing nothing — stop and re-run Task 1.

- [ ] **Step 4: Run the full dashboard test file — all 14 tests must PASS (GREEN)**

Run: `emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert -l test/emacs-anki-ir-dashboard-test.el -f ert-run-tests-batch-and-exit 2>&1 | tail -10`

Expected: 14/14 passing (10 existing + 4 new). The 4 new tests are the Allium contract: line-emitted, unconditional-when-empty, headline-resolved, headline-missing, headline-truncation.

- [ ] **Step 5: Commit**

```bash
git add test/emacs-anki-ir-dashboard-test.el
git commit -m "test(dashboard): 4 RED-first tests for the register-queue stats line

Covers the LEARN-TEXTS-1C Allium contract:
- stats-shows-register-queue: line is in the stats string, above
  'Due today' (register-stats-line-emitted, register-stats-headline-resolved)
- stats-handles-empty-register-queue: N=0 still emits the line
  with latest '-' (register-stats-line-unconditional)
- stats-headline-missing: when the most-recent noteId is not in
  the cached cards, latest is '-' (register-stats-headline-missing)
- stats-truncates-headline: 200-char title is truncated to
  40 chars + '…' (register-stats-headline-truncation)

All tests use cl-letf / unwind-protect to keep the register queue
in a known state. The test helper emacs-anki-ir-dashboard-test--make-roots
produces a minimal root list so --stats-string has something to
iterate; only the new line is asserted, not the existing five
(stats Articles/Extracts/etc are already covered by the existing
10-test dashboard suite).

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 3: docs — extend verify-ir-register.sh and SPEC-TASKS close-out

**Files:**
- Modify: `scripts/verify-ir-register.sh` — add the dashboard test file to the ERT loop.
- Modify: `handoff/SPEC-TASKS.md` — insert the LEARN-TEXTS-1C close-out entry between LEARN-TEXTS-1B and the next slice.

- [ ] **Step 1: Extend `verify-ir-register.sh`**

Read the current file (created in commit `e57757f` for LEARN-TEXTS-1B). It currently iterates over a fixed list of test files for ERT. Add `test/emacs-anki-ir-dashboard-test.el` to that list (alphabetical order: between `test/emacs-anki-ir-dashboard-test.el` and `test/emacs-anki-ir-import-test.el`, or wherever it best fits the existing sequence — match the project's existing alphabetical convention).

The script header comment at the top must also be updated: the existing comment lists "8 register + 18 IR regression + 22 LWT regression + 11 LWT dict regression + 1 LWT e2e regression = 60/60". After this task, the gate is "8 register + 14 dashboard (10 existing + 4 new) + 18 IR + 22 LWT + 11 LWT dict + 1 LWT e2e = 74/74".

If the existing script's `for f in ...` loop does not include the dashboard test, add it. Use `set -euo pipefail` and the same byte-compile / ERT pattern as the rest of the file.

- [ ] **Step 2: Run the full verify script — must pass**

Run: `bash scripts/verify-ir-register.sh 2>&1 | tail -40`

Expected: byte-compile phases exit 0; ERT phases show 74/74 (8 + 14 + 18 + 22 + 11 + 1) GREEN; the script exits 0. The 14 dashboard tests include the 4 new Allium-rule tests; the 18 IR tests are the load-bearing regression for the wire-up (the IR family still resolves through `emacs-anki-ir.el`); the 22 + 11 + 1 LWT tests are the load-bearing regression that LWT's call site at `lisp/emacs-anki-lwt.el:477` still works after the dashboard reads the same queue.

- [ ] **Step 3: SPEC-TASKS close-out**

Insert a new entry in `handoff/SPEC-TASKS.md` between the LEARN-TEXTS-1B close-out (line 2112) and the MINDMAP-1 entry (line 2113). The new entry must:

- Reference the design (`docs/specs/2026-10-12-learn-texts-1c-ir-dashboard-queue-design.md`), allium (`docs/requirements/2026-10-12-learn-texts-1c-ir-dashboard-queue.allium`), and this plan (`docs/plans/2026-10-12-learn-texts-1c-ir-dashboard-queue-plan.md`).
- Record all 3 atomic tasks (Task 1, Task 2, this commit) with their commit hashes (fill in after commits land).
- State the gate result (`74/74 GREEN, exit 0`).
- State which Allium rules pass: `register-stats-line-emitted`, `register-stats-line-unconditional`, `register-stats-headline-resolved`, `register-stats-headline-missing`, `register-stats-headline-truncation`, `register-stats-no-rpc`, `register-stats-no-new-custom`, `register-stats-no-new-keybinding`, `register-stats-no-new-file`, `register-stats-no-new-register-accessor` (all 10).
- End with `LEARN-TEXTS-1C closed: 2026-10-12.`

- [ ] **Step 4: Commit**

```bash
git add scripts/verify-ir-register.sh handoff/SPEC-TASKS.md
git commit -m "docs(ir-register): extend verify script + SPEC-TASKS LEARN-TEXTS-1C close-out

scripts/verify-ir-register.sh: add test/emacs-anki-ir-dashboard-test.el
to the ERT loop. New gate: 8 register + 14 dashboard (10 existing
+ 4 new) + 18 IR + 22 LWT + 11 LWT dict + 1 LWT e2e = 74/74 GREEN,
exit 0. The 18 IR and 22 + 11 + 1 LWT regressions are the
load-bearing evidence that the dashboard's new read of the
register queue did not break the family require chain or the
LWT call site at lisp/emacs-anki-lwt.el:477.

handoff/SPEC-TASKS.md: LEARN-TEXTS-1C close-out entry inserted
between LEARN-TEXTS-1B and MINDMAP-1. Records all 3 atomic tasks
with their commit hashes, the gate result, and the 10 Allium
rules that pass (the four headline + the unconditional + the
truncation + the no-rpc + the four YAGNI guards:
no-new-custom, no-new-keybinding, no-new-file, no-new-register-accessor).
LEARN-TEXTS-1C closed: 2026-10-12.

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

## Self-review

### Spec coverage

| Allium rule                                                   | Task |
|---------------------------------------------------------------|------|
| `register-stats-line-emitted`                                 | 1 (insertion in `--stats-string`), 2 (test `stats-shows-register-queue`) |
| `register-stats-line-unconditional`                           | 1, 2 (test `stats-handles-empty-register-queue`) |
| `register-stats-headline-resolved`                            | 1 (`seq-find` by noteId, `alist-get 'Title`), 2 (test `stats-shows-register-queue` asserts the title) |
| `register-stats-headline-missing`                             | 1, 2 (test `stats-headline-missing` asserts "—") |
| `register-stats-headline-truncation`                          | 1 (substring 0 40 + "…"), 2 (test `stats-truncates-headline`) |
| `register-stats-no-rpc`                                       | 1 (no `emacs-anki-ir--rpc` call in `--register-stats`; reads cache only) |
| `register-stats-no-new-custom`                                | 1 (no `defcustom` added) |
| `register-stats-no-new-keybinding`                            | 1 (no `define-key` added) |
| `register-stats-no-new-file`                                  | 1 (no new file in `lisp/`) |
| `register-stats-no-new-register-accessor`                     | 1 (uses existing `emacs-anki-ir-register--queue` from LEARN-TEXTS-1B) |

All 10 rules are covered.

### Placeholder scan

`grep -nE "(TBD|TODO|FIXME)" docs/plans/2026-10-12-learn-texts-1c-ir-dashboard-queue-plan.md` — none.

### Type consistency

- `emacs-anki-ir-dashboard--register-stats` (defined in Task 1) takes `(cards)` and returns a string.
- `emacs-anki-ir-dashboard--stats-string` (modified in Task 1) now takes `(roots cards)`; the only caller is `--refresh` (modified in Step 3 of Task 1) which passes `emacs-anki-ir-dashboard--cache`.
- The new test helper `emacs-anki-ir-dashboard-test--make-roots` (Task 2) returns a list of items suitable for the existing `roots` argument.
- The new test helper name does not collide with the existing `emacs-anki-ir-dashboard-test--make-card` (different suffix, different return shape).

### Out-of-scope guard

The plan does not edit `lisp/emacs-anki-ir-register.el` (the data plane is unchanged). It does not edit `lisp/emacs-anki-ir.el` (no new require). It does not add a new view to the dashboard keymap. It does not mutate the session queue.

### Risks and follow-ups

- If a future epic needs the headline to be clickable (jump to org from the stats panel), the new function's return value is a single string, not a struct — that future epic would refactor `--register-stats` to return a `(count . title)` cons or a `cl-defstruct`, then have `--stats-string` format. The v1 string-only return is the smallest change that satisfies the Allium contract today.
- If a future epic needs the queue to drive a new "Freshly registered" view, that work is a new design (LEARN-TEXTS-1D in spirit). The v1 stats line is a one-line freshness signal; a view would need its own filter, keybinding, and `--filter-fresh` function.
- If a future epic needs the register queue to be prepended to `emacs-anki-ir-session-queue` on the next read, that work is a new design that touches the session-queue data structure and the `emacs-anki-ir-read` function. The v1 design carved that out explicitly; LEARN-TEXTS-1C honors the carve-out.

Plan saved to `docs/plans/2026-10-12-learn-texts-1c-ir-dashboard-queue-plan.md`.
Options: **(1) Subagent-Driven** — use subagent-driven-dev skill. **(2) Inline Execution** — use this skill's EXECUTE mode.
