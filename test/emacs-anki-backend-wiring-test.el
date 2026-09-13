;;; emacs-anki-backend-wiring-test.el --- Backend reachability and ownership -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;;
;; Three review lenses each found the same shape of defect: the code exists and
;; nothing reaches it.  These tests are about reachability and ownership rather
;; than about what any single function computes.
;;
;; The ownership ones matter more than they look.  Nothing writes through the
;; native backend yet, so a stale handle cannot corrupt anything today.  It can
;; the moment Phase 4 lands, and by then the missing release is old code that
;; looks deliberate.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-native-db-test)

;;; Reachability

(ert-deftest emacs-anki-backend-wiring-test-native-is-reachable ()
  "Selecting the Emacs backend reaches it, rather than reporting it absent.
Loading `emacs-anki' alone must be enough: a user who sets the option from
Customize never requires anything by hand."
  (let ((emacs-anki-backend 'emacs-anki))
    (should (emacs-anki--rpc "bridge_ping"))))

(ert-deftest emacs-anki-backend-wiring-test-offered-choices-all-work ()
  "Every backend the option offers in Customize can actually serve a request."
  (dolist (choice (cdr (get 'emacs-anki-backend 'custom-type)))
    (let ((emacs-anki-backend (car (last choice))))
      (cl-letf (((symbol-function 'emacs-anki--request) (lambda (&rest _) t)))
        ;; Must not signal "not installed": either it answers or it refuses a
        ;; specific API, but the backend itself has to exist.
        (should (condition-case err (progn (emacs-anki--rpc "bridge_ping") t)
                  (emacs-anki-unsupported
                   (not (string-match-p "not installed"
                                        (format "%s" (cdr err)))))))))))

;;; Ownership

(ert-deftest emacs-anki-backend-wiring-test-switch-releases-collection ()
  "Changing the backend releases the collection the old one held."
  (let ((path (emacs-anki-native-db-test--make 11)))
    (unwind-protect
        (let ((emacs-anki-collection-path path))
          (customize-set-variable 'emacs-anki-backend 'emacs-anki)
          (emacs-anki--rpc "config_get")
          (should (emacs-anki-native--db))
          (customize-set-variable 'emacs-anki-backend 'anki-native)
          (should-not emacs-anki-native--db))
      (customize-set-variable 'emacs-anki-backend 'anki-native)
      (delete-file path))))

(ert-deftest emacs-anki-backend-wiring-test-path-change-reopens ()
  "Pointing at another collection serves that one, not the one already held."
  (let ((a (emacs-anki-native-db-test--make 11))
        (b (emacs-anki-native-db-test--make 11)))
    (unwind-protect
        (let ((emacs-anki-backend 'emacs-anki))
          (let ((emacs-anki-collection-path a))
            (should (equal (alist-get 'collectionPath (emacs-anki--rpc "config_get")) a)))
          (let ((emacs-anki-collection-path b))
            (should (equal (alist-get 'collectionPath (emacs-anki--rpc "config_get")) b))))
      (emacs-anki-native-close)
      (delete-file a)
      (delete-file b))))

(ert-deftest emacs-anki-backend-wiring-test-bridge-not-started-for-native ()
  "A command needing a collection starts the bridge only for the bridge backend."
  (let ((started 0))
    (cl-letf (((symbol-function 'emacs-anki-start) (lambda () (cl-incf started))))
      (let ((emacs-anki-backend 'emacs-anki))
        (emacs-anki--ensure-backend-ready)
        (should (= started 0)))
      (let ((emacs-anki-backend 'anki-native))
        (emacs-anki--ensure-backend-ready)
        (should (= started 1))))))

(provide 'emacs-anki-backend-wiring-test)
;;; emacs-anki-backend-wiring-test.el ends here
