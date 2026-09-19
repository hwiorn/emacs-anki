# ELISP-SEARCH-WILDCARD-1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or this skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** The pure Emacs search compiler compiles `*` as a wildcard in
plain-text terms and refuses parenthesized groups by name, instead of
silently matching nothing for either.
**Architecture:** Two isolated changes inside `emacs-anki-elisp--search-term`
(`lisp/emacs-anki-elisp.el`): a new wildcard-aware pattern builder for the
catch-all plain-text branch, and a paren check ahead of it in the same
`cond`. No change to the OR/AND-group compiler, the tokenizer, or any other
branch (`deck:`/`tag:`/`is:`/`nid:` untouched).
**Tech Stack:** Emacs Lisp, ERT, the bundled Anki 26.08.1 (measured ground
truth already captured in the design doc).
**Spec:** `docs/specs/2026-09-19-elisp-search-wildcard-design.md`
**Allium:** `docs/requirements/2026-09-19-elisp-search-wildcard.allium`

---

## File Map

- Modify: `lisp/emacs-anki-elisp.el` — add
  `emacs-anki-elisp--search-wildcard-pattern` (escape SQL specials, then
  translate `*` → `%`); use it in place of the current inline `format` in
  `emacs-anki-elisp--search-term`'s catch-all branch; add a paren check as
  a new `cond` clause ahead of the `:`-refusal clause.
- Test: `test/emacs-anki-elisp-test.el` — new tests alongside the existing
  search-compiler tests (`emacs-anki-elisp-test-search-*` naming).

---

### Task 1: `*` wildcard in the plain-text branch

**Files:**
- Modify: `lisp/emacs-anki-elisp.el`
- Test: `test/emacs-anki-elisp-test.el`

- [ ] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-elisp-test-search-wildcard-matches-prefix-suffix-and-interior ()
  "ELISP-SEARCH-WILDCARD-1: `*' compiles as a SQL wildcard, the same as
