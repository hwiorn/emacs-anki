# LEARN-TEXTS-1B: IR priority-queue insert — Design

> **Status:** design (Nexus seed `learn_texts_1b_ir_priority_queue_insert`,
> status `ready_to_generate`).
> **Scope:** data-plane only. v1 inserts LWT-pushed note-ids into an
> in-memory FIFO queue with a fixed cap. Consuming the queue from the IR
> dashboard is recorded as an explicit non-goal; it is the natural
> follow-up, not part of this bundle.

## 1. Context and motivation

LEARN-TEXTS-1 shipped the Learn-with-Texts (LWT) flow on 2026-10-11. The
last remaining seam in that epic is a function called once per successful
LWT push:

```elisp
;; lisp/emacs-anki-lwt.el:477
(when note-id
  (emacs-anki-lwt-status-update note-id status)
  (emacs-anki-ir-register-term note-id)
  ...)
```

`emacs-anki-ir-register-term` is currently a 5-line no-op stub at
`lisp/emacs-anki-ir.el:1728-1733` (LEARN-TEXTS-1 deliberately fixed the
signature so LWT could call it now and the follow-up would not have to
re-edit the call site). The follow-up — LEARN-TEXTS-1B — is to give that
stub a real body that does what the name promises: insert the note-id
into a priority queue the rest of the IR system can later read.

The IR family already has two queue-like structures, and the new function
must not collide with either:

| Existing structure                     | What it holds                          | Ordering          | Persistence |
|----------------------------------------|----------------------------------------|-------------------|-------------|
| `emacs-anki-ir-session-queue`          | Anki cards for the active IR session   | insertion order   | in-memory, per-session |
| `emacs-anki-ir--build-queue`           | Anki cards due for review (IRMeta)     | Anki due-date     | RPC read, fresh per call |
| **NEW `emacs-anki-ir-register--queue`** | **note-ids just pushed by LWT**        | **newest-first**  | **in-memory, global, FIFO-evicted at cap** |

The new queue is the third tier: a small, ephemeral "freshly registered"
list that the IR dashboard can later surface ahead of the Anki-due-date
queue when the user opens a new session.

## 2. Decisions (least-surprising safe defaults)

These are the decisions that were resolved from existing project evidence
and the Nexus seed interview answers. No live user decision is required
to proceed; a later user correction reopens the relevant section.

| # | Question                       | Decision                                                | Source of truth |
|---|--------------------------------|---------------------------------------------------------|-----------------|
| 1 | Data structure                 | Plain Elisp list of note-ids (no metadata in v1)        | LWT only ever passes one note-id; "FIFO at fixed cap" in seed scope |
| 2 | Insertion order                | Newest at the head (`push`); oldest at the tail         | A "priority queue" of fresh registrations wants newest first |
| 3 | Eviction policy                | FIFO at fixed cap: when `length > max`, drop the tail   | Seed scope_boundary: "FIFO at fixed cap; evict when full" |
| 4 | Dedup                          | Re-registering a note-id already in the queue is a no-op (preserves position) | Avoids pushing the same freshly-registered note to the head twice; the seed doesn't speak to this, but it's the only sensible behavior |
| 5 | Session binding                | Global, not per-session or per-major-mode               | Per-session partitioning needs a session-id plumbing story we don't have; the seed scope is global FIFO |
| 6 | Persistence                    | In-memory `defvar`, no Anki round-trip, no file save    | Ephemeral by design; survives the session, dies with Emacs |
| 7 | Cap default                    | 100 entries                                             | Round number; large enough that re-pushing the same term within one session is rare, small enough that a long LWT session does not bloat the list |
| 8 | File split                     | New file `lisp/emacs-anki-ir-register.el`, sibling of `emacs-anki-ir-state.el` and `emacs-anki-ir-backend.el` | Matches the IR family convention (one concern per file) |
| 9 | Invalid input                  | `nil` (do not signal)                                   | LWT's call site already gates on `when note-id`; a `user-error` would surprise LWT, which has no recovery path |

