# Controller integration (gamepad → emacs-anki actions) — design

> **For agentic workers:** REQUIRED SUB-SKILL: Use `subagent-driven-dev` skill
> (recommended) or `planning` skill EXECUTE mode. Steps use `- [ ]` syntax for
> tracking.

**Goal:** Let a wired Xbox/general gamepad drive the same Anki review actions
that keyboard does (grade again / hard / good / easy, show answer, undo, deck
browser up / down / select), via a small external helper that reads the OS-level
input layer and feeds events into Emacs over a subprocess filter.

**Architecture:** A Python helper `scripts/emacs-anki-controller-helper.py`
reads `/dev/input/jsN` (Linux, v1) and writes a line-delimited event stream to
stdout. An Emacs Lisp module `lisp/emacs-anki-controller.el` spawns the helper
via `make-process`, parses each line, looks the event up in a per-context
binding table (reviewer / deck-browser / browser / global) modeled on Contanki's
per-context binding with global fallback, and dispatches to the existing
`emacs-anki.el` action vocabulary (no new review backend, no new RPC).

**Tech Stack:** Python 3 standard library only (no `inputs` / no `pygame` /
no `SDL`). On Linux v1 reads `/dev/input/jsN` directly via the
`struct`-from-fd trick, no third-party dep. Elisp side uses `make-process`,
process filter, sentinel, `read-event`, and the existing action vocabulary
already exposed by `emacs-anki.el` (e.g. `emacs-anki-study-answer-again`,
`emacs-anki-study-show-answer`, `emacs-anki-decks-start-study`; the list moves
with `previous-line` and `next-line`).

**Spec:** this file.
**Allium:** `docs/requirements/2026-10-12-controller-integration.allium`
**Decisions:** `decisions/emacs-anki-483b2109/emacs-anki-483b2109-8d2fecb9a68a20c0.org`
(IPC = subprocess filter; recorded via `omnia_decision_support`).
**Reference:** `wiki/captures/urls/20261012T110849--contanki-controller-support-for-anki-github-mirror...org`
(Contanki addon 1898790263, AGPL-3.0).

---

## Motivation and prior art

Users studying a long review session in terminal or GUI Anki-mode get hand
fatigue on `Space` / `1` / `2` / `3` / `4`. A wired gamepad sitting on the
desk is a natural alternative input. Emacs has no native gamepad reader in a
terminal session; the reference path on the Anki side is the Contanki addon
(`https://ankiweb.net/shared/info/1898790263`, repo
`github.com/roxgib/anki-contanki`, AGPL-3.0), which is in-process Python on
top of `inputs` / SDL / WGI.

We cannot use in-process Python from pure Elisp and we cannot ship a custom
SDL binding to a terminal Emacs. The agreed alternative is an external helper
process that reads the OS-level input layer and emits a stream of events that
Emacs parses. The user picked this direction on 2026-10-11
(`handoff/SPEC-TASKS.md:1789-1813`).

## Components

| Component | Path | Responsibility |
|---|---|---|
| Helper | `scripts/emacs-anki-controller-helper.py` | Open `/dev/input/js0..jsN` (Linux v1), parse Linux joystick events, emit one line per event. No network, no SDL, no `inputs`. Pure stdlib (`os`, `struct`, `select`). |
| Elisp adapter | `lisp/emacs-anki-controller.el` | Spawn the helper, parse each line, look up the (context, event) in a binding table, dispatch to existing `emacs-anki.el` actions. |
| User config | existing `emacs-anki.el` defcustoms + a new `emacs-anki-controller-helper-program` defcustom (nil = feature off) | One defcustom gates the feature; bindings are set via a defcustom alist (not `defvar` magic). |
| Test | `test/emacs-anki-controller-test.el` | Pure-Elisp tests of the binding-table resolver and the line parser; the helper itself is smoke-tested by `scripts/verify-controller-helper.sh` on real hardware when present, otherwise skipped. |

The adapter does NOT call into `emacs-anki.el`'s Python bridge. The gamepad
events never travel over the anki-bridge RPC — they map directly to existing
Elisp interactive commands, so the helper's only consumer is the adapter.

## Wire format (helper stdout)

Line-delimited, one event per line, no leading whitespace, LF-terminated.

```
BUTTON_DOWN <button-name>
BUTTON_UP <button-name>
AXIS <axis-name> <value>
```

Where:

- `<button-name>` ∈ `{A, B, X, Y, LB, RB, LT, RT, SELECT, START, L3, R3, UP, DOWN, LEFT, RIGHT}`.
  Naming follows the Xbox-controller convention because that is the
  dominant wired gamepad on Linux; the helper maps evdev `BTN_*` /
  `KEY_*` codes to these names.
- `<axis-name>` ∈ `{LX, LY, RX, RY}`.
- `<value>` is a signed decimal in `[-1.0, 1.0]`; 0.0 is the rest position.
  The helper applies a dead-zone (default 0.15) before emitting so the
  stream does not flood at idle.