Anki's own grammar (measured: `alph*' -> 2, `alpha*' -> 1, `*star' -> 1
against the bundled Anki, docs/specs/2026-09-19-elisp-search-wildcard-
design.md)."
  (emacs-anki-elisp-test--with db
    (emacs-anki-elisp-test--put db "Basic" '(("Front" . "alpha star") ("Back" . "x")))
    (emacs-anki-elisp-test--put db "Basic" '(("Front" . "alph*literal") ("Back" . "y")))
    (should (= 2 (length (emacs-anki-elisp--browser-search-ids db "alph*"))))
    (should (= 1 (length (emacs-anki-elisp--browser-search-ids db "alpha*"))))
    (should (= 1 (length (emacs-anki-elisp--browser-search-ids db "*star"))))))

(ert-deftest emacs-anki-elisp-test-search-wildcard-expands-inside-a-quoted-term ()
  "Quoting a term does not suppress `*' expansion (measured: `\"alph*\"'
still matches 2 against the bundled Anki -- only a backslash does,
Non-goals in the design doc)."
  (emacs-anki-elisp-test--with db
    (emacs-anki-elisp-test--put db "Basic" '(("Front" . "alpha star") ("Back" . "x")))
    (emacs-anki-elisp-test--put db "Basic" '(("Front" . "alph*literal") ("Back" . "y")))
    (should (= 2 (length (emacs-anki-elisp--browser-search-ids db "\"alph*\""))))))

(ert-deftest emacs-anki-elisp-test-search-wildcard-does-not-affect-a-plain-term ()
  "A term with no `*' compiles exactly as before -- no accidental widening."
  (emacs-anki-elisp-test--with db
    (emacs-anki-elisp-test--put db "Basic" '(("Front" . "alpha star") ("Back" . "x")))
    (emacs-anki-elisp-test--put db "Basic" '(("Front" . "beta") ("Back" . "y")))
    (should (= 1 (length (emacs-anki-elisp--browser-search-ids db "alpha"))))))
```

(Use whatever this test file's existing helpers are actually named for
"create a temp db" and "run browser_search, return note/card ids" --
read the file first; the names above are illustrative, not literal.)

- [ ] **Step 2: Run tests — must fail**
Run: `emacs -Q --batch -L lisp -L test -l test/emacs-anki-elisp-test.el --eval '(ert-run-tests-batch-and-exit "wildcard")'`
Expected: FAIL — `alph*` finds 0, not 2 (and similarly for the others).

- [ ] **Step 3: Write the minimal implementation**

```elisp
(defun emacs-anki-elisp--search-wildcard-pattern (term)
  "Return a SQL LIKE pattern for TERM, with `*' as Anki's own wildcard.

Escapes the three characters SQL LIKE already treats specially (`\\',
`%', `_', via `emacs-anki-elisp--search-escape') first, so a literal
`%'/`_'/`\\' in TERM stays literal; only THEN replaces every remaining
(now-guaranteed-literal) `*' with SQL's own `%' -- the escape step never
introduces a `*', so this order has no ambiguity.  Quoting TERM does not
suppress this (ELISP-SEARCH-WILDCARD-1): measured against the bundled
Anki, `\"alph*\"' still wildcards, matching Anki's own grammar; only a
backslash immediately before `*' suppresses it there, which this
function does not parse (documented, deferred divergence -- see the
design doc's Non-goals)."
  (replace-regexp-in-string
   "\\*" "%" (emacs-anki-elisp--search-escape term)))
```

Then in `emacs-anki-elisp--search-term`'s catch-all `(t ...)` clause,
replace:

```elisp
(cons "n.flds like ? escape '\\'"
      (list (format "%%%s%%" (emacs-anki-elisp--search-escape term))))
```

with:

```elisp
(cons "n.flds like ? escape '\\'"
      (list (format "%%%s%%" (emacs-anki-elisp--search-wildcard-pattern term))))
```

- [ ] **Step 4: Run tests — must pass**
Run: same as Step 2.
Expected: PASS, all three.

- [ ] **Step 5: Mutation check**
Revert `emacs-anki-elisp--search-wildcard-pattern` to call
`emacs-anki-elisp--search-escape` directly (i.e. undo the `*`→`%`
replace) and confirm the wildcard tests fail; restore.

- [ ] **Step 6: Commit**
```bash
git add lisp/emacs-anki-elisp.el test/emacs-anki-elisp-test.el
git commit -m "fix(search): compile * as a wildcard in the plain-text branch (ELISP-SEARCH-WILDCARD-1)"
```

---

### Task 2: refuse parenthesized groups by name

**Files:**
- Modify: `lisp/emacs-anki-elisp.el`
- Test: `test/emacs-anki-elisp-test.el`

- [ ] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-elisp-test-search-parenthesized-group-is-refused-not-empty ()
  "ELISP-SEARCH-WILDCARD-1: a paren-grouped term is refused by name
instead of silently matching nothing -- this module's compiler has no
representation for real nested precedence (design doc, Approach 2)."
  (emacs-anki-elisp-test--with db
    (should-error (emacs-anki-elisp--browser-search-ids db "(alpha or delta)")
                  :type 'emacs-anki-unsupported)
    (should-error (emacs-anki-elisp--browser-search-ids db "deck:(JP::Core)")
                  :type 'emacs-anki-unsupported)))
```

- [ ] **Step 2: Run test — must fail**
Expected: FAIL — no error signaled, 0 results returned silently instead.

- [ ] **Step 3: Write the minimal implementation**

In `emacs-anki-elisp--search-term`'s `cond`, add a clause ahead of the
`:`-refusal clause (paren check must come first, since a term like
`deck:(x)` also contains `:` and should be refused for the paren, not
silently fall through the `deck:` branch's own prefix match -- confirm
by reading the current `cond` order before editing):

```elisp
   ((string-match-p "[()]" term)
    (emacs-anki-elisp--search-refuse term))
```

- [ ] **Step 4: Run test — must pass**

- [ ] **Step 5: Mutation check**
Remove the new clause, confirm the test fails (silent 0-result pass
again); restore.

- [ ] **Step 6: Commit**
```bash
git add lisp/emacs-anki-elisp.el test/emacs-anki-elisp-test.el
git commit -m "fix(search): refuse a parenthesized group by name (ELISP-SEARCH-WILDCARD-1)"
```

---

## Verification (both tasks)

- [ ] Full suite (`EMACS_ANKI_REQUIRE_INTEROP=1`) 0 unexpected.
- [ ] `lisp/emacs-anki-elisp.el` byte-compiles clean with
      `byte-compile-error-on-warn` bound to `t`.
- [ ] Re-run the three prior rounds' search probes that are still on disk
      (`scratchpad/import-r11/probe/p-search.el`,
      `scratchpad/import-r12/probe/p12-search.el` if still present) against
      the changed code to confirm no regression in the OR/AND/nid:
      combinator behavior those rounds fixed.
- [ ] Update `docs/specs/2026-09-19-elisp-search-wildcard-design.md`'s
      Testing section and `handoff/SPEC-TASKS.md`'s
      **ELISP-SEARCH-WILDCARD-1** entry with the actual commits and gate
      numbers; validate every Allium rule (✓/✗ per rule in the `.allium`
      file's validation convention).

## Known Gaps (do not touch in this plan)

- `\*` → literal asterisk (Anki's own escape syntax) — deferred, see
  design doc Non-goals.
- Wildcards inside `tag:`/`deck:` — deferred, not measured as failing.
- Real nested-precedence grouping — deferred; refusal is the accepted
  outcome for this round.
