;;; emacs-anki-backend.el --- Backend selection and dispatch -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;;
;; Every collection request in emacs-anki passes through `emacs-anki--rpc'.
;; This file owns that function and decides which backend serves the request:
;; the Python bridge, which needs the official anki package, or the pure Emacs
;; Lisp backend, which needs nothing but Emacs.
;;
;; Two vocabularies meet here, and they do not line up.  The option's values
;; are `anki-native\=' for the Python bridge and `emacs-anki\=' for the pure Emacs
;; Lisp backend -- named that way because that is what the user asked for, and
;; changing a configuration name after people have written it costs them more
;; than the confusion costs us.  The code implementing the pure Emacs backend
;; is named for what it is: `emacs-anki-elisp-\=' throughout.  So:
;;
;;   option value `anki-native\='  -> the Python bridge  -> `emacs-anki--request\='
;;   option value `emacs-anki\='   -> pure Emacs Lisp    -> `emacs-anki-elisp-*\='
;;
;; Reading the pcase clauses below with that in mind matters, because this is
;; the code that keeps two owners off one collection.
;;
;; The one rule worth stating twice: a request the chosen backend cannot serve
;; is refused by name and never quietly handed to the other one.  A fallback
;; would leave a Python process and an Emacs SQLite handle holding the same
;; collection open, and a collection with two writers loses data without
;; saying so.

;;; Code:

