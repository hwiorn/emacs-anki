;; test/emacs-anki-mindmap-delegation-test.el
;;; emacs-anki-mindmap-delegation-test.el --- Delegation test -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; MINDMAP-1 Task 3 delegation test.  Verifies that the public surface
;; exposed through the family require chain matches the contract
;; recorded in the Allium file (build-tree, render-dot, render, open,
;; and the deck-filter defcustom).

;;; Code:

(require 'ert)
(require 'emacs-anki)

(ert-deftest emacs-anki-mindmap-test-family-delegation ()
  "Public surface bound through the family require chain matches Allium.
Allium: entity rules on-call, on-customize for deck-filter."
  (should (fboundp 'emacs-anki-mindmap-build-tree))
  (should (fboundp 'emacs-anki-mindmap-render-dot))
  (should (fboundp 'emacs-anki-mindmap-render))
  (should (fboundp 'emacs-anki-mindmap-open))
  (should (custom-variable-p 'emacs-anki-mindmap-deck-filter))
  (should (custom-variable-p 'emacs-anki-mindmap-title-max))
  (should (custom-variable-p 'emacs-anki-mindmap-card-limit)))

(provide 'emacs-anki-mindmap-delegation-test)
;;; emacs-anki-mindmap-delegation-test.el ends here
