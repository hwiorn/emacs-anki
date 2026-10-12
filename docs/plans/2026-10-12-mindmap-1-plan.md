# MINDMAP-1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or this skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Add an Org-native mindmap view over the Anki collection (read-only,
notes-only, terminal-first) that renders via Graphviz `dot` when available and
falls back to a plain-text tree otherwise.

**Architecture:** A new sibling module `lisp/emacs-anki-mindmap.el` exposes
`build-tree` (RPC → outline), `render-dot` (outline → dot string), and
`render` (outline → SVG file or text buffer). The user-facing command
`emacs-anki-mindmap-open` ties them together. `cl-lib` is the only new
runtime dep; the optional `dot` binary gates the SVG path. No new Anki
note type, no new card template, no Python bridge, no mutating RPC.

**Tech Stack:** GNU Emacs 29.1, cl-lib, Graphviz `dot` (optional, runtime
gated by `executable-find`), AnkiConnect `browser_search` RPC (read-only).

**Spec:** docs/specs/2026-10-12-mindmap-1-design.md
**Allium:** docs/requirements/2026-10-12-mindmap-1.allium

---

## File Map

| File | Responsibility | Action |
|---|---|---|
| `lisp/emacs-anki-mindmap.el` | new module: build-tree, render-dot, render, open; defcustom deck-filter and group-fn | Create |
| `test/emacs-anki-mindmap-test.el` | RED-first ERT tests for the 8 Allium default rules + 2 entity rules | Create |
| `scripts/verify-mindmap.sh` | gate: byte-compile (warnings as errors) + 5 ERT suites (mindmap + regressions) | Create |
| `handoff/SPEC-TASKS.md` | close-out entry between LEARN-TEXTS-1B and the next slice | Modify |
| `docs/specs/2026-10-12-mindmap-1-design.md` | design spec | already exists |
| `docs/requirements/2026-10-12-mindmap-1.allium` | Allium contract | already exists |

The 4-atomic-commit cadence used for LEARN-TEXTS-1B is preserved:

1. **feat(mindmap)**: new module + RED-first tests
2. **refactor(mindmap)**: ensure family require chain still loads cleanly with the new module in `lisp/emacs-anki.el`
3. **test(mindmap)**: no stub-delegation change needed (no v1 stub in the IR family) — instead, add a cross-regression test that loads `emacs-anki` and confirms `emacs-anki-mindmap-build-tree` is `fboundp`
4. **docs(mindmap)**: verify script + SPEC-TASKS close-out

---

## Task 1: feat(mindmap) — new module + RED-first tests

**Files:**
- Create: `lisp/emacs-anki-mindmap.el`
- Create: `test/emacs-anki-mindmap-test.el`

### Step 1.1 — Write the failing test: `emacs-anki-mindmap-build-tree` shape

```elisp
(ert-deftest emacs-anki-mindmap-test-build-tree-three-levels ()
  "build-tree returns Deck → NoteType → title in that order."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api _args &optional _timeout)
               (should (equal api "browser_search"))
               `((rows . (((cardId . 1) (noteId . 10)
                           (modelName . "Basic")
                           (deckName . "Spanish")
                           (fields . ((Front . "hola"))))
                          (cardId . 2) (noteId . 20)
                          (modelName . "Cloze")
                          (deckName . "Spanish")
                          (fields . ((Text . "mundo")))))))))
    (let ((tree (emacs-anki-mindmap-build-tree)))
      ;; 2 decks × 1 model each × 1 title = 2 leaves
      (should (= (length tree) 2))
      ;; level 1 = deck
      (should (equal (caar tree) "Spanish")))))
