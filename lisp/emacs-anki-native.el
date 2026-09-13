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

(defun emacs-anki-native--config-get (_args)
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

(defun emacs-anki-native--deck-tree-flat (_args)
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

(defconst emacs-anki-native--stats-period-days
  ;; Measured against the bundled Anki 26.8.1 (`stats.pyc',
  ;; `get_start_end_chunk'): the month view ends at 31 days and the year view
  ;; at 52 chunks of 7, which is 364 days -- not 30 and 365.
  '((0 . 31) (1 . 364))
  "Days each `stats_report' period covers.  A period absent here covers all.")

(defun emacs-anki-native--revlog (&optional period)
  "Return the review log as alists, in the shape the statistics reader takes.

PERIOD is the `stats_report' period: 0 for the month, 1 for the year, and
anything else for the whole history.  The window is measured back from the
collection's own day cutoff, as Anki measures it, not from the current
instant -- otherwise a review made earlier today could fall outside the
current day."
  (let* ((db (emacs-anki-native--db))
         (days (alist-get (or period 2) emacs-anki-native--stats-period-days))
         (cutoff (and days
                      (* 1000 (- (emacs-anki-native-db-day-cutoff db)
                                 (* days 86400))))))
    (mapcar (lambda (row)
              `((id . ,(nth 0 row)) (ease . ,(nth 1 row))
                (lastIvl . ,(nth 2 row)) (type . ,(nth 3 row))))
            (if cutoff
                (sqlite-select (emacs-anki-native-db-handle db)
                               "select id, ease, lastIvl, type from revlog \
where id >= ? order by id"
                               (list cutoff))
              (sqlite-select (emacs-anki-native-db-handle db)
                             "select id, ease, lastIvl, type from revlog order by id")))))

(defun emacs-anki-native--stats-report (args)
  "Answer `stats_report' for ARGS from the review log.

The bridge returns a page Anki rendered.  This backend has no Anki to render
one, so it reports the figures directly -- which is also the answer to the
question the rendered page cannot be asked: what the mature retention is.

The `period' in ARGS is honoured rather than ignored: a report that silently
covers a different span than the one asked for is wrong in a way the reader
cannot see."
  (let* ((entries (emacs-anki-native--revlog (alist-get 'period args)))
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
    ("browser_search" . emacs-anki-native--browser-search)
    ("config_get" . emacs-anki-native--config-get)
    ("deck_tree_flat" . emacs-anki-native--deck-tree-flat)
    ("stats_report" . emacs-anki-native--stats-report))
  "API names this backend serves, and the function that serves each.
Everything else in the contract refuses until it is added here.")

(defun emacs-anki-native--ping (_args)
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
  (ignore timeout)
  (let ((handler (cdr (assoc api emacs-anki-native--implemented))))
    (unless handler
      ;; Asked of `--native-cannot' directly.  Asking `supports-p' looked
      ;; right and could never be true: it now answers about what is served,
      ;; which is exactly the case this branch is already inside.
      (signal 'emacs-anki-unsupported
              (list api (if (member api emacs-anki-backend--native-cannot)
                            "not available in the pure Emacs backend"
                          "not implemented in the pure Emacs backend yet"))))
    (funcall handler args)))

;;; Search

(defconst emacs-anki-native--search-states
  ;; Anki's own definitions, from rslib's search compiler: `new', `learn' and
  ;; `review' ask about the card's type, while `suspended' and `buried' ask
  ;; about the queue it currently sits in.  The two are not interchangeable --
  ;; a review card that was suspended still has type 2 -- so each term uses
  ;; the column Anki uses for it.
  '(("new" . "c.type = 0")
    ("learn" . "c.type in (1, 3)")
    ("review" . "c.type = 2")
    ("suspended" . "c.queue = -1")
    ("buried" . "c.queue in (-2, -3)"))
  "Card states this backend compiles, and the condition each becomes.")

(defun emacs-anki-native--search-refuse (term)
  "Refuse search TERM by name.

Named rather than dropped.  A dropped term answers a different question than
the one asked and reports it as success: the caller gets a plausible result
set with no way to tell it is the wrong one."
  (signal 'emacs-anki-unsupported
          (list "browser_search"
                (format "the pure Emacs backend cannot compile `%s' in a search"
                        term))))

(defun emacs-anki-native--search-escape (text)
  "Escape TEXT for use inside a SQL LIKE pattern.
Without this a tag or word containing % or _ would match more than itself."
  (replace-regexp-in-string "[\\%_]" "\\\\\\&" text))

