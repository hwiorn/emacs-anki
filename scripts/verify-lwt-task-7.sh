#!/usr/bin/env bash
# scripts/verify-lwt-task-7.sh
# Verifies LWT Task 7 (status sync: field + tag in one call)
# RED -> GREEN step:
#   1. byte-compile clean for lisp/emacs-anki-backend.el
#      (no edits in Task 7, but the status update path now
#       calls emacs-anki--rpc directly with notes_info /
#       note_update / note_tags_add / note_tags_remove, so
#       the test stubs resolve)
#   2. byte-compile clean for lisp/emacs-anki-ir.el
#   3. byte-compile clean for lisp/emacs-anki-lwt-dict.el
#   4. byte-compile clean for lisp/emacs-anki-lwt.el
#   5. byte-compile clean for test/emacs-anki-lwt-dict-test.el
#   6. byte-compile clean for test/emacs-anki-lwt-test.el
#   7. ERT test suite:
#      - dict: 11 tests
#      - lwt:  13 tests (4 reader + 5 push + 4 status-update)
#
# RED step (before the GREEN status-update impl replaces the
# stub in lisp/emacs-anki-lwt.el):
#   - lwt status-update tests 10-13 fail (the stub body
#     issues no RPCs, so info-call is nil and the
#     out-of-range test never signals an error)
#   Expected result: 11/11 dict pass, 9/13 lwt pass.
#
# GREEN step (after the real impl is in lisp/emacs-anki-lwt.el):
#   Expected result: 11/11 dict pass, 13/13 lwt pass.
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-7.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 7 verification ==="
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

echo "--- 7. ERT test suite (dict 11, lwt 13; expect 11+13=24/24 in GREEN) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -l ert \
  -l test/emacs-anki-lwt-dict-test.el \
  -l test/emacs-anki-lwt-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 7 verification complete ==="
