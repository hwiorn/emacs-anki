#!/usr/bin/env bash
# scripts/verify-lwt-task-10.sh
# Verifies LWT Task 10 (docs, SPEC-TASKS close-out, end-to-end smoke)
#
# This task is mostly docs + test infrastructure; the
# 2-atomic-commit pattern (feat + docs) does not apply, so
# the gate is:
#   1. byte-compile clean for lisp/emacs-anki-backend.el
#   2. byte-compile clean for lisp/emacs-anki-ir.el
#   3. byte-compile clean for lisp/emacs-anki-lwt-dict.el
#   4. byte-compile clean for lisp/emacs-anki-elisp.el
#      (the e2e test requires the pure-Elisp backend, so this
#       is the new compile gate Task 10 adds)
#   5. byte-compile clean for lisp/emacs-anki-lwt.el
#   6. byte-compile clean for test/emacs-anki-lwt-dict-test.el
#   7. byte-compile clean for test/emacs-anki-lwt-test.el
#   8. byte-compile clean for test/emacs-anki-lwt-e2e-test.el
#      (the new e2e smoke; skipped by default, opt-in via
#       EMACS_ANKI_REQUIRE_INTEROP=1 against a real Anki
#       collection -- same gate as the existing
#       emacs-anki-elisp-interop-test)
#   9. ERT test suite:
#      - dict: 11 tests
#      - lwt:  21 tests (the previous v1 close-out shipped 20;
#             the LWT-Term Recognition + Recall follow-up
#             added `test-push-term-registers-notetype-with-two-cards'
#             to assert both card templates are declared in
#             `note_type_ensure')
#      - e2e:  1 test (the e2e test auto-runs whenever the
#             bundled Anki is on disk; in the current env the
#             bundled Anki is present at refs/anki-linux/ so
#             the test runs live. Without the bundle the test
#             is skipped via `skip-unless')
#      - elisp backend: 72 tests (the pure-Elisp backend
#             gained `note_tags_add' / `note_tags_remove' as
#             part of the LWT contract; the new round-trip
#             test sits alongside the existing 71)
#
# Expected result: 11/11 dict + 21/21 lwt + 72/72 elisp = 104
# pass, plus 1 e2e test (passes when refs/anki-linux/ is
# present, otherwise skipped) = 105 results. EMACS_ANKI_REQUIRE_INTEROP=1
# forces the interop branch and turns a missing-bundle skip
# into a hard failure.
#
# Run from the repo root:
#   bash scripts/verify-lwt-task-10.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"

cd "$REPO_ROOT"

echo "=== LWT Task 10 verification ==="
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

echo "--- 4. byte-compile lisp/emacs-anki-elisp.el (warnings as errors) ---"
rm -f lisp/emacs-anki-elisp.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-elisp.el")'
rm -f lisp/emacs-anki-elisp.elc
echo "OK: emacs-anki-elisp.el byte-compile clean"
echo

echo "--- 5. byte-compile lisp/emacs-anki-lwt.el (warnings as errors) ---"
rm -f lisp/emacs-anki-lwt.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "lisp/emacs-anki-lwt.el")'
rm -f lisp/emacs-anki-lwt.elc
echo "OK: emacs-anki-lwt.el byte-compile clean"
echo

echo "--- 6. byte-compile test/emacs-anki-lwt-dict-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-dict-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-dict-test.el")'
rm -f test/emacs-anki-lwt-dict-test.elc
echo "OK: emacs-anki-lwt-dict-test.el byte-compile clean"
echo

echo "--- 7. byte-compile test/emacs-anki-lwt-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-test.el")'
rm -f test/emacs-anki-lwt-test.elc
echo "OK: emacs-anki-lwt-test.el byte-compile clean"
echo

echo "--- 8. byte-compile test/emacs-anki-lwt-e2e-test.el (warnings as errors) ---"
rm -f test/emacs-anki-lwt-e2e-test.elc
"$EMACS_BIN" -Q --batch \
  -L lisp -L test \
  --eval '(setq byte-compile-warnings t
                byte-compile-error-on-warn t)
        (byte-compile-file "test/emacs-anki-lwt-e2e-test.el")'
rm -f test/emacs-anki-lwt-e2e-test.elc
echo "OK: emacs-anki-lwt-e2e-test.el byte-compile clean"
echo

echo "--- 9. ERT test suite (dict 11, lwt 20, e2e 1, elisp 72; expect 11+20+72+1=104 results) ---"
"$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
  -l test/emacs-anki-elisp-test.el \
  -l test/emacs-anki-lwt-dict-test.el \
  -l test/emacs-anki-lwt-test.el \
  -l test/emacs-anki-lwt-e2e-test.el \
  -f ert-run-tests-batch-and-exit
echo

echo "=== Task 10 verification complete ==="