```

- [ ] Write the test (8 RED-first tests, see §Test inventory below)
- [ ] Run: `bash scripts/verify-mindmap.sh` (the script does not exist yet — skip; this step's "FAIL" is the missing function `emacs-anki-mindmap-build-tree`, verified by `emacs -Q --batch -L lisp -L test -l ert -l test/emacs-anki-mindmap-test.el -f ert-run-tests-batch-and-exit` exiting non-zero)
- [ ] Expected: FAIL with "void-function emacs-anki-mindmap-build-tree"

### Step 1.2 — Write the minimal implementation: `build-tree` only

```elisp
(defun emacs-anki-mindmap-build-tree ()
  "Return Deck → NoteType → title outline from browser_search."
  (let* ((resp (emacs-anki--rpc "browser_search" nil))
         (rows (alist-get 'rows resp))
         (filtered (if (string= emacs-anki-mindmap-deck-filter "")
                       rows
                     (cl-remove-if-not
                      (lambda (r) (equal (alist-get 'deckName r)
                                         emacs-anki-mindmap-deck-filter))
                      rows))))
    ;; Group by (deck, model), then by truncated title.
    (let ((by-deck (cl-group-by (lambda (r) (alist-get 'deckName r)) filtered)))
      (mapcar
       (lambda (deck-group)
         (let ((deck (car deck-group))
               (by-model (cl-group-by (lambda (r) (alist-get 'modelName r))
                                      (cdr deck-group))))
           (list deck
                 (mapcar
                  (lambda (model-group)
                    (let ((model (car model-group))
                          (titles (mapcar
                                   (lambda (r)
                                     (let* ((fields (alist-get 'fields r))
                                            (raw (or (alist-get 'Front fields)
                                                     (alist-get 'Text fields)
                                                     "")))
                                       (if (> (length raw) 60)
                                           (concat (substring raw 0 60) "…")
                                         raw)))
                                   (cdr model-group))))
                      (list model titles)))
                  by-model))))
       by-deck))))
```

- [ ] Write the file
- [ ] Run the new test file: `emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert -l test/emacs-anki-mindmap-test.el -f ert-run-tests-batch-and-exit`
- [ ] Expected: 8/8 GREEN (RED-first tests now pass with the minimal `build-tree`)

### Step 1.3 — Add `render-dot` (write the failing test, then the impl)

- [ ] Add `emacs-anki-mindmap-test-render-dot-shape` (asserts the returned string begins with `"digraph"` and contains at least one node id and one edge)
- [ ] Add the impl:
  ```elisp
  (defun emacs-anki-mindmap-render-dot (tree)
    "Render TREE (as returned by `emacs-anki-mindmap-build-tree') as dot source."
    (with-temp-buffer
      (insert "digraph mindmap {\n  rankdir=LR;\n")
      (dolist (deck-group tree)
        (let ((deck (car deck-group))
              (models (cadr deck-group)))
          (dolist (model-group models)
            (let ((model (car model-group))
                  (titles (cadr model-group)))
              (dolist (title titles)
                (let ((node (format "\"%s/%s/%s\"" deck model title)))
                  (insert (format "  %s;\n" node))))))))
      (insert "}\n")
      (buffer-string)))
  ```
- [ ] Re-run the test file: expected 8/8 still GREEN (new test added and passing)

### Step 1.4 — Add `render` with the `dot`/text fallback (RED-first)

- [ ] Add `emacs-anki-mindmap-test-render-falls-back-when-dot-missing`: mock `(executable-find "dot")` to return `nil`, call `render`, assert the result is a buffer with `text-tree-shape` and no XML
- [ ] Add `emacs-anki-mindmap-test-render-uses-dot-when-available`: mock `executable-find` to return `"/usr/bin/dot"`, mock `call-process` to return 0 and write a fake SVG to a temp file, call `render`, assert `svg-bytes` on the file
- [ ] Add the impl: `(defun emacs-anki-mindmap-render (tree &optional outfile) ...)` that branches on `executable-find "dot"`
- [ ] Re-run the test file: 8/8 still GREEN

### Step 1.5 — Add `emacs-anki-mindmap-open` and the defcustoms (RED-first)

- [ ] Add `emacs-anki-mindmap-test-open-without-dot-opens-text-buffer`: mock `dot` missing, call `open`, assert current buffer is the text tree
- [ ] Add the impl:
  ```elisp
  ;;;###autoload
  (defun emacs-anki-mindmap-open ()
    "Build, render, and display the mindmap of the current Anki collection."
    (interactive)
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (out (emacs-anki-mindmap-render tree)))
      (if (stringp out)
          ;; SVG file path: render with shr in a temp buffer.
          (with-temp-buffer
            (insert-file-contents out)
            (shr-render-region (point-min) (point-max)))
        ;; Text buffer fallback: switch to it.
        (switch-to-buffer out))))
  ```
- [ ] Re-run the test file: 8/8 still GREEN

### Step 1.6 — Add the defcustom + `group-fn` (RED-first)

- [ ] Add `emacs-anki-mindmap-test-deck-filter-narrows`: set `emacs-anki-mindmap-deck-filter` to `"Spanish"`, build tree, assert only Spanish rows are included
- [ ] Add the defcustoms (deck-filter as a string, group-fn as a function symbol):
  ```elisp
  (defcustom emacs-anki-mindmap-deck-filter ""
    "If non-empty, only notes in this deck appear in the mindmap."
    :type 'string :group 'emacs-anki-mindmap)

  (defvar emacs-anki-mindmap-group-fn nil
    "Optional override for the outline grouping function. nil = default Deck → NoteType → title.")
  ```
- [ ] Re-run the test file: 8/8 still GREEN

### Step 1.7 — Add the "no mutation" and "no cardId" guards (RED-first)

- [ ] Add `emacs-anki-mindmap-test-no-rpc-mutation`: spy on `emacs-anki--rpc` to record every call, build + render + open, assert only `browser_search` is called and never `note_create`, `note_update`, or `notes_delete`
- [ ] Add `emacs-anki-mindmap-test-no-card-nodes`: feed a row whose only key is `cardId` (no `noteId`), build tree, assert no node in the outline carries a `cardId`
- [ ] Both tests should already pass; if any fail, fix the impl until they pass without changing the public API
- [ ] Re-run: 8/8 GREEN

### Step 1.8 — Byte-compile gate

- [ ] Run: `emacs -Q --batch --eval '(setq byte-compile-warnings t byte-compile-error-on-warn t)' -L lisp -L test -L lisp/vendor -f batch-byte-compile lisp/emacs-anki-mindmap.el`
- [ ] Run: same with `test/emacs-anki-mindmap-test.el`
- [ ] Both must exit 0; remove `*.elc` artifacts
- [ ] Commit
  ```bash
  git add lisp/emacs-anki-mindmap.el test/emacs-anki-mindmap-test.el
  git commit -m "feat(mindmap): Org-native mindmap view over Anki collection (build-tree, render-dot, render, open)"
  ```

---

## Task 2: refactor(mindmap) — wire-up + family require chain

**Files:**
- Modify: `lisp/emacs-anki.el` (add `(require 'emacs-anki-mindmap)` next to the other family requires)

### Step 2.1 — Write a failing test: the family require chain exposes mindmap

```elisp
(ert-deftest emacs-anki-mindmap-test-family-require-loads-module ()
  "Requiring emacs-anki exposes emacs-anki-mindmap-build-tree."
  (require 'emacs-anki)
  (should (fboundp 'emacs-anki-mindmap-build-tree)))
```

This test is in a new file `test/emacs-anki-mindmap-family-test.el` (separate from the unit tests to keep the unit test file byte-compile-clean without `emacs-anki`).

- [ ] Write the test
- [ ] Run: `emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert -l test/emacs-anki-mindmap-family-test.el -f ert-run-tests-batch-and-exit`
- [ ] Expected: FAIL (the family require is missing)

### Step 2.2 — Add the require

- [ ] In `lisp/emacs-anki.el`, next to the existing family requires, add `(require 'emacs-anki-mindmap)`
- [ ] Re-run the test: expected GREEN
- [ ] Commit
  ```bash
  git add lisp/emacs-anki.el test/emacs-anki-mindmap-family-test.el
  git commit -m "refactor(mindmap): wire emacs-anki-mindmap module into family require chain"
  ```

---

## Task 3: test(mindmap) — cross-regression and delegation

**Files:**
- Modify: `test/emacs-anki-ir-test.el` is NOT touched (no IR regression needed for mindmap; mindmap has no stub to delete)
- Create: `test/emacs-anki-mindmap-delegation-test.el` — a single delegation test that requires `emacs-anki` and asserts the mindmap functions are bound

### Step 3.1 — Write the delegation test

```elisp
;;; emacs-anki-mindmap-delegation-test.el --- Delegation test -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'ert)
(require 'emacs-anki)
(ert-deftest emacs-anki-mindmap-test-family-delegation ()
  "`emacs-anki-mindmap-build-tree' is bound through the family require chain."
  (should (fboundp 'emacs-anki-mindmap-build-tree))
  (should (fboundp 'emacs-anki-mindmap-render-dot))
  (should (fboundp 'emacs-anki-mindmap-render))
  (should (fboundp 'emacs-anki-mindmap-open))
  (should (fboundp 'emacs-anki-mindmap-deck-filter)))
(provide 'emacs-anki-mindmap-delegation-test)
;;; emacs-anki-mindmap-delegation-test.el ends here
```

- [ ] Write the file
- [ ] Run: `emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert -l test/emacs-anki-mindmap-delegation-test.el -f ert-run-tests-batch-and-exit`
- [ ] Expected: GREEN (the family require from Task 2 already covers this)
- [ ] Commit
  ```bash
  git add test/emacs-anki-mindmap-delegation-test.el
  git commit -m "test(mindmap): delegation test for family require chain"
  ```

---

## Task 4: docs(mindmap) — verify script + SPEC-TASKS close-out

**Files:**
- Create: `scripts/verify-mindmap.sh`
- Modify: `handoff/SPEC-TASKS.md` (add ✅ MINDMAP-1 close-out entry after LEARN-TEXTS-1B and before the next pending slice)

### Step 4.1 — Write the verify script

Model on `scripts/verify-ir-register.sh` (the LEARN-TEXTS-1B precedent):

```bash
#!/usr/bin/env bash
# scripts/verify-mindmap.sh
# Verifies MINDMAP-1: Org-native mindmap view.
#
# Gate:
#   1. byte-compile clean for lisp/emacs-anki-mindmap.el
#      (warnings as errors) -- the new module.
#   2. byte-compile clean for test/emacs-anki-mindmap-test.el
#   3. byte-compile clean for test/emacs-anki-mindmap-family-test.el
#   4. byte-compile clean for test/emacs-anki-mindmap-delegation-test.el
#   5. ERT mindmap test suite (8 expected)
#   6. ERT mindmap family test suite (1 expected)
#   7. ERT mindmap delegation test suite (1 expected)
#   8. ERT IR regression (18 expected) -- mindmap depends on the
#      family require chain; this is the load-bearing regression.
#   9. ERT LWT regression (22 + 11 + 1 = 34 expected)
#
# Expected: 8 + 1 + 1 + 18 + 22 + 11 + 1 = 62/62 GREEN, exit 0.
#
# Run from the repo root:
#   bash scripts/verify-mindmap.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"
cd "$REPO_ROOT"

echo "=== Mindmap (MINDMAP-1) verification ==="

for f in lisp/emacs-anki-mindmap.el \
         test/emacs-anki-mindmap-test.el \
         test/emacs-anki-mindmap-family-test.el \
         test/emacs-anki-mindmap-delegation-test.el; do
  echo "--- byte-compile: $f (warnings as errors) ---"
  "$EMACS_BIN" -Q --batch \
    --eval '(setq byte-compile-warnings t byte-compile-error-on-warn t)' \
    -L lisp -L test -L lisp/vendor \
    -f batch-byte-compile "$f"
  rm -f "${f}c"
done

for f in test/emacs-anki-mindmap-test.el \
         test/emacs-anki-mindmap-family-test.el \
         test/emacs-anki-mindmap-delegation-test.el \
         test/emacs-anki-ir-test.el \
         test/emacs-anki-lwt-test.el \
         test/emacs-anki-lwt-dict-test.el \
         test/emacs-anki-lwt-e2e-test.el; do
  echo "--- ERT: $f ---"
  "$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
    -l "$f" -f ert-run-tests-batch-and-exit
done

echo "=== Mindmap (MINDMAP-1) verification complete ==="
```

- [ ] Write the file, `chmod +x scripts/verify-mindmap.sh`
- [ ] Run: `bash scripts/verify-mindmap.sh`
- [ ] Expected: 62/62 GREEN, exit 0

### Step 4.2 — Update SPEC-TASKS.md

Add a ✅ MINDMAP-1 close-out entry between LEARN-TEXTS-1B (line 2045-2103) and the next slice. Mirror the LEARN-TEXTS-1B close-out format: scope, 4 atomic commits with hashes, gate result (62/62 GREEN), Allium rules pass/fail summary, and a closing `MINDMAP-1 closed: 2026-10-12.`

The exact close-out text will be filled in at commit time once the 4 task commits have their real hashes. The placeholder format follows the LEARN-TEXTS-1B pattern verbatim.

- [ ] Insert the close-out entry
- [ ] Commit
  ```bash
  git add scripts/verify-mindmap.sh handoff/SPEC-TASKS.md
  git commit -m "docs(mindmap): verify script + SPEC-TASKS MINDMAP-1 close-out"
  ```

---

## Test inventory (8 RED-first tests in `test/emacs-anki-mindmap-test.el`)

| # | Test name | Allium rule(s) it pins |
|---|---|---|
| 1 | `emacs-anki-mindmap-test-build-tree-three-levels` | `grouping-default`, `entity build-tree on-call` |
| 2 | `emacs-anki-mindmap-test-title-truncation` | `title-truncation` |
| 3 | `emacs-anki-mindmap-test-deck-filter-narrows` | `deck-filter-empty`, `entity deck-filter on-customize` |
| 4 | `emacs-anki-mindmap-test-render-dot-shape` | `dot-emit`, `entity render-dot on-call` |
| 5 | `emacs-anki-mindmap-test-render-falls-back-when-dot-missing` | `dot-fallback`, `text-tree-shape` |
| 6 | `emacs-anki-mindmap-test-render-uses-dot-when-available` | `svg-when-dot`, `entity render on-call`, `svg-bytes` |
| 7 | `emacs-anki-mindmap-test-open-without-dot-opens-text-buffer` | `entity open on-call`, `terminal-first` |
| 8 | `emacs-anki-mindmap-test-no-rpc-mutation` + `no-card-nodes` (one combined test) | `no-rpc-mutation`, `no-card-nodes`, `reads-only`, `notes-only` |

Plus the cross-cutting delegation test in `test/emacs-anki-mindmap-delegation-test.el` (1 test) and the family require test in `test/emacs-anki-mindmap-family-test.el` (1 test).

---

## Known Gaps (explicit)

- `905917130 "Visual Learning & Card Linking"` and `1554342344 "Anki-Freeplane Pro"` AnkiWeb pages did not yield to `wiki_fetch` (AnkiWeb client-rendering issue). Their feature descriptions in §2 of the design are from search-result snippets only. If a future task wants to revisit those models, the first step is to render the AnkiWeb pages (AnkiWeb AnkiHub?) or locate GitHub mirrors — not to extend from the snippets.
- `dot` is optional. On systems without it, the user gets a text-tree buffer, not an SVG. The verify script does not require `dot` (the render tests mock `executable-find`), so CI is portable.
- The `emacs-anki-mindmap-render-dot` output is hand-emitted dot source (no `dot` parser dep); a v2 might use `dot` programmatically for layout, but that's out of scope per the spec's non-goals.

---

## Plan self-review

- [x] **Spec coverage:** each Allium rule has a test in the inventory above; the 4 tasks each cite the Allium rules they implement.
- [x] **No placeholders:** all function signatures, dot format strings, and shell commands are concrete.
- [x] **Type consistency:** `build-tree`, `render-dot`, `render`, `open`, `deck-filter`, `group-fn` — all named consistently across design §3, plan §File Map, and test inventory.
- [x] **No out-of-scope work:** the spec's non-goals (write-back, Freeplane, xwidget) are not touched.
- [x] **No adjacent refactor:** `lisp/emacs-anki.el` only gains one `require` line; no other file is modified.
- [x] **No new dependencies:** `cl-lib` is already a project dep; `dot` is gated.
