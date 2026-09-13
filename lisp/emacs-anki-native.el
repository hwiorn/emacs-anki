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
(require 'emacs-anki-stats-native)
(require 'emacs-anki-heatmap)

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

Counts are measured from the cards table, and a parent deck's include its
descendants', as Anki's deck tree does.

One divergence remains, stated because a reader of these numbers cannot see
it: Anki caps each deck's counts at its configured daily limit and this does
not, so a deck holding more than its limit reports the larger true number
here."
  (let ((db (emacs-anki-native--db)))
    (mapcar (lambda (entry)
              (let ((plist (cdr entry)))
                `((fullname . ,(car entry))
                  (newCount . ,(plist-get plist :new))
                  (lrnCount . ,(plist-get plist :learn))
                  (revCount . ,(plist-get plist :review)))))
            (emacs-anki-native-db-deck-due-counts db))))

(defun emacs-anki-native--revlog ()
  "Return the review log as alists, in the shape the statistics reader takes."
  (mapcar (lambda (row)
            `((id . ,(nth 0 row)) (ease . ,(nth 1 row))
              (lastIvl . ,(nth 2 row)) (type . ,(nth 3 row))))
          (sqlite-select (emacs-anki-native-db-handle (emacs-anki-native--db))
                         "select id, ease, lastIvl, type from revlog order by id")))

(defun emacs-anki-native--stats-report ()
  "Answer `stats_report' from the review log.

The bridge returns a page Anki rendered.  This backend has no Anki to render
one, so it reports the figures directly -- which is also the answer to the
question the rendered page cannot be asked: what the mature retention is."
  (let* ((entries (emacs-anki-native--revlog))
         (r (emacs-anki-stats--retention entries))
         (days (emacs-anki-stats--daily entries))
         (rate (lambda (key total)
                 (let ((v (plist-get r key)))
                   (if v (format "%.0f%% of %d" (* 100 v) (plist-get r total))
                     "no reviews")))))
    (concat "<h2>Retention</h2>"
            (format "<p>Young: %s</p>" (funcall rate :young-rate :young-total))
            (format "<p>Mature: %s</p>" (funcall rate :mature-rate :mature-total))
            "<h2>History</h2>"
            (format "<pre>%s</pre>" (emacs-anki-heatmap-render days)))))

;;; Dispatch

(defconst emacs-anki-native--implemented
  '(("bridge_ping" . emacs-anki-native--ping)
    ("config_get" . emacs-anki-native--config-get)
    ("deck_tree_flat" . emacs-anki-native--deck-tree-flat)
    ("stats_report" . emacs-anki-native--stats-report))
  "API names this backend serves, and the function that serves each.
Everything else in the contract refuses until it is added here.")

(defun emacs-anki-native--ping ()
  "Answer the health check without touching a collection."
  t)

(defun emacs-anki-native-serves-p (api)
  "Return non-nil when this backend serves API today.

Distinct from what it is expected to serve eventually: a caller deciding
whether to offer a command needs to know what works now, not what is planned."
  (and (assoc api emacs-anki-native--implemented) t))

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