(require 'cl-lib)

(declare-function emacs-anki--request "emacs-anki" (api &optional args timeout))
(declare-function emacs-anki-elisp-dispatch "emacs-anki-elisp" (api &optional args timeout))

(defgroup emacs-anki-backends nil
  "Which backend serves collection requests."
  :group 'emacs-anki)

(defun emacs-anki-backend--release-native ()
  "Release the collection the Emacs backend holds, if it holds one.
Safe to do unasked: that backend commits every write as the request that made
it finishes and keeps nothing pending between requests, so closing its handle
loses nothing and the next request opens it again."
  (when (fboundp 'emacs-anki-elisp-close)
    (emacs-anki-elisp-close)))

(defun emacs-anki-backend--assert-sole-owner (backend)
  "Signal unless BACKEND can take the collection without a second owner.

Enforced here, on every request, rather than when the option is assigned.  A
`:set' handler runs for `customize-set-variable' and not for `setq', and
`setq' is how this option is normally written -- so ownership checked at
assignment is ownership that holds only on one of the two paths people use.

The two directions are not symmetric.  Releasing the Emacs handle is free, so
it happens.  Stopping the bridge is not: it may be midway through a sync, and
killing it from inside somebody's deck list would be a worse surprise than
refusing, so that case is reported and the user decides."
  (pcase backend
    ('emacs-anki
     (when (and (fboundp 'emacs-anki--process-live-p)
                (emacs-anki--process-live-p))
       (user-error "The Python bridge still holds the collection; \
run `emacs-anki-stop' before using the pure Emacs backend")))
    ('anki-native
     (emacs-anki-backend--release-native))))

(defun emacs-anki-backend--set (symbol value)
  "Set SYMBOL to VALUE, releasing the collection the Emacs backend held."
  (emacs-anki-backend--release-native)
  (set-default symbol value))

(defcustom emacs-anki-backend 'anki-native
  "Backend used to reach the Anki collection.

`anki-native' runs the Python bridge against the official `anki' package.
This is the default and is what every existing installation uses.

`emacs-anki' uses the pure Emacs Lisp backend.  It needs no Python and no
Anki installation, and it owns schema-11 collections -- the ones obtained
over the legacy AnkiWeb sync path.  A collection created by desktop Anki is
schema 18 and is not served by it; see `emacs-anki-elisp-db-open'."
  :type '(choice (const :tag "Python bridge (official anki package)" anki-native)
                 (const :tag "Pure Emacs Lisp (no Python)" emacs-anki))
  :set #'emacs-anki-backend--set
  :group 'emacs-anki-backends)

(define-error 'emacs-anki-unsupported
  "This emacs-anki backend does not implement that operation")

;;; The API contract

(defconst emacs-anki-backend--api-names
  '("bridge_ping"
    "browser_card" "browser_search"
    "cards_bury" "cards_forget" "cards_reschedule" "cards_set_due_date"
    "cards_set_flag" "cards_suspend" "cards_unbury" "cards_unsuspend"
    "config_get" "deck_create" "deck_set_current" "deck_tree_flat"
    "export_file" "export_poll" "export_start"
    "filtered_deck_create" "filtered_deck_empty" "filtered_deck_order_labels"
    "filtered_deck_rebuild"
    "import_csv_metadata" "import_file"
    "ir_all_cards" "ir_due_cards"
    "media_export" "media_import" "media_write_batch" "media_write_file"
    "note_create" "note_tags_add" "note_tags_remove" "note_type_ensure"
    "note_type_fields" "note_type_set_kind" "note_types_list" "note_update"
    "notes_can_add" "notes_create_batch" "notes_delete" "notes_info"
    "notes_update_batch"
    "plugins_list" "stats_report"
    "study_answer" "study_next" "study_undo"
    "sync_login" "sync_poll" "sync_run" "sync_start")
  "Every API name the bridge dispatches.

This list is the contract between the two backends, taken from the dispatch
branches of `scripts/emacs_anki_bridge.py'.  It is deliberately frozen:
inventing a new name would mean making two backends agree on a specification
that has never run against a real collection.")

(defconst emacs-anki-backend--native-cannot
  '(;; Both are zip containers.  Emacs can decompress gzip and cannot compress
    ;; anything at all, so writing an .apkg from Lisp is not possible.
    "export_file" "export_poll" "export_start"
    "import_csv_metadata" "import_file"
    ;; The bridge gets its undo stack from the Anki library.  Reproducing it
    ;; means recording an inverse for every write, which is its own design.
    "study_undo")
  "APIs the pure Emacs backend is not expected to serve.

Distinct from \"not implemented yet\": these need something Emacs does not
have.  An API that is merely unimplemented still signals the unsupported
error when called, but it is absent from this list, because it is expected
to arrive.")

(defun emacs-anki-backend--ensure-native-loaded ()
  "Load the pure Emacs backend if it is not already usable.

Loaded on demand rather than at the top of this file: the bridge backend is
the default and has no reason to carry the SQLite layer, and a top-level
require would point back at a file that requires this one.  Nothing else
loads it, so without this the whole backend is unreachable while looking
entirely present.

The guard is `fboundp\=' rather than `featurep\=', and the fallback is `load\='
rather than `require\=', because `require\=' does nothing once the feature is
present: a feature loaded with its entry point unbound would otherwise stay
broken for the rest of the session.  Defined once because both callers need
the same guarantee, and only one of them used to have it."
  (unless (fboundp 'emacs-anki-elisp-dispatch)
    (require 'emacs-anki-elisp nil t)
    (unless (fboundp 'emacs-anki-elisp-dispatch)
      (load "emacs-anki-elisp" :noerror :nomessage)))
  (fboundp 'emacs-anki-elisp-dispatch))

(defun emacs-anki-backend-supports-p (api &optional backend)
  "Return non-nil when BACKEND serves API right now.

BACKEND defaults to `emacs-anki-backend'.  An API outside the contract is
served by no backend.

This answers about today, not about intent.  A caller asks in order to decide
whether to offer a command, and an API that is planned but unimplemented
would be offered and then refused -- which is the overstatement the menu and
the backend option were both making."
  (and (member api emacs-anki-backend--api-names)
       (pcase (or backend emacs-anki-backend)
         ('anki-native t)
         ('emacs-anki
          (and (not (member api emacs-anki-backend--native-cannot))
               (emacs-anki-backend--ensure-native-loaded)
               (fboundp 'emacs-anki-elisp-serves-p)
               (emacs-anki-elisp-serves-p api)))
         (_ nil))
       t))

;;; Dispatch

(defun emacs-anki--rpc (api &optional args timeout)
  "Serve API with ARGS and TIMEOUT through the configured backend.

Signals `user-error' when `emacs-anki-backend' names no backend, and
`emacs-anki-unsupported' when the chosen backend cannot serve API.  Neither
case is retried against the other backend."
  (pcase emacs-anki-backend
    ('anki-native
     (emacs-anki-backend--assert-sole-owner 'anki-native)
     (emacs-anki--request api args timeout))
    ('emacs-anki
     (unless (emacs-anki-backend--ensure-native-loaded)
       (signal 'emacs-anki-unsupported
               (list api "the pure Emacs backend failed to load")))
     (emacs-anki-backend--assert-sole-owner 'emacs-anki)
     (emacs-anki-elisp-dispatch api args timeout))
    (other
     (user-error "Unknown `emacs-anki-backend' %S; expected anki-native or emacs-anki"
                 other))))

(provide 'emacs-anki-backend)
;;; emacs-anki-backend.el ends here
