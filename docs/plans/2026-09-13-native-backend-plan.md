# Native Backend Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or this
> skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Let `emacs-anki` serve a collection with no Python and no Anki installed.
**Architecture:** A dispatch layer at the single existing RPC boundary chooses between the Python bridge (`anki-native`) and a pure Emacs Lisp implementation (`emacs-anki`) built on Emacs 29's SQLite. The native side owns schema-11 collections obtained over the legacy AnkiWeb sync path, which needs neither zstd nor protobuf.
**Tech Stack:** Emacs Lisp, built-in `sqlite-*`, `json-parse-string`/`json-serialize`, `url.el`.
**Spec:** `docs/plans/2026-09-13-backend-split-plan.md` (decision record), `docs/research/2026-09-13-elisp-backend-feasibility.md`, `docs/research/2026-09-13-anki-sync-protocol.md`
**Allium:** `docs/requirements/2026-09-13-native-backend.allium`

---

## Which schema the native backend owns

The feasibility study measured against schema 18, because that is what desktop Anki
creates, and found six tables carrying a `unicase` collation Emacs's SQLite cannot
resolve — with `sqlite-load-extension` blocked, structural writes there are impossible.

That does not apply to the path this project took. Schema 11 has five tables, no
`COLLATE` anywhere in its DDL, and keeps notetypes, decks and deck config as JSON
inside the single `col` row. Verified: a schema-11 collection was created and written
in every table from `emacs -Q`, with the `\x1f` field separator surviving the round
trip. The legacy sync path is what hands back schema 11, so the compression escape
hatch and the collation escape hatch are the same decision.

So `deck_create`, `note_type_ensure` and `filtered_deck_create` — listed as impossible
in the research table — are possible here. They operate on JSON, not on collated tables.

The backend owns schema 11 and refuses anything else by version number rather than
guessing. A user with an existing desktop collection keeps using `anki-native`.

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-backend.el` | The `emacs-anki-backend` option, the dispatch, the `emacs-anki-unsupported` error, and capability lookup. Owns nothing else. |
| `lisp/emacs-anki-native-db.el` | Opening, closing and locking a schema-11 collection; transactions; the `col`-row JSON accessors; schema-version refusal. |
| `lisp/emacs-anki-native-sched.el` | SM-2 applied to `cards` and `revlog`, preserving `cards.data` it does not interpret. |
| `lisp/emacs-anki-native-sync.el` | Legacy multipart sync: `hostKey`, `meta`, `download`, then the incremental steps. |
| `lisp/emacs-anki-native.el` | The 47-name API contract implemented over the three layers above, plus the table of what it does not support. |
| `lisp/emacs-anki.el` | Modified only to require the dispatch and let it own `emacs-anki--rpc`. The 55 call sites are untouched. |
| `test/emacs-anki-backend-test.el` | Dispatch, selection, refusal. |
| `test/emacs-anki-native-db-test.el` | Schema ownership, `col` JSON, write bookkeeping. |

`browser_search`'s query compiler and `study_next`'s template renderer are the two
heavy pieces. They stay inside `emacs-anki-native.el` until one of them actually grows,
then split. Splitting before that is guessing which one gets big.

---

## Phase 1 — Dispatch, with no behaviour change

Nothing about a default installation may change. This phase is finished when the suite
passes unaltered and the only observable difference is that a new option exists.

### Task 1: The backend option and its dispatch

**Files:**
- Create: `lisp/emacs-anki-backend.el`
- Create: `test/emacs-anki-backend-test.el`
- Modify: `lisp/emacs-anki.el`

- [x] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-backend-test-defaults-to-bridge ()
  "An unconfigured installation still talks to the Python bridge."
  (should (eq emacs-anki-backend 'anki-native)))

(ert-deftest emacs-anki-backend-test-bridge-path-unchanged ()
  "With the default backend, --rpc reaches --request with its arguments intact."
  (let (seen)
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (api &optional args timeout) (setq seen (list api args timeout)) 'ok)))
      (should (eq (emacs-anki--rpc "config_get" '((a . 1)) 5) 'ok))
      (should (equal seen '("config_get" ((a . 1)) 5))))))

(ert-deftest emacs-anki-backend-test-rejects-unknown-backend ()
  "An unknown backend names the ones that exist and sends nothing."
  (let ((emacs-anki-backend 'nonesuch)
        (sent nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (&rest _) (setq sent t))))
      (let ((err (should-error (emacs-anki--rpc "config_get") :type 'user-error)))
        (should (string-match-p "anki-native" (error-message-string err)))
        (should (string-match-p "emacs-anki" (error-message-string err)))))
    (should-not sent)))

(ert-deftest emacs-anki-backend-test-unsupported-is-named-not-rerouted ()
  "A native backend that cannot serve an API names it and does not fall back."
  (let ((emacs-anki-backend 'emacs-anki)
        (sent nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (&rest _) (setq sent t)))
              ((symbol-function 'emacs-anki-native-dispatch)
               (lambda (api &rest _) (signal 'emacs-anki-unsupported (list api)))))
      (let ((err (should-error (emacs-anki--rpc "import_file")
                               :type 'emacs-anki-unsupported)))
        (should (member "import_file" (cdr err)))))
    (should-not sent)))
```

