# LEARN-TEXTS-1C: IR dashboard surfaces the register queue — Design

> **Status:** design (sister to LEARN-TEXTS-1B).
> **Scope:** read-side only. The dashboard exposes the count of
> freshly-registered note-ids and the headline title of the most recent
> one. The register queue itself stays an in-memory `defvar` — no RPC, no
> persistence, no session-queue mutation. Consuming the queue from the
> next IR read session is recorded as an explicit non-goal; it is the
> natural follow-up, not part of this bundle.

> **Errata (2026-10-24, completion review of cca1d47..89203a9).** Where
> this document and the code disagree, the code and this note win.
> 1. `emacs-anki-ir-dashboard--cache` holds root *item structs*, not the raw
>    `ir_all_cards` alists (decisions #3, §4.1, §5, §6, §7 assumed raw
>    cards). The join is against `--flatten-all` of the roots, via
>    `emacs-anki-ir-dashboard-item-note-id` / `-title`; `--stats-string`
>    takes `(roots)` again and no cache argument exists.
> 2. Truncation is by display width (`truncate-string-to-width` 40, then
>    `…`), and the line has no right border (it cannot fit the 35-column
>    box).
> 3. Not delivered: the `stats-omits-line-when-cap-zero` test, because
>    LEARN-TEXTS-1B does not honour cap 0 (`emacs-anki-ir-register-term`
>    skips eviction when the cap is <= 0, contradicting its docstring and
>    §6 "Cap = 0"); and the §7 item 5 RPC spy, replaced by making the
>    refresh-path tests fail on any `emacs-anki-ir--rpc` call.
> 4. Open (R1): LWT pushes notes into deck `LWT` (model `LWT-Term`, no
>    `Title` field) while the dashboard loads deck `emacs-anki-ir-deck`, so
>    for notes LWT pushed the headline always reads `—`; only the count is
>    informative until a decision on queue shape is made.

## 1. Context and motivation

LEARN-TEXTS-1B shipped the data plane on 2026-10-12 (commits
`d4784b2`, `c323974`, `ec5544f`, `e57757f`). LWT now lands note-ids on
a real in-memory FIFO whenever a card is pushed:

```elisp
;; lisp/emacs-anki-lwt.el:477
(when note-id
  (emacs-anki-lwt-status-update note-id status)
  (emacs-anki-ir-register-term note-id)        ; v1: real queue
  ...)
```

But nothing reads that queue. The IR dashboard
(`lisp/emacs-anki-ir-dashboard.el`) is the natural surface: it already
shows a stats panel (`emacs-anki-ir-dashboard--stats-string`,
line 369) with articles / extracts / due-today / avg-interval /
total-reviews. The register queue belongs in that panel as a "freshly
registered" line — the smallest read-side change that closes the
LWT → IR round-trip end-to-end.

The register queue is the third tier in the IR family:

| Queue                            | What it holds                        | Ordering        | Persistence        |
|----------------------------------|--------------------------------------|-----------------|--------------------|
| `emacs-anki-ir-session-queue`    | Cards for the active IR session      | insertion order | in-memory, per-session |
| `emacs-anki-ir--build-queue`     | Cards due for review (IRMeta)        | Anki due-date   | RPC, fresh per call |
| `emacs-anki-ir-register--queue`  | Note-ids just pushed by LWT (v1)     | newest-first    | in-memory, global, FIFO-evicted at cap |

The new bundle surfaces the third tier; it does not touch the first
two.

## 2. Decisions (least-surprising safe defaults)

