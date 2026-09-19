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

**Round-1 review correction (CRITICAL-1/MAJOR-3):** "anywhere" above was
too broad — it also refused a QUOTED literal paren, the exact shape the
browser itself builds for a deck whose real name has one
(`deck:"JP (Core 2k)"`, `emacs-anki.el`/`emacs-anki-ir.el`'s
`(format "deck:\"%s\"" deck)`), and a quoted text term or `tag:` value
holding one (`"smile (happy)"`, `tag:"foo(bar)"`). The refusal now reads
"anywhere UNQUOTED": `emacs-anki-elisp--search-term` takes an optional
QUOTED flag from `emacs-anki-elisp--search-tokens`'s already-computed
QUOTED-P (which `emacs-anki-elisp--search-split-or` and
`emacs-anki-elisp--compile-and-group` now carry through instead of
dropping), and only an unquoted paren refuses. See "Actual results" for
the fix commits.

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
- **An UNQUOTED paren inside a term's own text**, e.g. `note(1)` or
  `tag:foo(bar)` with no surrounding quotes. Measured against the
  bundled Anki: `note(1)` matches 1 note there (the paren is just a
  literal character mid-word), but this backend still refuses it after
  the round-1 fix — only a QUOTED term is exempted from the paren
  refusal (CRITICAL-1/MAJOR-3), because QUOTED-P is the only signal
  `emacs-anki-elisp--search-tokens` gives this compiler that a paren is
  literal rather than a structural-group open/close; an unquoted one
  carries no such signal. Quoting the term (`"note(1)"`,
  `tag:"foo(bar)"`) works today. A real remaining, deliberately
  deferred divergence, reproduced with the round-1 reviewer's
  `probe1.el` (`text-with-parens`/`tag-with-parens` cases).
- **A quoted `nid:` term holding a paren**, e.g. `nid:"(1)"`. The paren
  is quoted, so it is not refused by `paren-refused`/MAJOR-R2-1's
  trailing-unquoted-paren refusal either; it falls straight to the
  `nid:` branch, where `string-to-number` on `"(1)"` reads no leading
  digit and returns 0, silently compiling to `c.nid = 0` -- the same
  pre-existing, already-documented behavior as an unrelated non-numeric
  `nid:abc` (round-12). Not a new defect from round 2's fix; recorded
  here (MINOR-R2-2, round-2 review) because it is easy to mistake for
  one.
- **A quoted token with NO paren followed with no space by more
  unquoted text** (as opposed to MAJOR-R2-1's paren-holding case,
  which now refuses), e.g. `deck:"JP (Core 2k)"alpha` or
  `tag:"foo"alpha` (round-3 review, MAJOR-R3-2). `--search-tokens`
  finalizes this as one fused, quoted token -- there is no unquoted
  paren to trip `quoted-token-loose-paren-refused`, so nothing refuses
  it -- and the whole fused string (quotes and trailing text together)
  reaches the `deck:`/`tag:` branch, which finds no deck or tag by
  that literal name and returns zero, silently. Measured against the
  bundled Anki (26.08.1, `refs/anki-linux/python/bin/python3.13`):
  `deck:"JP (Core 2k)"alpha` matches 2 notes there (a deck named
  `JP (Core 2k)` holding two notes with "alpha" in a field) --
  same closing-quote split-and-AND behavior as MAJOR-R2-1's paren
  case, just with plain trailing text instead of a trailing group --
  and `tag:"foo"alpha` matches 2 notes there the same way. (A
  space-containing tag such as `tag:"foo bar"alpha` is not a usable
  example: Anki does not support a literal tag with an embedded space
  in the first place -- `tag:"foo bar"` alone matches 0 even with a
  note whose raw `tags` field literally contains `foo bar`, confirmed
  by direct probe -- so it cannot demonstrate this gap; `tag:"foo"`
  was used instead.) This backend returns `total: 0` for both queries,
  confirmed by direct probe against this worktree's `browser_search`
  dispatch. Reproduced identically before and after this round's test
  and documentation changes (no production code in
  `lisp/emacs-anki-elisp.el` was touched this round) -- a real,
  pre-existing divergence, not a regression introduced by round 2's
  `deck:"JP (Core 2k)"(alpha)` fix or round 3's remediation.
  Deliberately deferred for the same reason as the paren case above:
  this module has no representation for Anki's closing-quote token
  split, and adding one is out of proportion to this task's scope.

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

### Round-1 independent review remediation

- **CRITICAL-1/MAJOR-3** (`56164d0`): the paren refusal above broke the
  browser's own `deck:"JP (Core 2k)"`-shaped queries (regression) and
  any quoted text/`tag:` term holding a literal paren. Fixed by
  threading `--search-tokens`'s QUOTED-P through `--search-split-or`
  and `--compile-and-group` into `--search-term`, which now refuses
  only an UNQUOTED paren. `--compile-nid-or-chain` adapted to the
  group token's new (TEXT . QUOTED-P) shape (`caar` instead of `car`)
  in the same commit, to keep the `nid:` OR-chain fast path working.
