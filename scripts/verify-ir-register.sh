#!/usr/bin/env bash
# scripts/verify-ir-register.sh
# Verifies LEARN-TEXTS-1B: IR priority-queue insert.
#
# Gate:
#   1. byte-compile clean for lisp/emacs-anki-ir-register.el
#      (warnings as errors) -- the new sibling module.
#   2. byte-compile clean for test/emacs-anki-ir-register-test.el
#   3. ERT register test suite: 8 tests (the new file).
#   4. ERT IR test suite: 18 tests (regression -- the wired-up
#      `emacs-anki-ir.el' now requires the register module and
#      the v1 stub is gone).
#   5. ERT LWT test suite: 23 tests (regression -- LWT calls
#      `emacs-anki-ir-register-term' from `emacs-anki-lwt--do-push';
#      the symbol now resolves through the new module).
#   6. ERT LWT dict + e2e suites (regression).
#
# Note: lisp/emacs-anki-ir.el carries pre-existing byte-compile
# warnings (docstring width, free variable
# `emacs-anki-ir-reading-mode', obsolete `org-show-subtree'
# calls).  Those are out of scope for LEARN-TEXTS-1B.  The
# wire-up is verified by (4) above, not by a clean
# byte-compile-error-on-warn pass on that file.
#
# Expected: 8/8 register + 18/18 IR + 23/23 LWT + 14/14 LWT
# dict + 2/2 LWT e2e = 65/65.
#
# Run from the repo root:
#   bash scripts/verify-ir-register.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"
cd "$REPO_ROOT"

echo "=== IR register (LEARN-TEXTS-1B) verification ==="

echo "--- byte-compile: register module (warnings as errors) ---"
"$EMACS_BIN" -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile lisp/emacs-anki-ir-register.el
rm -f lisp/emacs-anki-ir-register.elc

echo "--- byte-compile: register test file (warnings as errors) ---"
"$EMACS_BIN" -Q --batch \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)' \
  -L lisp -L test -L lisp/vendor \
  -f batch-byte-compile test/emacs-anki-ir-register-test.el
rm -f test/emacs-anki-ir-register-test.elc

echo "--- ERT: register test suite (8 expected) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-register-test.el \
  -f ert-run-tests-batch-and-exit

echo "--- ERT: IR test suite (18 expected, regression) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-test.el \
  -f ert-run-tests-batch-and-exit

echo "--- ERT: LWT test suite (23 expected, regression) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-lwt-test.el \
  -f ert-run-tests-batch-and-exit

echo "--- ERT: LWT dict + e2e suites (regression) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-lwt-dict-test.el \
  -f ert-run-tests-batch-and-exit
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-lwt-e2e-test.el \
  -f ert-run-tests-batch-and-exit

echo "=== IR register (LEARN-TEXTS-1B) verification complete ==="
