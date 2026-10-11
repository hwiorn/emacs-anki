# LEARN-TEXTS-1: in-Emacs Learn-with-Texts (LWT) v1

**Spec:** docs/specs/2026-10-11-lwt-learning-with-texts-design.md
**Allium:** docs/requirements/2026-10-11-lwt-learning-with-texts.allium
**Research:** docs/research/2026-10-11-lwt-learning-with-texts-source.md
**Reference implementation:** refs/emacs-lwot/ (study target, see
spec section `## Reference implementation`)

## Task 1 — dict reader: TSV backend

TDD in `test/emacs-anki-lwt-dict-test.el`, fixture file
`test/fixtures/lwt/tsv-sample.txt`.

1. RED:
   - `test-tsv-load-reads-four-column-rows` — fixture
     `hello<TAB>/<TAB>안녕<TAB>greeting` parses to
     `((:word "hello" :reading "/" :translation "안녕"
       :context "greeting"))`.
   - `test-tsv-load-tolerates-blank-reading-and-context` — fixture
     `cat<TAB><TAB>고양이<TAB>` parses to
     `((:word "cat" :reading "" :translation "고양이"
       :context ""))`.
   - `test-tsv-load-refuses-malformed-lines-but-completes` — fixture
     with one well-formed line and one with only one column; the
     well-formed line is returned and the refused count is 1.
   - `test-tsv-lookup-returns-entries-by-surface-form` — after load,
     `(emacs-anki-lwt-dict-lookup "cat")` returns the cat entry,
     `(emacs-anki-lwt-dict-lookup "absent")` returns nil.
2. GREEN: implement `emacs-anki-lwt-dict-source` defcustom
   (path), `emacs-anki-lwt-dict-backend` defcustom
   (symbol, default `edict`), and the TSV path of
   `emacs-anki-lwt-dict-load` /
   `emacs-anki-lwt-dict-lookup`. For Task 1 the backend
   symbol is just a tag; the real backend dispatch is
   Task 3.

## Task 2 — dict reader: EDICT (JMDict) backend

TDD in `test/emacs-anki-lwt-dict-test.el`, fixture file
`test/fixtures/lwt/edict-sample.txt`.

1. RED:
   - `test-edict-load-parses-kanji-line` —
     `食べる [たべる] /(v1,vt) to eat/(v1,vt) to live on (e.g. a salary)/`
     parses to one entry with `:word "食べる"`, `:reading "たべる"`,
     `:translation "to eat | to live on (e.g. a salary)"` (multiple
     glosses joined with ` | `).
   - `test-edict-load-parses-kana-only-line` — `あめ [あめ] /(n) candy/(n) rain/`
     parses with `:word "あめ"`, `:reading "あめ"`, two glosses joined.
   - `test-edict-load-parses-multiple-kanji-form-line` —
     `食べる 喰べる [たべる] /(v1,vt) to eat/`.
   - `test-edict-load-refuses-malformed-lines` — a line missing the
     `[reading]` block is refused, the well-formed lines still load.
   - `test-edict-lookup-matches-kanji-and-kana` — after load,
     `(emacs-anki-lwt-dict-lookup "食べる")` and
     `(emacs-anki-lwt-dict-lookup "あめ")` both return entries.
2. GREEN: add the EDICT path of
   `emacs-anki-lwt-dict-load`. Lookups remain O(1) hash
   on the lowercase kanji / kana form.

## Task 3 — dict reader: pluggable backend

TDD in `test/emacs-anki-lwt-dict-test.el`.

1. RED:
   - `test-dispatch-uses-selected-backend-symbol` — with
     `emacs-anki-lwt-dict-backend` set to a custom symbol and a
     `cl-defmethod emacs-anki-lwt-dict-lookup` registered for it,
     `emacs-anki-lwt-dict-lookup` dispatches to that method (not
     `edict` / `tsv`).
   - `test-dispatch-rejects-unregistered-backend` — with
     `emacs-anki-lwt-dict-backend` set to a symbol with no
     `cl-defmethod`, the lookup signals `emacs-anki-unsupported`
     naming the variable and the missing method.
