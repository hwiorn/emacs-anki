;;; emacs-anki-ir-register-test.el --- Tests for the IR register queue -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium
;; Plan:     docs/plans/2026-10-12-learn-texts-1b-ir-priority-queue-plan.md
;;
;; Each ert-deftest corresponds to one Allium rule.  Tests are
;; pure: no Anki, no bridge process, no emacs-anki--rpc.  The
;; queue lives in a defvar; every test calls
;; emacs-anki-ir-register--reset in an unwind-protect so test
;; order does not matter.

;;; Code:

(require 'ert)
(require 'cl-lib)

(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (add-to-list 'load-path (expand-file-name "lisp" root))
  (add-to-list 'load-path (expand-file-name "lisp/vendor" root)))

;; The test file spies on emacs-anki--rpc to assert
;; register-term never reaches the bridge.  Define a no-op
;; symbol so cl-letf has a place to bind even when the
;; emacs-anki module is not loaded into the test process.
(defun emacs-anki--rpc (&rest _args) nil)

(require 'emacs-anki-ir-register)

(ert-deftest emacs-anki-ir-register-test-term-returns-note-id ()
  "register-term returns the note-id on a valid call.
Allium: register-term-success."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (eq 42 (emacs-anki-ir-register-term 42))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-newest-at-head ()
  "After two inserts, the head of the queue is the most recent.
Allium: register-term-newest-at-head."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 100)
        (emacs-anki-ir-register-term 200)
        (let ((q (emacs-anki-ir-register--queue)))
          (should (equal q '(200 100)))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-idempotent ()
  "Re-inserting the same note-id does not duplicate and does not
move it.  Allium: register-term-idempotent."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 100)
        (emacs-anki-ir-register-term 200)
        (emacs-anki-ir-register-term 100)  ; re-register 100
        (let ((q (emacs-anki-ir-register--queue)))
          (should (equal q '(200 100)))
          (should (= 2 (length q)))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-evicts-oldest-at-cap ()
  "When the queue is at cap, the next insert drops the tail.
Allium: register-term-evicts-oldest."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (let ((emacs-anki-ir-register-max-queue 3))
          (emacs-anki-ir-register-term 1)
          (emacs-anki-ir-register-term 2)
          (emacs-anki-ir-register-term 3)
          (emacs-anki-ir-register-term 4)  ; should evict 1
          (let ((q (emacs-anki-ir-register--queue)))
            (should (equal q '(4 3 2)))
            (should (= 3 (length q))))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-rejects-non-positive ()
  "nil, 0, and negative note-ids return nil and leave the queue
untouched.  Allium: register-term-rejects-non-positive."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (null (emacs-anki-ir-register-term nil)))
        (should (null (emacs-anki-ir-register-term 0)))
        (should (null (emacs-anki-ir-register-term -5)))
        (should (= 0 (emacs-anki-ir-register--length))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-term-does-not-call-rpc ()
  "register-term MUST NOT invoke emacs-anki--rpc; the queue is
in-memory.  Allium: register-term-no-rpc."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (let ((rpc-called nil))
        (cl-letf (((symbol-function 'emacs-anki--rpc)
                   (lambda (&rest _) (setq rpc-called t) nil)))
          (emacs-anki-ir-register-term 7)
          (should-not rpc-called)))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-queue-returns-copy ()
  "The --queue accessor returns a copy; mutating it does not
affect the internal queue.  Allium: register-queue-readonly."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 1)
        (let ((q (emacs-anki-ir-register--queue)))
          (setcar q 9999)  ; mutate the returned list
          ;; The internal queue must still hold 1
          (should (equal (emacs-anki-ir-register--queue) '(1)))))
    (emacs-anki-ir-register--reset)))

(ert-deftest emacs-anki-ir-register-test-reset-clears ()
  "emacs-anki-ir-register--reset empties the queue.
Allium: register-queue-reset."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (emacs-anki-ir-register-term 1)
        (emacs-anki-ir-register-term 2)
        (emacs-anki-ir-register-term 3)
        (should (= 3 (emacs-anki-ir-register--length)))
        (emacs-anki-ir-register--reset)
        (should (= 0 (emacs-anki-ir-register--length)))
        (should (null (emacs-anki-ir-register--queue))))
    nil))

(provide 'emacs-anki-ir-register-test)
;;; emacs-anki-ir-register-test.el ends here
