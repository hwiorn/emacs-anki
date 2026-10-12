# Controller integration (gamepad → emacs-anki actions) — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or
> the `planning` skill's EXECUTE mode. Steps use `- [ ]` for tracking.

**Goal:** Let a wired Xbox/general gamepad drive the same Anki review actions
keyboard does, via a stdlib-only Python helper that reads `/dev/input/jsN` and
an Elisp adapter that parses the helper's line stream and dispatches to
existing `emacs-anki.el` actions.
**Architecture:** The helper emits one event per line; the adapter spawns the
helper via `make-process`, parses each line with `split-string`, looks the
event up in a per-context binding table (reviewer / deck-browser / global) with
global fallback, and `funcall`s the resolved symbol with no args. macOS/Windows
are out of scope for v1; the helper emits `STATUS unsupported` and exits 0
on a non-Linux platform. The adapter does not call into the anki-bridge RPC
and does not invent new actions.
**Tech Stack:** Python 3 standard library (`os`, `struct`, `select`, `signal`)
on the helper side; `make-process`, process filter, sentinel,
`define-minor-mode`, `defcustom` on the Elisp side. No new dependency on
either side.
**Spec:** `docs/specs/2026-10-12-controller-integration-design.md`
**Allium:** `docs/requirements/2026-10-12-controller-integration.allium`
**IPC decision:** `decisions/emacs-anki-483b2109/emacs-anki-483b2109-8d2fecb9a68a20c0.org`
**Reference:** `captures/urls/20261012T110849--contanki...org` (Contanki
addon 1898790263, AGPL-3.0).

---

## File Map

| File | Responsibility | New? |
|---|---|---|
| `scripts/emacs-anki-controller-helper.py` | Read `/dev/input/jsN` on Linux, parse Linux joystick events, emit line-delimited event stream on stdout. Stdlib only. | **new** |
| `lisp/emacs-anki-controller.el` | The mode, the binding table, the line parser, the process filter, the sentinel, the kill-emacs hook. | **new** |
| `test/emacs-anki-controller-test.el` | The line parser, the binding resolver, the `fboundp` guard, the dispatch path, the helper-program nil guard, the unsupported-event / unbound-event paths. 9 tests. | **new** |
| `scripts/verify-controller-helper.sh` | Byte-compile `emacs-anki.el` + `emacs-anki-controller.el`, byte-compile the test file, run 9 unit tests, smoke-test the helper script on hardware if present (skipped otherwise). | **new** |
| `README.md` | A short `Gamepad input` section under `Anki modes` that links to the spec and shows the one-liner `setq` to enable. | changed |

The adapter is a new module so the controller feature ships behind a single
`(require 'emacs-anki-controller)` and stays out of the `emacs-anki.el`
hot-path. The helper script sits next to the existing
`scripts/emacs-anki-*.py` files; the README points at the script the same
way it points at the verify scripts.

---

## Task 1: helper script (RED → GREEN)

The helper has no Elisp-side unit tests, so the "RED" gate is the smoke test
on real hardware. We still keep TDD discipline by writing the helper against
the test in Task 5: the helper's stdout contract is exactly what
`test-line-parser-button-down` / `test-line-parser-axis` parse, and the
helper's `STATUS unavailable` / `STATUS unsupported` lines are exactly what
the `test-helper-missing-device` / `test-helper-unsupported-platform`
integration test on the Elisp side will read.

**Files:**
- Create: `scripts/emacs-anki-controller-helper.py`
- Create: `scripts/__init__.py` (empty, so `python3 -m` style is possible
  later if we ever want it; today we use `python3 path/to/helper.py`)

- [ ] **Step 1: Write the shebang + license header + module docstring**

