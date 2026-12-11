;;; emacs-anki-backend-test.el --- Backend dispatch contract -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;; Plan:     docs/plans/2026-09-13-native-backend-plan.md (Phase 1)
;;
;; Phase 1 adds the choice and the dispatch and changes nothing else.  The
;; tests that matter most here are the ones asserting that a default
;; installation is untouched, and that neither an unknown backend nor an
;; unsupported operation quietly reaches the other backend: two writers on one
;; collection is the failure this contract exists to prevent.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)

;;; Selection

(ert-deftest emacs-anki-backend-test-defaults-to-native ()
  "An unconfigured installation defaults to the pure Emacs Lisp backend."
  (should (eq (default-value 'emacs-anki-backend) 'emacs-anki)))

(ert-deftest emacs-anki-backend-test-bridge-path-unchanged ()
  "With the default backend, --rpc reaches --request with arguments intact."
  (let ((emacs-anki-backend 'anki-native)
        seen)
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (api &optional args timeout)
                 (setq seen (list api args timeout))
                 'ok)))
      (should (eq (emacs-anki--rpc "config_get" '((a . 1)) 5) 'ok))
      (should (equal seen '("config_get" ((a . 1)) 5))))))

(ert-deftest emacs-anki-backend-test-passes-optional-arguments-through ()
  "Callers that omit args and timeout still reach the bridge unchanged."
  (let ((emacs-anki-backend 'anki-native)
        seen)
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (api &optional args timeout)
                 (setq seen (list api args timeout))
                 'ok)))
      (emacs-anki--rpc "bridge_ping")
      (should (equal seen '("bridge_ping" nil nil))))))

(ert-deftest emacs-anki-backend-test-routes-to-native ()
  "Selecting the native backend sends the request there and not to the bridge."
  ;; The dispatch loads the native backend on demand, and that load would
  ;; replace the stub below with the real function.  Load it first.
  (require 'emacs-anki-elisp)
  (let ((emacs-anki-backend 'emacs-anki)
        (bridged nil)
        seen)
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (&rest _) (setq bridged t)))
              ((symbol-function 'emacs-anki-elisp-dispatch)
               (lambda (api &optional args timeout)
                 (setq seen (list api args timeout))
                 'native-ok)))
      (should (eq (emacs-anki--rpc "config_get" '((b . 2)) 7) 'native-ok))
      (should (equal seen '("config_get" ((b . 2)) 7))))
    (should-not bridged)))

(ert-deftest emacs-anki-backend-test-rejects-unknown-backend ()
  "An unknown backend names the ones that exist and sends nothing anywhere."
  (let ((emacs-anki-backend 'nonesuch)
        (sent nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (&rest _) (setq sent t)))
              ((symbol-function 'emacs-anki-elisp-dispatch)
               (lambda (&rest _) (setq sent t))))
      (let ((msg (cadr (should-error (emacs-anki--rpc "config_get")
                                     :type 'user-error))))
        (should (string-match-p "anki-native" msg))
        (should (string-match-p "emacs-anki" msg))))
    (should-not sent)))

;;; Never a silent fallback

(ert-deftest emacs-anki-backend-test-unsupported-is-named-not-rerouted ()
  "An operation the native backend cannot serve is named, not sent to the bridge."
  (let ((emacs-anki-backend 'emacs-anki)
        (bridged nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (&rest _) (setq bridged t)))
              ((symbol-function 'emacs-anki-elisp-dispatch)
               (lambda (api &rest _) (signal 'emacs-anki-unsupported (list api)))))
      (let ((err (should-error (emacs-anki--rpc "import_file")
                               :type 'emacs-anki-unsupported)))
        (should (member "import_file" (cdr err)))))
    (should-not bridged)))

(ert-deftest emacs-anki-backend-test-unsupported-error-is-defined ()
  "The unsupported signal exists and carries a readable message."
  (should (get 'emacs-anki-unsupported 'error-conditions))
  (should (stringp (get 'emacs-anki-unsupported 'error-message))))

;;; Capability lookup

(ert-deftest emacs-anki-backend-test-capability-lookup ()
  "Capability answers what a backend serves today, not what it may serve later.

A caller asks in order to decide whether to offer a command.  Answering about
intent would have it offer `plugins_list\=' on the Emacs backend, which then
refuses -- the overstatement the menu was making."
  (let ((emacs-anki-backend 'anki-native))
    (should (emacs-anki-backend-supports-p "plugins_list"))
    (should (emacs-anki-backend-supports-p "import_file")))
  (let ((emacs-anki-backend 'emacs-anki))
    (should (emacs-anki-backend-supports-p "deck_tree_flat"))
    ;; Studying is served here now, and the capability says so.
    (should (emacs-anki-backend-supports-p "study_next"))
    (should (emacs-anki-backend-supports-p "study_answer"))
    ;; Planned but unimplemented: not offered.
    (should-not (emacs-anki-backend-supports-p "plugins_list"))
    ;; Never coming: also not offered.
    (should-not (emacs-anki-backend-supports-p "import_file")))
  (let ((emacs-anki-backend 'anki-native))
    (should-not (emacs-anki-backend-supports-p "no_such_api"))))

(ert-deftest emacs-anki-backend-test-capability-covers-the-contract ()
  "Every API name the bridge dispatches is known to the capability table.
The table is the contract between the two backends; a name missing from it
would make `emacs-anki-backend-supports-p' answer nil for an API that works."
  (let ((declared emacs-anki-backend--api-names)
        (bridge-dispatch
         ;; Extracted from scripts/emacs_anki_bridge.py's dispatch branches.
         '("bridge_ping" "config_get" "deck_tree_flat" "deck_set_current"
           "study_next" "study_answer" "study_undo"
           "browser_search" "browser_card" "note_update"
           "sync_login" "sync_start" "sync_poll" "sync_run"
           "plugins_list" "stats_report"
           ;; CONNECT-YOMITAN-1
           "note_types_list" "note_type_fields" "notes_info"
           "notes_can_add" "media_write_file")))
    (dolist (api bridge-dispatch)
      (should (member api declared)))))

(provide 'emacs-anki-backend-test)
;;; emacs-anki-backend-test.el ends here
