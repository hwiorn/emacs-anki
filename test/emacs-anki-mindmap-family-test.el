;; test/emacs-anki-mindmap-family-test.el
;;; emacs-anki-mindmap-family-test.el --- Family require chain test -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Verifies that requiring the family entry point `emacs-anki' pulls
;; in `emacs-anki-mindmap' (MINDMAP-1 refactor).

;;; Code:

(require 'ert)

(ert-deftest emacs-anki-mindmap-test-family-require-loads-module ()
  "Requiring `emacs-anki' exposes the mindmap public surface.
Allium: cross-cutting, family-require chain."
  (require 'emacs-anki)
  (should (fboundp 'emacs-anki-mindmap-build-tree))
  (should (fboundp 'emacs-anki-mindmap-render-dot))
  (should (fboundp 'emacs-anki-mindmap-render))
  (should (fboundp 'emacs-anki-mindmap-open)))

(provide 'emacs-anki-mindmap-family-test)
;;; emacs-anki-mindmap-family-test.el ends here