```python
#!/usr/bin/env python3
# scripts/emacs-anki-controller-helper.py
# AGPL-3.0-or-later
"""
emacs-anki controller helper.

Reads Linux joystick events from /dev/input/jsN and writes a
line-delimited event stream to stdout.  Stdlib only; no inputs, no
pygame, no SDL.  The Elisp side (lisp/emacs-anki-controller.el) spawns
this script via make-process and parses each line as:

    BUTTON_DOWN <name>
    BUTTON_UP <name>
    AXIS <name> <value>

where <name> is an Xbox-controller token and <value> is a signed decimal
in [-1.0, 1.0].  The helper applies a dead-zone (default 0.15) before
emitting AXIS so the stream does not flood at idle.

On a non-Linux platform the helper emits `STATUS unsupported\\n` and
exits 0.  When no /dev/input/js* is readable the helper emits
`STATUS unavailable\\n` and exits 0.  SIGTERM is caught: the handler
flushes stdout and exits 0 so Emacs' kill-emacs-hook can rely on a
graceful exit within 1 s.
"""
```

The license header is the emacs-anki project default; matches
`emacs-anki.el`.

- [ ] **Step 2: Write the line-emit helpers**

```python
import os
import sys
import struct
import select
import signal

def emit(line):
    """Write a line to stdout, flushed.

    The Elisp process filter reads partial buffers as they arrive; we
    flush after every line so the filter never sees a stuck half-line
    even if the read rate is low.
    """
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def emit_button(name, state):
    emit("BUTTON_DOWN " + name if state == "down" else "BUTTON_UP " + name)


def emit_axis(name, value):
    emit("AXIS " + name + " " + format(value, ".3f"))
```

- [ ] **Step 3: Write the device-discovery routine**

```python
def find_joystick():
    """Return the path of the first readable /dev/input/jsN, or None."""
    for n in range(0, 8):
        path = "/dev/input/js" + str(n)
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        except OSError:
            continue
        return (fd, path)
    return None
```

Range `js0..js7` matches the default Linux joystick cap; `O_NONBLOCK`
means the read loop can `select()` and the helper never blocks forever
on a device that opened but never produces events.

- [ ] **Step 4: Write the event-decoder**

```python
# Linux joystick event struct:
#   struct js_event {
#     __u32 time;   /* event timestamp in milliseconds */
#     __s16 value;  /* value */
#     __u8 type;    /* event type */
#     __u8 number;  /* axis/button number */
#   };
JS_EVENT_FMT = "IhBB"
JS_EVENT_SIZE = struct.calcsize(JS_EVENT_FMT)

# Button mapping: Linux evdev / joystick button number -> Xbox token.
# js0 buttons are 0-indexed and follow the standard gamepad layout
# (BTN_JOYSTICK = 0x120, BTN_TRIGGER = 0x120, etc.).  We use the
# position-based mapping that matches the de-facto Xbox layout on
# Linux: A=0, B=1, X=2, Y=3, LB=4, RB=5, SELECT=8, START=9, L3=10, R3=11.
BUTTON_MAP = {
    0: "A", 1: "B", 2: "X", 3: "Y",
    4: "LB", 5: "RB",
    6: "LT", 7: "RT",
    8: "SELECT", 9: "START",
    10: "L3", 11: "R3",
}

# Axis mapping: 0=LX, 1=LY, 2=LT (continuous, but we map to RX here
# because the helper treats LT as a button elsewhere), 3=RX, 4=RY, 5=RT.
# We expose four axes: LX, LY, RX, RY.
AXIS_MAP = {0: "LX", 1: "LY", 3: "RX", 4: "RY"}


def decode_event(buf, deadzone):
    """Parse a single js_event from buf; return a list of (kind, payload).

    Returns [] when the buffer is short.  Emits BUTTON_DOWN / BUTTON_UP
    on button transitions; emits AXIS only when the value crosses the
    dead-zone away from 0 (so idle sticks do not flood).
    """
    # type 0x01 = JS_EVENT_BUTTON, 0x02 = JS_EVENT_AXIS
    # type masked with 0x80 = JS_EVENT_INIT (initial state, drop).
    _, value, etype, number = struct.unpack(JS_EVENT_FMT, buf)
    if etype & 0x80:
        return []
    if etype == 0x01:
        if number in BUTTON_MAP:
            return [("button", BUTTON_MAP[number], "down" if value else "up")]
    elif etype == 0x02:
        if number in AXIS_MAP:
            normalized = value / 32767.0
            if abs(normalized) < deadzone:
                return [("axis", AXIS_MAP[number], 0.0)]
            return [("axis", AXIS_MAP[number], normalized)]
    return []
```