2. GREEN: replace the Task 1 / Task 2 branch with
   `cl-defgeneric emacs-anki-lwt-dict-load`,
   `cl-defmethod emacs-anki-lwt-dict-load ((_ (eql tsv)))`,
   `cl-defmethod emacs-anki-lwt-dict-load ((_ (eql edict)))`,
   `cl-defgeneric emacs-anki-lwt-dict-lookup`, plus the
   `:around` method that checks the source path is set
   and signals `emacs-anki-unsupported` if not.
3. REFACTOR: extract the refused-line counter from both
   backends into the `:around` method, so each backend
   only returns the parsed list and the count is
   computed in one place.

## Task 4 — IR hook stub in `lisp/emacs-anki-ir.el`

TDD in `test/emacs-anki-ir-test.el` (extend existing file
if present; create a new test if not).

1. RED:
   - `test-ir-register-term-is-defined` — calling
     `emacs-anki-ir-register-term` with a fake note id does
     not signal `void-function`.
   - `test-ir-register-term-is-a-no-op` — returns nil,
     leaves no side effects visible to a spy.
2. GREEN: add `(defun emacs-anki-ir-register-term (note-id)
   "Stub: priority-queue insert is a follow-up task.
   The signature is fixed here so LWT can call it now
   without a later edit." (ignore note-id) nil)` to
   `lisp/emacs-anki-ir.el`. A comment block calls out
   that a real implementation (priority queue + first
   review scheduling) is the IR-side follow-up.

## Task 5 — reader: `*LWT-Lookup*` buffer and lookup-at-point

TDD in `test/emacs-anki-lwt-test.el`. Use a hand-rolled
hash fixture injected via
`emacs-anki-lwt-dict--install-fixture` (a test-only
helper in the dict module, gated by a `fboundp` so it
is invisible to production). The dict parser is not
called from the reader tests.

1. RED:
   - `test-lookup-at-point-shows-entries-in-dedicated-buffer` —
     preloaded hash with two entries for "cat"; calling
     `emacs-anki-lwt-lookup-at-point` from a buffer with
     "cat" at point creates `*LWT-Lookup*` with the
     entries listed, the buffer is read-only, and
     `selected-window` shows it.
   - `test-lookup-at-point-prioritizes-region-over-word` —
     with an active region "ship" inside a buffer where
     the word at point would be "the", the region wins.
   - `test-lookup-buffer-supports-entry-navigation` —
     `n` / `TAB` move to next entry, `p` / `S-TAB` to
     previous, both wrap at boundaries; `l` buries the
     buffer and returns focus to the source.
   - `test-lookup-buffer-shows-no-entry-message` — when
     the surface is not in the hash, the buffer shows
     "no entry for X" and the push keymap is inert
     (no note created, no error signalled).
2. GREEN: implement `*LWT-Lookup*` mode (read-only,
   `q` to quit, `n` / `p` / `TAB` / `S-TAB` to navigate,
   `l` to switch back, push bindings added in Task 6),
   `emacs-anki-lwt-lookup-at-point`, and the
   read-only-entry buffer renderer.

## Task 6 — reader: push to Anki (`p` and `1`..`5`)

TDD in `test/emacs-anki-lwt-test.el`. Stub the bridge
RPC layer directly via `cl-letf` against
`emacs-anki--rpc` (the established pattern in
`test/emacs-anki-test.el`, used 50+ times; the codebase
does not ship a high-level `emacs-anki-note-create`
helper — every consumer calls `emacs-anki--rpc
"note_create" …` directly). No real Anki collection,
no bridge.

1. RED:
   - `test-push-term-calls-note-create-with-lwt-term-shape` —
     with `p` in `*LWT-Lookup*` and one entry, the
     stubbed `emacs-anki--rpc` receives a `note_create`
     call with `modelName = "LWT-Term"` and a fields
     plist containing `Word`, `Reading`,
     `Translation`, `Context`, `Status`, `Session`;
     `*LWT-Lookup*` shows "card #N created".
   - `test-push-with-status-uses-chosen-status` — `3`
     in `*LWT-Lookup*` calls
     `emacs-anki-lwt-status-update` with status 3 and
     the note id from the create call, not 1.
   - `test-push-term-registers-notetype-on-first-use` —
     when `LWT-Term` is not in the collection, the
     first push issues a `note_type_ensure` RPC before
     `note_create`, in a single user-visible action.
     The spec argument is a plist with `:name "LWT-Term"`
     and the documented fields.
   - `test-push-term-calls-ir-hook` — after a successful
     create, `emacs-anki-ir-register-term` is called
     with the new note id. (The stub from Task 4 is
     already in place.)
   - `test-push-term-no-entry-is-inert` — with the
     "no entry for X" state, `p` and `1`..`5` are
     inert: no `note_create` / `note_type_ensure` /
     `note_update` call, no error.