No JSON. No length prefix. Just three small token kinds. Elisp
`split-string` on whitespace is the only parser needed.

The helper's stderr is reserved for fatal errors only (open failure,
permission denied on `/dev/input/js*`); non-fatal "device not present"
is reported on stdout as a single `STATUS unavailable\n` line and then
the helper exits 0. The Elisp side surfaces `STATUS unavailable` as a
one-shot `message` and goes inert (no retry storm).

## Event mapping (binding table)

The adapter maintains a binding table shaped like Contanki's:

```
(reviewer    (("A"   . emacs-anki-study-show-answer)
              ("LB"  . emacs-anki-study-answer-again)
              ("X"   . emacs-anki-study-answer-hard)
              ("Y"   . emacs-anki-study-answer-good)
              ("B"   . emacs-anki-study-answer-easy)
              ("UP"  . emacs-anki-study-undo)))
 (deck-browser (("A"   . emacs-anki-decks-start-study)
                ("UP"  . previous-line)
                ("DOWN" . next-line)))
 (browser    (("A"   . emacs-anki-browser-open-card)
              ("UP"  . previous-line)
              ("DOWN" . next-line)))
 (global     (("START" . emacs-anki-controller-toggle-mode)
              ("SELECT" . emacs-anki-controller-show-bindings-help))))
```

The lookup is: pick the per-context binding if it has a key for the event;
otherwise fall back to the global binding; otherwise drop the event silently
(no error). This matches Contanki's "global settings that are used if a
control isn't assigned to a particular context" rule.

Bindings are user-overridable via a single defcustom
`emacs-anki-controller-bindings` (an alist of (CONTEXT . alist)). The
default value above is the v1 default; users can change it from their init
file without forking the module.

`emacs-anki.el` already exposes the action names the default table
references. The adapter does not invent new actions; the test asserts each
referenced symbol resolves to a function via `fboundp`.

## Lifecycle

| Event | Adapter action |
|---|---|
| User enables `emacs-anki-controller-mode` (interactive `M-x`) | `make-process` with `:program` = `emacs-anki-controller-helper-program`; default `scripts/emacs-anki-controller-helper.py` relative to `load-path`. Process filter pushes each line into a per-line parser. |
| Helper emits `STATUS unavailable\n` | adapter shows `(message "emacs-anki-controller: no gamepad detected")` and sets the process filter to a no-op for the rest of the session (one-shot, not a retry storm). |
| Helper exits 0 (clean) | process sentinel deletes the process object and shows `(message "emacs-anki-controller: helper exited")`. |
| Helper exits non-zero | process sentinel shows `(message "emacs-anki-controller: helper failed: %s" exit-info)` and the mode is auto-disabled so the user sees the error once, not in a loop. |
| `kill-emacs` | `kill-emacs-hook` sends `SIGTERM` to the helper and waits up to 1 s; if it does not exit, `SIGKILL`. The helper installs its own `SIGTERM` handler that flushes stdout and exits 0. |
| User disables the mode | `delete-process`, mode exit. |

The mode is buffer-local? No — global minor mode (`define-minor-mode` with
`:global t`), so the binding table is shared across all emacs-anki buffers.
The `emacs-anki-controller-mode` lighter shows in the modeline when on.

## Configuration (defcustom)

| Defcustom | Default | Effect when nil |
|---|---|---|
| `emacs-anki-controller-helper-program` | The path of `scripts/emacs-anki-controller-helper.py` resolved at load time | Mode refuses to start; `(message "emacs-anki-controller: no helper configured")`. |
| `emacs-anki-controller-bindings` | The alist above | N/A (always an alist). |
| `emacs-anki-controller-axis-deadzone` | 0.15 | Helper uses 0.0 → all axis motion is emitted; expect high-rate floods. |
| `emacs-anki-controller-debug` | nil | When non-nil, the process filter also echoes every parsed event to `*Messages*` for debugging. Off by default. |

## Platform scope (v1)

| Platform | v1 support |
|---|---|
| Linux + X11/Wayland | Yes — read `/dev/input/js0..jsN` directly; user must be in `input` group or the device must be `chmod a+r` by udev rule. |
| macOS | Out of scope for v1. SDL/pygame are not in scope (no third-party Python deps). Follow-up: `CONTROLLER-INTEGRATION-2`. |
| Windows | Out of scope. The repo does not target Windows today. |

The helper detects Linux by `sys.platform == "linux"`. On any other
platform it emits `STATUS unsupported\n` and exits 0 so the Elisp side
shows the same "unavailable" message it shows for missing hardware.

## Testing strategy