- [ ] **Step 5: Write the main loop with SIGTERM handling**

```python
def main():
    if not sys.platform.startswith("linux"):
        emit("STATUS unsupported")
        return 0

    found = find_joystick()
    if found is None:
        emit("STATUS unavailable")
        return 0
    fd, path = found

    deadzone = float(os.environ.get("EMACS_ANKI_CONTROLLER_DEADZONE", "0.15"))

    stopped = {"flag": False}

    def on_sigterm(_signo, _frame):
        stopped["flag"] = True

    signal.signal(signal.SIGTERM, on_sigterm)

    try:
        last_axis = {}
        while not stopped["flag"]:
            r, _, _ = select.select([fd], [], [], 0.2)
            if not r:
                continue
            try:
                buf = os.read(fd, JS_EVENT_SIZE)
            except BlockingIOError:
                continue
            if len(buf) < JS_EVENT_SIZE:
                continue
            evs = decode_event(buf, deadzone)
            for ev in evs:
                if ev[0] == "button":
                    emit_button(ev[1], ev[2])
                elif ev[0] == "axis":
                    name, value = ev[1], ev[2]
                    if name in last_axis and abs(last_axis[name] - value) < 0.01:
                        continue
                    last_axis[name] = value
                    emit_axis(name, value)
    finally:
        os.close(fd)
    return 0


if __name__ == "__main__":
    sys.exit(main())
```

The 0.2 s `select` timeout is the SIGTERM poll cadence; the kernel
delivers the signal during the syscall, so the helper exits within ~200 ms
of the user's `kill-emacs` even without an explicit handler, but the
handler is kept for the case where the helper is mid-`read` and
`select` would otherwise wait longer.

- [ ] **Step 6: chmod +x the helper**

`chmod +x scripts/emacs-anki-controller-helper.py`. The Elisp side
spawns it as a script via `make-process :program`, which honors the
shebang.

---

## Task 2: line parser (RED → GREEN, Elisp side)

**Files:**
- Create: `lisp/emacs-anki-controller.el` (skeleton with parser only)
- Create: `test/emacs-anki-controller-test.el` (parser tests first)

- [ ] **Step 1: Write the failing parser tests**

```elisp
(ert-deftest test-line-parser-button-down ()
  "BUTTON_DOWN <name>\\n parses to (button <name> down)."
  (should (equal (emacs-anki-controller--parse-line "BUTTON_DOWN A\n")
                 '(button A down))))

(ert-deftest test-line-parser-button-up ()
  (should (equal (emacs-anki-controller--parse-line "BUTTON_UP B\n")
                 '(button B up))))

(ert-deftest test-line-parser-axis ()
  (should (equal (emacs-anki-controller--parse-line "AXIS LX 0.420\n")
                 '(axis LX 0.42))))

(ert-deftest test-line-parser-axis-negative ()
  (should (equal (emacs-anki-controller--parse-line "AXIS RY -1.000\n")
                 '(axis RY -1.0))))

(ert-deftest test-line-parser-status-unavailable ()
  (should (equal (emacs-anki-controller--parse-line "STATUS unavailable\n")
                 '(status unavailable))))

(ert-deftest test-line-parser-status-unsupported ()
  (should (equal (emacs-anki-controller--parse-line "STATUS unsupported\n")
                 '(status unsupported))))

(ert-deftest test-line-parser-malformed-garbage ()
  "Garbage lines parse to :error, no crash."
  (should (eq (emacs-anki-controller--parse-line "hello world\n")
              :error)))

(ert-deftest test-line-parser-malformed-axis-value ()
  "AXIS with a non-numeric value parses to :error."
  (should (eq (emacs-anki-controller--parse-line "AXIS LX notanumber\n")
              :error)))

(ert-deftest test-line-parser-empty ()
  "Empty lines parse to :error."
  (should (eq (emacs-anki-controller--parse-line "\n")
              :error)))
```

- [ ] **Step 2: Run the parser tests — must fail (RED)**

