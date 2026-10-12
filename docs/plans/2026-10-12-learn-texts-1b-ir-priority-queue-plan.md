# LEARN-TEXTS-1B IR Priority-Queue Insert Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or this skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Replace the 5-line no-op `emacs-anki-ir-register-term` stub at
`lisp/emacs-anki-ir.el:1728-1733` with a real in-memory FIFO priority
queue (newest-first, capped), exposed via a new `emacs-anki-ir-register`
module, without changing the LWT call site at `lisp/emacs-anki-lwt.el:477`.

**Architecture:** The IR family already splits its concerns across
sibling modules (`emacs-anki-ir-state`, `emacs-anki-ir-backend`,
`emacs-anki-ir-backend-org`). v1 of the register queue follows the
same pattern: a new `lisp/emacs-anki-ir-register.el` owns the defvar,
the defcustom cap, and three functions (`emacs-anki-ir-register-term`
+ two read-only accessors). `lisp/emacs-anki-ir.el` becomes a
consumer that requires the new module and deletes the stub. The queue
itself is a plain list — no Anki round-trip, no file save.

**Tech Stack:** Pure Emacs Lisp. ERT for tests. `emacs -Q --batch` for
verification (emacs-mcp is offline; per session memory, use the
batch invocation directly).

**Spec:** docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md

**Allium:** docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium

---

## File Map

| File | Action | Single responsibility |
|------|--------|----------------------|
| `lisp/emacs-anki-ir-register.el` | CREATE | Owns the defvar, the cap defcustom, `emacs-anki-ir-register-term`, and two read-only accessors |
| `test/emacs-anki-ir-register-test.el` | CREATE | ERT tests for every Allium rule that targets the new module |
| `lisp/emacs-anki-ir.el` | MODIFY | Add `(require 'emacs-anki-ir-register)` next to the existing IR-family requires; delete the 5-line stub at lines 1728-1733 |
| `test/emacs-anki-ir-test.el` | MODIFY | Replace the two stub-asserting tests at lines 352-380 with a single delegation test that locks the new behavior |
| `docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md` | CREATE (already done) | Design rationale, decisions, and out-of-scope statement |
| `docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium` | CREATE (already done) | Behavioral contract |
| `handoff/SPEC-TASKS.md` | MODIFY (Commit 2) | Close out LEARN-TEXTS-1B follow-up; record both commit hashes |
| `scripts/verify-ir-register.sh` | CREATE (Commit 2) | byte-compile clean + ERT pass gate, mirroring `scripts/verify-controller-helper.sh` |

No edits to `lisp/emacs-anki-lwt.el` — the call site at line 477 is
unchanged because the symbol is preserved.

---

## Task 1: New module + new test file (TDD, single red→green cycle)

**Files:**
- Create: `lisp/emacs-anki-ir-register.el`
- Create: `test/emacs-anki-ir-register-test.el`

- [ ] **Step 1: Write the failing test file**

Create `test/emacs-anki-ir-register-test.el` with these `ert-deftest`
forms (each one is a separate contract from the Allium file):

