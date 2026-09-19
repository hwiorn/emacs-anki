# Pure Emacs search compiler: `*` wildcard and parenthesized groups

**Spec:** this file
**Allium:** `docs/requirements/2026-09-19-elisp-search-wildcard.allium` ✓
**Carried forward from:** ORG-IMPORT-UPSERT-1 round 12 (MAJOR-R12-2)

## Problem

`emacs-anki-elisp--compile-query` and its helpers (`lisp/emacs-anki-elisp.el`)
compile a `browser_search`-style query into SQL. Every term this module
cannot compile is refused by name (`emacs-anki-elisp--search-refuse`) —
except two, which instead silently compile to a query that matches nothing,
answering a different question than the one asked with no way to tell:

- **`*` wildcard.** A plain-text term containing `*` reaches the catch-all
  branch of `emacs-anki-elisp--search-term`, which escapes it as a literal
  character in a SQL `LIKE` pattern. Real Anki reads `*` as a wildcard
  equivalent to SQL's `%` — `alph*` matches any field starting with
  "alph". Measured against the bundled Anki (26.08.1): `alph*` → 2 notes
  in real Anki, 0 in this backend today.
- **Parenthesized groups.** `(deck:A OR tag:B)` groups terms for
  precedence in Anki's real grammar. This module's compiler is a flat,
  two-level structure (`OR`-separated `AND`-groups,
  `emacs-anki-elisp--search-split-or` /
  `emacs-anki-elisp--compile-and-group`) with no representation for a
  nested group at all — a paren character reaches
  `emacs-anki-elisp--search-term`'s catch-all branch like any other
  character and is searched for literally.

Reachable from org import's free-text search prompt
(`emacs-anki-org-import-notes-async`), the interactive browser search, and
AnkiConnect's `findNotes`/`findCards` passthrough — so a mistyped or
copy-pasted real-Anki query silently returns "no notes found" instead of
the intended result or a clear refusal.

## Measured facts (bundled Anki 26.08.1, `col.find_notes`)

| Query | Real Anki | This backend today |
|---|---|---|
| `alph*` | 2 (substring, both ends) | 0 |
| `alpha*` | 1 (prefix) | 0 |
| `*star` | 1 (suffix) | 0 |
| `"alph*"` (quoted) | 2 — **quoting does not suppress `*`** | 0 |
| `alph\*` (backslash-escaped) | 1 — matches only the literal `alph*` text | 0 |
| `(alpha or delta)` | 1 — real precedence grouping | 0 |

Quoting a term does not turn off wildcard expansion in Anki's own grammar;
only a backslash immediately before `*` does, which is a distinct escape
mechanism this module's tokenizer does not parse today (see Non-goals).

## Approach

Two independent, differently-scoped fixes, matching this module's existing
policy: **compile correctly, or refuse by name — never answer a different
question silently.**

### 1. `*` → SQL `%` in the plain-text branch

