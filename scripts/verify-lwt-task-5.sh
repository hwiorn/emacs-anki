#!/usr/bin/env bash
# scripts/verify-lwt-task-5.sh
# Verifies LWT Task 5 (reader: *LWT-Lookup* buffer and lookup-at-point)
# RED -> GREEN step:
#   1. byte-compile clean for lisp/emacs-anki-lwt-dict.el
#      (now returns a list of entries; load loop appends; the
#      test-only fixture installer is added)
#   2. byte-compile clean for lisp/emacs-anki-lwt.el
#   3. byte-compile clean for test/emacs-anki-lwt-dict-test.el
#      (lookup-shape assertions updated to use car on a list)
#   4. byte-compile clean for test/emacs-anki-lwt-test.el
#      (declare-function in the test file silences the
#       missing-symbol warning for emacs-anki-lwt-dict-lookup
#       while the reader is still under test)
#   5. ERT test suite:
#      - dict: 11 tests (2 of which were updated for the
#        list-of-entries shape (lookup-by-surface-form and
#        edict-kanji-kana), plus 1 updated dispatch test)
#      - lwt:  4 RED tests in the Task 5 reader
#
# RED step (before the GREEN lisp/emacs-anki-lwt.el is added):
#   - lwt tests 1-4 fail (no *LWT-Lookup* buffer created)
#   Expected result: 11/11 dict pass, 0/4 lwt pass.
#
# GREEN step (after lisp/emacs-anki-lwt.el is added):
#   Expected result: 11/11 dict pass, 4/4 lwt pass.
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-5.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 5 verification ==="
echo "REPO_ROOT : $REPO_ROOT"
echo "EMACS_BIN : $EMACS_BIN"
echo

echo "--- 1. byte-compile lisp/emacs-anki-lwt-dict.el (warnings as errors) ---"
rm -f lisp/emacs-anki-lwt-dict.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-lwt-dict.el")'
rm -f lisp/emacs-anki-lwt-dict.elc
echo "OK: emacs-anki-lwt-dict.el byte-compile clean"
echo

echo "--- 2. byte-compile lisp/emacs-anki-lwt.el (warnings as errors) ---"
rm -f lisp/emacs-anki-lwt.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-lwt.el")'
rm -f lisp/emacs-anki-lwt.elc
echo "OK: emacs-anki-lwt.el byte-compile clean"
echo

echo "--- 3. byte-compile test/emacs-anki-lwt-dict-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-dict-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-dict-test.el")'
rm -f test/emacs-anki-lwt-dict-test.elc
echo "OK: emacs-anki-lwt-dict-test.el byte-compile clean"
echo

echo "--- 4. byte-compile test/emacs-anki-lwt-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-test.el")'
rm -f test/emacs-anki-lwt-test.elc
echo "OK: emacs-anki-lwt-test.el byte-compile clean"
echo

echo "--- 5. ERT test suite (dict 11 tests, lwt 4 tests; expect 11+4=15/15 in GREEN) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -l ert \
  -l test/emacs-anki-lwt-dict-test.el \
  -l test/emacs-anki-lwt-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 5 verification complete ==="
