#!/usr/bin/env bash
# scripts/verify-lwt-task-9.sh
# Verifies LWT Task 9 (minor mode and session id)
# RED -> GREEN step:
#   1. byte-compile clean for lisp/emacs-anki-backend.el
#   2. byte-compile clean for lisp/emacs-anki-ir.el
#   3. byte-compile clean for lisp/emacs-anki-lwt-dict.el
#   4. byte-compile clean for lisp/emacs-anki-lwt.el
#      (adds emacs-anki-lwt-mode-map,
#       emacs-anki-lwt-mode via define-minor-mode, and
#       emacs-anki-lwt-session-id)
#   5. byte-compile clean for test/emacs-anki-lwt-dict-test.el
#   6. byte-compile clean for test/emacs-anki-lwt-test.el
#      (adds 2 declare-function lines for the new defuns
#       and 4 new ert-deftest tests)
#   7. ERT test suite:
#      - dict: 11 tests
#      - lwt:  20 tests (4 reader + 5 push + 4 status-update
#             + 3 region/minibuffer/context-hint
#             + 4 minor-mode + session-id)
#
# RED step (before the GREEN minor-mode + session-id
# code is added to lisp/emacs-anki-lwt.el):
#   - lwt tests 17-20 fail (the new entry points and
#     session-id are undefined, so the calls signal
#     `void-function')
#   Expected result: 11/11 dict pass, 16/20 lwt pass.
#
# GREEN step (after lisp/emacs-anki-lwt.el gains the
# minor-mode + session-id code):
#   Expected result: 11/11 dict pass, 20/20 lwt pass.
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-9.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 9 verification ==="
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

echo "--- 7. ERT test suite (dict 11, lwt 20; expect 11+20=31/31 in GREEN) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -l ert \
  -l test/emacs-anki-lwt-dict-test.el \
  -l test/emacs-anki-lwt-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 9 verification complete ==="