If any of these defaults are wrong for the project, the
**least-surprising escape hatch** is to widen a `defcustom` rather than
to re-architect. None of them is a behavior the user has explicitly
contracted for outside this spec.

## 3. Architecture

```
lisp/emacs-anki-ir-register.el   (new, real impl)
        |
        | (defun emacs-anki-ir-register-term NOTE-ID)
        |   -> push NOTE-ID to head of emacs-anki-ir-register--queue
        |   -> dedup (if NOTE-ID already in queue, no-op)
        |   -> truncate to emacs-anki-ir-register-max-queue
        |   -> return NOTE-ID
        |
        +-- (provide 'emacs-anki-ir-register)

lisp/emacs-anki-ir.el             (slim the stub away)
        |
        | (require 'emacs-anki-ir-register)         ; new
        | (defun emacs-anki-ir-register-term ...)   ; DELETED (was the stub)
        |
        v

lisp/emacs-anki-lwt.el            (no edit)
        |
        | (emacs-anki-ir-register-term note-id)     ; unchanged at line 477
```

The load order is preserved by adding
`(require 'emacs-anki-ir-register)` to `emacs-anki-ir.el` next to the
existing `emacs-anki-ir-state` and `emacs-anki-ir-backend` requires
(line 21-23). Because LWT requires `emacs-anki-ir` transitively
(`lisp/emacs-anki-lwt.el:21-22`), the symbol is defined before the LWT
call site at line 477 fires.

## 4. Components

### 4.1 `lisp/emacs-anki-ir-register.el` (new file)

Three public symbols + two test helpers.

```elisp
(defcustom emacs-anki-ir-register-max-queue 100
  "Maximum number of note-ids kept in the IR register queue.
When the queue exceeds this cap, the oldest entry (the tail)
is dropped on the next insert."
  :type 'integer :group 'emacs-anki-ir)

(defvar emacs-anki-ir-register--queue nil
  "List of note-ids just registered by LWT, newest first.
FIFO-evicted at `emacs-anki-ir-register-max-queue'.")

(defun emacs-anki-ir-register-term (note-id)
  "Insert NOTE-ID into the IR register queue.
Newest-first; if NOTE-ID is already in the queue, the position
is preserved (no duplicate).  The queue is capped at
`emacs-anki-ir-register-max-queue'; when the cap is exceeded,
the oldest entry is dropped.  Returns NOTE-ID, or nil if
NOTE-ID is not a positive integer."
  ...)

(defun emacs-anki-ir-register--queue ()
  "Return a copy of the current register queue (newest first).
Read-only access for the IR dashboard (future) and tests."
  (copy-sequence emacs-anki-ir-register--queue))

(defun emacs-anki-ir-register--reset ()
  "Clear the register queue.  Test helper only."
  (interactive)
  (setq emacs-anki-ir-register--queue nil))

(defun emacs-anki-ir-register--length ()
  "Return the number of entries in the register queue.  Test helper."
  (length emacs-anki-ir-register--queue))

(provide 'emacs-anki-ir-register)
```

The `cl-lib` `member` (linear scan) is acceptable here because the cap
defaults to 100 and the queue is only touched on LWT push.

### 4.2 `lisp/emacs-anki-ir.el` (modify)

Two edits, in two places:

- **Add require** near the top, next to the existing IR family requires:
  ```elisp
  (require 'emacs-anki-ir-state)
  (require 'emacs-anki-ir-backend)
  (require 'emacs-anki-ir-backend-org)
  (require 'emacs-anki-ir-register)   ; NEW
  ```
- **Delete the stub** at lines 1728-1733 (the only `defun
  emacs-anki-ir-register-term` in the file). The function is now
  provided by `emacs-anki-ir-register.el`.

### 4.3 `test/emacs-anki-ir-test.el` (modify)

Replace the two stub-asserting tests at lines 352-380 with a single
delegation test that confirms the symbol still exists and is no longer
a no-op:

```elisp
(ert-deftest emacs-anki-ir-test-register-term-delegates ()
  "`emacs-anki-ir-register-term' is the real implementation
provided by `emacs-anki-ir-register.el', not the v1 stub.

The body now inserts NOTE-ID into the register queue; this test
asserts the function returns the note-id (not nil, which the
stub returned) and that the queue is no longer empty."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (fboundp 'emacs-anki-ir-register-term))
        (should (eq 99999 (emacs-anki-ir-register-term 99999)))
        (should (= 1 (emacs-anki-ir-register--length))))
    (emacs-anki-ir-register--reset)))
```

The `declare-function` at line 23 stays as-is — the symbol still lives
in the `emacs-anki-ir` namespace for callers' sake (LWT, IR dashboard
in the future), but its definition is now loaded transitively from
`emacs-anki-ir-register.el`.

