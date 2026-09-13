;;; emacs-anki-ir-state-test.el --- Tests for IR state module -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Tests for the minimal ir-state module retained after v2 refactor.
;; Only `emacs-anki-ir-state--ensure-id' and the defcustoms remain;
;; all v1 property-CRUD / scheduling / article-init tests are removed.

;;; Code:

(require 'ert)
(require 'org)
(require 'org-id)
(require 'emacs-anki-ir-state)

(ert-deftest emacs-anki-ir-state-test-ensure-id-creates ()
  "ensure-id creates an ID on a heading that has none."
  (with-temp-buffer
    (org-mode)
    (insert "* Test Heading\n")
    (goto-char (point-min))
    (let ((id (emacs-anki-ir-state--ensure-id)))
      (should (stringp id))
      (should (> (length id) 0))
      (should (equal (org-entry-get nil "ID") id)))))

(ert-deftest emacs-anki-ir-state-test-ensure-id-idempotent ()
  "ensure-id returns the existing ID when one is already set."
  (with-temp-buffer
    (org-mode)
    (insert "* Test Heading\n:PROPERTIES:\n:ID: fixed-uuid\n:END:\n")
    (goto-char (point-min))
    (should (equal (emacs-anki-ir-state--ensure-id) "fixed-uuid"))
    ;; Calling again must not change it.
    (should (equal (emacs-anki-ir-state--ensure-id) "fixed-uuid"))))

(ert-deftest emacs-anki-ir-state-test-defcustoms-exist ()
  "All shared defcustoms are defined with expected types."
  (should (integerp emacs-anki-ir-default-priority))
  (should (integerp emacs-anki-ir-extract-priority-boost))
  (should (floatp emacs-anki-ir-initial-interval))
  (should (floatp emacs-anki-ir-extract-initial-interval))
  (should (floatp emacs-anki-ir-default-a-factor))
  (should (numberp emacs-anki-ir-again-interval)))

(provide 'emacs-anki-ir-state-test)
;;; emacs-anki-ir-state-test.el ends here