2. GREEN: implement `emacs-anki-lwt-push-term` and the
   `p` / `1`..`5` bindings in `*LWT-Lookup*` mode.
   Implementation calls `emacs-anki--rpc "note_create"`
   and `emacs-anki--rpc "note_type_ensure"` directly
   (no wrapper — the bridge RPC is the established
   seam, and adding a wrapper would only be
   indirection).

## Task 7 — status sync: field + tag in one call

TDD in `test/emacs-anki-lwt-test.el`. Stub
`emacs-anki--rpc` (the bridge RPC) so the test does
not touch a real collection. Status update issues
three RPCs in sequence on the same `(note-id,
status)` call: `note_update` for the field, then
`note_tags_remove` for each stale
`LWT::status::M` tag, then `note_tags_add` for the
new `LWT::status::N` tag. The "single call" guarantee
is the user-visible atomicity — one Lisp call, no
half-state between the field write and the tag
write; not a database transaction.

1. RED:
   - `test-status-update-sets-field-and-tag` — given
     an existing `LWT-Term` note id and status 2,
     `emacs-anki-lwt-status-update` issues a
     `note_update` RPC with the `Status` field set to
     `"2"` and, if the previous tags were empty, only
     a `note_tags_add` for `LWT::status::2`. No
     `note_tags_remove` is needed when no stale
     `LWT::status::*` tag is present.
   - `test-status-update-removes-stale-tags` — when
     the test fixture pre-sees the note as already
     carrying `LWT::status::1` and `LWT::status::2`
     tags, status 3 issues one `note_tags_remove`
     for each, then a `note_tags_add` for
     `LWT::status::3`; no `note_update` is needed
     when the field is already correct.
   - `test-status-update-converges-divergent-state` —
     when the field already says 4 but the tags carry
     no `LWT::status::*` member, the call issues only
     a `note_tags_add` for `LWT::status::4`. (The
     `note_update` is conditional on a real change to
     the field, not always-on — this keeps the
     `id` csum/mtime low for repeated status touches
     that don't change the value.)
   - `test-status-update-rejects-out-of-range` — a
     call with status 0 or 6 signals
     `wrong-type-argument` (matching the
     `status-in-range` rule in the Allium contract)
     with a message naming the value, before any RPC
     fires.
2. GREEN: implement `emacs-anki-lwt-status-update` so
   field and tag converge in a single Lisp call.
   Read existing tags via `note_tags` (the bridge
   returns the full tag list for a note); the impl
   diffs against `(cons new-tag stale-tags)`, applies
   the remove/add pair, and writes the field only
   when it differs.

## Task 8 — reader: region and minibuffer entry points

TDD in `test/emacs-anki-lwt-test.el`.

1. RED:
   - `test-lookup-region-uses-region-as-surface` —
     with the region "machine" active in a buffer
     where the word at point is "the",
     `emacs-anki-lwt-lookup-region` looks up
     "machine".
   - `test-lookup-region-prefills-context-hint` —
     when `*LWT-Lookup*` is opened from a region,
     the Context hint line in the buffer shows the
     region text.
   - `test-lookup-minibuffer-reads-surface` —
     `emacs-anki-lwt-lookup-minibuffer` reads
     "Schadenfreude" from the minibuffer, opens
     `*LWT-Lookup*`, shows the entry.
2. GREEN: implement `emacs-anki-lwt-lookup-region`,
   `emacs-anki-lwt-lookup-minibuffer`, and the
   context-hint line in `*LWT-Lookup*`.

## Task 9 — minor mode and session id

TDD in `test/emacs-anki-lwt-test.el`.

1. RED:
   - `test-lwt-mode-binds-lookup-at-point` —
     `(emacs-anki-lwt-mode 1)` in any buffer binds
     `C-c . l` to `emacs-anki-lwt-lookup-at-point`;
     `(emacs-anki-lwt-mode 0)` removes the binding.
   - `test-lwt-mode-is-buffer-local` —
     `emacs-anki-lwt-mode` in one buffer does not
     enable it in another.
   - `test-session-id-includes-source-file-and-timestamp` —
     in a buffer visiting
     `/tmp/foo.org`, the session id from
     `emacs-anki-lwt-session-id` contains
     `foo.org` and a timestamp string.
   - `test-session-id-stable-across-lookups` —
     two consecutive lookups in the same buffer
     return session ids with the same source
     identifier (timestamps may be equal at second
     resolution).
2. GREEN: implement
   `emacs-anki-lwt-mode` (define-minor-mode),
   `emacs-anki-lwt-session-id`, and the
   `C-c . l` binding via `emacs-anki-lwt-mode-map`.

## Task 10 — docs, SPEC-TASKS close-out, end-to-end smoke

1. `README.md`: short subsection under "Anki modes" or
   a new "Learning with Texts" section. Names the v1
   surface, the defcustoms, the LWT-Term note type
   field set, and the documented follow-ups from the
   design spec's `## Reference implementation` section
   (multi-word, parent/child, book tracking, TTS,
   translation, vtable dashboard, LUTE palette).
2. `handoff/SPEC-TASKS.md`: mark LEARN-TEXTS-1 ✅ and
   list what shipped, what was deferred, and any
   limitations of the in-environment verification
   (this environment does not have a real Anki
   collection, so the e2e path is `EMACS_ANKI_REQUIRE_INTEROP=0`
   only; the same caveat the existing bridge tests
   already carry).
3. End-to-end smoke test
   (`test/emacs-anki-lwt-e2e-test.el`,
   `EMACS_ANKI_REQUIRE_INTEROP=1` only): one test
   that runs the full lookup → push → status-update
   flow against a real Anki collection. Skipped by
   default so the regular `emacs -batch` run stays
   fast and hermetic; opt-in with the env var.

## Verification

- `emacs -Q --batch -L lisp -L test -l ert -l
  test/emacs-anki-lwt-dict-test.el -f
  ert-run-tests-batch-and-exit` — Task 1, 2, 3.
- `emacs -Q --batch -L lisp -L test -l ert -l
  test/emacs-anki-lwt-test.el -f
  ert-run-tests-batch-and-exit` — Task 5, 6, 7, 8, 9.
- `emacs -Q --batch -L lisp -l
  test/emacs-anki-lwt-dict-test.el --eval
  '(byte-compile-file "lisp/emacs-anki-lwt-dict.el")'`
  and the same for `lisp/emacs-anki-lwt.el`. Warnings
  treated as failures, `.elc` removed after.
- Mutations (at least three, one reverted after
  confirming the test fails):
  1. TSV parser: swap the column order so `reading` is
     read as the translation. Fails Task 1
     `test-tsv-load-reads-four-column-rows`.
  2. EDICT parser: drop the kana-only branch. Fails
     Task 2 `test-edict-load-parses-kana-only-line`.
  3. `emacs-anki-lwt-status-update`: write the new
     `Status` field but skip the tag-update branch.
     Fails Task 7 `test-status-update-sets-field-and-tag`
     and `test-status-update-removes-stale-tags`.
- Existing test suite baseline: 955 run, 942 as
  expected, 0 unexpected, 13 skipped (pre-existing,
  unrelated to this task). After the work: same
  shape, with the new tests added on top.
- The existing `omni` tests in `test/test_bridge.py`
  and the existing Elisp tests in
  `test/emacs-anki-*-test.el` must pass unchanged
  (no regressions in the `note-create` /
  `note-update` / `note-type-ensure` paths LWT
  consumes).
- No new Python deps, no new Elisp deps beyond
  `cl-lib` (already required by `lisp/emacs-anki.el`
  transitively) and the existing
  `emacs-anki--rpc` bridge seam (used directly as
  `emacs-anki--rpc "note_create"`,
  `emacs-anki--rpc "note_update"`,
  `emacs-anki--rpc "note_type_ensure"`,
  `emacs-anki--rpc "note_tags_add"`,
  `emacs-anki--rpc "note_tags_remove"`,
  `emacs-anki--rpc "note_tags"`). The codebase has
  no high-level `emacs-anki-note-create` /
  `emacs-anki-note-update` / `emacs-anki-note-tags`
  helpers; every existing consumer calls the bridge
  RPC layer directly, and the LWT module follows
  the same pattern.