### 4.4 `test/emacs-anki-ir-register-test.el` (new file)

Covers the real behavior — this is the file that grows as the queue
grows. The initial commit ships these tests:

| Test                                  | Asserts                                                |
|---------------------------------------|--------------------------------------------------------|
| `register-term-is-defined`            | `fboundp` + accepts a positive note-id without error   |
| `register-term-appends-newest-first`  | Two inserts: `queue` is `(newer older)`                |
| `register-term-is-idempotent`         | Re-inserting the same note-id does not duplicate and does not move it |
| `register-term-evicts-oldest-at-cap`  | With `max-queue = 3`, inserting 4 distinct ids leaves the oldest 3 |
| `register-term-eviction-preserves-insertion-order` | The 3 retained entries are in newest-first order |
| `register-term-cap-uses-defcustom`    | Changing `emacs-anki-ir-register-max-queue` retakes effect for new inserts |
| `register-term-returns-note-id`       | Returns the note-id on success (mirrors the existing LWT call site contract) |
| `register-term-rejects-non-positive`  | `note-id = 0` and `note-id = -1` return `nil`; `note-id = nil` returns `nil` |
| `register-term-does-not-call-rpc`     | Spies on `emacs-anki--rpc`; v1 must not call it (queue is in-memory) |
| `register-queue--reset-clears`        | `emacs-anki-ir-register--reset` empties the queue      |
| `register-queue--queue-returns-copy`  | Mutating the returned list does not affect the internal queue |

All tests are pure: no Anki, no bridge process, no `emacs-anki--rpc`
calls. The queue lives in a `defvar`; tests reset it in
`unwind-protect` to keep order independence.

### 4.5 No edits to `lisp/emacs-anki-lwt.el`

The call site at line 477 is unchanged. The stub-to-real swap is
internal to the IR family.

## 5. Data flow

```
User runs M-x emacs-anki-lwt-push-term
  -> emacs-anki-lwt--do-push 1
    -> note_create RPC      ; creates LWT-Term card
    -> emacs-anki-lwt-status-update note-id 1
    -> emacs-anki-ir-register-term note-id    ; NEW BEHAVIOR
         -> if NOTE-ID is positive:
              -> if already in queue: no-op
              -> else: (push NOTE-ID queue)
              -> if (> (length queue) max): (setq queue (butlast queue))
              -> return NOTE-ID
         -> else: return nil (no signal)
    -> echo "card #N created"
```

A future LEARN-TEXTS-1C (out of scope for this bundle) wires the IR
dashboard to read `emacs-anki-ir-register--queue` and prepend those
note-ids to the next session's `emacs-anki-ir-session-queue`.

## 6. Error handling

- **Invalid input (nil, zero, negative):** `emacs-anki-ir-register-term`
  returns `nil` and does not touch the queue. No signal. LWT does not
  check the return value, so this is a safe no-op from LWT's
  perspective.
- **Cap = 0:** If a user sets `emacs-anki-ir-register-max-queue` to 0
  via `customize`, the next insert drops everything. This is
  documented in the defcustom doc string. Not a bug; the user opted
  in.
- **Cap = 0 or negative:** the queue stays empty on every insert
  (the truncation step drops the just-pushed entry before it can
  settle). This is a coherent "disable the queue" mode and is
  documented in the defcustom. No clamp, no warning — the user's
  `customize` choice is respected.