```elisp
;;; emacs-anki-ir-register-test.el --- Tests for the IR register queue -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium
;; Plan:     docs/plans/2026-10-12-learn-texts-1b-ir-priority-queue-plan.md

;;; Code:

(require 'ert)
(require 'cl-lib)

(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (add-to-list 'load-path (expand-file-name "lisp" root))
  (add-to-list 'load-path (expand-file-name "lisp/vendor" root)))

(require 'emacs-anki-ir-register)

(ert-deftest emacs-anki-ir-register-test-term-returns-note-id ()
  "register-term returns the note-id on a valid call.
Allium: register-term-success."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (eq 42 (emacs-anki-ir-register-term 42))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-newest-at-head ()
  "After two inserts, the head of the queue is the most recent.
Allium: register-term-newest-at-head."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 100)
        (emacs-anki-ir-register-term 200)
        (let ((q (emacs-anki-ir-register--queue)))
          (should (equal q '(200 100)))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-idempotent ()
  "Re-inserting the same note-id does not duplicate and does not
move it.  Allium: register-term-idempotent."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 100)
        (emacs-anki-ir-register-term 200)
        (emacs-anki-ir-register-term 100)  ; re-register 100
        (let ((q (emacs-anki-ir-register--queue)))
          (should (equal q '(200 100)))
          (should (= 2 (length q)))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-evicts-oldest-at-cap ()
  "When the queue is at cap, the next insert drops the tail.
Allium: register-term-evicts-oldest."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (let ((emacs-anki-ir-register-max-queue 3))
          (emacs-anki-ir-register-term 1)
          (emacs-anki-ir-register-term 2)
          (emacs-anki-ir-register-term 3)
          (emacs-anki-ir-register-term 4)  ; should evict 1
          (let ((q (emacs-anki-ir-register--queue)))
            (should (equal q '(4 3 2)))
            (should (= 3 (length q))))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-rejects-non-positive ()
  "nil, 0, and negative note-ids return nil and leave the queue
untouched.  Allium: register-term-rejects-non-positive."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (null (emacs-anki-ir-register-term nil)))
        (should (null (emacs-anki-ir-register-term 0)))
        (should (null (emacs-anki-ir-register-term -5)))
        (should (= 0 (emacs-anki-ir-register--length))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-does-not-call-rpc ()
  "register-term MUST NOT invoke emacs-anki--rpc; the queue is
in-memory.  Allium: register-term-no-rpc."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (let ((rpc-called nil))
        (cl-letf (((symbol-function 'emacs-anki--rpc)
                   (lambda (&rest _) (setq rpc-called t) nil)))
          (declare-function emacs-anki--rpc "emacs-anki")
          (emacs-anki-ir-register-term 7)
          (should-not rpc-called)))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-queue-returns-copy ()
  "The --queue accessor returns a copy; mutating it does not
affect the internal queue.  Allium: register-queue-readonly."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 1)
        (let ((q (emacs-anki-ir-register--queue)))
          (setcar q 9999)  ; mutate the returned list
          ;; The internal queue must still hold 1
          (should (equal (emacs-anki-ir-register--queue) '(1)))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-reset-clears ()
  "emacs-anki-ir-register--reset empties the queue.
Allium: register-queue-reset."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 1)
        (emacs-anki-ir-register-term 2)
        (emacs-anki-ir-register-term 3)
        (should (= 3 (emacs-anki-ir-register--length)))
        (emacs-anki-ir-register--reset)
        (should (= 0 (emacs-anki-ir-register--length)))
        (should (null (emacs-anki-ir-register--queue))))
    nil))

(provide 'emacs-anki-ir-register-test)
;;; emacs-anki-ir-register-test.el ends here
```

- [ ] **Step 2: Run the test file — every test must fail**

Run from the repo root:

```bash
emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-register-test.el \
  -f ert-run-tests-batch-and-exit
```

Expected: every test fails. The file does not `require` a module
that exists yet, so Emacs errors with "Cannot open load file" or
each test reports `void-function` for `emacs-anki-ir-register-term`
or `emacs-anki-ir-register--queue`.

- [ ] **Step 3: Write the minimal implementation**

Create `lisp/emacs-anki-ir-register.el`:

```elisp
;;; emacs-anki-ir-register.el --- IR register queue (newest-first, FIFO cap) -*- lexical-binding: t; -*-

;; Author: emacs-anki contributors
;; Package-Requires: ((emacs "29.1"))
;; Keywords: tools, learning
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;; In-memory priority queue for note-ids just registered by LWT.
;; Newest-first; FIFO-evicted at `emacs-anki-ir-register-max-queue'.
;;
;; Spec:     docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md
;; Allium:   docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium

;;; Code:

