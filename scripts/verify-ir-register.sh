#!/usr/bin/env bash
# scripts/verify-ir-register.sh
# Verifies LEARN-TEXTS-1B + LEARN-TEXTS-1C: IR priority-queue insert
# + IR dashboard surfaces the register queue.
#
# Gate:
#   1. byte-compile clean for lisp/emacs-anki-ir-register.el
#      (warnings as errors) -- the new sibling module.
#   2. byte-compile clean for test/emacs-anki-ir-register-test.el
#   3. ERT register test suite: 8 tests (LEARN-TEXTS-1B).
#   4. ERT dashboard test suite: 12 tests (LEARN-TEXTS-1C; 5
#      existing -- build-tree, filter-outstanding,
#      filter-pending, pp-article, pp-extract -- plus 7 new
#      covering the Allium register-stats rules through --refresh).
#   5. ERT IR test suite: 18 tests (regression -- the wired-up
#      `emacs-anki-ir.el' now requires the register module and
#      the v1 stub is gone).
#   6. ERT LWT test suite: 22 tests (regression -- LWT calls
#      `emacs-anki-ir-register-term' at lisp/emacs-anki-lwt.el:477;
#      the symbol now resolves through the new module).
#   7. ERT LWT dict + e2e suites (regression).
#
# Note: lisp/emacs-anki-ir.el carries pre-existing byte-compile
# warnings (docstring width, free variable
# `emacs-anki-ir-reading-mode', obsolete `org-show-subtree'
# calls).  Those are out of scope for LEARN-TEXTS-1B / -1C.
# The wire-up is verified by (5) above, not by a clean
# byte-compile-error-on-warn pass on that file.  Likewise
# lisp/emacs-anki-ir-dashboard.el carries pre-existing
# byte-compile issues (org-show-subtree obsolete at line 593,
# split-window-left undeclared at line 602, docstring over 80
# chars at line 831) that are out of scope for LEARN-TEXTS-1C;
# only the dashboard TEST file is added to the ERT gate here.
#
# Expected: 8/8 register + 12/12 dashboard (5 existing + 7 new) +
# 18/18 IR + 22/22 LWT + 11/11 LWT dict + 1/1 LWT e2e = 72/72.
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

echo "--- ERT: dashboard test suite (9 expected: 5 existing + 4 new) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-dashboard-test.el \
  -f ert-run-tests-batch-and-exit

echo "--- ERT: IR test suite (18 expected, regression) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-ir-test.el \
  -f ert-run-tests-batch-and-exit

echo "--- ERT: LWT test suite (22 expected, regression) ---"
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
