#!/usr/bin/env bash
# scripts/verify-lwt-task-3.sh
# Verifies LWT Task 3 (pluggable dispatch) GREEN step:
#   1. byte-compile clean for lisp/emacs-anki-lwt-dict.el
#   2. ERT test suite — all 11 tests pass
#      (4 Task 1 TSV + 5 Task 2 EDICT + 2 Task 3 dispatch)
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-3.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 3 verification ==="
echo "REPO_ROOT : $REPO_ROOT"
echo "EMACS_BIN : $EMACS_BIN"
echo

echo "--- 1. byte-compile (warnings as errors) ---"
rm -f lisp/emacs-anki-lwt-dict.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(let ((byte-compile-warnings t)
                (byte-compile-error-on-warn t))
            (byte-compile-file "lisp/emacs-anki-lwt-dict.el"))'
rm -f lisp/emacs-anki-lwt-dict.elc
echo "OK: byte-compile clean"
echo

echo "--- 2. ERT test suite (11 tests, expect 11/11 pass) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -l ert \
  -l test/emacs-anki-lwt-dict-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 3 verification complete ==="
