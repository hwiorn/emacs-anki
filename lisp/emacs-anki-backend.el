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
;; The one rule worth stating twice: a request the chosen backend cannot serve
;; is refused by name and never quietly handed to the other one.  A fallback
;; would leave a Python process and an Emacs SQLite handle holding the same
;; collection open, and a collection with two writers loses data without
;; saying so.

;;; Code:

(require 'cl-lib)

(declare-function emacs-anki--request "emacs-anki" (api &optional args timeout))
(declare-function emacs-anki-native-dispatch "emacs-anki-native" (api &optional args timeout))

(defgroup emacs-anki-backends nil
  "Which backend serves collection requests."
  :group 'emacs-anki)

(defun emacs-anki-backend--release-all ()
  "Make every backend let go of whatever collection it holds.
Called before a switch takes effect.  One collection must never be held by a
Python process and an Emacs SQLite handle at once: that is two writers, and
two writers lose data without reporting it."
  (when (fboundp 'emacs-anki-native-close)
    (emacs-anki-native-close)))

(defun emacs-anki-backend--set (symbol value)
  "Set SYMBOL to VALUE after releasing the collection the old backend held."
  (emacs-anki-backend--release-all)
  (set-default symbol value))

(defcustom emacs-anki-backend 'anki-native
  "Backend used to reach the Anki collection.

`anki-native' runs the Python bridge against the official `anki' package.
This is the default and is what every existing installation uses.

`emacs-anki' uses the pure Emacs Lisp backend.  It needs no Python and no
Anki installation, and it owns schema-11 collections -- the ones obtained
over the legacy AnkiWeb sync path.  A collection created by desktop Anki is
schema 18 and is not served by it; see `emacs-anki-native-db-open'."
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
    "media_export" "media_import" "media_write_batch"
    "note_create" "note_tags_add" "note_tags_remove" "note_type_ensure"
    "note_type_set_kind" "note_update" "notes_create_batch" "notes_delete"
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

(defun emacs-anki-backend-supports-p (api &optional backend)
  "Return non-nil when BACKEND is expected to serve API.
BACKEND defaults to `emacs-anki-backend'.  An API outside the contract is
supported by no backend."
  (and (member api emacs-anki-backend--api-names)
       (pcase (or backend emacs-anki-backend)
         ('anki-native t)
         ('emacs-anki (not (member api emacs-anki-backend--native-cannot)))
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
     (emacs-anki--request api args timeout))
    ('emacs-anki
     ;; Loaded on demand rather than at the top of the file: the bridge backend
     ;; is the default and has no reason to carry the SQLite layer, and a
     ;; top-level require here would point back at a file that requires this
     ;; one.  Nothing else loads it, so without this line the whole backend is
     ;; unreachable while looking entirely present.
     (unless (featurep 'emacs-anki-native)
       (require 'emacs-anki-native nil t))
     (unless (fboundp 'emacs-anki-native-dispatch)
       (signal 'emacs-anki-unsupported
               (list api "the pure Emacs backend failed to load")))
     (emacs-anki-native-dispatch api args timeout))
    (other
     (user-error "Unknown `emacs-anki-backend' %S; expected anki-native or emacs-anki"
                 other))))

(provide 'emacs-anki-backend)
;;; emacs-anki-backend.el ends here
