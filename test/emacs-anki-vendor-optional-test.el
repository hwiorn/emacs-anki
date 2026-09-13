;;; emacs-anki-vendor-optional-test.el --- Optional vendor dependency tests -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; emacs-anki ships optional vendored packages under lisp/vendor.  Those
;; packages may declare dependencies (for example `compat') that are absent in
;; a vanilla `emacs -Q' session, which is the session scripts/run_vanilla.sh
;; creates.  Loading emacs-anki must still succeed there, and the helpers that
;; have vendored fast paths must fall back to their built-in implementations.

;;; Code:

(require 'ert)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)

(ert-deftest emacs-anki-vendor-optional-test-loads-without-vendor-deps ()
  "emacs-anki loads even when a vendored optional package cannot load."
  (should (featurep 'emacs-anki)))

(ert-deftest emacs-anki-vendor-optional-test-line-count-falls-back ()
  "Line counting works whether or not the vendored enlight package loaded."
  (should (equal (emacs-anki--string-line-count "a\nb\nc") 3))
  (should (equal (emacs-anki--string-line-count "") 0)))

(ert-deftest emacs-anki-vendor-optional-test-line-width-falls-back ()
  "Max line width works whether or not the vendored enlight package loaded."
  (should (equal (emacs-anki--string-max-line-width "ab\nabcd\na") 4))
  (should (equal (emacs-anki--string-max-line-width "") 1)))

(ert-deftest emacs-anki-vendor-optional-test-require-optional-swallows-errors ()
  "`emacs-anki--require-optional' returns nil instead of signalling."
  (should (null (emacs-anki--require-optional
                 'emacs-anki-test-definitely-absent-feature))))

(provide 'emacs-anki-vendor-optional-test)
;;; emacs-anki-vendor-optional-test.el ends here