- **Process death between push and register:** impossible — LWT calls
  register-term synchronously after a successful RPC. The note-id
  exists by the time register-term runs.
- **Emacs restart:** the queue is gone. This is intentional. The IR
  dashboard rebuilds its queue from Anki's IRMeta cards on demand via
  `emacs-anki-ir--build-queue`; the register queue is only a
  freshness signal, not the source of truth.

## 7. Testing strategy

The contract under test is small and pure:

1. **Shape contract:** `emacs-anki-ir-register-term` exists, accepts a
   note-id, returns the note-id (or nil for invalid input).
2. **Ordering contract:** newest at head, FIFO eviction at tail.
3. **Idempotence contract:** duplicate registration is a no-op.
4. **Cap contract:** `emacs-anki-ir-register-max-queue` is honored;
   eviction drops the oldest (tail) first.
5. **Isolation contract:** no `emacs-anki--rpc` call; the queue is
   pure in-memory.
6. **Reset contract:** the test helper empties the queue.

The test file follows the existing IR test convention
(`test/emacs-anki-ir-test.el`): one `ert-deftest` per contract, no
shared mutable state across tests (every test calls
`emacs-anki-ir-register--reset` in an `unwind-protect`).

## 8. Out of scope (explicit non-goals)

- **IR dashboard integration.** Reading `emacs-anki-ir-register--queue`
  and merging it into `emacs-anki-ir-session-queue` is a separate
  epic. The data plane has to exist first; v1 ships the data plane.
- **Per-session partitioning.** A future design may key the queue by
  `emacs-anki-lwt-session-id` (already plumbed end-to-end in
  LEARN-TEXTS-1A). Today's seed scope is global FIFO; partitioning
  would change the public surface and is a breaking change for any
  future consumer.
- **Anki-side persistence.** Some priority queues persist the queue
  order to Anki as a tag or field. We do not — Anki's IRMeta card
  already provides due-date ordering; the register queue is purely a
  in-memory "freshness" hint.
- **Priority beyond recency.** A future variant might order by LWT
  status (Recognition vs Recall), or by user-assigned importance.
  v1 is recency only.

## 9. Risks and mitigations

| Risk                                                          | Likelihood | Mitigation                                                                                  |
|---------------------------------------------------------------|------------|---------------------------------------------------------------------------------------------|
| A future caller assumes `register-term` is a no-op            | Low        | The delegation test in `emacs-anki-ir-test.el` makes the new behavior explicit              |
| `emacs-anki-ir-register-max-queue` set to 0 by a misclick     | Low        | Doc string + the 9-test suite exercises cap=3 explicitly; the queue drops everything safely |
| A test forgets to call `--reset` and contaminates another     | Medium     | `unwind-protect` in every test; also `setq` of the defvar at the start of each test         |
| LWT double-fires the register call (once today, once in a future refactor) | Low        | Idempotence is a first-class contract (`register-term-is-idempotent` test)                  |
| Stale queue after Emacs restart looks like a bug to the user  | Low        | The queue is internal; the IR dashboard reads from Anki IRMeta first. Document the intent. |

## 10. Spec self-review

- **Placeholders:** none. The "TBD" in section 6 is a sub-decision
  for the RED test step, not a design placeholder.
- **Internal consistency:** the data-flow diagram in section 5 matches
  the LWT call site at `lisp/emacs-anki-lwt.el:477`. The file split
  in section 4 matches the load order in section 3.
- **Scope:** data-plane only. The IR dashboard follow-up is named
  explicitly in section 8.
- **Ambiguity:** "newest-first" is defined concretely as
  "head is the most recently inserted; tail is evicted when the cap
  is exceeded." Eviction is named "FIFO at the tail" (oldest first),
  distinct from "FIFO at the head" which would be a different queue.
- **Prior-art survey:** N/A. This is an internal data structure in an
  existing module, not a new field. The IR family has no external
  prior art to compare against.