| Test | Asserts |
|---|---|
| `test-line-parser-button-down` | `"BUTTON_DOWN A\n"` → `(button A down)`. |
| `test-line-parser-axis` | `"AXIS LX 0.42\n"` → `(axis LX 0.42)`. |
| `test-line-parser-malformed` | `"hello world\n"` → `:error` (no crash, no dispatched action). |
| `test-binding-resolve-reviewer` | A pressed in reviewer context → `emacs-anki-study-show-answer` is the resolved symbol. |
| `test-binding-resolve-falls-back-to-global` | START in deck-browser context → global START binding. |
| `test-binding-resolve-unbound-drops` | an event with no per-context and no global entry → nil, no dispatched symbol. |
| `test-binding-resolve-rejects-unknown-symbol` | binding alist references a symbol that is not `fboundp` → load-time `byte-compile-warning`, not a runtime crash. |
| `test-mode-off-without-helper-program` | `emacs-anki-controller-helper-program` = nil → calling `emacs-anki-controller-mode` interactively signals a user-error and does not spawn a process. |
| `test-helper-stdin-smoke` (smoke, gated on hardware) | With a real `/dev/input/js0` present, `python3 scripts/emacs-anki-controller-helper.py` reads one byte, then SIGTERM; the test parses the resulting lines and asserts at least one `BUTTON_DOWN` or `AXIS` was emitted. Skipped when `/dev/input/js*` is not present. |
| `test-dispatch-invokes-resolved-symbol` (spy) | `cl-letf` over `emacs-anki-study-show-answer` records the call; pushing a synthetic `BUTTON_DOWN A` through the filter invokes the function with no args. |

The helper has no Elisp-side unit tests because pure stdlib Python is
outside the Elisp test runner. The smoke test is the only place we depend
on real hardware; the rest is unit-tested at the Elisp parser/resolver
layer.

## YAGNI / non-goals (v1)

- No haptic rumble. We never send a byte to the device.
- No axis-to-mouse emulation (Contanki's right-stick = mouse). The adapter only routes to Anki review actions, not to general Emacs cursor movement. If the user wants mouse, they can keep their touchpad or a separate `gamepad-mouse` package; that is a follow-up task.
- No binding editor / quick-select menu UI. Contanki's right-trigger overlay is a separate UX surface; out of scope.
- No multi-controller (Joy-Cons etc). Single controller at a time, same as Contanki today.
- No 8BitDo / Steam Deck quirks. The user sets their device to a standard X-mode; the helper assumes that.

## Migration / rollout

- v1 ships disabled by default. The defcustom
  `emacs-anki-controller-helper-program` is nil until the user opts in
  by adding `(setq emacs-anki-controller-helper-program
  (expand-file-name "scripts/emacs-anki-controller-helper.py"
                    (file-name-directory (locate-library "emacs-anki"))))`
  to their init.
- The helper is a standalone script; the README `Gamepad input`
  section will document `pip install` is **not** required and that on
  Linux the user needs to be in the `input` group (or to have a udev
  rule that grants the device to the user).

## Risks and mitigations

| Risk | Mitigation |
|---|---|
| Helper floods the event stream at idle | Dead-zone of 0.15; helper emits `AXIS` only on change above the dead-zone; emits `BUTTON_DOWN`/`UP` only on actual transitions. |
| Helper left running after Emacs crash | `kill-emacs-hook` sends SIGTERM with 1s grace then SIGKILL. Helper also flushes stdout on SIGTERM. |
| Process filter runs in a temp buffer; long lines could exhaust memory | Each line is bounded (<32 bytes) so the temp buffer is bounded. We do not call `read-line` on the process directly; the standard `process-filter` callback is fine because each line is small and we split immediately. |
| User on macOS / Windows | v1 emits `STATUS unsupported` and the Elisp side goes inert with a one-shot message. No crash. |
| Helper stdout interleaves with stderr if a tool forks | Helper does not fork. It is a single `select()` loop on one fd. |
| Binding to a function that does not exist at runtime | The defcustom is checked at mode-enable time: if any referenced symbol is not `fboundp`, the mode refuses to enable with a `user-error` naming the missing symbol. Unit test asserts the load-time signal. |

## Acceptance criteria

- `bash scripts/verify-controller-helper.sh` exits 0 with all
  `test/emacs-anki-controller-test.el` tests GREEN.
- Manual: on a Linux box with a wired Xbox controller in `/dev/input/js0`
  and `emacs-anki-controller-helper-program` set, `M-x
  emacs-anki-controller-mode` shows the lighter; pressing A in a
  reviewer buffer invokes `emacs-anki-study-show-answer`; pressing X
  invokes `emacs-anki-study-answer-hard`; releasing A does not invoke
  anything.
- Manual: on a Linux box with no gamepad present, the same `M-x` shows
  the "no gamepad detected" message once and the mode remains
  off (lighter does not appear).
- Manual: `kill-emacs` after starting the mode terminates the helper
  within 1 s (verified by `ps` showing no `emacs-anki-controller-helper.py`
  process).