`emacs-anki-elisp--search-term`'s catch-all branch (the one that already
builds `n.flds like '%...%'`) gains a wildcard-aware pattern builder: escape
the three SQL-`LIKE`-significant characters (`\`, `%`, `_`) exactly as
`emacs-anki-elisp--search-escape` does today, then replace every remaining
(now-guaranteed-literal) `*` with SQL's own `%`. Because the escape step
never introduces a `*`, this order has no ambiguity.

Scoped to the plain-text branch only. `deck:`/`tag:`/`is:`/`nid:` are
untouched — `deck:` and `nid:` are exact/prefix/subtree lookups with no
`LIKE` pattern to begin with, and no failing case for `tag:*` wildcards was
measured or reported. This keeps the fix to exactly the reported and
ground-truthed defect (a small deliberate scope boundary, not an oversight
— see Non-goals).

### 2. Parenthesized groups: refuse by name

Compiling real nested-precedence grouping would mean rewriting this
module's flat OR-of-AND-groups model into a recursive-descent parser — a
substantially larger, higher-risk change than the defect calls for, and
this module already has a working, precedent-setting answer for "can't
compile this": refuse by name (`emacs-anki-elisp--search-refuse`), the
same policy every other unsupported term already gets (a `:`-qualified
term this module doesn't know, a dangling `OR`, a bare `AND`).

A term is refused when it contains a literal `(` or `)` anywhere — checked
in `emacs-anki-elisp--search-term`'s `cond`, ahead of the plain-text
fallback, so `(grouped)` and `deck:(A)` both refuse instead of silently
searching for the parenthesis characters. This closes the silent-wrong-
answer gap without attempting real precedence support.

## Non-goals (measured, deliberately deferred)

- **`\*` → literal asterisk.** Anki's own grammar lets a backslash
  suppress wildcard expansion for one `*`. This module's tokenizer
  (`emacs-anki-elisp--search-tokens`) does not parse backslash-escapes at
  all today — closing this gap would mean teaching the tokenizer a second
  escaping layer (independent of the quote-handling it already does),
  which is out of proportion to the reported defect. A query containing
  `\*` compiles today's way: the backslash is a literal character and `*`
  still wildcards. Left as a documented, measured divergence, the same
  way this task has documented every other backend/bridge gap.
- **Wildcards inside `tag:`/`deck:`.** Not measured as part of this
  defect (the round-12 finding was plain-text terms and parens); adding
  it without a ground-truthed failing case would be scope creep.
- **Real nested-precedence grouping.** See above — refused by name
  instead of implemented.

## Testing

- Unit tests against a real `emacs-anki-elisp-db` collection (no mocks),
  matching this file's existing test style: `alph*`/`alpha*`/`*star`
  wildcard cases against a small fixture, a literal `*`-free control case
  unaffected, and each paren case (`(x)`, `deck:(x)`) refusing by name
  with `emacs-anki-unsupported`.
- Mutation check: reverting the wildcard-to-`%` translation, and removing
  the paren refusal, must each fail a dedicated test — the same
  discipline every round of ORG-IMPORT-UPSERT-1 applied.
- Full suite + byte-compile clean, as always.

### Actual results (implemented)

- Commits: `e61a918` (Task 1, `*` wildcard),
  `209c5fd` (Task 2, parenthesized-group refusal), on branch
  `worktree-agent-a82016f1e40d7b734`, rebased onto `main` at `00ffc1b`
  with no conflicts before either commit.
- Tests added: `emacs-anki-elisp-test-search-wildcard-matches-prefix-
  suffix-and-interior`, `-expands-inside-a-quoted-term`,
  `-does-not-affect-a-plain-term`,
  `emacs-anki-elisp-test-search-parenthesized-group-is-refused-not-
  empty` (this last one covers both the bare `(alpha or delta)` case
  and the prefixed `deck:(JP::Core)` case in one test, matching the
  plan's example) — all in `test/emacs-anki-elisp-test.el`.
- Ordering finding: the paren-refusal clause could not go merely ahead
  of the generic `:`-refusal clause as first drafted — `deck:(x)` also
  matches `deck:`'s own prefix branch earlier in the `cond`, so placed
  there it still fell into `deck:` first and matched nothing silently
  (reproduced directly: moving the clause to that position made the
  `deck:(JP::Core)` half of the test fail the same way it failed before
  the fix existed). The clause is the first `cond` branch in the
  shipped code, ahead of `deck:`/`nid:`/`tag:`/`is:` as well.
- Mutation checks (both by hand, dedicated `should`/`should-error`
  failures, not by inspection): reverting
  `emacs-anki-elisp--search-wildcard-pattern` to call
  `emacs-anki-elisp--search-escape` directly failed both wildcard-
  matching tests (2 unexpected) while leaving the control test green;
  removing the paren-refusal `cond` clause failed the parenthesized-
  group test (silent 0-result pass again, `"did not signal an error"`).
  Both reverted and re-confirmed green afterward.
- Full suite, `EMACS_ANKI_REQUIRE_INTEROP=1` (bundled Anki reference
  linked in from the sibling checkout for this run; not tracked in this
  worktree, per `.gitignore`): 1336 run, 0 unexpected, 11 skipped (only
  the real-AnkiWeb live-sync tests, same as every prior round).
  `lisp/emacs-anki-elisp.el` byte-compiles clean with
  `byte-compile-error-on-warn` bound to `t`.
- The round-11/round-12 search probes
  (`scratchpad/import-r11/probe/p-search.el`,
  `scratchpad/import-r12/probe/p12-search.el`) referenced by the plan's
  verification step are not present in this worktree, the sibling
  checkout, or git history — nothing to re-run. OR/AND/`nid:`
  combinator regression coverage instead comes from the full suite run
  above, which includes every existing `emacs-anki-elisp-test-search-
  *` test (OR-split, dangling-OR refusal, case-insensitive OR, bare-AND
  refusal, `nid:`/`nid: OR nid:`/large `nid:` OR-chain) — all still
  green.
