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
  "Return the collection named by the configuration, opening it if needed.

The held path is compared, not merely its existence.  Keeping a handle open
after the configured path changed would answer questions about a collection
the user did not ask about, and `config_get' would report that other path,
which the caller caches and resolves media against."
  (let ((want (emacs-anki-native--collection-path)))
    (when (and emacs-anki-native--db
               (emacs-anki-native-db-handle emacs-anki-native--db)
               (not (equal (emacs-anki-native-db-path emacs-anki-native--db) want)))
      (emacs-anki-native-close))
    (unless (and emacs-anki-native--db
                 (emacs-anki-native-db-handle emacs-anki-native--db))
      (setq emacs-anki-native--db (emacs-anki-native-db-open want))))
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

Counts are measured from the cards table.  A zero here means nothing is due,
which is the same thing it means coming from the bridge.

One divergence, stated because a reader of these numbers cannot see it: Anki
caps each deck's counts at its configured daily limit and this does not, so a
deck holding more than its limit reports the larger true number here."
  (let* ((db (emacs-anki-native--db))
         (decks (emacs-anki-native-db-decks db))
         (counts (emacs-anki-native-db-due-counts db))
         (by-name (make-hash-table :test #'equal)))
    ;; Counts arrive keyed by deck id; the table wants them by full name.
    (dolist (entry decks)
      (let* ((id (string-to-number (symbol-name (car entry))))
             (name (alist-get 'name (cdr entry)))
             (plist (cdr (assq id counts))))
        (when name
          (puthash name (or plist '(:new 0 :learn 0 :review 0)) by-name))))
    (mapcar (lambda (name)
              (let ((plist (gethash name by-name '(:new 0 :learn 0 :review 0))))
                `((fullname . ,name)
                  (newCount . ,(plist-get plist :new))
                  (lrnCount . ,(plist-get plist :learn))
                  (revCount . ,(plist-get plist :review)))))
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
              (list api (if (emacs-anki-backend-supports-p api 'emacs-anki)
                            "not implemented in the pure Emacs backend yet"
                          "not available in the pure Emacs backend"))))
    (funcall handler)))

(provide 'emacs-anki-native)
;;; emacs-anki-native.el ends here