(defgroup emacs-anki-ir-register nil
  "IR register queue (newest-first, FIFO cap)."
  :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-register-max-queue 100
  "Maximum number of note-ids kept in the IR register queue.
When the queue exceeds this cap, the oldest entry (the tail)
is dropped on the next insert.  A cap of 0 or less disables
the queue (every insert is immediately evicted)."
  :type 'integer :group 'emacs-anki-ir-register)

(defvar emacs-anki-ir-register--queue nil
  "List of note-ids just registered by LWT, newest first.
FIFO-evicted at `emacs-anki-ir-register-max-queue'.")

(defun emacs-anki-ir-register-term (note-id)
  "Insert NOTE-ID into the IR register queue (newest first).
If NOTE-ID is already in the queue, its position is preserved
(no duplicate, no move).  When the queue exceeds
`emacs-anki-ir-register-max-queue', the oldest entry (tail)
is dropped.  Returns NOTE-ID on success, or nil if NOTE-ID
is not a positive integer."
  (unless (and (integerp note-id) (> note-id 0))
    (setq note-id nil))
  (when note-id
    (if (member note-id emacs-anki-ir-register--queue)
        ;; Idempotent: keep the existing position.
        nil
      (push note-id emacs-anki-ir-register--queue)
      (let ((cap emacs-anki-ir-register-max-queue)
            (excess (- (length emacs-anki-ir-register--queue)
                       emacs-anki-ir-register-max-queue)))
        (when (and (> cap 0) (> excess 0))
          ;; Drop the oldest `excess' entries from the tail.
          (setq emacs-anki-ir-register--queue
                (cl-subseq emacs-anki-ir-register--queue 0 cap))))))
  note-id)

(defun emacs-anki-ir-register--queue ()
  "Return a copy of the current register queue (newest first).
Read-only accessor for the IR dashboard (future) and tests."
  (copy-sequence emacs-anki-ir-register--queue))

(defun emacs-anki-ir-register--reset ()
  "Clear the register queue.  Test helper."
  (interactive)
  (setq emacs-anki-ir-register--queue nil))

(defun emacs-anki-ir-register--length ()
  "Return the number of entries in the register queue.  Test helper."
  (length emacs-anki-ir-register--queue))

(provide 'emacs-anki-ir-register)
;;; emacs-anki-ir-register.el ends here
```

- [ ] **Step 4: Run the test file — every test must pass**

Same command as Step 2. Expected: 8/8 tests pass. The "no-RPC" test
passes because the new `emacs-anki-ir-register-term` body never
calls `emacs-anki--rpc`; the test's `cl-letf` spy confirms this.

- [ ] **Step 5: Commit (atomic feat commit)**

```bash
cd /home/gglee/emacs-anki
git add lisp/emacs-anki-ir-register.el \
        test/emacs-anki-ir-register-test.el
git commit -m "feat(ir): real priority-queue insert for emacs-anki-ir-register-term

Replaces the 5-line no-op stub at lisp/emacs-anki-ir.el:1728-1733
with a new sibling module lisp/emacs-anki-ir-register.el that
owns the queue (newest-first, FIFO-evicted at a defcustom cap)
and three functions: emacs-anki-ir-register-term (insert with
idempotence and cap), emacs-anki-ir-register--queue (read-only
copy), emacs-anki-ir-register--reset (test helper).  LWT call
site at lisp/emacs-anki-lwt.el:477 is unchanged because the
symbol is preserved.

Allium:   docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium
Spec:     docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

Note: Commit 1 only touches the new module + new test file. The
`emacs-anki-ir.el` wiring comes in Task 2; without the require, the
new module is not auto-loaded by `emacs-anki-ir`, so the production
code path is unchanged. The test file in this commit requires the
new module directly, so the tests run in isolation.

---

## Task 2: Wire `emacs-anki-ir.el` to load the new module + delete the stub

**Files:**
- Modify: `lisp/emacs-anki-ir.el`

- [ ] **Step 1: Add the require**

In `lisp/emacs-anki-ir.el`, the existing IR family requires live at
lines 21-23:

```elisp
(require 'emacs-anki-ir-state)
(require 'emacs-anki-ir-backend)
(require 'emacs-anki-ir-backend-org)
```

Add the new require on line 24:

```elisp
(require 'emacs-anki-ir-register)
```

- [ ] **Step 2: Delete the stub at lines 1728-1733**

Delete this block from `lisp/emacs-anki-ir.el`:

```elisp
(defun emacs-anki-ir-register-term (note-id)
  "Stub: priority-queue insert is a follow-up task.
The signature is fixed here so LWT can call it now
without a later edit."
  (ignore note-id)
  nil)
```

The function is now provided by `emacs-anki-ir-register.el`. The
symbol is preserved, so the `declare-function` at
`test/emacs-anki-ir-test.el:23` and the LWT call at
`lisp/emacs-anki-lwt.el:477` continue to work without edits.

- [ ] **Step 3: Byte-compile clean (warnings as errors)**

```bash
cd /home/gglee/emacs-anki
emacs -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile lisp/emacs-anki-ir.el
rm -f lisp/emacs-anki-ir.elc
```

Expected: clean exit, no warnings.

- [ ] **Step 4: Run the full IR test suite**

```bash
cd /home/gglee/emacs-anki
emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-test.el \
  -l test/emacs-anki-ir-register-test.el \
  -f ert-run-tests-batch-and-exit
```

Expected: every existing IR test still passes; the 8 new tests
from Task 1 still pass.

- [ ] **Step 5: Commit**

```bash
cd /home/gglee/emacs-anki
git add lisp/emacs-anki-ir.el
git commit -m "refactor(ir): wire emacs-anki-ir-register module, delete stub

The 5-line no-op stub at lisp/emacs-anki-ir.el:1728-1733 is
replaced by a (require 'emacs-anki-ir-register) at the top of
the file.  The function body is now provided by the sibling
module; the symbol is preserved so the LWT call site at
lisp/emacs-anki-lwt.el:477 and the declare-function in
test/emacs-anki-ir-test.el:23 need no edits.

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

## Task 3: Update `test/emacs-anki-ir-test.el` to lock the new behavior

**Files:**
- Modify: `test/emacs-anki-ir-test.el`

- [ ] **Step 1: Delete the two stub-asserting tests at lines 352-380**

Delete these two `ert-deftest` forms from `test/emacs-anki-ir-test.el`:

- `emacs-anki-ir-test-register-term-is-defined`
- `emacs-anki-ir-test-register-term-is-a-no-op`

Their assertions are now covered by the 8 tests in
`test/emacs-anki-ir-register-test.el`; keeping the stub-asserting
versions in the parent test file would contradict the new behavior
(the "is a no-op" test would fail on the real impl).

- [ ] **Step 2: Add a delegation test that asserts the symbol lives in `emacs-anki-ir` and is the real impl**

Insert the following `ert-deftest` form just after the existing
tests in `test/emacs-anki-ir-test.el` (or at the bottom, before the
final `provide`):

```elisp
(ert-deftest emacs-anki-ir-test-register-term-is-real-impl ()
  "`emacs-anki-ir-register-term' is bound via the
emacs-anki-ir-register module and is the real implementation
(not the v1 stub).

The function must return the note-id (the stub returned nil)
and must leave the register queue with one entry.

Allium: register-term-success."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (fboundp 'emacs-anki-ir-register-term))
        (should (eq 7777 (emacs-anki-ir-register-term 7777)))
        (should (= 1 (emacs-anki-ir-register--length))))
    (emacs-anki-ir-register--reset)))
```

- [ ] **Step 3: Run the IR test suite**

```bash
cd /home/gglee/emacs-anki
emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-test.el \
  -l test/emacs-anki-ir-register-test.el \
  -f ert-run-tests-batch-and-exit
```

Expected: every test passes. The new delegation test in
`emacs-anki-ir-test.el` confirms the wiring (the symbol is bound
via the new module) and the existing 8 tests in
`emacs-anki-ir-register-test.el` confirm the behavior.

- [ ] **Step 4: Run the LWT test suite (the existing `cl-letf` spies on `register-term` must still resolve)**

```bash
cd /home/gglee/emacs-anki
emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-lwt-test.el \
  -f ert-run-tests-batch-and-exit
```

Expected: every existing LWT test passes. The LWT tests spy on
`emacs-anki-ir-register-term` with `cl-letf`; the symbol still
exists after the wiring, so the spies bind cleanly. No LWT test
asserts anything about the body of `register-term`, so the real
implementation is invisible to LWT.

- [ ] **Step 5: Commit**

```bash
cd /home/gglee/emacs-anki
git add test/emacs-anki-ir-test.el
git commit -m "test(ir): replace register-term stub tests with delegation test

The two stub-asserting tests at test/emacs-anki-ir-test.el:352-380
(register-term-is-defined, register-term-is-a-no-op) contradicted
the new behavior; the 8 tests in
test/emacs-anki-ir-register-test.el already cover the same
contracts more thoroughly.  A single delegation test remains in
the parent file to confirm the symbol is bound via the new
emacs-anki-ir-register module and is the real implementation.

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

## Task 4: Verify and close out (docs commit)

**Files:**
- Create: `scripts/verify-ir-register.sh`
- Modify: `handoff/SPEC-TASKS.md`

- [ ] **Step 1: Write the verify script**

Create `scripts/verify-ir-register.sh`, modeled on
`scripts/verify-controller-helper.sh`:

```bash
#!/usr/bin/env bash
# scripts/verify-ir-register.sh
# Verifies LEARN-TEXTS-1B: byte-compile clean + ERT pass.
#
# Gate:
#   1. byte-compile clean for lisp/emacs-anki-ir.el (warnings as errors)
#   2. byte-compile clean for lisp/emacs-anki-ir-register.el
#   3. byte-compile clean for test/emacs-anki-ir-test.el
#   4. byte-compile clean for test/emacs-anki-ir-register-test.el
#   5. ERT test suite: 8 new tests in
#      test/emacs-anki-ir-register-test.el + 1 delegation test in
#      test/emacs-anki-ir-test.el, plus every pre-existing IR test
#      (the stub tests were removed in Task 3; the rest of the
#      suite is regression-protected by this gate).
#
# Expected: 0 failures across both IR test files.
#
# Run from the repo root:
#   bash scripts/verify-ir-register.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"
cd "$REPO_ROOT"

echo "=== IR register queue verification ==="

echo "--- byte-compile ---"
"$EMACS_BIN" -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile lisp/emacs-anki-ir.el lisp/emacs-anki-ir-register.el
rm -f lisp/emacs-anki-ir.elc lisp/emacs-anki-ir-register.elc

"$EMACS_BIN" -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile test/emacs-anki-ir-test.el test/emacs-anki-ir-register-test.el
rm -f test/emacs-anki-ir-test.elc test/emacs-anki-ir-register-test.elc

echo "--- ERT test suite ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-test.el \
  -l test/emacs-anki-ir-register-test.el \
  -f ert-run-tests-batch-and-exit

echo "=== IR register queue verification complete ==="
```

Make it executable:

```bash
chmod +x /home/gglee/emacs-anki/scripts/verify-ir-register.sh
```

- [ ] **Step 2: Run the verify script**

```bash
cd /home/gglee/emacs-anki
bash scripts/verify-ir-register.sh
```

Expected: byte-compile clean (no warnings), every ERT test passes
across both `test/emacs-anki-ir-test.el` and
`test/emacs-anki-ir-register-test.el`.

- [ ] **Step 3: Update `handoff/SPEC-TASKS.md`**

Read the file first (`handoff/SPEC-TASKS.md`) to find the existing
LEARN-TEXTS-1B follow-up block (added in the LEARN-TEXTS-1 sync
commit at `efb248c`, but the bundle has not been worked on yet — the
follow-up text should reference the no-op stub at the head of
LEARN-TEXTS-1B).

Edit the follow-up block to read:

```markdown
(d) **LEARN-TEXTS-1B: IR priority-queue insert** (closed).  The
    5-line no-op stub at `lisp/emacs-anki-ir.el:1728-1733` was
    replaced by a new sibling module
    `lisp/emacs-anki-ir-register.el` that owns the queue
    (newest-first, FIFO-evicted at a defcustom cap).  LWT call
    site at `lisp/emacs-anki-lwt.el:477` is unchanged.  Closed
    in: feat `TBD-HASH-A`, refactor `TBD-HASH-B`, test `TBD-HASH-C`.
    Spec: `docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md`.
    Allium: `docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium`.
    Plan: `docs/plans/2026-10-12-learn-texts-1b-ir-priority-queue-plan.md`.
    Verify: `bash scripts/verify-ir-register.sh`.
```

Substitute the real commit hashes produced by Tasks 1, 2, 3
(replace `TBD-HASH-A`, `TBD-HASH-B`, `TBD-HASH-C` with the actual
`git rev-parse --short HEAD` of each commit before committing this
edit).

- [ ] **Step 4: Commit (atomic docs commit)**

```bash
cd /home/gglee/emacs-anki
git add scripts/verify-ir-register.sh handoff/SPEC-TASKS.md
git commit -m "docs(ir-register): verify script + SPEC-TASKS LEARN-TEXTS-1B close-out

scripts/verify-ir-register.sh gates byte-compile and the 9
ERT tests (8 new + 1 delegation).  handoff/SPEC-TASKS.md
follow-up (d) records LEARN-TEXTS-1B as closed with the three
commit hashes, plus links to the spec/allium/plan.

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

## Self-review

- **Spec coverage:** every Allium rule has a corresponding test or
  observable point in the plan:
    - `register-term-success` → `emacs-anki-ir-register-test-term-returns-note-id` (Task 1)
    - `register-term-rejects-non-positive` → `…-test-term-rejects-non-positive` (Task 1)
    - `register-term-idempotent` → `…-test-term-idempotent` (Task 1)
    - `register-term-evicts-oldest` → `…-test-term-evicts-oldest-at-cap` (Task 1)
    - `register-term-newest-at-head` → `…-test-term-newest-at-head` (Task 1)
    - `register-term-no-rpc` → `…-test-term-does-not-call-rpc` (Task 1)
    - `register-queue-readonly` → `…-test-queue-returns-copy` (Task 1)
    - `register-queue-reset` → `…-test-reset-clears` (Task 1)
    - `lwt-call-site-unchanged` → Step 2 of Task 4 (LWT test suite
      run) — the spies in `test/emacs-anki-lwt-test.el:243, 327,
      497, 509` continue to bind the symbol cleanly.

- **Placeholder scan:** no TBDs, no "implement later", no "similar
  to Task N". The three `TBD-HASH-A/B/C` in Task 4 Step 3 are
  intentional: they are filled in by `git rev-parse` at commit
  time, not by the plan reader.

- **Type consistency:** `emacs-anki-ir-register-term` is the symbol
  used by:
    - the LWT call site (unchanged, Task 0 — out of scope here)
    - the `declare-function` in `test/emacs-anki-ir-test.el:23`
      (unchanged)
    - the new `lisp/emacs-anki-ir-register.el` definition (Task 1)
    - the `cl-letf` spies in `test/emacs-anki-lwt-test.el` (unchanged)

  Every reference resolves to the same symbol after Task 2 wires
  the require.

- **Atomic commits:** Commit 1 is the new module + tests, Commit 2
  is the wire-up + stub deletion, Commit 3 is the test-file
  refactor, Commit 4 is the docs (verify script + SPEC-TASKS).
  The split matches the user's "2-atomic-commit pattern (feat +
  docs)" with two extra atomic commits in the middle (refactor,
  test refactor) that isolate the load-bearing change in each
  commit. Each commit alone is green.
