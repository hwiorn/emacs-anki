;;; emacs-anki-native.el --- Pure Emacs backend API surface -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;;
;; The API names the bridge serves, answered from Emacs alone.  Replies carry
;; the same field names the bridge uses, because the 55 call sites in
;; emacs-anki.el read those fields by name and none of them know, or should
;; need to know, which backend answered.
;;
;; An API this backend has not implemented refuses by name.  It never returns
;; an empty result: a caller cannot tell an empty collection from an
;; unimplemented operation, and would read the second as the first.

;;; Code:

(require 'cl-lib)
(require 'emacs-anki-backend)
(require 'emacs-anki-native-db)

(declare-function emacs-anki--collection-path "emacs-anki" ())
(defvar emacs-anki-collection-path)

(defvar emacs-anki-native--db nil
  "The collection this backend currently holds, or nil.
Only one backend may hold a collection at a time; opening here is what makes
that true for this side.")

(defun emacs-anki-native--collection-path ()
  "Return the collection path this backend should open.

The bridge can discover a profile collection on its own; this backend cannot,
because discovery means reading Anki's own profile database.  An unset path is
therefore an error here rather than a search."
  (let ((path (and (boundp 'emacs-anki-collection-path)
                   emacs-anki-collection-path)))
    (when (or (null path) (string-empty-p path))
      (user-error "Set `emacs-anki-collection-path': the pure Emacs backend \
cannot discover a collection on its own"))
    path))

(defun emacs-anki-native--db ()
  "Return the open collection, opening it if needed."
  (unless (and emacs-anki-native--db
               (emacs-anki-native-db-handle emacs-anki-native--db))
    (setq emacs-anki-native--db
          (emacs-anki-native-db-open (emacs-anki-native--collection-path))))
  emacs-anki-native--db)

(defun emacs-anki-native-close ()
  "Release the collection this backend holds, if any."
  (when emacs-anki-native--db
    (emacs-anki-native-db-close emacs-anki-native--db)
    (setq emacs-anki-native--db nil)))

;;; Reads

(defun emacs-anki-native--config-get ()
  "Answer `config_get' in the shape the bridge uses."
  (let* ((db (emacs-anki-native--db))
         (conf (emacs-anki-native-db-config db))
         (current (emacs-anki-native-db-deck db (or (alist-get 'curDeck conf) 1))))
    `((currentDeck . ,(or (alist-get 'name current) ""))
      (currentModel . ,(or (alist-get 'name
                                     (emacs-anki-native-db-model
                                      db (or (alist-get 'curModel conf) 0)))
                           ""))
      (collectionPath . ,(emacs-anki-native-db-path db)))))

(defun emacs-anki-native--deck-tree-flat ()
  "Answer `deck_tree_flat' in the shape the deck table reads.

Counts are zero until the scheduler lands in a later phase.  They are real
zeroes for an empty collection rather than placeholders: a deck with nothing
due and a deck whose counts are unknown look the same to a caller, so this
must not ship alongside a collection that has cards until the queue
arithmetic is implemented."
  (let ((db (emacs-anki-native--db)))
    (mapcar (lambda (name)
              `((fullname . ,name)
                (newCount . 0)
                (lrnCount . 0)
                (revCount . 0)))
            (emacs-anki-native-db-deck-names db))))

;;; Dispatch

(defconst emacs-anki-native--implemented
  '(("bridge_ping" . emacs-anki-native--ping)
    ("config_get" . emacs-anki-native--config-get)
    ("deck_tree_flat" . emacs-anki-native--deck-tree-flat))
  "API names this backend serves, and the function that serves each.
Everything else in the contract refuses until it is added here.")

(defun emacs-anki-native--ping ()
  "Answer the health check without touching a collection."
  t)

(defun emacs-anki-native-dispatch (api &optional args timeout)
  "Serve API with ARGS from Emacs alone.

Signals `emacs-anki-unsupported' naming API when this backend does not serve
it, whether because it never will or because it does not yet."
  (ignore args timeout)
  (let ((handler (cdr (assoc api emacs-anki-native--implemented))))
    (unless handler
      (signal 'emacs-anki-unsupported
              (list api (if (member api emacs-anki-backend--native-cannot)
                            "not available in the pure Emacs backend"
                          "not implemented in the pure Emacs backend yet"))))
    (funcall handler)))

(provide 'emacs-anki-native)
;;; emacs-anki-native.el ends here