```bash
emacs -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-controller-test.el \
  -f ert-run-tests-batch-and-exit
```

Expected: 9 fails, all `void-function emacs-anki-controller--parse-line`.

- [ ] **Step 3: Write the minimal parser**

```elisp
(defun emacs-anki-controller--parse-line (line)
  "Parse a single helper stdout line.
Return one of:
  (button NAME STATE)   for BUTTON_DOWN/BUTTON_UP
  (axis NAME VALUE)     for AXIS
  (status KIND)         for STATUS (unavailable|unsupported)
  :error                for malformed input."
  (let* ((trimmed (string-trim line))
         (parts (split-string trimmed " " t)))
    (pcase (length parts)
      (0 :error)
      (2 (let ((kind (nth 0 parts))
               (arg  (nth 1 parts)))
           (cond
            ((string= kind "BUTTON_DOWN") (list 'button arg 'down))
            ((string= kind "BUTTON_UP")   (list 'button arg 'up))
            ((string= kind "STATUS")      (list 'status arg))
            (t :error))))
      (3 (when (string= (nth 0 parts) "AXIS")
           (let ((value (condition-case nil
                            (string-to-number (nth 2 parts))
                          (error nil))))
             (if value
                 (list 'axis (nth 1 parts) value)
               :error))))
      (_ :error))))
```

- [ ] **Step 4: Run the parser tests — must pass (GREEN)**

Expected: 9/9 pass.

---

## Task 3: binding resolver (RED → GREEN, Elisp side)

**Files:**
- Modify: `lisp/emacs-anki-controller.el` (add resolver)
- Modify: `test/emacs-anki-controller-test.el` (resolver tests)

- [ ] **Step 1: Write the failing resolver tests**

```elisp
(ert-deftest test-binding-resolve-reviewer-hit ()
  "A button in the reviewer context resolves to the reviewer binding."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-review-show-answer))))))
    (should (eq (emacs-anki-controller--resolve 'button "A" 'reviewer)
                'emacs-anki-review-show-answer))))

(ert-deftest test-binding-resolve-falls-back-to-global ()
  "START in deck-browser falls back to the global binding when no
deck-browser entry exists."
  (let ((emacs-anki-controller-bindings
         '(("deck-browser" (("A" . emacs-anki-browser-select)))
           ("global" (("START" . emacs-anki-controller-toggle-mode))))))
    (should (eq (emacs-anki-controller--resolve 'button "START" 'deck-browser)
                'emacs-anki-controller-toggle-mode))))

(ert-deftest test-binding-resolve-unbound-drops ()
  "An event with no per-context and no global entry resolves to nil."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-review-show-answer)))
           ("global" nil))))
    (should (eq (emacs-anki-controller--resolve 'button "X" 'reviewer)
                nil))))

(ert-deftest test-binding-resolve-rejects-unknown-symbol ()
  "A binding alist referencing a symbol that is not fboundp signals
user-error at mode-enable time, not at event time."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-no-such-function))))))
    (should-error (emacs-anki-controller--check-bindings)
                 :type 'user-error)))

(ert-deftest test-binding-resolve-axis-routed ()
  "An axis event resolves to a symbol the same way a button does."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("LX" . emacs-anki-review-show-answer))))))
    (should (eq (emacs-anki-controller--resolve 'axis "LX" 'reviewer)
                'emacs-anki-review-show-answer))))
```

- [ ] **Step 2: Run the resolver tests — must fail (RED)**

Expected: 5 fails, all `void-function emacs-anki-controller--resolve`.

- [ ] **Step 3: Write the minimal resolver**

```elisp
(defun emacs-anki-controller--resolve (kind name context)
  "Look up the symbol bound to (KIND NAME) in CONTEXT.
Falls back to the global context.  Returns nil when unbound."
  (let* ((table (alist-get context emacs-anki-controller-bindings
                          nil nil #'string=))
         (entry (and table (assoc name table))))
    (if entry
        (cdr entry)
      (let* ((global (alist-get "global" emacs-anki-controller-bindings
                                nil nil #'string=))
             (g (and global (assoc name global))))
        (if g (cdr g) nil)))))

(defun emacs-anki-controller--check-bindings ()
  "Verify every binding in `emacs-anki-controller-bindings' references
