#!/usr/bin/env bash
# scripts/verify-lwt-task-4.sh
# Verifies LWT Task 4 (IR hook stub) RED -> GREEN step:
#   1. byte-compile clean for lisp/emacs-anki-ir.el
#   2. byte-compile clean for test/emacs-anki-ir-test.el
#      (declare-function in the test file silences the missing-symbol
#       warning while the stub is still RED)
#   3. ERT test suite — 19 tests, 2 of which are new for Task 4
#      (17 prior IR tests + 2 register-term stub tests)
#
# RED step (before the GREEN defun is added to emacs-anki-ir.el):
#   - test 18 fails: register-term-is-defined (fboundp is nil)
#   - test 19 fails: register-term-is-a-no-op (void-function signaled)
#   Expected result: 17/19 pass, 2/19 fail.
#
# GREEN step (after the stub is added):
#   Expected result: 19/19 pass.
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-4.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 4 verification ==="
echo "REPO_ROOT : $REPO_ROOT"
echo "EMACS_BIN : $EMACS_BIN"
echo

echo "--- 1. byte-compile lisp/emacs-anki-ir.el (warnings as errors) ---"
rm -f lisp/emacs-anki-ir.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-ir.el")'
rm -f lisp/emacs-anki-ir.elc
echo "OK: emacs-anki-ir.el byte-compile clean"
echo

echo "--- 2. byte-compile test/emacs-anki-ir-test.el (warnings as errors) ---"
rm -f test/emacs-anki-ir-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-ir-test.el")'
rm -f test/emacs-anki-ir-test.elc
echo "OK: emacs-anki-ir-test.el byte-compile clean"
echo

echo "--- 3. ERT test suite (19 tests, expect 17/19 pass in RED, 19/19 in GREEN) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -l ert \
  -l test/emacs-anki-ir-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 4 verification complete ==="