- [x] **Step 2: Run — must fail**
Run: `emacs -Q --batch -L lisp -L test -l ert -l test/emacs-anki-backend-test.el -f ert-run-tests-batch-and-exit`
Expected: FAIL, `emacs-anki-backend` is not defined.

- [x] **Step 3: Minimal implementation**

```elisp
(defcustom emacs-anki-backend 'anki-native
  "Which backend serves collection requests.

`anki-native' uses the Python bridge and the official anki package.
`emacs-anki' uses the pure Emacs Lisp backend, which owns schema-11
collections and needs no Python."
  :type '(choice (const :tag "Python bridge (official anki package)" anki-native)
                 (const :tag "Pure Emacs Lisp" emacs-anki))
  :group 'emacs-anki)

(define-error 'emacs-anki-unsupported
  "This backend does not implement that operation")

(defun emacs-anki--rpc (api &optional args timeout)
  "Serve API through the configured backend."
  (pcase emacs-anki-backend
    ('anki-native (emacs-anki--request api args timeout))
    ('emacs-anki (emacs-anki-native-dispatch api args timeout))
    (other (user-error "Unknown `emacs-anki-backend' %S; use anki-native or emacs-anki"
                       other))))
```

- [x] **Step 4: Run — must pass**
Run the same command. Expected: PASS.

- [x] **Step 5: Run the whole suite — no regression**
Run: `for f in test/*.el; do emacs -Q --batch -L lisp -L test -l ert -l "$f" -f ert-run-tests-batch-and-exit; done`
Expected: 392 + the new tests, 0 unexpected.

- [x] **Step 6: Commit**
```bash
git add lisp/emacs-anki-backend.el lisp/emacs-anki.el test/emacs-anki-backend-test.el
git commit -m "feat(backend): add the backend option and its dispatch"
```

### Task 2: Capability lookup

Callers need to ask before they offer a command the current backend cannot run.

**Files:**
- Modify: `lisp/emacs-anki-backend.el`, `test/emacs-anki-backend-test.el`

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-backend-test-capability-lookup ()
  "Capability answers per backend, and an unknown API is not supported anywhere."
  (let ((emacs-anki-backend 'anki-native))
    (should (emacs-anki-backend-supports-p "study_next"))
    (should (emacs-anki-backend-supports-p "import_file")))
  (let ((emacs-anki-backend 'emacs-anki))
    (should (emacs-anki-backend-supports-p "study_next"))
    (should-not (emacs-anki-backend-supports-p "import_file")))
  (should-not (emacs-anki-backend-supports-p "no_such_api")))
```

- [x] **Step 2: Run — must fail** (`emacs-anki-backend-supports-p` undefined)
- [x] **Step 3: Implement** the API name list and the per-backend unsupported set, deriving the bridge's set from the 47 names in the research inventory.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(backend): report what the active backend can serve`

---

## Phase 2 — Reading a collection with no Python

Read-only. Nothing in this phase writes, so nothing in it can corrupt a collection.

### Task 3: Opening a collection the backend owns

**Files:** Create `lisp/emacs-anki-native-db.el`, `test/emacs-anki-native-db-test.el`

**Done** (`44b93a1`, plus the review round). Tests in
`test/emacs-anki-native-db-test.el`.

- [x] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-native-db-test-opens-schema-11 ()
  (let ((f (emacs-anki-native-db-test--make-collection 11)))
    (unwind-protect
        (let ((db (emacs-anki-native-db-open f)))
          (should db)
          (emacs-anki-native-db-close db))
      (delete-file f))))

(ert-deftest emacs-anki-native-db-test-refuses-other-schema ()
  "A schema it does not own is refused by number, naming the backend that can."
  (let ((f (emacs-anki-native-db-test--make-collection 18)))
    (unwind-protect
        (let ((err (should-error (emacs-anki-native-db-open f) :type 'user-error)))
          (should (string-match-p "18" (error-message-string err)))
          (should (string-match-p "anki-native" (error-message-string err))))
      (delete-file f))))
```

- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** `emacs-anki-native-db-open`, reading `select ver from col` and refusing anything but 11.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(native): open the collections this backend owns`

### Task 4: Decks and config, read from the col row

**Done** (`4c5dfd4`). Schema 11 keeps decks, notetypes and config as JSON in `col`.

- [x] **Step 1: Write the failing tests** for `config_get` and `deck_tree_flat` against a
  fixture collection, asserting the same field names the bridge returns
  (`fullname`, `newCount`, `lrnCount`, `revCount`), per the `read-parity` rule.
- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** the `col`-row JSON accessors and the deck-tree projection.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(native): serve config and the deck tree`

### Task 5: Due counts from cards

**Done.** Counts come from the cards table: new is queue 0, learning is queue 1 due
by wall clock or queue 3 due by day number, review is queue 2 due by day number.
Suspended and buried cards sit in negative queues and are excluded.

One divergence is stated rather than hidden: Anki caps each deck's counts at its
configured daily limit and this does not, so a deck holding more than its limit
reports the larger true number. Recorded in the contract as
`states-count-divergence`.

- [x] Counts measured, with a test that fails if any of the three is replaced by
      a constant -- the earlier version asserted only `integerp`, which is how a
      placeholder zero passed review.

### Task 6: `browser_search`, the subset that is honest

Anki's query language is large. This task implements `deck:`, `tag:`, `is:`, `-` and
bare text, and **refuses** anything else by naming the unsupported term rather than
silently returning a wrong result set.

**Done.** `deck:`, `tag:`, `is:`, `-` negation, quoted phrases and bare text
compile; `is:` states follow rslib's own split between `type` and `queue`.
Anything else -- `prop:`, `re:`, `added:`, an unclosed quote -- is refused by
name.

- [x] Test that a supported query returns the right ids, and that `prop:lapses>7`
      raises `emacs-anki-unsupported` naming `prop:`.
- [x] Implement the compiler for the supported subset.
- [x] Commit `feat(native): compile the query subset it can answer, refuse the rest`

### Review gate

After Task 6: full suite and byte-compile.

**The read-parity run was recorded here as impossible. That was wrong, and the
error cost a defect.**

What is true: the official Anki package opens a schema-11 collection and
upgrades it to schema 18 in place, permanently, after which the native backend
refuses it by version. A faithful schema-11 fixture built from pylib's own
defaults went in at `ver 11` with five tables and came out at `ver 18` with
fourteen, reproducibly, using the interpreter bundled at
`refs/anki-linux/python/bin/python3`.

What does not follow: that the comparison cannot be made. The file is one-way;
copying it first costs nothing. Better still, Anki will produce a schema-11
collection on request, so the fixture need not be hand-built:

```python
# refs/anki-linux/python/bin/python3, PYTHONPATH=refs/anki-linux/app_packages
from anki.collection import Collection
col = Collection("real11.anki2")
col.decks.id("JP::Core")          # plus whatever the comparison needs
col.close(downgrade=True)          # writes it back out at ver 11
```

```bash
cp real11.anki2 a.anki2 && cp real11.anki2 b.anki2
# a.anki2 through the Emacs backend, b.anki2 through the bridge, compare
```

Recording the gate as unperformable let the parent-rollup divergence through --
a parent deck reported zero while a child held forty, which is exactly what the
gate existed to catch. The comparison takes minutes and found it immediately.

**Run 2026-09-13, and it paid for itself twice.** The rollup fix agrees with
the bridge. The preview queue did not: this backend counted a queue-4 card due
far in the future as learning, where the bridge counted none. Probing the
boundary showed the bridge uses the same `collapseTime` window it uses for
queue 1 -- 10 minutes ahead counts, 30 minutes ahead does not. Fixed and
re-measured against the bridge. Anki schedules in Rust now, so there was no
Python source to read: the number came from the measurement or not at all.

For a user, the one-way property still matters: opening a native collection
with desktop Anki leaves no way back to the Emacs backend for that file.

---

## Phase 3 onward — gated

**Phase 3 (sync), Phase 4 (study writes) and Phase 5 (note CRUD) cannot be planned in
detail yet, and writing speculative steps for them would be inventing decisions.**

Phase 3 depends on one fact nobody has: whether production AnkiWeb still accepts the
legacy protocol. `scripts/verify-ankiweb-legacy-sync.el` answers it against a real
account, read-only. Its verdict decides the shape of everything downstream:

- **accepts** — Phase 3 proceeds as the sync research describes: `hostKey`, `meta`,
  `download` first because a download cannot damage a remote collection, then the
  incremental steps. No external binaries.
- **rejects** — sync version 11 is required: an external `zstd` binary and a protobuf
  codec for schema-18 blobs. The feasibility study showed a 40-line wire-format codec
  round-trips all 33 real Anki blobs byte for byte, so this is work rather than a wall,
  but it changes the dependency story and the user decides again at that point.

Phases 4 and 5 additionally depend on the write-bookkeeping rules in the contract
(`marks-local-changes`, `records-deletions`, `stamps-collection-modified`,
`preserves-unread-card-state`) holding against a real sync, which Phase 3 establishes.

Run the probe, record the verdict here, then plan Phase 3.

## Known gaps

- `study_next` needs a template renderer for Anki's Mustache variant, including
  `{{cloze:}}`, conditionals and filter chains. Sized but not scheduled.
- `study_undo` needs an undo stack the bridge gets from the Anki library.
- `export_file` and `import_file` need zip, which Emacs cannot write. External binary
  or permanently unsupported on this backend.
- `note_update` and the rest of note CRUD wait on Phase 5; the backend reads only.