(defun emacs-anki-native--search-tokens (query)
  "Split QUERY into terms, keeping double-quoted runs whole.

A quoted phrase split on its spaces would quietly become several independent
terms and match fewer notes than were asked for, so quoting is honoured here.
An unclosed quote is refused rather than guessed at."
  (let ((tokens nil) (current nil) (quoted nil) (i 0) (n (length query)))
    (while (< i n)
      (let ((ch (aref query i)))
        (cond
         ((eq ch ?\")
          (setq quoted (not quoted))
          (unless current (setq current "")))
         ((and (memq ch '(?\s ?\t ?\n)) (not quoted))
          (when current (push current tokens) (setq current nil)))
         (t (setq current (concat (or current "") (char-to-string ch))))))
      (cl-incf i))
    (when quoted
      (emacs-anki-native--search-refuse (concat "\"" (or current ""))))
    (when current (push current tokens))
    (nreverse tokens)))

(defun emacs-anki-native--search-deck-ids (db name)
  "Return the id of the deck called NAME in DB and of every deck beneath it.

Anki matches a deck term against the whole subtree, so `deck:JP' finds cards
filed under `JP::Core'.  Comparison is case-insensitive, as deck names are."
  (let ((want (downcase name)) (ids nil))
    (dolist (entry (emacs-anki-native-db-decks db))
      (let ((deck-name (downcase (or (alist-get 'name (cdr entry)) ""))))
        (when (or (equal deck-name want)
                  (string-prefix-p (concat want "::") deck-name))
          (push (alist-get 'id (cdr entry)) ids))))
    ids))

(defun emacs-anki-native--search-term (db term)
  "Compile one search TERM against DB into a (SQL . PARAMS) cons."
  (cond
   ((string-prefix-p "deck:" term)
    (let ((ids (emacs-anki-native--search-deck-ids db (substring term 5))))
      ;; A name no deck has is an empty result rather than an error: asking
      ;; whether a deck holds anything is a reasonable thing to ask.
      (if ids
          (cons (format "c.did in (%s)" (mapconcat #'number-to-string ids ", "))
                nil)
        (cons "0" nil))))
   ((string-prefix-p "tag:" term)
    ;; Schema 11 stores tags space-padded on both sides.  Matching with those
    ;; spaces included is what keeps `tag:kan' from matching `kanji'.
    (cons "n.tags like ? escape '\\'"
          (list (format "%% %s %%"
                        (emacs-anki-native--search-escape (substring term 4))))))
   ((string-prefix-p "is:" term)
    (let* ((state (substring term 3))
           (condition (cdr (assoc state emacs-anki-native--search-states))))
      (cond
       (condition (cons condition nil))
       ((equal state "due")
        (cons "((c.queue in (2, 3) and c.due <= ?) or (c.queue = 1 and c.due <= ?))"
              (list (emacs-anki-native-db-today db)
                    (emacs-anki-native-db-learn-cutoff db))))
       (t (emacs-anki-native--search-refuse term)))))
   ((string-match-p ":" term)
    (emacs-anki-native--search-refuse term))
   (t
    (cons "n.flds like ? escape '\\'"
          (list (format "%%%s%%" (emacs-anki-native--search-escape term)))))))

(defun emacs-anki-native--compile-query (db query)
  "Compile QUERY against DB into a (SQL . PARAMS) cons for the where clause.

Terms are joined with AND, as Anki joins them, and a term may be negated with
a leading `-'.  Anything this backend cannot compile is refused by name."
  (let ((clauses nil) (params nil))
    (dolist (token (emacs-anki-native--search-tokens (or query "")))
      (let* ((negated (and (> (length token) 1) (string-prefix-p "-" token)))
             (body (if negated (substring token 1) token))
             (compiled (emacs-anki-native--search-term db body)))
        (push (if negated (format "not (%s)" (car compiled)) (car compiled))
              clauses)
        (setq params (append params (cdr compiled)))))
    (cons (if clauses (mapconcat #'identity (nreverse clauses) " and ") "1")
          params)))

(defun emacs-anki-native--browser-search (args)
  "Answer `browser_search' for ARGS in the shape the browser reads.

`total' counts every match and the rows are the requested page of them, as
the bridge does, so a browser paging through a large result sees the same
numbers under either backend."
  (let* ((db (emacs-anki-native--db))
         (handle (emacs-anki-native-db-handle db))
         (compiled (emacs-anki-native--compile-query db (alist-get 'query args)))
         (offset (or (alist-get 'offset args) 0))
         (limit (or (alist-get 'limit args) 200))
         (total (or (caar (sqlite-select
                           handle
                           (format "select count(*) from cards c \
join notes n on n.id = c.nid where %s" (car compiled))
                           (cdr compiled)))
                    0))
         (rows (sqlite-select
                handle
                (format "select c.id, c.nid, c.did, c.queue, c.due, n.flds, \
c.lapses, c.ivl, c.factor, c.reps \
from cards c join notes n on n.id = c.nid where %s order by c.id limit ? offset ?"
                        (car compiled))
                (append (cdr compiled) (list limit offset)))))
    `((total . ,total)
      (rows . ,(mapcar
                (lambda (row)
                  `((cardId . ,(nth 0 row))
                    (noteId . ,(nth 1 row))
                    (deck . ,(or (alist-get 'name
                                            (emacs-anki-native-db-deck db (nth 2 row)))
                                 ""))
                    (front . ,(car (split-string (or (nth 5 row) "") "\037")))
                    (queue . ,(nth 3 row))
                    (due . ,(nth 4 row))
                    ;; The browser's configurable columns can ask for these,
                    ;; and a column the backend does not supply is reported to
                    ;; the user rather than left blank -- so supply them.
                    (lapses . ,(nth 6 row))
                    (ivl . ,(nth 7 row))
                    (factor . ,(nth 8 row))
                    (reps . ,(nth 9 row))))
                rows)))))

(provide 'emacs-anki-native)
;;; emacs-anki-native.el ends here
