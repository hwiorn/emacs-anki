#!/usr/bin/env bash
# scripts/verify-mindmap.sh
# Verifies MINDMAP-1: Org-native mindmap view over the collection.
#
# Gate:
#   1. byte-compile clean for lisp/emacs-anki-mindmap.el
#      (warnings as errors) -- the new sibling module.
#   2. byte-compile clean for test/emacs-anki-mindmap-test.el
#   3. byte-compile clean for test/emacs-anki-mindmap-family-test.el
#   4. byte-compile clean for test/emacs-anki-mindmap-delegation-test.el
#   5. byte-compile clean for test/emacs-anki-mindmap-e2e-test.el
#   6. ERT mindmap test suite (18 expected).
#   7. ERT mindmap family test suite (1 expected).
#   8. ERT mindmap delegation test suite (1 expected).
#   9. ERT mindmap e2e test suite (2 expected; builds a real collection
#      with refs/anki-linux, skipped when the bundled Anki is absent
#      unless EMACS_ANKI_REQUIRE_INTEROP is set).
#  10. ERT IR test suite (18 expected, regression -- the family
#      require chain is the load-bearing surface).
#  11. ERT LWT test suite (23 expected, regression).
#  12. ERT LWT dict test suite (14 expected, regression).
#  13. ERT LWT e2e test suite (2 expected, regression; same gate as 9).
#  14. ERT LWT load test suite (2 expected, regression; fresh Emacs).
#
# Expected: 18 + 1 + 1 + 2 + 18 + 23 + 14 + 2 + 2 = 81/81 GREEN, exit 0.
#
# Run from the repo root:
#   bash scripts/verify-mindmap.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EMACS_BIN="${EMACS_BIN:-emacs}"
cd "$REPO_ROOT"

echo "=== Mindmap (MINDMAP-1) verification ==="

for f in lisp/emacs-anki-mindmap.el \
         test/emacs-anki-mindmap-test.el \
         test/emacs-anki-mindmap-family-test.el \
         test/emacs-anki-mindmap-delegation-test.el \
         test/emacs-anki-mindmap-e2e-test.el; do
  echo "--- byte-compile: $f (warnings as errors) ---"
  "$EMACS_BIN" -Q --batch \
    --eval '(setq byte-compile-warnings t
                  byte-compile-error-on-warn t)' \
    -L lisp -L test -L lisp/vendor \
    -f batch-byte-compile "$f"
  rm -f "${f}c"
done

for f in test/emacs-anki-mindmap-test.el \
         test/emacs-anki-mindmap-family-test.el \
         test/emacs-anki-mindmap-delegation-test.el \
         test/emacs-anki-mindmap-e2e-test.el \
         test/emacs-anki-ir-test.el \
         test/emacs-anki-lwt-test.el \
         test/emacs-anki-lwt-dict-test.el \
         test/emacs-anki-lwt-e2e-test.el \
         test/emacs-anki-lwt-load-test.el; do
  echo "--- ERT: $f ---"
  "$EMACS_BIN" -Q --batch -L lisp -L test -L lisp/vendor -l ert \
    -l "$f" -f ert-run-tests-batch-and-exit
done

echo "=== Mindmap (MINDMAP-1) verification complete ==="
