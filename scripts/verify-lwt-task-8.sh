#!/usr/bin/env bash
# scripts/verify-lwt-task-8.sh
# Verifies LWT Task 8 (reader: region and minibuffer entry points)
# RED -> GREEN step:
#   1. byte-compile clean for lisp/emacs-anki-backend.el
#      (no edits in Task 8, but the new region/minibuffer
#       entry points live in the same module as the push path,
#       so the test stubs resolve)
#   2. byte-compile clean for lisp/emacs-anki-ir.el
#   3. byte-compile clean for lisp/emacs-anki-lwt-dict.el
#   4. byte-compile clean for lisp/emacs-anki-lwt.el
#      (adds emacs-anki-lwt-lookup-region,
#       emacs-anki-lwt-lookup-minibuffer, the
#       emacs-anki-lwt-lookup--context-hint buffer-local,
#       and the `Context hint: REGION' renderer line)
#   5. byte-compile clean for test/emacs-anki-lwt-dict-test.el
#   6. byte-compile clean for test/emacs-anki-lwt-test.el
#      (adds declare-function lines for the new entry points
#       and extends the cat fixture with `machine' and
#       `Schadenfreude' so the new tests have surfaces to
#       look up; the installer replaces the hash, so this
#       one call carries every entry the suite needs)
#   7. ERT test suite:
#      - dict: 11 tests
#      - lwt:  16 tests (4 reader + 5 push + 4 status-update
#             + 3 region/minibuffer/context-hint)
#
# RED step (before the GREEN region/minibuffer/context-hint
# code is added to lisp/emacs-anki-lwt.el):
#   - lwt tests 14-16 fail (the new entry points are
#     undefined, so the calls signal `void-function')
#   Expected result: 11/11 dict pass, 13/16 lwt pass.
#
# GREEN step (after lisp/emacs-anki-lwt.el gains the
# region/minibuffer/context-hint code):
#   Expected result: 11/11 dict pass, 16/16 lwt pass.
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-8.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 8 verification ==="
echo "REPO_ROOT : $REPO_ROOT"
echo "EMACS_BIN : $EMACS_BIN"
echo

echo "--- 1. byte-compile lisp/emacs-anki-backend.el (warnings as errors) ---"
rm -f lisp/emacs-anki-backend.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-backend.el")'
rm -f lisp/emacs-anki-backend.elc
echo "OK: emacs-anki-backend.el byte-compile clean"
echo

echo "--- 2. byte-compile lisp/emacs-anki-ir.el (warnings as errors) ---"
rm -f lisp/emacs-anki-ir.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-ir.el")'
rm -f lisp/emacs-anki-ir.elc
echo "OK: emacs-anki-ir.el byte-compile clean"
echo

echo "--- 3. byte-compile lisp/emacs-anki-lwt-dict.el (warnings as errors) ---"
rm -f lisp/emacs-anki-lwt-dict.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-lwt-dict.el")'
rm -f lisp/emacs-anki-lwt-dict.elc
echo "OK: emacs-anki-lwt-dict.el byte-compile clean"
echo

echo "--- 4. byte-compile lisp/emacs-anki-lwt.el (warnings as errors) ---"
rm -f lisp/emacs-anki-lwt.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-lwt.el")'
rm -f lisp/emacs-anki-lwt.elc
echo "OK: emacs-anki-lwt.el byte-compile clean"
echo

echo "--- 5. byte-compile test/emacs-anki-lwt-dict-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-dict-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-dict-test.el")'
rm -f test/emacs-anki-lwt-dict-test.elc
echo "OK: emacs-anki-lwt-dict-test.el byte-compile clean"
echo

echo "--- 6. byte-compile test/emacs-anki-lwt-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-test.el")'
rm -f test/emacs-anki-lwt-test.elc
echo "OK: emacs-anki-lwt-test.el byte-compile clean"
echo

echo "--- 7. ERT test suite (dict 11, lwt 16; expect 11+16=27/27 in GREEN) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -l ert \
  -l test/emacs-anki-lwt-dict-test.el \
  -l test/emacs-anki-lwt-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 8 verification complete ==="
