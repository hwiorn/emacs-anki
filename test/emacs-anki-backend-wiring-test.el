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
(require 'emacs-anki-native-fixture)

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
  (let ((path (emacs-anki-native-fixture-make 11)))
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
  (let ((a (emacs-anki-native-fixture-make 11))
        (b (emacs-anki-native-fixture-make 11)))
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

(ert-deftest emacs-anki-backend-wiring-test-setq-path-is-enforced ()
  "Ownership holds on the assignment path the README actually recommends.
A `:set' handler only runs for `customize-set-variable'; plain `setq' walks
past it, and `setq' is what every other option in this README is set with.
Enforcement therefore has to sit where requests are served."
  (let ((path (emacs-anki-native-fixture-make 11)))
    (unwind-protect
        (let ((emacs-anki-collection-path path))
          (setq emacs-anki-backend 'emacs-anki)
          (emacs-anki--rpc "config_get")
          (should emacs-anki-native--db)
          ;; The bypassing assignment, then a request through the other backend.
          (setq emacs-anki-backend 'anki-native)
          (cl-letf (((symbol-function 'emacs-anki--request) (lambda (&rest _) 'ok)))
            (emacs-anki--rpc "config_get"))
          (should-not emacs-anki-native--db))
      (setq emacs-anki-backend 'anki-native)
      (emacs-anki-native-close)
      (delete-file path))))

(ert-deftest emacs-anki-backend-wiring-test-refuses-while-bridge-holds-it ()
  "The Emacs backend refuses while the bridge process still holds a collection.
Closing the bridge from inside a read would abort a sync that is in flight,
so the request is refused and the user is told what to close."
  (let ((path (emacs-anki-native-fixture-make 11)))
    (unwind-protect
        (let ((emacs-anki-backend 'emacs-anki)
              (emacs-anki-collection-path path))
          (cl-letf (((symbol-function 'emacs-anki--process-live-p) (lambda () t)))
            (let ((msg (cadr (should-error (emacs-anki--rpc "config_get")
                                           :type 'user-error))))
              (should (string-match-p "emacs-anki-stop" msg)))))
      (emacs-anki-native-close)
      (delete-file path))))

(ert-deftest emacs-anki-backend-wiring-test-lazy-load-survives-unbinding ()
  "A dispatch recovers when the feature is loaded but the entry point is gone.
`require' is a no-op once the feature is present, so guarding on `featurep'
would leave the backend permanently refusing after anything unbound the
function -- which `cl-letf' does on exit when the symbol started unbound."
  (require 'emacs-anki-native)
  (let ((emacs-anki-backend 'emacs-anki))
    (cl-letf (((symbol-function 'emacs-anki-native-dispatch) nil))
      (fmakunbound 'emacs-anki-native-dispatch)
      (should (emacs-anki--rpc "bridge_ping")))))

(ert-deftest emacs-anki-backend-wiring-test-sync-refuses-before-asking ()
  "Sync refuses on a backend that cannot sync before asking for a password.
Gating the bridge process is not enough: the command kept running and the
credential prompt sits ahead of the refusal, so the user typed an AnkiWeb
password for an operation that was never going to run."
  (let ((asked nil))
    (cl-letf (((symbol-function 'emacs-anki--sync-credentials)
               (lambda (&rest _) (setq asked t) (list "a@b.c" "secret" nil))))
      (let ((emacs-anki-backend 'emacs-anki))
        (should-error (emacs-anki-sync-start) :type 'emacs-anki-unsupported)
        (should-not asked)))))

(ert-deftest emacs-anki-backend-wiring-test-menu-offers-what-works ()
  "The dashboard offers the commands the active backend can actually serve.
`emacs-anki-backend-supports-p' already knows; without reading it the menu
lists fourteen entries of which one works."
  (let ((native (let ((emacs-anki-backend 'emacs-anki))
                  (emacs-anki--available-menu-keys)))
        (bridge (let ((emacs-anki-backend 'anki-native))
                  (emacs-anki--available-menu-keys))))
    (should (member "d" bridge))
    (should (member "r" bridge))
    (should (member "d" native))
    ;; Studying needs an API the Emacs backend does not serve yet.
    (should-not (member "r" native))
    (should (< (length native) (length bridge)))))

(ert-deftest emacs-anki-backend-wiring-test-deck-counts-state-their-divergence ()
  "The deck table says how its counts differ from Anki's, on the backend that differs.

The contract requires the divergence to be recorded where a reader of the
counts will find it.  A README paragraph is not that place: the person reading
`New 40\=' is looking at the deck table, and under the Emacs backend that 40 is
a true due count where Anki would have shown the deck\='s daily limit."
  (let ((note (let ((emacs-anki-backend 'emacs-anki))
                (emacs-anki--deck-counts-caveat))))
    (should (stringp note))
    (should (string-match-p "daily limit" note)))
  (should-not (let ((emacs-anki-backend 'anki-native))
                (emacs-anki--deck-counts-caveat))))

(provide 'emacs-anki-backend-wiring-test)
;;; emacs-anki-backend-wiring-test.el ends here