| # | Question                       | Decision                                                | Source of truth |
|---|--------------------------------|---------------------------------------------------------|-----------------|
| 1 | Where to surface               | Stats panel of the IR dashboard                          | `emacs-anki-ir-dashboard--stats-string` already exists at line 369; this is the one-line extension that fits the existing pattern |
| 2 | What to show                   | Count of registered note-ids + the title of the most recent | A bare count is invisible (the user can't act on a number); a headline title is a clickable pointer to the org source, which is what the dashboard already does (`emacs-anki-ir-dashboard--goto-org`) |
| 3 | Title source                   | Look up the note's `Title` field via the existing dashboard card fetch (not a new RPC) | The dashboard already calls `ir_all_cards`; a single extra filter + `alist-get 'fields` is one extra pass, not a new RPC. The IR cards use field name `Title` (per `lisp/emacs-anki-ir-dashboard.el:74` and `lisp/emacs-anki-ir.el:125`); not `IRTitle` |
| 4 | Position in the stats panel     | New line, just above "Due today"                        | "Freshly registered" is a freshness signal; surfacing it next to the immediate-action "Due today" reinforces the read-this-first story |
| 5 | When to show                   | Always, regardless of count                              | A line that says "Freshly registered: 0" is fine — it's stable, low-noise, and matches the other always-shown lines |
| 6 | Headline title length          | Truncated at 40 chars, ellipsis, matching `--pp` line 1 | The dashboard pretty-printer already truncates titles at 40 chars (line 275); reusing that constant keeps the two surfaces in sync |
| 7 | Action on the headline         | None — the dashboard does not gain a new keybinding    | The headline is a passive read; the user can `g` (refresh data) and `o` (goto org) on any item. A new keybinding would expand the keymap for a feature that is purely informational |
| 8 | Cache TTL                      | Inherits the dashboard's existing 60-second cache       | The stats panel already re-renders on every refresh; a separate TTL would create a stale-when-queue-changed bug. The dashboard cache is fine — the register queue is global and the user invokes `g` if they want a fresh view |
| 9 | New functions in the register module | No — surface a read-only accessor in the dashboard, not a new method on the queue | The queue's public surface is already minimal: `emacs-anki-ir-register--queue` returns a copy. The dashboard joins on note-id in its own fetch and looks up the title — no new abstraction |
| 10 | Tests                          | Add to `test/emacs-anki-ir-dashboard-test.el` (existing), not a new test file | The new behavior is a change to `--stats-string` and one new join; the existing dashboard test file already exercises the stats path indirectly. A new file would mirror LEARN-TEXTS-1B but adds zero coverage of the new wiring |
| 11 | File split                     | No new files. Edit `lisp/emacs-anki-ir-dashboard.el` and `test/emacs-anki-ir-dashboard-test.el` only | The data plane is already in `lisp/emacs-anki-ir-register.el`; the dashboard already owns the stats panel. There is no third concern to extract |
| 12 | New defcustoms                 | None                                                    | The cap is `emacs-anki-ir-register-max-queue` (already exists); the dashboard does not need a new toggle for the "show register queue in stats" behavior. Always-on matches the "freshness signal" framing |

If any of these defaults are wrong for the project, the **least-surprising
escape hatch** is a new defcustom on the dashboard (`nil` = hidden, `t`
= shown, default `t`). None of them is a behavior the user has
explicitly contracted for outside this spec.

## 3. Architecture

```
lisp/emacs-anki-ir-register.el   (unchanged, data plane)
        |
        | (emacs-anki-ir-register--queue)
        |   -> copy of (newest . ... . oldest)
        v

lisp/emacs-anki-ir-dashboard.el  (modify)
        |
        | (defun emacs-anki-ir-dashboard--register-stats (cards) ...)
        |   -> count = (length register-queue)
        |   -> headline = (or (title-of (car register-queue)) "—")
        |   -> "│ Freshly registered: N  (latest: <headline>)   │\n"
        |
        | (emacs-anki-ir-dashboard--stats-string roots)
        |   -> existing five lines
        |   -> + new line, inserted just before "Due today"
        v

test/emacs-anki-ir-dashboard-test.el  (modify)
        |
        | (ert-deftest emacs-anki-ir-dashboard-test-stats-shows-register-queue ...)
        |   -> with mocked register queue, the stats string contains
        |      "Freshly registered: N  (latest: <title>)"
        | (ert-deftest emacs-anki-ir-dashboard-test-stats-handles-empty-register-queue ...)
        |   -> register queue empty -> "Freshly registered: 0" still shown
        | (ert-deftest emacs-anki-ir-dashboard-test-stats-truncates-headline ...)
        |   -> 200-char title -> truncated to 40 chars + "…"
        v

no new files.
```

The load order is preserved: the dashboard already requires
`emacs-anki-ir-register` transitively through `lisp/emacs-anki-ir.el`.
No require additions needed.

## 4. Components

### 4.1 `lisp/emacs-anki-ir-dashboard.el` (modify)

**One new private function, one edit to `--stats-string`.**

```elisp
(defun emacs-anki-ir-dashboard--register-stats (cards)
  "Return the \"Freshly registered\" stats line.

COUNTS note-ids in `emacs-anki-ir-register--queue' (the LEARN-TEXTS-1B
data plane) and looks up the title of the most recent one in CARDS
(the dashboard's own `ir_all_cards' result).  Title is truncated at
40 chars + ellipsis, matching `--pp' line 1.  Returns a string of
the form \"Freshly registered: N  (latest: <title>)\".

If the register queue is empty, the latest title is \"—\" and the
line is still emitted (the count is always shown)."
  (let* ((queue (emacs-anki-ir-register--queue))
         (count (length queue))
         (latest-id (car queue))
         (title (or (and latest-id
                        (let* ((card (seq-find
                                      (lambda (c) (= (alist-get 'noteId c) latest-id))
                                      cards))
                               (fields (and card (alist-get 'fields card))))
                          (alist-get 'Title fields)))
                   "—"))
         (truncated (if (> (length title) 40)
                        (concat (substring title 0 40) "…")
                      title)))
    (format "│ Freshly registered: %-3d  (latest: %-40s)│\n"
            count truncated)))
```

The new line is inserted in `emacs-anki-ir-dashboard--stats-string`
between the "Extracts" line and the "Due today" line. The function
already takes `roots`; we extend its signature to also accept `cards`
(the raw `ir_all_cards` result, which is already cached at the call
site in `--fetch`). One small plumbing change: `--stats-string` is
called from `--refresh` (line 417) which has access to the cache via
`emacs-anki-ir-dashboard--cache`. No new fetch is needed.

### 4.2 `test/emacs-anki-ir-dashboard-test.el` (modify)

Three new tests, mirroring the existing 10-test suite's style:

| Test                                              | Asserts                                                                              |
|---------------------------------------------------|--------------------------------------------------------------------------------------|
| `stats-shows-register-queue`                      | With `emacs-anki-ir-register--queue` set to `(N1 N2)`, `--register-stats` returns a line containing `Freshly registered: 2` and the title of the note with `noteId = N1` |
| `stats-handles-empty-register-queue`              | With queue empty, the line is still emitted with count 0 and `latest: —`             |
| `stats-truncates-headline`                        | 200-char title in the cards result -> headline is 40 chars + `…`                     |
| `stats-omits-line-when-cap-zero`                  | When `emacs-anki-ir-register-max-queue` is 0, queue is always empty, line still shows count 0 (not omitted) — the "disable the queue" cap is not a "hide the stats line" trigger |

The new tests use `cl-letf` to mock
`emacs-anki-ir-register--queue` (a function, easy to mock) — the
real defvar is left alone. Each test calls
`emacs-anki-ir-register--reset` in an `unwind-protect` for order
independence. The test file's existing helpers
(`emacs-anki-ir-dashboard-test--make-card`) already produce cards
with the right `fields` shape, so the new tests are 5-10 lines each.

## 5. Data flow

```
LWT push path (unchanged)
  -> emacs-anki-lwt--do-push
    -> note_create RPC
    -> emacs-anki-lwt-status-update note-id
    -> emacs-anki-ir-register-term note-id
         -> push NOTE-ID to register queue           (v1 data plane)
    -> echo "card #N created"

IR dashboard refresh (NEW: stats line)
  -> M-x emacs-anki-ir-dashboard
  -> --fetch
    -> ir_all_cards RPC                              (existing)
    -> --build-tree (existing)                       (existing)
  -> --refresh
    -> --stats-string
      -> existing five lines
      -> NEW: --register-stats
         -> emacs-anki-ir-register--queue            (read-only)
         -> seq-find by noteId in cached cards       (no RPC)
         -> alist-get 'Title fields                  (no RPC)
         -> "│ Freshly registered: N  (latest: T) │\n"
```

No new RPC. No new persistence. No new major mode. No new keymap.
The data plane stays in `emacs-anki-ir-register.el`; the dashboard
stays in `emacs-anki-ir-dashboard.el`. The two are joined by an
existing public accessor (`emacs-anki-ir-register--queue`) that was
already added in LEARN-TEXTS-1B for exactly this purpose.

## 6. Error handling

- **Register queue empty:** `--register-stats` returns the line with
  count 0 and `latest: —`. No signal. The dashboard renders it
  unconditionally.
- **Latest note-id not in cards:** `seq-find` returns nil, title
  becomes "—". No signal. The note may have been deleted from the
  collection since LWT pushed it; the queue is in-memory and not
  pruned against the collection. This is documented and intentional:
  the register queue is a freshness signal, not the source of truth.
- **Title field missing on the card:** `alist-get 'Title` returns
  nil, title becomes "—". Same path as the "note deleted" case.
- **Cap = 0:** the queue is always empty, the line shows count 0.
  Coherent with the cap-0 documented behavior in the v1 design
  ("every insert is immediately evicted").
- **`seq-find` on a nil cards list:** the dashboard's cache is never
  nil in `--refresh` (it's set in `--fetch`); the new code only runs
  from `--stats-string`, which is only called from `--refresh` after
  the cache is populated. The nil case is structurally excluded.

## 7. Testing strategy

The contract under test is small and pure:

1. **Shape contract:** `--register-stats` returns a single-line
   string with the right prefix, count, and headline.
2. **Empty queue contract:** the line is still emitted when the queue
   is empty.
3. **Truncation contract:** a long title is truncated to 40 chars +
   `…`, matching `--pp` line 1.
4. **Cap-zero contract:** setting `emacs-anki-ir-register-max-queue`
   to 0 does not omit the line; the line is emitted with count 0.
5. **No-RPC contract:** spying on `emacs-anki-ir--rpc` while
   `--stats-string` runs shows zero new calls (the function reads
   the cached cards, not the network).

The test file follows the existing dashboard test convention: one
`ert-deftest` per contract, no shared mutable state across tests
(every test calls `emacs-anki-ir-register--reset` in an
`unwind-protect`).

The IR regression suite (18 tests) and the LWT regression suite
(22 + 11 + 1 tests) are unchanged and still gate. The
LEARN-TEXTS-1B verify script (`scripts/verify-ir-register.sh`) is
extended to also run the dashboard test file.

## 8. Out of scope (explicit non-goals)

- **Consuming the queue in the next `emacs-anki-ir-read` session.**
  Prepending the register queue to `emacs-anki-ir-session-queue` is
  the natural follow-up (LEARN-TEXTS-1D, in spirit), but it touches
  the active-session data structure and the read function. The
  v1 design (§8) explicitly carved that out; LEARN-TEXTS-1C honors
  the carve-out. Surfacing the count is the smallest change that
  closes the LWT → IR round-trip.
- **A new "Freshly registered" view.** The stats panel is the right
  place for a one-line freshness signal. A new view (Contents /
  Outstanding / Pending / Dismissed / **Fresh**) would expand the
  keymap and the filter namespace. YAGNI until someone asks for it.
- **Clickable headline with a new keybinding.** The headline is a
  passive read. `g` (refresh data) and `o` (goto org) on any item
  already cover the user's actions. A new keybinding would expand
  the mode for a feature that is purely informational.
- **Removing stale note-ids from the register queue.** If a
  registered note-id is later deleted from the collection, the
  queue still holds it. The count is honest, the headline shows
  "—". A background reaper that cross-checks the queue against
  `ir_all_cards` is a separate epic.
- **Persistence of the register queue across Emacs restarts.** v1
  is in-memory; the LWT design says so explicitly. LEARN-TEXTS-1C
  does not change that. A user who restarts Emacs after a long
  reading session will see `Freshly registered: 0` until they push
  again. This is intentional.

## 9. Risks and mitigations

| Risk                                                                              | Likelihood | Mitigation                                                                          |
|-----------------------------------------------------------------------------------|------------|-------------------------------------------------------------------------------------|
| The headline title is long and the line wraps in a 30-column sidebar              | Low        | Title is truncated to 40 chars; the line width is 41 (`Freshly registered: N  (latest: <title>)`). Sidebar is 30 cols — the stats panel is the *main* dashboard buffer, not the sidebar |
| The user expects the headline to be a clickable target                            | Medium     | Documented in section 7; a future epic can add a keybinding without changing the data path |
| A reviewer thinks a 60/60 test gate from LEARN-TEXTS-1B is "good enough" and skips the dashboard re-verification | Low | The verify script in 4.3 explicitly extends to the dashboard test file; the gate is the new line, not a re-run of an old gate |
| `--register-stats` is called from a code path that hasn't populated the cache    | Low        | The function is only called from `--stats-string`, which is only called from `--refresh`, which runs after `--fetch` has populated the cache. The nil case is structurally excluded |
| The register queue grows beyond the dashboard's interest                          | Low        | The cap is `emacs-anki-ir-register-max-queue` (default 100); the headline is always the *most recent*. A user with a 100-item queue will see the right title and the right count |

## 10. Spec self-review

- **Placeholders:** none. The error-handling section enumerates five
  edge cases with explicit behavior; no TBD/TODO markers.
- **Internal consistency:** the data-flow diagram in section 5
  matches the call sites in `emacs-anki-ir-dashboard.el` (line 369
  for `--stats-string`, line 411 for `--refresh`, line 64 for the
  cache). The file split in section 4 matches the load order in
  section 3.
- **Scope:** read-side only. The session-queue follow-up is named
  explicitly in section 8.
- **Ambiguity:** "most recent" is defined concretely as `car` of
  the register queue (newest-first by construction, per the v1
  design). "Title" is defined as the `Title` field of the card
  with matching `noteId`, or "—" if no match. The truncation rule
  reuses the dashboard's existing 40-char constant.
- **Prior-art survey:** N/A. This is an internal data structure
  being surfaced in an existing UI, not a new field. The IR family
  has no external prior art to compare against.

> **Status: deferred (2026-10-24).** Split out as an LWT-family feature; the dashboard code was reverted. See `handoff/SPEC-TASKS.md`.
