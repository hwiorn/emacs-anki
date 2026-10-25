#!/usr/bin/env bash
# scripts/verify-controller-helper.sh
# Verifies CONTROLLER-INTEGRATION-1: byte-compile + 46 ERT tests + 19 helper
# unit tests + helper smoke.
#
# Gate:
#   1. byte-compile clean for lisp/emacs-anki.el (warnings as errors)
#   2. byte-compile clean for lisp/emacs-anki-controller.el
#   3. byte-compile clean for test/emacs-anki-controller-test.el
#   4. ERT test suite: 46 tests (parser, resolver, mode, shipped defaults,
#      filter buffering, sentinel lifecycle, status messages, context
#      tracking and dispatch environment)
#   5. Helper unit tests: 19 tests (D-pad hat decoding, run loop output)
#   6. Helper smoke test: run scripts/emacs-anki-controller-helper.py
#      for 0.5 s and expect `STATUS unavailable` (no /dev/input/js*
#      on a build host) or `STATUS unsupported` (non-Linux).  The
#      smoke is skipped in environments where neither STATUS line
#      can be observed (e.g. no python3 on PATH) -- the Elisp
#      tests are the durable gate; the smoke is the platform-shape
#      check.
#
# Expected: 46/46 ERT + 19/19 helper unit tests + 1/1 helper smoke (or skipped).
#
# Run from the repo root:
#   bash scripts/verify-controller-helper.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"
cd "$REPO_ROOT"

echo "=== Controller integration verification ==="

echo "--- byte-compile ---"
"$EMACS_BIN" -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile lisp/emacs-anki.el lisp/emacs-anki-controller.el
rm -f lisp/emacs-anki.elc lisp/emacs-anki-controller.elc

"$EMACS_BIN" -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile test/emacs-anki-controller-test.el
rm -f test/emacs-anki-controller-test.elc

echo "--- ERT test suite (46 expected) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-controller-test.el \
  -f ert-run-tests-batch-and-exit

echo "--- helper unit tests (19 expected) ---"
if command -v python3 >/dev/null 2>&1; then
  python3 -m unittest test.test_controller_helper
else
  echo "SKIP: python3 not on PATH"
fi

echo "--- helper smoke ---"
if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: python3 not on PATH"
elif [[ -r /dev/input/js0 ]]; then
  echo "INFO: /dev/input/js0 readable; hardware smoke would emit real"
  echo "      events, but on a CI host we still expect STATUS lines"
  echo "      because the helper exits after the first STATUS.  The"
  echo "      Elisp tests are the gate; the smoke is best-effort."
  out=$(timeout 1 python3 "$REPO_ROOT/scripts/emacs-anki-controller-helper.py" || true)
  echo "$out"
  case "$out" in
    "STATUS unavailable"*|"STATUS unsupported"*) echo "OK: smoke (real device path)" ;;
    "BUTTON_DOWN"*|"BUTTON_UP"*|"AXIS"*) echo "OK: smoke (real events seen)" ;;
    *) echo "FAIL: helper smoke did not emit expected lines" ; exit 1 ;;
  esac
else
  out=$(timeout 1 python3 "$REPO_ROOT/scripts/emacs-anki-controller-helper.py" || true)
  echo "$out"
  case "$out" in
    "STATUS unavailable"*|"STATUS unsupported"*) echo "OK: smoke (no hardware)" ;;
    *) echo "FAIL: helper smoke did not emit STATUS unavailable/unsupported" ; exit 1 ;;
  esac
fi

echo "=== Controller integration verification complete ==="