- **MAJOR-1** (`74ec831`): that same fast path ran ahead of the
  ordinary paren refusal, so `nid:(1) OR nid:(2)` -- which a lone
  `nid:(1)` already refuses -- silently compiled to `c.nid in (0, 0)`.
  Fixed by requiring the fast path's `nid:` term hold no paren; a
  paren-holding OR-chain now falls through to the ordinary compiler,
  which refuses it.
- Tests added: `emacs-anki-elisp-test-search-quoted-parens-in-deck-
  name-are-literal`, `-quoted-text-and-tag-parens-are-literal`,
  `-negated-unquoted-parens-still-refused` (regression guard),
  `-nid-or-chain-with-parens-is-refused`, all in
  `test/emacs-anki-elisp-test.el`. Each pinned RED before its fix and
  re-failed when the fix was reverted (TDD, per finding).
- Reviewer's `probe1.el`/`probe_deck.el`/`probe_e2e.el` re-run against
  this worktree's code after both commits: every scenario matches the
  design above (structural parens still refused; `nid:(1) OR nid:(2)`
  now refused; `deck:"JP (Core 2k)"` and `"smile (happy)"` now match
  instead of refusing; unquoted `note(1)`/`tag:foo(bar)` remain a
  documented divergence, see Non-goals).
- Full suite: 1340 run (1336 plus the 4 tests above), 0 unexpected, 15
  skipped (interop/live-sync tests requiring a local `anki` Python
  package or AnkiWeb credentials, neither available in this
  environment -- no network or credential access was made).
  `lisp/emacs-anki-elisp.el` byte-compiles clean with
  `byte-compile-error-on-warn` bound to `t`.

### Round-2 independent review remediation

- **MAJOR-R2-1** (`e83f05d`, blocking): a closing quote followed with
  no space by an unquoted paren (`deck:"JP (Core 2k)"(alpha)`) was one
  token whose QUOTED-P read "this token had a quote character
  somewhere" rather than "this paren sat inside an active quote" --
  so the trailing, genuinely-unquoted paren rode along as quoted, skipped
  the paren refusal, and `deck:`'s substring lookup for a deck literally
  named `JP (Core 2k)(alpha)` matched nothing, silently. Measured
  against the bundled Anki: that query matches 3 notes there (it splits
  the token at the closing quote and ANDs the trailing group in); this
  module still has no representation for that split (same documented
  Non-goal as real nested-precedence groups), so the fix refuses the
  whole token by name instead of returning 0. `--search-tokens` now
  tracks, per token, whether a paren was consumed while not inside an
  active quote, and refuses at token-finalization when a token is both
  ever-quoted and holds one. Reproduced and distinguished by shape
  (not by Korean gloss alone; measured against the bundled Anki
  directly, `refs/anki-linux/python/bin/python3.13`): the fused
  `deck:"JP (Core 2k)"(alpha)` and `"alpha"(delta)` cases (paren
  genuinely outside the quote) now refuse; the empty-quote variant
  `""(alpha)` also refuses under the same rule (the bundled Anki
  itself rejects it outright, as an invalid empty-quotes search, so
  refusing here is no less correct, only no longer silent); the pure
  literal `"(alpha or delta)"` (every paren INSIDE the quotes) has no
  unquoted paren at all and is unaffected.
- **MINOR-R2-1**: `--compile-and-group`'s docstring claims QUOTED-P
  travels with its term into `--search-term` even across a leading
  `-`, but nothing exercised that claim -- a mutation stripping
  QUOTED-P whenever the term is negated passed the full suite
  unnoticed. `emacs-anki-elisp-test-search-quoted-parens-in-deck-
  name-are-literal` (`72489c6`) now also asserts `-deck:"JP (Core
  2k)"` compiles without signalling and returns the complement count;
  confirmed by applying the described mutation directly (the new
  assertion then fails: "cannot compile `deck:JP (Core 2k)' in a
  search") and reverting it (green again, no production-code diff --
  this finding needed no fix, only the missing coverage).
- **MINOR-R2-2** (`1f8bd8d`, docs only): recorded in this file's
  Non-goals and the Allium's `nid-or-chain-paren-refused` entity that
  a QUOTED `nid:` term holding a paren (`nid:"(1)"`) is untouched by
  either refusal -- it still compiles to `c.nid = 0`, silently, the
  same pre-existing, already-documented class as a non-numeric
  `nid:abc`. Confirmed by direct probe against this worktree's
  `--search-tokens`/`--search-term` rather than assumed.