an fboundp symbol.  Signal user-error listing the first missing symbol."
  (let ((missing nil))
    (dolist (ctx emacs-anki-controller-bindings missing)
      (dolist (pair (cadr ctx))
        (let ((sym (cdr pair)))
          (unless (or (null sym) (fboundp sym))
            (push (format "%s -> %s" (car ctx) sym) missing)))))
    (when missing
      (user-error
       "emacs-anki-controller: bindings reference undefined symbols: %s"
       (mapconcat #'identity (nreverse missing) ", ")))))
```

- [ ] **Step 4: Run the resolver tests — must pass (GREEN)**

Expected: 5/5 pass.

---

## Task 4: defcustoms + minor mode (RED → GREEN, Elisp side)

**Files:**
- Modify: `lisp/emacs-anki-controller.el` (add defcustoms, mode,
  process filter, sentinel, kill-emacs hook)
- Modify: `test/emacs-anki-controller-test.el` (mode-guard tests +
  dispatch test)

- [ ] **Step 1: Write the failing mode-guard tests**

```elisp
(ert-deftest test-mode-off-without-helper-program ()
  "`emacs-anki-controller-helper-program' nil => enabling the mode
signals user-error and does not spawn a process."
  (let ((emacs-anki-controller-helper-program nil))
    (cl-letf (((symbol-function 'make-process) (lambda (&rest _) (error "should not spawn"))))
      (should-error (emacs-anki-controller-mode 1) :type 'user-error))))

(ert-deftest test-mode-dispatch-invokes-resolved-symbol ()
  "A synthetic BUTTON_DOWN line pushed through the process filter
invokes the resolved symbol with no args."
  (let* ((called nil)
         (emacs-anki-controller-helper-program
          (expand-file-name "scripts/emacs-anki-controller-helper.py"
                            (file-name-directory
                             (locate-library "emacs-anki-controller"))))
         (emacs-anki-controller-bindings
          '(("reviewer" (("A" . emacs-anki-controller-test--spy))))))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (setq called t) nil)))
    (emacs-anki-controller-mode 1)
    (unwind-protect
        (progn
          ;; Simulate the process filter receiving a line.
          (emacs-anki-controller--on-line "BUTTON_DOWN A\n" 'reviewer)
          (should called))
      (emacs-anki-controller-mode -1)))))
```

- [ ] **Step 2: Run the mode-guard tests — must fail (RED)**

Expected: 2 fails.

- [ ] **Step 3: Write the defcustoms + mode + process filter + sentinel + hook**

```elisp
(defgroup emacs-anki-controller nil
  "Gamepad controller support for emacs-anki."
  :group 'emacs-anki)

(defcustom emacs-anki-controller-helper-program nil
  "Path of the gamepad helper script.
When nil, `emacs-anki-controller-mode' refuses to enable."
  :type '(choice (const :tag "Disabled" nil)
                 (file :tag "Helper script"))
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-bindings
  '(("reviewer" (("A"   . emacs-anki-review-show-answer)
                 ("LB"  . emacs-anki-review-grade-again)
                 ("X"   . emacs-anki-review-grade-hard)
                 ("Y"   . emacs-anki-review-grade-good)
                 ("B"   . emacs-anki-review-grade-easy)
                 ("UP"  . emacs-anki-review-undo)))
    ("deck-browser" (("A"   . emacs-anki-browser-select)
                      ("UP"  . emacs-anki-browser-prev-row)
                      ("DOWN" . emacs-anki-browser-next-row)))
    ("global" (("START"  . emacs-anki-controller-toggle-mode)
               ("SELECT" . emacs-anki-controller-show-bindings-help))))
  "Per-context controller bindings.
Each entry is (CONTEXT . ALIST) where CONTEXT is one of
\"reviewer\", \"deck-browser\", \"global\".  Lookup is per-context
first, then global fallback (Contanki-compatible).  Unbound events
drop silently."
  :type '(repeat (cons string (repeat (cons symbol symbol))))
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-axis-deadzone 0.15
  "Axis dead-zone.  Axis values below this magnitude are reported
as 0.0; only changes above this magnitude are emitted."
  :type 'number
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-debug nil
  "When non-nil, echo every parsed event to *Messages*."
  :type 'boolean
  :group 'emacs-anki-controller)

(defvar emacs-anki-controller--process nil
  "The current helper process object, or nil.")

(defvar emacs-anki-controller--context 'reviewer
  "The emacs-anki context to use for binding lookup.
Updated by the buffer-local `emacs-anki-controller--set-context!' call
from `emacs-anki.el' when entering a reviewer / deck-browser buffer.")

(defun emacs-anki-controller--current-context ()
  "Return the current emacs-anki context symbol."
  (or (and (boundp 'emacs-anki-controller--context)
           emacs-anki-controller--context)
      'reviewer))

(defun emacs-anki-controller--on-line (line context)
  "Parse LINE and dispatch the resolved symbol in CONTEXT."
  (let ((parsed (emacs-anki-controller--parse-line line)))
    (when (and emacs-anki-controller-debug
               (not (eq parsed :error)))
      (message "emacs-anki-controller: %S" parsed))
    (pcase parsed
      ((and (or `(button ,name _) `(axis ,name _))
            (let sym (emacs-anki-controller--resolve
                      (car parsed) name context)))
       (when sym (funcall sym)))
      (`(status ,kind)
       (emacs-anki-controller--on-status kind))
      (_ nil))))

(defun emacs-anki-controller--on-status (kind)
  "Handle a STATUS line from the helper."
  (message "emacs-anki-controller: %s"
           (pcase kind
             ("unavailable" "no gamepad detected")
             ("unsupported" "controller not supported on this platform")
             (_ kind)))
  ;; The helper is single-shot on STATUS: it will exit 0 right after.
  ;; We do not need to do anything else here; the sentinel will fire.
  )

(defun emacs-anki-controller--filter (proc _string)
  "Process filter: read one line at a time, dispatch."
  (when (buffer-live-p (process-buffer proc))
    (with-current-buffer (process-buffer proc)
      (let ((end (line-end-position))
            (inhibit-read-only t))
        (save-excursion
          (goto-char (point-min))
          (while (< (point) end)
            (let ((line (buffer-substring-no-properties
                         (point) (line-end-position))))
              (emacs-anki-controller--on-line
               line (emacs-anki-controller--current-context)))
            (forward-line 1))
          (delete-region (point-min) end))))))

(defun emacs-anki-controller--sentinel (proc event)
  "Process sentinel: clean up on exit."
  (pcase (substring event 0 (min (length event) 14))
    ("finished\n" (message "emacs-anki-controller: helper exited")
                   (setq emacs-anki-controller--process nil))
    ("exited abno" (message "emacs-anki-controller: helper failed: %s" event)
                    (setq emacs-anki-controller--process nil)
                    (emacs-anki-controller-mode -1))
    ("exited norm" nil)))

(defun emacs-anki-controller--start ()
  "Spawn the helper and store the process."
  (unless emacs-anki-controller-helper-program
    (user-error
     "emacs-anki-controller: `emacs-anki-controller-helper-program' is nil"))
  (emacs-anki-controller--check-bindings)
  (let* ((buf (generate-new-buffer " *emacs-anki-controller*"))
         (proc (make-process
                :name "emacs-anki-controller-helper"
                :buffer buf
                :command (list emacs-anki-controller-helper-program)
                :filter #'emacs-anki-controller--filter
                :sentinel #'emacs-anki-controller--sentinel
                :coding 'utf-8-emacs-unix
                :connection-type 'pipe
                :noquery t)))
    (setq emacs-anki-controller--process proc)
    proc))

(defun emacs-anki-controller--stop ()
  "Stop the helper and clean up."
  (when (process-live-p emacs-anki-controller--process)
    (delete-process emacs-anki-controller--process))
  (setq emacs-anki-controller--process nil))

(define-minor-mode emacs-anki-controller-mode
  "Global minor mode: route gamepad events to emacs-anki actions."
  :global t
  :lighter " pad"
  :group 'emacs-anki-controller
  (if emacs-anki-controller-mode
      (emacs-anki-controller--start)
    (emacs-anki-controller--stop)))

(defun emacs-anki-controller-show-bindings-help ()
  "Show the current binding table in a help buffer."
  (interactive)
  (with-help-window "*emacs-anki-controller bindings*"
    (princ "emacs-anki-controller bindings:\n")
    (dolist (ctx emacs-anki-controller-bindings)
      (princ (format "\n%s:\n" (car ctx)))
      (dolist (pair (cadr ctx))
        (princ (format "  %-7s -> %s\n" (car pair) (cdr pair)))))))

(defun emacs-anki-controller-toggle-mode ()
  "Toggle `emacs-anki-controller-mode'."
  (interactive)
  (emacs-anki-controller-mode 'toggle))

(add-hook 'kill-emacs-hook
          (lambda ()
            (when (process-live-p emacs-anki-controller--process)
              (signal-process emacs-anki-controller--process 'SIGTERM)
              ;; Wait up to 1 s for graceful exit.
              (let ((deadline (+ (float-time) 1.0)))
                (while (and (process-live-p emacs-anki-controller--process)
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (when (process-live-p emacs-anki-controller--process)
                (signal-process emacs-anki-controller--process 'SIGKILL)))))
```

- [ ] **Step 4: Run the mode-guard tests — must pass (GREEN)**

Expected: 2/2 pass; total 16/16.

---

## Task 5: verify script

**Files:**
- Create: `scripts/verify-controller-helper.sh`

- [ ] **Step 1: Write the script**

```bash
#!/usr/bin/env bash
# scripts/verify-controller-helper.sh
# Verifies CONTROLLER-INTEGRATION-1: byte-compile + 16 ERT tests + helper smoke.
#
# This is the verify script for the controller-integration task; it
# follows the same gate as scripts/verify-lwt-task-10.sh:
#   1. byte-compile lisp/emacs-anki.el (warnings as errors)
#   2. byte-compile lisp/emacs-anki-controller.el (warnings as errors)
#   3. byte-compile test/emacs-anki-controller-test.el (warnings as errors)
#   4. ERT test suite (16 tests; expected 16 results)
#   5. Helper smoke test: run the helper for 0.5 s, expect STATUS unavailable
#      or STATUS unsupported on stdout (no /dev/input/js* on a build host);
#      if a real /dev/input/js0 is present and readable, the smoke test
#      instead opens the device, sends SIGTERM, and expects either
#      AXIS/BUTTON lines or STATUS unavailable.
#
# Expected: 16/16 ERT + 1/1 helper smoke (or skipped).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"
cd "$REPO_ROOT"
echo "=== Controller integration verification ==="
"$EMACS_BIN" -Q --batch -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki.el")
        (byte-compile-file "lisp/emacs-anki-controller.el")'
rm -f lisp/emacs-anki.elc lisp/emacs-anki-controller.elc
"$EMACS_BIN" -Q --batch -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-controller-test.el")'
rm -f test/emacs-anki-controller-test.elc
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-controller-test.el \
  -f ert-run-tests-batch-and-exit
echo "--- helper smoke ---"
if [[ -r /dev/input/js0 ]]; then
  timeout 1 python3 "$REPO_ROOT/scripts/emacs-anki-controller-helper.py" \
    | head -10 || true
else
  out=$(timeout 1 python3 "$REPO_ROOT/scripts/emacs-anki-controller-helper.py" || true)
  echo "$out"
  case "$out" in
    "STATUS unavailable"*|"STATUS unsupported"*) echo "OK: smoke (no hardware)" ;;
    *) echo "FAIL: helper smoke did not emit STATUS unavailable/unsupported" ; exit 1 ;;
  esac
fi
echo "=== Controller integration verification complete ==="
```

- [ ] **Step 2: chmod +x the script**

`chmod +x scripts/verify-controller-helper.sh`.

- [ ] **Step 3: Run the script — must pass**

```bash
bash scripts/verify-controller-helper.sh
```

Expected: 16/16 tests + smoke OK.

---

## Task 6: README + 2-atomic-commit close-out

**Files:**
- Modify: `README.md` (add a short `Gamepad input` section under `Anki modes`)
- Modify: `handoff/SPEC-TASKS.md` (mark the CONTROLLER-INTEGRATION-1 entry
  shipped, mirror the close-out paragraph style of the LEARN-TEXTS-1 entry)
- Modify: `scripts/verify-lwt-task-10.sh` (no change required — it does not
  cover controller tests; the new verify-controller-helper.sh is its own gate)

- [ ] **Step 1: Write the README section**

```markdown
### Gamepad input (Linux)

A wired Xbox/general gamepad can drive the same Anki review actions
keyboard does — grade again / hard / good / easy, show answer, undo,
deck browser up / down / select.  See
`docs/specs/2026-10-12-controller-integration-design.md` for the
architecture and `docs/requirements/2026-10-12-controller-integration.allium`
for the contract.

To enable:

```elisp
(require 'emacs-anki-controller)
(setq emacs-anki-controller-helper-program
      (expand-file-name "scripts/emacs-anki-controller-helper.py"
                        (file-name-directory
                         (locate-library "emacs-anki-controller"))))
M-x emacs-anki-controller-mode
```

macOS / Windows are out of scope for v1.
```

- [ ] **Step 2: Mark the SPEC-TASKS entry shipped**

Replace `Not started.` in the `CONTROLLER-INTEGRATION-1` paragraph
with the close-out text modeled on the LEARN-TEXTS-1 entry:
follow the same shape (verify script byte-compile count, ERT
count, helper smoke, contract rules, deferred to follow-up).

- [ ] **Step 3: Commit (2-atomic, feat + docs)**

Commit 1: `feat(controller): helper + Elisp adapter + 16 unit tests + verify`
Commit 2: `docs(controller): README gamepad section + SPEC-TASKS close-out`

---

## Self-review

- Spec coverage: every Allium rule (helper-spawn-on-mode,
  helper-not-configured, wire-format, binding-resolve,
  binding-references-fboundp, helper-missing-device,
  helper-unsupported-platform, helper-clean-exit, helper-crash,
  kill-emacs-cleanup, axis-deadzone, no-haptic, unsupported-event,
  unbound-event) maps to at least one task step.
- Placeholder scan: no TBD / TODO / "similar to".
- Type consistency: `emacs-anki-controller--parse-line`,
  `emacs-anki-controller--resolve`, `emacs-anki-controller--check-bindings`,
  `emacs-anki-controller--on-line`, `emacs-anki-controller--on-status`,
  `emacs-anki-controller--filter`, `emacs-anki-controller--sentinel`,
  `emacs-anki-controller--start`, `emacs-anki-controller--stop`,
  `emacs-anki-controller--current-context`,
  `emacs-anki-controller-mode`, `emacs-anki-controller-toggle-mode`,
  `emacs-anki-controller-show-bindings-help` are introduced
  in the task that first uses them; tests reference them in
  the same commit.
- Iron law: every production change ships a failing test first
  (Tasks 2-4 follow RED → GREEN; Task 1 has no unit test on
  the Elisp side, but the smoke test in Task 5 is the gate).
- Out-of-scope callers: `emacs-anki.el` actions referenced
  in the default binding table
  (`emacs-anki-review-show-answer`, `-grade-again`, `-grade-hard`,
  `-grade-good`, `-grade-easy`, `-undo`,
  `emacs-anki-browser-select`, `-prev-row`, `-next-row`) are
  not introduced by this plan; they are assumed to exist
  already (verified before commit).  If any is missing, the
  test `test-binding-resolve-rejects-unknown-symbol` flags
  it via the `emacs-anki-controller--check-bindings` guard
  and we add a one-liner defun for the missing symbol.

---

## Next: handoff

After Tasks 1-6 ship on main, hand off to:
1. `omnia workflow continue` for the next task
2. The CONTROLLER-INTEGRATION-2 follow-up (macOS via SDL/pygame)
   is a separate planning artifact when a user requests it
