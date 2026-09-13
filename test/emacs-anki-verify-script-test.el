;;; emacs-anki-verify-script-test.el --- The probe tests the real code -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Plan: docs/plans/2026-09-13-legacy-sync-plan.md (Task 6)
;;
;; `scripts/verify-ankiweb-legacy-sync.el' exists to answer one question with
;; a real account: does AnkiWeb still accept the uncompressed request shape?
;; Its answer is only worth something if it asks the question the way the
;; backend will ask it.  With its own copy of the transport it drifted
;; immediately -- it declared sync version 9 while the backend declares 10.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-verify-script-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(add-to-list 'load-path (expand-file-name "lisp" emacs-anki-verify-script-test--root))
(require 'emacs-anki-elisp-sync)

(defconst emacs-anki-verify-script-test--script
  (expand-file-name "scripts/verify-ankiweb-legacy-sync.el"
                    emacs-anki-verify-script-test--root))

(ert-deftest emacs-anki-verify-script-test-loads-without-running ()
  "The script can be loaded without contacting anything.
A probe that runs on load cannot be tested, and cannot be read by anyone
deciding whether to trust it with their password."
  (let ((load-succeeded (load emacs-anki-verify-script-test--script nil t)))
    (should load-succeeded)
    (should (fboundp 'verify-ankiweb-run))))

(ert-deftest emacs-anki-verify-script-test-probes-the-version-the-backend-uses ()
  "The probe declares the version the backend will declare.

It declared 9 while the backend declared 10.  A pass would then have proven
that AnkiWeb accepts a request nobody sends."
  (load emacs-anki-verify-script-test--script nil t)
  (should (= verify-ankiweb--sync-version emacs-anki-elisp-sync-version)))

(ert-deftest emacs-anki-verify-script-test-uses-the-production-transport ()
  "The probe's requests go through the code that will do the syncing.

Asserted by stubbing the production transport and watching the probe's own
request arrive there.  With its own copy, a change to the real transport
would leave the probe testing something else and still reporting PASS."
  (load emacs-anki-verify-script-test--script nil t)
  (let ((seen nil))
    (let ((emacs-anki-elisp-sync--transport
           (lambda (url body) (setq seen (cons url body)) (cons 200 "{}"))))
      (verify-ankiweb--post "meta" '(("k" . "KEY")) "{}"))
    (should seen)
    (should (string-suffix-p "/sync/meta" (car seen)))
    ;; And the body is the production multipart, uncompressed.
    (should (string-match-p "name=\"c\"\r\n\r\n0\r\n" (cdr seen)))))

(provide 'emacs-anki-verify-script-test)
;;; emacs-anki-verify-script-test.el ends here