- Reviewer's `probe2.el`/`probe3.el` (round-2 scratchpad) re-run
  against this worktree's code after all three commits: every case
  matches the design above -- `deck:"JP (Core 2k)"(alpha)`,
  `""(alpha)`, `deck:"JP"(Core)`, and `"alpha"(delta)` all now signal
  by name instead of compiling to an empty or wrong result;
  `"(alpha or delta)"`, `-deck:"JP (Core 2k)"`, `-"smile (happy)"`,
  `tag:"foo (bar)"`, `nid:"(1)"`, `nid:"(1)" OR nid:"(2)"`, and every
  OR/AND/dangling-OR/wildcard case probed unchanged from round 1.
- Full suite with `EMACS_ANKI_REQUIRE_INTEROP=1` (bundled Anki linked
  in from the sibling checkout for this run via a gitignored `refs`
  symlink, the same arrangement noted for the original implementation
  round; not tracked in this worktree): 1341 run, 0 unexpected, 11
  skipped (only the real-AnkiWeb live-sync tests -- no network or
  credential access was made). `lisp/emacs-anki-elisp.el` byte-compiles
  clean with `byte-compile-error-on-warn` bound to `t`. `git rebase
  main` (main at `0bc9f3d`) completed with no conflicts before this
  round's work began.

### Round-3 independent review remediation

- Test-only + docs-only round: no change to `lisp/emacs-anki-elisp.el`.
- **MAJOR-R3-1** (test-only): every round-2 test for the
  `quoted-token-loose-paren-refused` refusal put the fused token at the
  very end of the query, so `--search-tokens`'s end-of-string
  finalization site was the only one ever exercised -- deleting the
  whitespace-boundary (mid-query) finalization site's check left the
  full suite green. Closed with a test-only fix: the new test puts the
  fused token in a non-terminal position
  (`deck:"JP (Core 2k)"(alpha) beta`), forcing whitespace-boundary
  finalization. Mutation check, each site reverted independently and
  confirmed by hand: reverting only the whitespace-boundary site fails
  the new mid-query test alone (the original end-of-string test stays
  green); reverting only the end-of-string site fails the original
  end-of-string test alone (the new mid-query test stays green) --
  confirming both sites are now independently covered. The
  round-2 remediation section's mutation-check note above and the
  Allium's matching validation note are both corrected in place (not
  removed) to record this distinction rather than the combined-revert
  check that missed it. No production-code change: both finalization
  sites already carried the correct `(and current-quoted
  current-loose-paren)` check; only the missing coverage needed
  closing.
- **MAJOR-R3-2** (docs only, no code fix -- the finding is accepted as
  a documented, deliberately deferred divergence, not a defect to
  fix): a fused quoted token with NO paren, followed with no space by
  more unquoted text (`deck:"JP (Core 2k)"alpha`, `tag:"foo"alpha`),
  has no loose paren to trip `quoted-token-loose-paren-refused` and
  still silently returns 0 -- the same class of silent-zero-result gap
  as MAJOR-R2-1's paren case, just with plain trailing text instead of
  a trailing group, and untouched by that fix because there is no
  paren for it to find. Measured against the bundled Anki (26.08.1,
  `refs/anki-linux/python/bin/python3.13`, linked in the same way as
  every prior round): `deck:"JP (Core 2k)"alpha` matches 2 notes there
  and `tag:"foo"alpha` matches 2 notes there -- both the same
  closing-quote split-and-AND behavior MAJOR-R2-1 already documented
  for the paren case. A space-containing tag such as
  `tag:"foo bar"alpha` (the shape named in the brief) turned out not to
  be a usable example: measured directly, `tag:"foo bar"` alone
  matches 0 in the bundled Anki even against a note whose raw `tags`
  database field literally contains ` foo bar `, because Anki does not
  support a single tag with an embedded space in the first place (a
  space-joined `note.tags` list is stored, and matched, as separate
  single-word tags) -- an unrelated Anki quirk, not this backend's
  gap, so it cannot demonstrate the divergence; `tag:"foo"alpha` was
  measured instead. Confirmed reproducible with no production-code
  change this round, the same as before it: this backend's
  `browser_search` returns `total: 0` for both queries, confirmed by
  direct probe against this worktree's dispatch, not assumed. A real,
  pre-existing divergence carried unchanged through rounds 1 and 2 (not
  a regression introduced by either), recorded here and in the
  Allium's `quoted-token-loose-paren-refused` entity, the same
  precedent MINOR-R2-2 set for the analogous quoted-`nid:` gap.
- Full suite with `EMACS_ANKI_REQUIRE_INTEROP=1` (bundled Anki linked
  in via a gitignored `refs` symlink, the same arrangement as every
  prior round): 1342 run, 0 unexpected, 11 skipped (only the
  real-AnkiWeb live-sync tests -- no network or credential access was
  made). `lisp/emacs-anki-elisp.el` byte-compiles clean with
  `byte-compile-error-on-warn` bound to `t`. `git rebase main` (main at
  `8920a8e`, this task's own prior merge) completed with no conflicts
  before this round's work began.
