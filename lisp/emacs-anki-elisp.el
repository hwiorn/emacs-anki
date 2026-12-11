;;; emacs-anki-elisp.el --- Pure Emacs backend API surface -*- lexical-binding: t; -*-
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
(require 'ucs-normalize)
(require 'emacs-anki-backend)
(require 'sqlite)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-queue)
(require 'emacs-anki-elisp-sync-collect)
(require 'emacs-anki-elisp-media)
(require 'emacs-anki-elisp-note)
(require 'emacs-anki-elisp-notetype)
(require 'emacs-anki-elisp-zip)
(require 'emacs-anki-elisp-render)
(require 'emacs-anki-elisp-sched)
(require 'emacs-anki-elisp-cards)
(require 'emacs-anki-elisp-study)
(require 'emacs-anki-stats-native)
(require 'emacs-anki-heatmap)
(require 'emacs-anki-elisp-sync)
(require 'emacs-anki-elisp-sync-apply)

(defvar emacs-anki-collection-path)

(defcustom emacs-anki-elisp-default-collection-path
  (expand-file-name "emacs-anki/collection.anki2" user-emacs-directory)
  "Default schema-11 collection path when `emacs-anki-collection-path' is unset."
  :type 'file
  :group 'emacs-anki-backends)

(defcustom emacs-anki-elisp-auto-create-collection (not noninteractive)
  "When non-nil, auto-create `emacs-anki-elisp-default-collection-path' if unset."
  :type 'boolean
  :group 'emacs-anki-backends)

(defvar emacs-anki-elisp--db nil
  "The collection this backend currently holds, or nil.
Only one backend may hold a collection at a time; opening here is what makes
that true for this side.")

(defvar emacs-anki-elisp--undo-stack nil
  "Stack of pre-answer card snapshots for `study_undo' in the pure Emacs backend.")

(defun emacs-anki-elisp--collection-path ()
  "Return the collection path this backend should open.

When `emacs-anki-collection-path' is unset and
`emacs-anki-elisp-auto-create-collection' is non-nil, initialize and return
`emacs-anki-elisp-default-collection-path' so emacs-anki works out of the box
without Python or desktop Anki."
  (let ((path (and (boundp 'emacs-anki-collection-path)
                   emacs-anki-collection-path)))
    (cond
     ((and (stringp path) (not (string-empty-p path))) path)
     (emacs-anki-elisp-auto-create-collection
      (emacs-anki-elisp-db-init-collection emacs-anki-elisp-default-collection-path))
     (t
      (user-error "Set `emacs-anki-collection-path': the pure Emacs backend \
cannot discover a collection on its own")))))

(defun emacs-anki-elisp--db ()
  "Return the collection named by the configuration, opening it if needed.

The held path is compared, not merely its existence.  Keeping a handle open
after the configured path changed would answer questions about a collection
the user did not ask about, and `config_get' would report that other path,
which the caller caches and resolves media against."
  (let ((want (emacs-anki-elisp--collection-path)))
    (when (and emacs-anki-elisp--db
               (emacs-anki-elisp-db-handle emacs-anki-elisp--db)
               (not (equal (emacs-anki-elisp-db-path emacs-anki-elisp--db) want)))
      (emacs-anki-elisp-close))
    (unless (and emacs-anki-elisp--db
                 (emacs-anki-elisp-db-handle emacs-anki-elisp--db))
      (setq emacs-anki-elisp--db (emacs-anki-elisp-db-open want))))
  emacs-anki-elisp--db)

(defun emacs-anki-elisp-close ()
  "Release the collection this backend holds, if any."
  (when emacs-anki-elisp--db
    (emacs-anki-elisp-db-close emacs-anki-elisp--db)
    (setq emacs-anki-elisp--db nil)))

;;; Reads

(defun emacs-anki-elisp--current-deck (db)
  "Return the current deck of DB, or nil when there is none.
`curDeck' names it.  Anki leaves that id naming a deck that has since been
deleted, and reads it as deck 1; so does this."
  (let ((id (alist-get 'curDeck (emacs-anki-elisp-db-config db))))
    (or (and id (emacs-anki-elisp-db-deck db id))
        (emacs-anki-elisp-db-deck db 1))))

(defun emacs-anki-elisp--config-get (_args)
  "Answer `config_get' in the shape the bridge uses."
  (let* ((db (emacs-anki-elisp--db))
         (conf (emacs-anki-elisp-db-config db))
         (current (emacs-anki-elisp--current-deck db)))
    `((currentDeck . ,(or (alist-get 'name current) ""))
      (currentModel . ,(or (alist-get 'name
                                     (emacs-anki-elisp-db-model
                                      db (or (alist-get 'curModel conf) 0)))
                           ""))
      (collectionPath . ,(emacs-anki-elisp-db-path db)))))

(defun emacs-anki-elisp--deck-create (args)
  "Answer `deck_create' for ARGS, creating the deck and any `::' parents."
  (let* ((raw (alist-get 'name args))
         (name (string-trim (if (stringp raw) raw ""))))
    (when (string-empty-p name)
      (user-error "name is required"))
    (let* ((db (emacs-anki-elisp--db))
           (decks (emacs-anki-elisp-db--col-json db "decks" 'array))
           (parts (split-string name "::" t))
           (prefix nil)
           (target-id nil))
      (dolist (part parts)
        (setq prefix (if prefix (concat prefix "::" part) part))
        (let ((existing (cl-find-if (lambda (entry)
                                      (equal (alist-get 'name (cdr entry)) prefix))
                                    decks)))
          (if existing
              (setq target-id (alist-get 'id (cdr existing)))
            (let* ((now-ms (truncate (* (float-time) 1000)))
                   (id now-ms))
              (while (cl-find-if (lambda (e) (eql (alist-get 'id (cdr e)) id)) decks)
                (setq id (1+ id)))
              (setq decks
                    (append decks
                            (list (cons (intern (number-to-string id))
                                        `((id . ,id)
                                          (name . ,prefix)
                                          (collapsed . :false)
                                          (dyn . 0)
                                          (conf . 1)
                                          (mod . ,(truncate (float-time)))
                                          (usn . -1))))))
              (setq target-id id)))))
      (emacs-anki-elisp-db-set-col-json db "decks" decks)
      `((deckId . ,target-id) (name . ,name)))))

(defun emacs-anki-elisp--deck-set-current (args)
  "Answer `deck_set_current' for ARGS, updating `curDeck' in `col.conf'.
Returns t when the named deck exists, nil when it does not, and signals
`user-error' when no deck name is given."
  (let* ((raw (alist-get 'deck args))
         (name (string-trim (if (stringp raw) raw ""))))
    (when (string-empty-p name)
      (user-error "deck is required"))
    (let* ((db (emacs-anki-elisp--db))
           (match (cl-find-if (lambda (entry)
                                (equal (alist-get 'name (cdr entry)) name))
                              (emacs-anki-elisp-db-decks db))))
      (if (not match)
          nil
        (let* ((did (alist-get 'id (cdr match)))
               (conf (emacs-anki-elisp-db--col-json db "conf" 'array)))
          (setf (alist-get 'curDeck conf) did)
          (emacs-anki-elisp-db-set-col-json db "conf" conf)
          t)))))

(defun emacs-anki-elisp--deck-tree-flat (_args)
  "Answer `deck_tree_flat' in the shape the deck table reads.

Counts are measured from the cards table, and a parent deck's include its
descendants', as Anki's deck tree does.

One divergence remains, stated because a reader of these numbers cannot see
it: Anki caps each deck's counts at its configured daily limit and this does
not, so a deck holding more than its limit reports the larger true number
here."
  (let ((db (emacs-anki-elisp--db)))
    (mapcar (lambda (entry)
              (let ((plist (cdr entry)))
                `((fullname . ,(car entry))
                  (newCount . ,(plist-get plist :new))
                  (lrnCount . ,(plist-get plist :learn))
                  (revCount . ,(plist-get plist :review)))))
            (emacs-anki-elisp-db-deck-due-counts db))))

(defconst emacs-anki-elisp--stats-period-days
  ;; Measured against the bundled Anki 26.8.1 (`stats.pyc',
  ;; `get_start_end_chunk'): the month view ends at 31 days and the year view
  ;; at 52 chunks of 7, which is 364 days -- not 30 and 365.
  '((0 . 31) (1 . 364))
  "Days each `stats_report' period covers.  A period absent here covers all.")

(defun emacs-anki-elisp--revlog (&optional period)
  "Return the review log as alists, in the shape the statistics reader takes.

PERIOD is the `stats_report' period: 0 for the month, 1 for the year, and
anything else for the whole history.  The window is measured back from the
collection's own day cutoff, as Anki measures it, not from the current
instant -- otherwise a review made earlier today could fall outside the
current day."
  (let* ((db (emacs-anki-elisp--db))
         (days (alist-get (or period 2) emacs-anki-elisp--stats-period-days))
         (cutoff (and days
                      (* 1000 (- (emacs-anki-elisp-db-day-cutoff db)
                                 (* days 86400))))))
    (mapcar (lambda (row)
              `((id . ,(nth 0 row)) (ease . ,(nth 1 row))
                (lastIvl . ,(nth 2 row)) (type . ,(nth 3 row))))
            (if cutoff
                (sqlite-select (emacs-anki-elisp-db-handle db)
                               "select id, ease, lastIvl, type from revlog \
where id >= ? order by id"
                               (list cutoff))
              (sqlite-select (emacs-anki-elisp-db-handle db)
                             "select id, ease, lastIvl, type from revlog order by id")))))

(defun emacs-anki-elisp--stats-report (args)
  "Answer `stats_report' for ARGS from the review log.

The bridge returns a page Anki rendered.  This backend has no Anki to render
one, so it reports the figures directly -- which is also the answer to the
question the rendered page cannot be asked: what the mature retention is.

The `period' in ARGS is honoured rather than ignored: a report that silently
covers a different span than the one asked for is wrong in a way the reader
cannot see."
  (let* ((entries (emacs-anki-elisp--revlog (alist-get 'period args)))
         (r (emacs-anki-stats-retention entries))
         (crt (emacs-anki-elisp-db-crt (emacs-anki-elisp--db)))
         (days (emacs-anki-stats-daily entries crt))
         (rate (lambda (key total)
                 (let ((v (plist-get r key)))
                   (if v (format "%.0f%% of %d" (* 100 v) (plist-get r total))
                     "no reviews")))))
    (concat "<h2>Retention</h2>"
            (format "<p>Young: %s</p>" (funcall rate :young-rate :young-total))
            (format "<p>Mature: %s</p>" (funcall rate :mature-rate :mature-total))
            "<h2>History</h2>"
            (format "<pre>%s</pre>" (emacs-anki-heatmap-render
                                   days (lambda (day)
                                          (emacs-anki-stats-day-label day crt)))))))

;;; Sync

(defun emacs-anki-elisp--sync-login (args)
  "Answer `sync_login' for ARGS by exchanging credentials for a host key.

Returns the shape the caller checks -- whether a key came back -- and not the
key itself.  A host key is a bearer credential for the account, and there is
no reason for it to travel back through the RPC layer and into whatever a
caller decides to log."
  (emacs-anki-elisp-sync--assert-endpoint-usable)
  (emacs-anki-elisp-sync-with-credentials
    (let ((key (emacs-anki-elisp-sync-login (or (alist-get 'email args) "")
                                            (or (alist-get 'password args) ""))))
      `((ok . ,(and key t))))))

(defconst emacs-anki-elisp--content-tables '("cards" "notes" "revlog")
  "Tables whose contents a full download would destroy.

Cards alone are not the answer.  A collection part-way through an import, or
one whose cards were deleted but whose notes remain, holds work that took
longer to make than the cards did -- and a download replaces all of it.")

(defun emacs-anki-elisp--collection-empty-p ()
  "Return non-nil when there is nothing here that a download would destroy.

An absent file is empty: that is the first sync of a new install, and it has
to be allowed to fetch.

A collection that cannot be read is **not** empty -- the error propagates.
It used to be swallowed, so a desktop Anki collection at schema 18 read as
empty, decided a full download, and was replaced.  For an operation with no
undo, the answer to \"I cannot tell\" has to be no."
  (let ((path (and (boundp 'emacs-anki-collection-path) emacs-anki-collection-path)))
    (or (null path) (string-empty-p path) (not (file-exists-p path))
        (let ((handle (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))))
          (cl-every (lambda (table)
                      (zerop (or (caar (sqlite-select
                                        handle
                                        (format "select count(*) from %s" table)))
                                 0)))
                    emacs-anki-elisp--content-tables)))))

(defun emacs-anki-elisp--local-stamps ()
  "Return (MOD SCM) from the held collection, or (nil nil) when there is no file.

A file that exists but cannot be read signals rather than reporting nil
stamps: nil compares equal to a missing server stamp, which would read as
\"nothing to do\" for a collection nobody could open."
  (let ((path (and (boundp 'emacs-anki-collection-path) emacs-anki-collection-path)))
    (if (or (null path) (string-empty-p path) (not (file-exists-p path)))
        (list nil nil)
      (let ((row (car (sqlite-select
                       (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                       "select mod, scm from col"))))
        (list (nth 0 row) (nth 1 row))))))

(defconst emacs-anki-elisp--pending-usn -1
  "Update sequence number Anki writes on a row changed locally and not yet sent.
A sync replaces it with the number the server assigns.")

(defun emacs-anki-elisp--collection-exists-p ()
  "Return non-nil when there is a collection file at the configured path."
  (let ((path (and (boundp 'emacs-anki-collection-path) emacs-anki-collection-path)))
    (and path (not (string-empty-p path)) (file-exists-p path))))

(defun emacs-anki-elisp--pending-local-changes-p ()
  "Return how many rows the collection holds that no server has taken.

Nil when there are none, not zero: zero is true in Lisp, and a predicate
answering it would have every caller believe there was something waiting.

An incremental sync sends these rows.  A full download does not: it replaces
the file they are in, and they would be lost -- so finding them is what makes
refusing that download possible.

Studying is what creates them: a card answered here and the review written
for it are both marked as changed here and not yet sent.  Counting rather
than merely answering yes lets the refusal say how much is waiting, which is
the difference between a warning and a number the user can weigh."
  (let ((handle (emacs-anki-elisp-db-handle (emacs-anki-elisp--db)))
        (total 0))
    (dolist (table '("cards" "notes" "revlog" "graves"))
      (setq total (+ total
                     (or (caar (sqlite-select
                                handle
                                (format "select count(*) from %s where usn = ?" table)
                                (list emacs-anki-elisp--pending-usn)))
                         0))))
    (and (> total 0) total)))

(defun emacs-anki-elisp--sync-incrementally (key session meta)
  "Exchange only what changed with the server, and apply it.

The seven steps run with one transaction around everything they write, so an
interruption anywhere leaves the collection as it was.  The sanity check at
the end is the server's chance to say the two sides have diverged; when it
does, the rollback is the whole point, because the alternative is a
collection that is neither the one that was here nor the one over there."
  (let* ((db (emacs-anki-elisp--db))
         (min-usn (or (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                           "select usn from col"))
                      0))
         (server-usn (or (alist-get 'usn meta) 0))
         ;; Whose configuration wins.  Hardcoded false while this backend
         ;; could only download; now it is the question it always was.
         (newer (> (or (nth 0 (emacs-anki-elisp--local-stamps)) 0)
                   (or (alist-get 'mod meta) 0)))
         (pulled 0)
         (sent 0)
         ;; Everything the server has, fetched before the collection is opened
         ;; for writing.  A request made inside the transaction is time the
         ;; collection is locked against everything else, and how many chunk
         ;; requests there are is the server's decision rather than this
         ;; side's.  Only the sanity check and `finish' have to stay inside,
         ;; because the counts they carry are of the applied state.
         (graves (emacs-anki-elisp-sync-start key session min-usn newer))
         (changes
          (progn
            ;; Skipped entirely when there is nothing to delete, which is what
            ;; a real client does: it goes straight from `start' to
            ;; `applyChanges'.
            (when (emacs-anki-elisp-sync-collect-pending-graves-p db)
              (emacs-anki-elisp-sync-send-graves
               key session (emacs-anki-elisp-sync-collect-graves db)))
            (emacs-anki-elisp-sync-exchange-changes
             key session
             (emacs-anki-elisp-sync-collect-changes db server-usn :newer newer))))
         (chunks (emacs-anki-elisp-sync-chunks key session))
         ;; Collected after the server's deletions are known, and excluding
         ;; them: uploading a row the server has just deleted would put it
         ;; back, and the two sides would then disagree about a row that does
         ;; not exist.
         (ours (emacs-anki-elisp-sync-collect-chunks
                db server-usn :excluding graves :always t)))
    (dolist (chunk ours)
      (cl-incf sent (+ (length (alist-get 'cards chunk))
                       (length (alist-get 'notes chunk))
                       (length (alist-get 'revlog chunk))))
      (emacs-anki-elisp-sync-send-chunk key session chunk))
    (emacs-anki-elisp-db-transaction
     db
     (lambda ()
       (emacs-anki-elisp-sync-apply-graves db graves)
       (emacs-anki-elisp-sync-apply-changes db changes)
       (dolist (chunk chunks)
         (emacs-anki-elisp-sync-apply-cards
          db (append (alist-get 'cards chunk) nil))
         (emacs-anki-elisp-sync-apply-notes
          db (append (alist-get 'notes chunk) nil))
         (emacs-anki-elisp-sync-apply-revlog
          db (append (alist-get 'revlog chunk) nil))
         (cl-incf pulled (+ (length (alist-get 'cards chunk))
                            (length (alist-get 'notes chunk))
                            (length (alist-get 'revlog chunk)))))
       ;; After the server's rows, so a row it sent back is not stamped as
       ;; ours, and before the sanity check, so the counts are of the state
       ;; both sides now believe in.
       (emacs-anki-elisp-sync-apply-stamp-uploaded db server-usn)
       (emacs-anki-elisp-sync-sanity-check
        key session (emacs-anki-elisp-sync-apply-counts db))
       (emacs-anki-elisp-sync-apply-finish
        db (emacs-anki-elisp-sync-finish key session) server-usn)))
    `((status . "synced") (rows . ,pulled) (sent . ,sent))))

(defun emacs-anki-elisp--sync-media (key session)
  "Bring the collection's media down.  Return a plist of what changed.

`:downloaded' and `:removed'.  Signals when the exchange fails, which the
caller turns into a note beside the collection's own result rather than over
the top of it."
  (let ((media (emacs-anki-elisp-media-open (emacs-anki-elisp--collection-path)))
        (downloaded 0)
        (removed 0)
        (uploaded 0)
        (moved nil))
    (unwind-protect
        (let ((server-usn (emacs-anki-elisp-sync-media-begin key session))
              (highest (emacs-anki-elisp-media-last-usn media))
              (wanted nil))
          (when (/= server-usn highest)
            (setq moved t)
            ;; The server reports in pages, and the page after the last one is
            ;; empty.  Asking once would leave a collection missing whatever
            ;; did not fit.
            (let ((more t))
              (while more
                (let ((changes (emacs-anki-elisp-sync-media-changes
                                key session highest)))
                  (if (null changes)
                      (setq more nil)
                    (dolist (change changes)
                      (let ((name (nth 0 change))
                            (usn (nth 1 change))
                            (checksum (nth 2 change)))
                        (setq highest (max highest (or usn 0)))
                        (cond
                         ;; No checksum means the file was deleted there.
                         ((null checksum)
                          (emacs-anki-elisp-media-remove media name)
                          (cl-incf removed))
                         ;; Already held, and the same file.
                         ((equal (emacs-anki-elisp-media-checksum media name)
                                 checksum))
                         (t (push (cons name checksum) wanted)))))))))
            (setq wanted (nreverse wanted))
            (while wanted
              (let* ((batch (seq-take wanted emacs-anki-elisp-sync-media-batch))
                     (archive (emacs-anki-elisp-sync-media-download
                               key session (mapcar #'car batch)))
                     (entries (emacs-anki-elisp-zip-entries archive))
                     ;; The archive names its entries by index and carries the
                     ;; real filenames in `_meta'.
                     (meta (json-parse-string
                            (or (cdr (assoc "_meta" entries)) "{}")
                            :object-type 'alist))
                     (stored nil))
                (dolist (pair meta)
                  (let* ((name (cdr pair))
                         (bytes (cdr (assoc (symbol-name (car pair)) entries)))
                         (checksum (cdr (assoc name batch))))
                    (when (and bytes checksum)
                      (emacs-anki-elisp-media-store media name bytes checksum)
                      (push name stored)
                      (cl-incf downloaded))))
                ;; The server stops filling an archive at a size, so it may
                ;; hold only some of the files asked for.  Those that came
                ;; are done with; the rest are asked for again.  A batch of
                ;; which none came is given up, or it would be asked for
                ;; for ever.
                (setq wanted (if stored
                                 (seq-remove (lambda (want) (member (car want) stored))
                                             wanted)
                               (seq-drop wanted (length batch))))))
            (emacs-anki-elisp-media-set-last-usn media highest))
          ;; Then whatever this folder holds that the server does not.  Not
          ;; inside the branch above: a server with nothing new to send can
          ;; still be missing every file a user has just copied in.
          (let ((local (emacs-anki-elisp-media-local-changes media)))
            (when local (setq moved t))
            (while local
              (let* ((batch (seq-take local emacs-anki-elisp-sync-media-batch))
                     (answer (emacs-anki-elisp-sync-media-upload
                              key session
                              (emacs-anki-elisp-media-archive media batch))))
                (setq local (seq-drop local emacs-anki-elisp-sync-media-batch))
                (cl-incf uploaded (car answer))
                ;; Recorded only once the server has them.  A file marked as
                ;; sent before the request succeeded is one no later sync
                ;; would ever send.
                (dolist (change batch)
                  (if (cdr change)
                      (emacs-anki-elisp-media-note-sent media (car change)
                                                        (cdr change))
                    (emacs-anki-elisp-media-remove media (car change))))
                (emacs-anki-elisp-media-set-last-usn media (cdr answer)))))
          (when moved
            (let ((verdict (emacs-anki-elisp-sync-media-sanity
                            key session (emacs-anki-elisp-media-count media))))
              (unless (equal verdict "OK")
                ;; What the server disagreed about is this backend's record of
                ;; what it holds, so that is what gets thrown away.  The files
                ;; stay; they are the user's.
                (emacs-anki-elisp-media-forget-all media)
                (signal 'emacs-anki-sync-failed
                        (list "The server and this machine disagree about which \
media files are here, so the local media record was rebuilt.  The next sync \
will fetch them again")))))
          (list :downloaded downloaded :removed removed :uploaded uploaded))
      (emacs-anki-elisp-media-close media))))

(defun emacs-anki-elisp--sync-with-media (key session reply)
  "Run a media sync and fold what happened into REPLY.

A media failure is reported beside the collection's result rather than raised
over it.  Losing a review is losing study history; a missing image is a card
with a gap in it, and the two do not share an outcome."
  (condition-case err
      (let ((outcome (emacs-anki-elisp--sync-media key session)))
        (append reply
                `((mediaDownloaded . ,(plist-get outcome :downloaded))
                  (mediaRemoved . ,(plist-get outcome :removed))
                  (mediaUploaded . ,(plist-get outcome :uploaded)))))
    (error (append reply `((mediaError . ,(error-message-string err)))))))

(defun emacs-anki-elisp--sync-run (args)
  "Answer `sync_run' for ARGS.

Downloads when the server's copy is the one to take, and **names** the cases
it cannot serve rather than doing something close to them.  An incremental
sync approximated by a full download would discard whatever the user changed
locally, which is the opposite of what they asked for."
  (emacs-anki-elisp-sync--assert-endpoint-usable)
  (let* ((key (emacs-anki-elisp-sync-with-credentials
                (emacs-anki-elisp-sync-login (or (alist-get 'email args) "")
                                             (or (alist-get 'password args) ""))))
         (session (emacs-anki-elisp-sync-session-key))
         (meta (emacs-anki-elisp-sync-meta key session))
         (stamps (emacs-anki-elisp--local-stamps))
         (empty (emacs-anki-elisp--collection-empty-p))
         (decision (emacs-anki-elisp-sync--decide meta (nth 0 stamps) (nth 1 stamps)
                                                  empty)))
    (pcase decision
      ('no-changes
       ;; Media still, because a collection that is current can be missing
       ;; every image in it.
       (emacs-anki-elisp--sync-with-media key session '((status . "no-changes"))))
      ('full-download
       ;; An incremental sync carries local changes now.  A download does not
       ;; -- it replaces the file, and rows that reached nobody go with it --
       ;; so the guard that once refused every sync lives here, on the one
       ;; path where it is still true.
       ;;
       ;; This is not a theoretical case.  A collection whose cards and notes
       ;; were all deleted here holds nothing but deletions, counts as empty,
       ;; and is therefore exactly the collection a download is offered for.
       ;; Asked only of a collection that exists.  The first sync of an
       ;; install that holds nothing is a download too, and there is no file
       ;; to have unsent rows in.
       (let ((pending (and (emacs-anki-elisp--collection-exists-p)
                           (emacs-anki-elisp--pending-local-changes-p))))
         (when pending
           (signal 'emacs-anki-sync-failed
                   (list (format "%d row%s here have not reached a server, and \
taking the server's copy would replace the file they are in.  Sync \
incrementally first, which sends them; a download is only safe once nothing \
is waiting"
                                 pending (if (= pending 1) "" "s"))))))
       ;; Release the handle first: the file is about to be replaced under it.
       (emacs-anki-elisp-close)
       (emacs-anki-elisp-sync-download key session
                                       (emacs-anki-elisp--collection-path))
       (emacs-anki-elisp--sync-with-media key session '((status . "downloaded"))))
      ('normal-sync-required
       ;; Media after the collection, and only after it commits: which files
       ;; are needed is a question about a collection whose state would
       ;; otherwise be unknown.
       (emacs-anki-elisp--sync-with-media
        key session (emacs-anki-elisp--sync-incrementally key session meta)))
      ('full-sync-required
       (signal 'emacs-anki-sync-failed
               (list "The schemas differ and both sides hold cards, so one copy \
has to be chosen over the other.  The pure Emacs backend cannot upload yet; to \
take the server's copy and lose local changes, move the collection aside and \
sync again")))
)))

;;; Studying

(defconst emacs-anki-elisp--study-ratings
  '((1 . :again) (2 . :hard) (3 . :good) (4 . :easy))
  "The button the frontend sends, and the rating the scheduler names.")

(defconst emacs-anki-elisp--study-rating-labels
  '((1 "again" "Again") (2 "hard" "Hard") (3 "good" "Good") (4 "easy" "Easy"))
  "Each button's number, the name the frontend keys on, and its label.")

(defun emacs-anki-elisp--study-deck-id (db name)
  "Return the id of the deck called NAME in DB, or nil for no deck at all.

An empty name is not a missing deck: it is the whole collection, which is
what the frontend sends before the user has chosen one."
  (when (and name (not (string-empty-p name)))
    (let ((found nil))
      (dolist (entry (emacs-anki-elisp-db-decks db) found)
        (when (and (not found) (equal (alist-get 'name (cdr entry)) name))
          (setq found (string-to-number (symbol-name (car entry))))))
      (unless found
        (user-error "No deck named %s in this collection" name))
      found)))

(defun emacs-anki-elisp--study-note (db note-id)
  "Return NOTE-ID's notetype id, field contents and tags from DB."
  ;; Read as bytes: the card editor sends these fields back, and a carriage
  ;; return decoded as a newline would be stored as one.
  (let ((row (mapcar (lambda (value)
                       (if (stringp value) (emacs-anki-elisp-db-text value) value))
                     (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                         "select mid, cast(flds as blob), \
cast(tags as blob) from notes where id = ?"
                                         (list note-id))))))
    (unless row
      (error "Card %s points at note %s, which this collection does not hold"
             note-id note-id))
    (list :model-id (nth 0 row)
          ;; Anki joins a note's fields with U+001F.  `split-string' without
          ;; OMIT-NULLS keeps an empty field in its place, which matters:
          ;; dropping it would shift every field after it by one.
          :fields (split-string (or (nth 1 row) "") (string 31))
          :tags (split-string (or (nth 2 row) "") " " t))))

(defun emacs-anki-elisp--study-field-alist (model contents)
  "Pair MODEL's field names with CONTENTS, in the notetype's own order."
  (let ((names (mapcar (lambda (field) (alist-get 'name field))
                       (sort (copy-sequence (alist-get 'flds model))
                             (lambda (a b) (< (or (alist-get 'ord a) 0)
                                              (or (alist-get 'ord b) 0))))))
        (result nil))
    (dolist (name names (nreverse result))
      (push (cons name (or (pop contents) "")) result))))

(defun emacs-anki-elisp--notes-info-batch (db raw-ids)
  "Return `notes_info' rows from DB for RAW-IDS using batched SQLite queries.
Parses `col.models' once and fetches notes and cards in chunks of 500 IDs
instead of issuing 3 queries + 1 JSON parse per note."
  (let* ((handle (emacs-anki-elisp-db-handle db))
         (unique-ids (let ((seen (make-hash-table :test 'eql))
                           (acc nil))
                       (dolist (id raw-ids (nreverse acc))
                         (when (and (numberp id) (not (gethash id seen)))
                           (puthash id t seen)
                           (push id acc))))))
    (if (null unique-ids)
        (make-list (length raw-ids) nil)
      (let* ((models (emacs-anki-elisp-db-models db))
             (model-cache (make-hash-table :test 'eql))
             (notes-by-id (make-hash-table :test 'eql :size (length unique-ids)))
             (cards-by-nid (make-hash-table :test 'eql :size (length unique-ids)))
             (chunk-size 500)
             (rest unique-ids))
        (while rest
          (let* ((chunk (let ((c nil) (n 0))
                          (while (and rest (< n chunk-size))
                            (push (pop rest) c)
                            (cl-incf n))
                          (nreverse c)))
                 (placeholders (mapconcat (lambda (_) "?") chunk ",")))
            (dolist (row (sqlite-select
                          handle
                          (format "select id, mid, flds, tags from notes where id in (%s)"
                                  placeholders)
                          chunk))
              (puthash (nth 0 row) row notes-by-id))
            (dolist (crow (sqlite-select
                           handle
                           (format "select nid, id from cards where nid in (%s) order by nid, id"
                                   placeholders)
                           chunk))
              (push (nth 1 crow) (gethash (nth 0 crow) cards-by-nid)))))
        (mapcar
         (lambda (raw-id)
           (when (numberp raw-id)
             (condition-case nil
                 (let ((row (gethash raw-id notes-by-id)))
                   (when row
                     (let* ((mid (nth 1 row))
                            (meta (or (gethash mid model-cache)
                                      (let ((m (emacs-anki-elisp-db--by-id models mid)))
                                        (when m
                                          (let* ((mname (or (alist-get 'name m) ""))
                                                 (fnames (mapcar (lambda (f) (alist-get 'name f))
                                                                 (sort (copy-sequence (alist-get 'flds m))
                                                                       (lambda (a b)
                                                                         (< (or (alist-get 'ord a) 0)
                                                                            (or (alist-get 'ord b) 0))))))
                                                 (entry (cons mname fnames)))
                                            (puthash mid entry model-cache)
                                            entry))))))
                       (when meta
                         (let* ((contents (split-string (or (nth 2 row) "") (string 31)))
                                (tags (split-string (or (nth 3 row) "") " " t))
                                (order -1)
                                (fields (mapcar (lambda (fname)
                                                  (cl-incf order)
                                                  (cons (intern fname)
                                                        `((value . ,(or (pop contents) ""))
                                                          (order . ,order))))
                                                (cdr meta))))
                           `((noteId . ,raw-id)
                             (modelName . ,(car meta))
                             (tags . ,tags)
                             (fields . ,fields)
                             (cards . ,(nreverse (copy-sequence (gethash raw-id cards-by-nid))))))))))
               (error nil))))
         raw-ids)))))

(defun emacs-anki-elisp--notes-info (args)
  "Answer `notes_info' for ARGS: fields, tags and notetype per note id.

ARGS carries `notes', a list of note ids.  A requested id that does not
resolve -- not a number, or no such note in the collection -- answers
nil at that position rather than being skipped, so the reply still lines
up positionally with the ids that were asked for, the same as the
bridge's own `notes_info' (`scripts/emacs_anki_bridge.py')."
  (emacs-anki-elisp--notes-info-batch (emacs-anki-elisp--db)
                                      (alist-get 'notes args)))

(defun emacs-anki-elisp--study-template (model ord)
  "Return the template MODEL uses for a card at ORD.

A cloze notetype has one template however many deletions a note carries, and
indexing it by the card's ordinal would run off the end on the second cloze."
  (let ((templates (alist-get 'tmpls model)))
    (if (eql (alist-get 'type model) 1)
        (car templates)
      (or (nth ord templates)
          (error "This notetype has no template %d" ord)))))

(defun emacs-anki-elisp--study-interval-label (seconds)
  "Return SECONDS as the interval label an answer button shows.

The thresholds are Anki's, read off its own labels: under a day it shows
minutes with a leading `<', then whole days to a month, then months to a
year, then years.  A month is a twelfth of a year, which is what makes 228
days read as 7.5mo the way Anki prints it."
  (let ((days (/ (float seconds) 86400)))
    (cond
     ((< days 1) (format "<%dm" (max 1 (ceiling (/ (float seconds) 60)))))
     ((< days 30) (format "%dd" (round days)))
     ((< days 365) (format "%.1fmo" (/ days (/ 365.0 12))))
     (t (format "%.1fy" (/ days 365.0))))))

(defun emacs-anki-elisp--study-answer-options (db card-id)
  "Return the answer buttons for CARD-ID in DB, each with its own interval.

Every label is the scheduler's actual answer for that button, obtained by
scheduling the card four times and writing none of them.  A fixed table would
be a guess shown to the user at the moment they are deciding."
  (let* ((row (car (sqlite-select
                    (emacs-anki-elisp-db-handle db)
                    "select did, data from cards where id = ?" (list card-id))))
         (settings (emacs-anki-elisp-study-parameters db (nth 0 row)))
         (memory (emacs-anki-elisp-sched-memory-state (nth 1 row)))
         (now (truncate (float-time))))
    (mapcar
     (lambda (entry)
       (let* ((ease (nth 0 entry))
              (scheduled (apply #'emacs-anki-elisp-sched-answer
                                :memory-state memory
                                :rating (alist-get ease emacs-anki-elisp--study-ratings)
                                :now now
                                (append
                                 (when (plist-get settings :desired-retention)
                                   (list :desired-retention
                                         (plist-get settings :desired-retention)))
                                 (when (plist-get settings :parameters)
                                   (list :parameters
                                         (plist-get settings :parameters)))))))
         `((ease . ,ease)
           (rating . ,(nth 1 entry))
           (label . ,(nth 2 entry))
           (interval . ,(emacs-anki-elisp--study-interval-label
                         (- (plist-get scheduled :due-seconds) now))))))
     emacs-anki-elisp--study-rating-labels)))

(defun emacs-anki-elisp--card-detail (db card-id)
  "Return what is known about CARD-ID in DB, as the alist both card readers share.

`study_next' adds its buttons and counts to this, and `browser_card' adds the
deck and queue.  A card that is not there is refused with Anki's own `No such
card' wording, which AnkiConnect's `cardsInfo' recognises.  Rendering may
signal, and it is allowed to: a template this backend cannot handle is
reported by name rather than shown as a card with a hole in it."
  (let* ((row (or (car (sqlite-select
                        (emacs-anki-elisp-db-handle db)
                        "select nid, did, ord, flags from cards where id = ?"
                        (list card-id)))
                  (user-error "No such card: %s" card-id)))
         (note (emacs-anki-elisp--study-note db (nth 0 row)))
         (model (emacs-anki-elisp-db-model db (plist-get note :model-id)))
         (cloze (eql (alist-get 'type model) 1))
         (ord (nth 2 row))
         (template (emacs-anki-elisp--study-template model ord))
         (fields (emacs-anki-elisp--study-field-alist model (plist-get note :fields)))
         (tags (plist-get note :tags))
         (rendered (emacs-anki-elisp-render
                    :question-template (alist-get 'qfmt template)
                    :answer-template (alist-get 'afmt template)
                    :fields fields
                    :css (alist-get 'css model)
                    :cloze-ordinal (and cloze (1+ ord))))
         (front (plist-get rendered :question))
         (back (plist-get rendered :answer))
         (typed (and (string-match "\\[\\[type:\\(.*?\\)\\]\\]" front)
                     (match-string 1 front))))
    `((cardId . ,card-id)
      (noteId . ,(nth 0 row))
      (deckId . ,(nth 1 row))
      (ord . ,ord)
      (cardType . ,(if cloze "cloze" "basic"))
      (clozeIndex . ,(and cloze (1+ ord)))
      (noteType . ,(alist-get 'name model))
      (typedAnswerRequired . ,(and typed t))
      (typedAnswerPrompt . ,(or typed ""))
      (typedAnswerExpected . ,(if typed (or (cdr (assoc typed fields)) "") ""))
      (flag . ,(logand (or (nth 3 row) 0) 7))
      (marked . ,(and (member "marked" (mapcar #'downcase tags)) t))
      (leech . ,(and (member "leech" (mapcar #'downcase tags)) t))
      (fields . ,fields)
      (tags . ,tags)
      (front . ,front)
      (back . ,back)
      ;; Media is a separate endpoint family this backend does not serve, so
      ;; there is nothing to play rather than something omitted.
      (questionAudio . ,nil)
      (answerAudio . ,nil)
      (replayQuestionAudioOnAnswer . ,nil))))

(defun emacs-anki-elisp--study-payload (db card remaining)
  "Return the study reply for CARD in DB, with REMAINING already counted.

CARD is what the queue answered."
  (let ((card-id (plist-get card :card-id)))
    (append (emacs-anki-elisp--card-detail db card-id)
            `((ansButtonCount . ,(length emacs-anki-elisp--study-rating-labels))
              (answerOptions . ,(emacs-anki-elisp--study-answer-options db card-id))
              (remaining . ((newCount . ,(plist-get remaining :new))
                            (lrnCount . ,(plist-get remaining :learning))
                            (revCount . ,(plist-get remaining :review))))))))

(defun emacs-anki-elisp--browser-card (args)
  "Answer `browser_card' for ARGS' `cardId' in the shape the bridge uses.

The card's detail plus its deck, by name, and its queue.  `fields' is keyed by
symbol, as the bridge's own object decodes: `emacs-anki-palace' and the org
sync both read it that way."
  (let* ((db (emacs-anki-elisp--db))
         (card-id (alist-get 'cardId args)))
    (unless (integerp card-id)
      (user-error "browser_card needs a card id"))
    (let* ((detail (emacs-anki-elisp--card-detail db card-id))
           (row (car (sqlite-select (emacs-anki-elisp-db-handle db)
                                    "select queue from cards where id = ?"
                                    (list card-id)))))
      (append
       (mapcar (lambda (entry)
                 (if (eq (car entry) 'fields)
                     (cons 'fields (mapcar (lambda (field)
                                             (cons (intern (car field)) (cdr field)))
                                           (cdr entry)))
                   entry))
               detail)
       `((deck . ,(or (alist-get 'name (emacs-anki-elisp-db-deck
                                        db (alist-get 'deckId detail)))
                      ""))
         (queue . ,(nth 0 row)))))))

(defun emacs-anki-elisp--study-next (args)
  "Answer `study_next' for ARGS, or nil when nothing is due."
  (let* ((db (emacs-anki-elisp--db))
         (deck-id (emacs-anki-elisp--study-deck-id db (alist-get 'deckName args)))
         (card (emacs-anki-elisp-queue-next db :deck-id deck-id)))
    (when card
      (emacs-anki-elisp--study-payload db card (plist-get card :remaining)))))

(defun emacs-anki-elisp--study-answer (args)
  "Answer `study_answer' for ARGS and reply with whatever comes next.

The button is checked before the collection is touched.  A number outside one
to four is not a rating, and scheduling something with it would write a
review nobody can read back."
  (let* ((db (emacs-anki-elisp--db))
         (card-id (alist-get 'cardId args))
         (ease (alist-get 'ease args))
         (rating (alist-get ease emacs-anki-elisp--study-ratings)))
    (unless rating
      (user-error "Ease %s is not a button; Anki has 1 to 4" ease))
    (let* ((handle (emacs-anki-elisp-db-handle db))
           (snap (car (sqlite-select
                       handle
                       "select type, queue, due, ivl, factor, reps, lapses, left, mod, usn, data from cards where id = ?"
                       (list card-id))))
           (last-rev (or (caar (sqlite-select handle "select max(id) from revlog")) 0)))
      (emacs-anki-elisp-study-answer db card-id rating)
      (when snap
        (push (list :path (emacs-anki-elisp-db-path db)
                    :card-id card-id
                    :card-row snap
                    :after-rev last-rev)
              emacs-anki-elisp--undo-stack)))
    (emacs-anki-elisp--study-next args)))

(defun emacs-anki-elisp--study-undo (_args)
  "Answer `study_undo', restoring the last answered card and removing its revlog."
  (let* ((db (emacs-anki-elisp--db))
         (path (emacs-anki-elisp-db-path db))
         (entry (and emacs-anki-elisp--undo-stack
                     (equal (plist-get (car emacs-anki-elisp--undo-stack) :path) path)
                     (pop emacs-anki-elisp--undo-stack))))
    (if (not entry)
        nil
      (let ((handle (emacs-anki-elisp-db-handle db))
            (cid (plist-get entry :card-id))
            (row (plist-get entry :card-row))
            (after-rev (plist-get entry :after-rev)))
        (with-sqlite-transaction handle
          (sqlite-execute
           handle
           "update cards set type=?, queue=?, due=?, ivl=?, factor=?, reps=?, lapses=?, left=?, mod=?, usn=?, data=? where id=?"
           (append row (list cid)))
          (sqlite-execute
           handle
           "delete from revlog where cid = ? and id > ?"
           (list cid after-rev)))
        t))))

;;; Editing

(defun emacs-anki-elisp--note-update (args)
  "Answer `note_update' for ARGS.

ARGS carries `noteId', `fields' -- an alist of field name to new text -- and
`tags'.  Answers t, as the bridge does.

A refusal is raised rather than answered.  Telling a card editor that an edit
worked when it wrote nothing is the one outcome it cannot recover from: it
closes the buffer, and the text is gone."
  (let ((note-id (alist-get 'noteId args)))
    (unless (integerp note-id)
      (user-error "note_update needs a note id"))
    (apply #'emacs-anki-elisp-note-update
           (emacs-anki-elisp--db) note-id
           (append
            (when (assq 'fields args) (list :fields (alist-get 'fields args)))
            ;; Present and empty is a request to clear them; absent is not.
            (when (assq 'tags args) (list :tags (alist-get 'tags args)))))
    t))

(defun emacs-anki-elisp--tags-from-args (args key)
  "Return the list of tag strings ARGS carries under KEY.
Empty or absent is refused: a tag RPC with no tags to add or remove
is a programming error on the caller's side, and silently answering
it would leave the caller thinking the operation was a no-op when
it was actually a missed call."
  (let ((raw (alist-get key args)))
    (cond
     ((null raw)
      (user-error "%s must be a non-empty list" key))
     ((and (consp raw) (cl-every #'stringp raw))
      (let ((cleaned (delete "" (mapcar (lambda (s) (or (and (stringp s) s) "")) raw))))
        (unless cleaned
          (user-error "%s must be a non-empty list" key))
        cleaned))
     (t
      (user-error "%s must be a list of strings" key)))))

(defun emacs-anki-elisp--tag-target-note-ids (db args)
  "Return the distinct note ids ARGS names, in the order it names them.

`noteIds' wins when it is a non-empty list, the way the bridge's own
`_note_ids_from_args' reads it; otherwise `cardIds' or `cardId' is mapped to
the notes the cards belong to -- the study screen, the card view and the
browser all send card ids and never note ids.  The card ids are read as every
other card API reads them (`emacs-anki-elisp--card-ids') and looked up through
one JSON array rather than a bound variable each, which SQLite caps.  A card
id no card has is refused rather than skipped: skipping it would answer for
fewer notes than were asked about."
  (let ((note-ids (alist-get 'noteIds args)))
    (if (and (consp note-ids) (cl-every #'integerp note-ids))
        (delete-dups (copy-sequence note-ids))
      (let ((card-ids (emacs-anki-elisp--card-ids args))
            (owners (make-hash-table)))
        (dolist (row (sqlite-select
                      (emacs-anki-elisp-db-handle db)
                      "select id, nid from cards where id in (select value from json_each(?))"
                      (list (json-serialize (vconcat card-ids)))))
          (puthash (car row) (cadr row) owners))
        (delete-dups
         (mapcar (lambda (card-id)
                   (or (gethash card-id owners)
                       (user-error "No card %s in this collection" card-id)))
                 card-ids))))))

(defun emacs-anki-elisp--tags-edit (args edit)
  "Apply EDIT to the tags of every note ARGS names; answer as the bridge does.

EDIT takes a note's current tags and the requested ones and answers the tags
the note should carry.  A note whose tags EDIT leaves unchanged is not
written: rewriting it would bump `mod' and `usn' and queue an upload of a row
the server already holds in exactly that state.  The answer is the bridge's
`{count, noteIds, tags}', `count' being the notes actually changed.

Every note is checked to exist before any is written, so a refusal part-way
through the list does not leave the list half applied."
  (let* ((db (emacs-anki-elisp--db))
         (tags (emacs-anki-elisp--tags-from-args args 'tags))
         (note-ids (emacs-anki-elisp--tag-target-note-ids db args))
         (current (mapcar
                   (lambda (note-id)
                     (let ((row (car (sqlite-select
                                      (emacs-anki-elisp-db-handle db)
                                      "select cast(tags as blob) from notes where id = ?"
                                      (list note-id)))))
                       (unless row
                         (user-error "No note %s in this collection" note-id))
                       (split-string (or (emacs-anki-elisp-db-text (car row)) "")
                                     " " t)))
                   note-ids))
         (changed 0))
    (cl-mapc (lambda (note-id before)
               (let ((after (funcall edit before tags)))
                 (unless (equal after before)
                   (emacs-anki-elisp-note-update db note-id :tags after)
                   (cl-incf changed))))
             note-ids current)
    `((count . ,changed) (noteIds . ,note-ids) (tags . ,tags))))

(defun emacs-anki-elisp--note-tags-add (args)
  "Answer `note_tags_add' for ARGS.
ARGS carries `noteIds' or `cardIds' and `tags', the tag names to add to each
note.  Tags are compared ignoring case, as Anki compares them: adding `EMTAG'
to a note that holds `emtag' changes nothing.  The merged list is written
through `emacs-anki-elisp-note-update', which keeps `csum' and `mod' in step
with the tags and registers every tag it writes."
  (emacs-anki-elisp--tags-edit
   args
   (lambda (current tags)
     (let ((seen (make-hash-table :test 'equal))
           (added nil))
       (dolist (tag current)
         (puthash (downcase tag) t seen))
       (dolist (tag tags)
         (let ((key (downcase tag)))
           (unless (gethash key seen)
             (puthash key t seen)
             (push tag added))))
       (if added
           (append current (nreverse added))
         current)))))

(defun emacs-anki-elisp--note-tags-remove (args)
  "Answer `note_tags_remove' for ARGS.
ARGS carries `noteIds' or `cardIds' and `tags', the tag names to remove from
each note, matched ignoring case.  A tag takes its descendants with it, as in
Anki's `col.tags.bulk_remove': removing `parent' removes `parent::child' too,
though not `parentX'.  What is removed is the text given: `*', `_' and a
backslash are not patterns here.  Removing a tag a note does not carry is a
no-op that leaves the note unwritten."
  (emacs-anki-elisp--tags-edit
   args
   (lambda (current tags)
     (cl-remove-if (lambda (tag)
                     (cl-some (lambda (removed)
                                (or (string-equal-ignore-case tag removed)
                                    (string-prefix-p (concat removed "::") tag t)))
                              tags))
                   current))))

;;; Making and removing notes

(defun emacs-anki-elisp--note-type-spec-from-args (args)
  "Return the note type spec ARGS carries, the way the bridge's own
`_note_type_spec_from_args' resolves it for both `note_type_ensure' and
`note_create'.

Reads `spec' first, falling through to `noteTypeSpec', `notetypeSpec' and
`note_type_spec' -- the bridge falls through only when `spec' is `None',
so a present `spec' of any other value, even an empty string, never does.
Here JSON `null', a missing key, `{}' and `false' all parse to nil, so all
four fall through.  The bridge agrees for the first two and refuses the
last two; keeping them apart would change what nil means for every other
caller of this parser, so the divergence is measured and accepted.

Whatever key wins, the value is returned only when it is dict-shaped --
nil or a proper alist -- the way the bridge's own `isinstance(raw, dict)'
judges it; any other shape, a JSON array (a vector, parsed this way) or a
bare string among them, answers nil rather than being handed to code that
expects an alist, matching the bridge's own `return None' for a `spec'
that is present but not a dict -- which, being truthy, also correctly
never falls through here, the same as it does not there."
  (let ((raw (or (alist-get 'spec args) (alist-get 'noteTypeSpec args)
                 (alist-get 'notetypeSpec args) (alist-get 'note_type_spec args))))
    (and (or (null raw) (consp raw)) raw)))

(defun emacs-anki-elisp--note-create (args)
  "Answer `note_create' for ARGS the way the bridge answers it.

ARGS carries `deckId' or `deck' (a name, created when missing), the notetype
under `noteType', `notetype' or `model', `fields' and `tags', and may carry a
note type spec under `spec', `noteTypeSpec', `notetypeSpec' or
`note_type_spec' -- the same keys `_note_type_spec_from_args' reads in the
bridge -- which creates that note type first when the collection lacks it,
in the same transaction as the note.  When no explicit notetype name is
given, the spec's own `name'/`noteType'/`notetype' key resolves the way
`emacs-anki-elisp-notetype-name' resolves it (Python-`or' falsy-aware, then
NFCed and quote-stripped) -- deliberately *not* the bridge's own
`ensured.get(\"name\")' fallback, which is only Python-`.strip()'d: for an
ordinary name the two agree, but for a quoted or NFD spec name the bridge's
raw fallback fails to find the note type Anki actually fixed the name to
on creation, while this backend's fixed fallback finds it.  Measured,
accepted divergence -- see `emacs-anki-elisp-notetype-name'.  Answers
`noteId', `deckId', `noteType', `cardIds' and `cardsCreated', plus
`duplicate' -- Anki reports a duplicate first field without refusing it."
  (let* ((spec (emacs-anki-elisp--note-type-spec-from-args args))
         (name (or (alist-get 'noteType args) (alist-get 'notetype args)
                   (alist-get 'model args)
                   (and spec (emacs-anki-elisp-notetype-name spec))))
         (made (emacs-anki-elisp-note-create
                (emacs-anki-elisp--db)
                :deck-id (alist-get 'deckId args)
                :deck (alist-get 'deck args)
                :notetype name
                :notetype-spec spec
                :fields (alist-get 'fields args)
                :tags (alist-get 'tags args))))
    `((noteId . ,(plist-get made :note-id))
      (deckId . ,(plist-get made :deck-id))
      (noteType . ,(plist-get made :notetype))
      (cardIds . ,(plist-get made :card-ids))
      (cardsCreated . ,(plist-get made :cards-created))
      (duplicate . ,(plist-get made :duplicate)))))

(defun emacs-anki-elisp--json-bool (args key default)
  "Read KEY from ARGS as a boolean, the way the bridge's own `bool(...)' does.

`json-parse-string' gives back `:false-object's value for a JSON `false' --
nil when a caller asks for `:false-object nil', but `:false' by default, and
some callers use `:json-false' by convention -- and both of the latter are
non-nil keyword symbols, so testing an alist value for truthiness directly
reads a JSON `false' as true.  The bridge reads `updateTemplates'/`updateCss'
with `bool(args.get(k, True))', and Python's `bool' also treats `0'/`0.0'
and `\"\"' as false, the same as `False' or an absent key -- an explicit
`updateTemplates: 0' must skip the template update exactly as `false'
would, not apply it as a truthy value would.  Returns DEFAULT when KEY is
absent from ARGS."
  (if (assq key args)
      (emacs-anki-elisp-notetype--truthy-p (alist-get key args))
    default))

(defun emacs-anki-elisp--note-type-ensure (args)
  "Answer `note_type_ensure' for ARGS the way the bridge answers it.

The spec comes under `spec', `noteTypeSpec', `notetypeSpec' or
`note_type_spec' -- see `emacs-anki-elisp--note-type-spec-from-args', the
same resolution `note_create' shares; `updateTemplates' and `updateCss'
default to true.  A schema change is refused -- see
`emacs-anki-elisp-notetype-ensure'."
  (let* ((spec (emacs-anki-elisp--note-type-spec-from-args args))
         (db (emacs-anki-elisp--db)))
    (unless (consp spec)
      (user-error "spec (or noteTypeSpec) must be an object"))
    (let ((result (emacs-anki-elisp-db-transaction
                   db
                   (lambda ()
                     (emacs-anki-elisp-notetype-ensure
                      db spec
                      :update-templates (emacs-anki-elisp--json-bool args 'updateTemplates t)
                      :update-css (emacs-anki-elisp--json-bool args 'updateCss t))))))
      `((name . ,(plist-get result :name))
        (created . ,(plist-get result :created))
        (updated . ,(plist-get result :updated))
        (fieldCount . ,(plist-get result :field-count))
        (templateCount . ,(plist-get result :template-count))))))

(defun emacs-anki-elisp--note-types-list (_args)
  "Answer `note_types_list': every note type name.

Ordered ignoring case, which is how Anki's notetype table orders them, so
`apple' comes before `Basic'."
  (sort (mapcar (lambda (entry) (alist-get 'name (cdr entry)))
                (emacs-anki-elisp-db-models (emacs-anki-elisp--db)))
        (lambda (a b) (string< (downcase a) (downcase b)))))

(defun emacs-anki-elisp--note-type-fields (args)
  "Answer `note_type_fields' for ARGS: one note type's field names, in order.

The note type is named by `modelName' or `name', trimmed the bridge's way and
found ignoring case.  A missing or unknown name is refused: unlike
`emacs-anki-elisp-note--notetype' this never stands in the current note type,
because the caller asked about a particular one."
  (let* ((raw (or (alist-get 'modelName args) (alist-get 'name args)))
         (name (emacs-anki-elisp-note--bridge-trim (if raw (format "%s" raw) "")))
         (model (and (not (string-empty-p name))
                     (cdr (emacs-anki-elisp-db-find-named
                           (emacs-anki-elisp-db-models (emacs-anki-elisp--db))
                           name)))))
    (when (string-empty-p name)
      (user-error "modelName is required"))
    (unless model
      (user-error "Note type not found: %s" name))
    (emacs-anki-elisp-note--field-names model)))

(defun emacs-anki-elisp--can-add-field-text (value)
  "Return VALUE as the text the bridge's `str(value)' makes of it; null is empty."
  (cond ((memq value '(nil :null :json-null)) "")
        ((stringp value) value)
        (t (format "%s" value))))

(defun emacs-anki-elisp--can-add-fields (model given)
  "Return a new note's fields for MODEL, filled from GIVEN as AnkiConnect does.

A field is matched ignoring case and the first match wins; a name the note
type does not have is dropped, which is why `{\"Nope\": \"x\"}' is an empty
note rather than an error."
  (let ((names (emacs-anki-elisp-note--field-names model)))
    (mapcar (lambda (name)
              (let ((entry (cl-find-if
                            (lambda (field)
                              (string-equal-ignore-case (format "%s" (car field)) name))
                            (reverse given))))
                (if entry (emacs-anki-elisp--can-add-field-text (cdr entry)) "")))
            names)))

(defun emacs-anki-elisp--scoped-duplicate-state (db model deck fields options)
  "Return `empty', `duplicate' or `normal' for a note under OPTIONS' scope rules.

The bridge's `_note_duplicate_or_empty' for a `duplicateScope' of `deck' or
`checkAllModels': emptiness is Python's strip of the raw first field, not
Anki's markup-stripping test, no cloze check is made, and a duplicate is any
other note of the same checksum -- in the same note type unless
`checkAllModels' -- that has a card in the scope's decks.  The scope is the
note's own deck, or `duplicateScopeOptions.deckName' when it names one (a
name no deck has makes duplicates impossible), plus the decks beneath it when
`checkChildren'."
  (let* ((scope-options (let ((raw (alist-get 'duplicateScopeOptions options)))
                          (and (consp raw) raw)))
         (by-deck (equal (alist-get 'duplicateScope options) "deck"))
         (all-models (emacs-anki-elisp-notetype--truthy-p
                      (alist-get 'checkAllModels scope-options)))
         (scope-name (and by-deck (alist-get 'deckName scope-options)))
         (scope-deck (and scope-name
                          (cdr (emacs-anki-elisp-db-find-named
                                (emacs-anki-elisp-db-decks db)
                                (format "%s" scope-name)))))
         (scope (or scope-deck deck))
         (handle (emacs-anki-elisp-db-handle db)))
    (cond
     ((string-empty-p (emacs-anki-elisp-note--bridge-trim (or (car fields) "")))
      'empty)
     ((and scope-name (not scope-deck)) 'normal)
     (t
      (let* ((dids (and by-deck
                        (if (emacs-anki-elisp-notetype--truthy-p
                             (alist-get 'checkChildren scope-options))
                            (emacs-anki-elisp--search-deck-ids
                             db (alist-get 'name scope))
                          (list (alist-get 'id scope)))))
             (csum (emacs-anki-elisp-note-checksum
                    (emacs-anki-elisp-note-checksum-text fields)))
             (others (mapcar #'car
                             (if all-models
                                 (sqlite-select
                                  handle "select id from notes where csum = ?"
                                  (list csum))
                               (sqlite-select
                                handle "select id from notes where csum = ? and mid = ?"
                                (list csum (alist-get 'id model)))))))
        (if (cl-some (lambda (note-id)
                       (or (null dids)
                           (cl-some (lambda (row) (memql (car row) dids))
                                    (sqlite-select handle
                                                   "select did from cards where nid = ?"
                                                   (list note-id)))))
                     others)
            'duplicate
          'normal))))))

(defun emacs-anki-elisp--note-can-add-one (db note)
  "Return the `{canAdd, error}' answer for NOTE, one AnkiConnect note object.

The bridge's `_note_can_add_one', in its order: the note type, then the deck,
then the fields' state.  The wording is AnkiConnect's own, which is what its
callers show the user."
  (if (not (consp note))
      '((canAdd . nil) (error . "note must be an object"))
    (let* ((model-name (emacs-anki-elisp-note--bridge-trim
                        (format "%s" (or (alist-get 'modelName note) ""))))
           (model (and (not (string-empty-p model-name))
                       (cdr (emacs-anki-elisp-db-find-named
                             (emacs-anki-elisp-db-models db) model-name))))
           (deck-name (emacs-anki-elisp-note--bridge-trim
                       (format "%s" (or (alist-get 'deckName note) ""))))
           (deck (and (not (string-empty-p deck-name))
                      (emacs-anki-elisp-db-find-named
                       (emacs-anki-elisp-db-decks db) deck-name))))
      (cond
       ((null model)
        `((canAdd . nil) (error . ,(format "model was not found: %s" model-name))))
       ((null deck)
        `((canAdd . nil) (error . ,(format "deck was not found: %s" deck-name))))
       (t
        (let* ((fields (emacs-anki-elisp--can-add-fields
                        model (let ((raw (alist-get 'fields note))) (and (consp raw) raw))))
               (options (let ((raw (alist-get 'options note))) (and (consp raw) raw)))
               (scoped (or (equal (alist-get 'duplicateScope options) "deck")
                           (emacs-anki-elisp-notetype--truthy-p
                            (alist-get 'checkAllModels
                                       (alist-get 'duplicateScopeOptions options)))))
               (state (if scoped
                          (emacs-anki-elisp--scoped-duplicate-state
                           db model (cdr deck) fields options)
                        (emacs-anki-elisp-note-fields-state db model fields))))
          (pcase state
            ('empty '((canAdd . nil) (error . "cannot create note because it is empty")))
            ('duplicate
             (if (emacs-anki-elisp-notetype--truthy-p (alist-get 'allowDuplicate options))
                 '((canAdd . t) (error . nil))
               '((canAdd . nil)
                 (error . "cannot create note because it is a duplicate"))))
            ('normal '((canAdd . t) (error . nil)))
            (_ '((canAdd . nil)
                 (error . "cannot create note for unknown reason"))))))))))

(defun emacs-anki-elisp--notes-can-add (args)
  "Answer `notes_can_add' for ARGS: `{canAdd, error}' per note in `notes'.

One answer for every note, in order: a note that is malformed or whose check
fails is a refusal at its own position and never aborts the batch, because a
caller asking about N notes needs N answers.  `notes' may be absent or empty,
which answers none, and must otherwise be a list or array."
  (let ((notes (alist-get 'notes args)))
    (unless (or (null notes) (listp notes) (vectorp notes))
      (user-error "notes must be a list of note objects"))
    (let ((db (emacs-anki-elisp--db)))
      (mapcar (lambda (note)
                (condition-case err
                    (emacs-anki-elisp--note-can-add-one db note)
                  (error `((canAdd . nil) (error . ,(error-message-string err))))))
              (append notes nil)))))

;;; Media written by a client

(defun emacs-anki-elisp--media-text-bytes (data)
  "Return DATA as the bytes a client's text is written as.

The bridge writes `str(data).encode(\"utf-8\")'.  A string is encoded that way;
a unibyte string comes out unchanged, which is what lets bytes Python's `str'
cannot hold make the round trip.  A number is its digits and nothing at all is
empty."
  (cond ((null data) "")
        ((numberp data) (number-to-string data))
        (t (encode-coding-string data 'utf-8 t))))

(defun emacs-anki-elisp--media-name (raw)
  "Return RAW, a media filename, trimmed the bridge's way and without a separator.
Refuses the empty name and a name carrying `/', as the bridge's own `basename'
comparison does; what normalizing later removes from the rest is Anki's call."
  (let ((name (emacs-anki-elisp-note--bridge-trim (if raw (format "%s" raw) ""))))
    (cons name (and (not (string-empty-p name))
                    (string-equal (file-name-nondirectory name) name)))))

(defun emacs-anki-elisp--media-write-batch (args)
  "Answer `media_write_batch' for ARGS: write each of `files', answer the count.

Each entry is `name' and `data', the data text written as UTF-8 -- see
`emacs-anki-elisp--media-text-bytes'.  Entries are written as they are
validated, so one refused part-way leaves the earlier ones written, which is
what the bridge does too."
  (let ((files (append (alist-get 'files args) nil))
        (media (emacs-anki-elisp-media-open (emacs-anki-elisp--collection-path)))
        (written 0))
    (unless files
      (user-error "files list is required and must not be empty"))
    (unwind-protect
        (dolist (entry files)
          (let* ((checked (emacs-anki-elisp--media-name (alist-get 'name entry)))
                 (name (car checked)))
            (when (string-empty-p name)
              ;; Signalled rather than formatted: `user-error' would turn the
              ;; bridge's ASCII quotes into curly ones.
              (signal 'user-error (list "each file entry requires a 'name'")))
            (unless (cdr checked)
              (user-error "filename must not include path separators: %s" name))
            (emacs-anki-elisp-media-write
             media name (emacs-anki-elisp--media-text-bytes (alist-get 'data entry)))
            (cl-incf written)))
      (emacs-anki-elisp-media-close media))
    `((written . ,written))))

(defun emacs-anki-elisp--media-write-file (args)
  "Answer `media_write_file' for ARGS: write one file, answer the name it has.

`data' is base64 when `encoding' is `base64' or `b64' and UTF-8 text when it is
`utf8', `utf-8' or absent.  `deleteExisting', true unless given, removes a file
already held under the name as given first, so the new bytes keep the name and
are not set aside under a checksum.  The error wording is the bridge's.

Emacs's base64 decoder, told to skip what is not in the alphabet as Python's is,
also accepts a missing `=' and text after a pad, which Python refuses.  The
bytes it reads are the ones the sender meant, so it is not tightened."
  (let* ((checked (emacs-anki-elisp--media-name (alist-get 'name args)))
         (name (car checked))
         (data (alist-get 'data args))
         (encoding (downcase (emacs-anki-elisp-note--bridge-trim
                              (format "%s" (or (alist-get 'encoding args) "utf8"))))))
    (when (string-empty-p name)
      (user-error "name is required"))
    (unless (and (cdr checked) (not (string-search "\0" name)))
      (user-error "filename must not include path separators: %s" name))
    (when (member name '("." ".."))
      (user-error "filename must not be . or ..: %s" name))
    (when (or (null data) (equal data ""))
      (user-error "data is required"))
    (let* ((bytes (cond
                   ((member encoding '("base64" "b64"))
                    (let ((text (format "%s" data)))
                      (when (string-match-p "[^\0-\177]" text)
                        (user-error "data is not valid base64: %s"
                                    "string argument should contain only ASCII characters"))
                      (base64-decode-string text nil t)))
                   ((member encoding '("utf8" "utf-8"))
                    (emacs-anki-elisp--media-text-bytes data))
                   (t (user-error "unsupported encoding: %s" encoding))))
           (media (emacs-anki-elisp-media-open (emacs-anki-elisp--collection-path))))
      (unwind-protect
          (progn
            (when (and (emacs-anki-elisp--json-bool args 'deleteExisting t)
                       (emacs-anki-elisp-media-safe-name-p name))
              (let ((existing (expand-file-name
                               name (emacs-anki-elisp-media-directory media))))
                (when (file-regular-p existing) (delete-file existing))))
            `((filename . ,(emacs-anki-elisp-media-write media name bytes))))
        (emacs-anki-elisp-media-close media)))))

(defun emacs-anki-elisp--notes-delete (args)
  "Answer `notes_delete' for ARGS: `deleted' is the count asked for."
  `((deleted . ,(emacs-anki-elisp-notes-delete (emacs-anki-elisp--db)
                                               (alist-get 'noteIds args)))))

(defun emacs-anki-elisp--batch (args handle)
  "Apply HANDLE to each of ARGS' `notes', collecting results as the bridge does.

HANDLE takes one note's arguments and returns its result entry, without the
index, or signals.  With `continueOnError' a failure becomes an entry in
`errors' naming its index and the rest go on; without it the first failure
is raised, and notes already handled stay handled -- each is its own
transaction, as each is its own call in the bridge."
  (let ((notes (append (alist-get 'notes args) nil))
        (continue (alist-get 'continueOnError args))
        (index 0)
        (results nil)
        (errors nil))
    (unless notes
      (user-error "notes must be a non-empty list"))
    (dolist (note notes)
      (if continue
          (condition-case err
              (push (cons (cons 'index index) (funcall handle note)) results)
            (error
             (push `((index . ,index) (error . ,(error-message-string err))) errors)))
        (push (cons (cons 'index index) (funcall handle note)) results))
      (setq index (1+ index)))
    `((count . ,(length results))
      (failed . ,(length errors))
      (results . ,(nreverse results))
      (errors . ,(nreverse errors)))))

(defun emacs-anki-elisp--notes-create-batch (args)
  "Answer `notes_create_batch' for ARGS: `note_create' per note."
  (emacs-anki-elisp--batch
   args (lambda (note) `((result . ,(emacs-anki-elisp--note-create note))))))

(defun emacs-anki-elisp--notes-update-batch (args)
  "Answer `notes_update_batch' for ARGS: `note_update' per note."
  (emacs-anki-elisp--batch
   args (lambda (note)
          (emacs-anki-elisp--note-update note)
          `((noteId . ,(alist-get 'noteId note)) (updated . t)))))

;;; Schedules and incremental reading

(defun emacs-anki-elisp--card-id (id)
  "Return ID as an integer when it is a string of digits, as `int()' reads it.
Anything else, including a string that is no integer, is returned as it is,
for the caller's integer check to refuse."
  (if (and (stringp id)
           (string-match-p "\\`[ \t\n\r\f\v]*[+-]?[0-9]+[ \t\n\r\f\v]*\\'" id))
      (string-to-number (string-trim id))
    id))

(defun emacs-anki-elisp--card-ids (args)
  "Return the card ids ARGS names under `cardIds', or under `cardId' alone.

Read as the bridge's `_card_ids' reads them: a list or an array, all of them
positive integers -- a string of digits counts, as the bridge's `int()' lets
it -- and refused by name otherwise, before anything is written, so a
request with one bad id changes no card."
  (let* ((raw (or (alist-get 'cardIds args)
                  (and (assq 'cardId args) (list (alist-get 'cardId args)))))
         (ids (and (or (listp raw) (vectorp raw))
                   (mapcar #'emacs-anki-elisp--card-id (append raw nil)))))
    (unless ids
      (user-error "cardIds or cardId is required"))
    (unless (cl-every #'integerp ids)
      (user-error "cardIds must be integers"))
    (unless (cl-every #'cl-plusp ids)
      (user-error "cardIds must be positive"))
    ids))

(defun emacs-anki-elisp--cards-set-due-date (args)
  "Answer `cards_set_due_date' for ARGS: `cardIds' and `days'.
Answers `count', the ids asked for, and `days' stripped of white space as
Python's `str.strip()' strips it, the way the bridge does before it hands the
text to Anki.
See `emacs-anki-elisp-cards-set-due-date' for what is written."
  (let ((ids (emacs-anki-elisp--card-ids args))
        (days (emacs-anki-elisp-note--bridge-trim
               (format "%s" (or (alist-get 'days args) "")))))
    (emacs-anki-elisp-cards-set-due-date (emacs-anki-elisp--db) ids days)
    `((count . ,(length ids))
      (days . ,days))))

(defun emacs-anki-elisp--cards-suspend (args)
  "Answer `cards_suspend' for ARGS: `count' is the cards that were suspended."
  `((count . ,(emacs-anki-elisp-cards-suspend
               (emacs-anki-elisp--db) (emacs-anki-elisp--card-ids args)))))

(defun emacs-anki-elisp--cards-unsuspend (args)
  "Answer `cards_unsuspend' for ARGS: `count' is the ids asked for."
  (let ((ids (emacs-anki-elisp--card-ids args)))
    (emacs-anki-elisp-cards-unsuspend (emacs-anki-elisp--db) ids)
    `((count . ,(length ids)))))

(defun emacs-anki-elisp--cards-bury (args)
  "Answer `cards_bury' for ARGS, setting queue=-2 on cards (or sibling notes)."
  (let* ((db (emacs-anki-elisp--db))
         (handle (emacs-anki-elisp-db-handle db))
         (ids (emacs-anki-elisp--card-ids args))
         (as-note (alist-get 'asNote args))
         (now (truncate (float-time)))
         (target-ids
          (if (not as-note)
              ids
            (let* ((ph (mapconcat (lambda (_) "?") ids ","))
                   (nids (mapcar #'car (sqlite-select handle (format "select distinct nid from cards where id in (%s)" ph) ids)))
                   (nph (mapconcat (lambda (_) "?") nids ",")))
              (if nids
                  (mapcar #'car (sqlite-select handle (format "select id from cards where nid in (%s)" nph) nids))
                ids)))))
    (with-sqlite-transaction handle
      (dolist (cid target-ids)
        (sqlite-execute handle "update cards set queue = -2, mod = ?, usn = -1 where id = ?"
                        (list now cid))))
    `((count . ,(length target-ids)))))

(defun emacs-anki-elisp--cards-unbury (args)
  "Answer `cards_unbury' for ARGS, restoring buried cards to their type queue."
  (let* ((db (emacs-anki-elisp--db))
         (handle (emacs-anki-elisp-db-handle db))
         (ids (emacs-anki-elisp--card-ids args))
         (now (truncate (float-time))))
    (with-sqlite-transaction handle
      (dolist (cid ids)
        (sqlite-execute handle "update cards set queue = type, mod = ?, usn = -1 where id = ? and queue in (-2, -3)"
                        (list now cid))))
    `((count . ,(length ids)))))

(defun emacs-anki-elisp--cards-forget (args)
  "Answer `cards_forget' for ARGS, resetting cards back to new queue."
  (let* ((db (emacs-anki-elisp--db))
         (handle (emacs-anki-elisp-db-handle db))
         (ids (emacs-anki-elisp--card-ids args))
         (now (truncate (float-time)))
         (conf (emacs-anki-elisp-db--col-json db "conf" 'array))
         (pos (or (alist-get 'nextPos conf) 1)))
    (with-sqlite-transaction handle
      (dolist (cid ids)
        (sqlite-execute
         handle
         "update cards set type = 0, queue = 0, ivl = 0, factor = 0, reps = 0, lapses = 0, left = 0, due = ?, mod = ?, usn = -1 where id = ?"
         (list pos now cid))
        (setq pos (1+ pos)))
      (setf (alist-get 'nextPos conf) pos)
      (emacs-anki-elisp-db-set-col-json db "conf" conf))
    `((count . ,(length ids)))))

(defun emacs-anki-elisp--cards-reschedule (args)
  "Answer `cards_reschedule' for ARGS, setting review interval and due day."
  (let* ((ids (emacs-anki-elisp--card-ids args))
         (min-days (alist-get 'minDays args))
         (max-days (alist-get 'maxDays args)))
    (unless (and (integerp min-days) (integerp max-days)
                 (>= min-days 0) (>= max-days min-days))
      (user-error "minDays and maxDays must be non-negative integers with maxDays >= minDays"))
    (let* ((db (emacs-anki-elisp--db))
           (days-str (if (= min-days max-days)
                         (format "%d!" min-days)
                       (format "%d-%d!" min-days max-days))))
      (emacs-anki-elisp-cards-set-due-date db ids days-str)
      `((count . ,(length ids))
        (minDays . ,min-days)
        (maxDays . ,max-days)
        (days . ,days-str)))))

(defun emacs-anki-elisp--cards-set-flag (args)
  "Answer `cards_set_flag' for ARGS, setting bottom 3 flag bits (0..7)."
  (let* ((ids (emacs-anki-elisp--card-ids args))
         (flag (alist-get 'flag args)))
    (unless (and (integerp flag) (<= 0 flag) (<= flag 7))
      (user-error "flag must be an integer between 0 and 7"))
    (let* ((db (emacs-anki-elisp--db))
           (handle (emacs-anki-elisp-db-handle db))
           (now (truncate (float-time))))
      (with-sqlite-transaction handle
        (dolist (cid ids)
          (sqlite-execute
           handle
           "update cards set flags = (flags & ~7) | ?, mod = ?, usn = -1 where id = ?"
           (list flag now cid))))
      `((count . ,(length ids)) (flag . ,flag)))))

(defun emacs-anki-elisp--ir-card (db row due-p)
  "Return the incremental-reading entry for ROW, a card of DB, as the bridge does.
ROW is (CARD-ID NOTE-ID TYPE QUEUE DUE).  `fields' maps each field's name to
its plain text, which is not the {value, order} object `notes_info' answers
with: the IR module reads `(alist-get \\='OrgID fields)' and expects a string.
`isDue' is t when DUE-P, which is how the dashboard counts what is due today."
  (pcase-let* ((`(,card-id ,note-id ,type ,queue ,due) row)
               (note (emacs-anki-elisp--study-note db note-id))
               (model (emacs-anki-elisp-db-model db (plist-get note :model-id))))
    `((cardId . ,card-id)
      (noteId . ,note-id)
      (modelName . ,(or (alist-get 'name model) ""))
      (fields . ,(mapcar (lambda (pair) (cons (intern (car pair)) (cdr pair)))
                         (emacs-anki-elisp--study-field-alist
                          model (plist-get note :fields))))
      (due . ,due)
      (isDue . ,due-p)
      (queue . ,queue)
      (type . ,type)
      (tags . ,(plist-get note :tags)))))

(defun emacs-anki-elisp--ir-card-rows (db deck search)
  "Return the (CARD-ID NOTE-ID TYPE QUEUE DUE) rows of DB for DECK matching SEARCH.
SEARCH is appended to the deck term and may be empty."
  (let ((compiled (emacs-anki-elisp--compile-query
                   db (format "\"deck:%s\"%s" deck search))))
    (sqlite-select (emacs-anki-elisp-db-handle db)
                   (format "select c.id, c.nid, c.type, c.queue, c.due \
from cards c join notes n on n.id = c.nid where %s order by c.id"
                           (car compiled))
                   (cdr compiled))))

(defun emacs-anki-elisp--ir-cards (args include-suspended)
  "Answer the cards of ARGS' `deck' (default `IR'), as the bridge's IR calls do.
The deck's subdecks are included.  Only the due cards when INCLUDE-SUSPENDED is
nil -- and a suspended card is never due -- and every card of the deck when it
is non-nil, which is how the dashboard sees what is suspended or still waiting.
Each card says whether it is due, by the `is:due' search the session queue
uses.  A deck no card is in answers nil rather than refusing."
  (let* ((db (emacs-anki-elisp--db))
         (deck (or (alist-get 'deck args) "IR"))
         (due-rows (emacs-anki-elisp--ir-card-rows db deck " is:due"))
         (due-ids (let ((table (make-hash-table)))
                    (dolist (row due-rows table)
                      (puthash (car row) t table)))))
    (mapcar (lambda (row) (emacs-anki-elisp--ir-card db row (gethash (car row) due-ids)))
            (if include-suspended
                (emacs-anki-elisp--ir-card-rows db deck "")
              due-rows))))

(defun emacs-anki-elisp--ir-due-cards (args)
  "Answer `ir_due_cards' for ARGS, which may ask for `include_suspended'."
  (emacs-anki-elisp--ir-cards
   args (emacs-anki-elisp--json-bool args 'include_suspended nil)))

(defun emacs-anki-elisp--ir-all-cards (args)
  "Answer `ir_all_cards' for ARGS: every card of the deck, suspended or not."
  (emacs-anki-elisp--ir-cards args t))

;;; Dispatch

(defconst emacs-anki-elisp--implemented
  '(("bridge_ping" . emacs-anki-elisp--ping)
    ("browser_card" . emacs-anki-elisp--browser-card)
    ("browser_search" . emacs-anki-elisp--browser-search)
    ("cards_bury" . emacs-anki-elisp--cards-bury)
    ("cards_forget" . emacs-anki-elisp--cards-forget)
    ("cards_reschedule" . emacs-anki-elisp--cards-reschedule)
    ("cards_set_due_date" . emacs-anki-elisp--cards-set-due-date)
    ("cards_set_flag" . emacs-anki-elisp--cards-set-flag)
    ("cards_suspend" . emacs-anki-elisp--cards-suspend)
    ("cards_unbury" . emacs-anki-elisp--cards-unbury)
    ("cards_unsuspend" . emacs-anki-elisp--cards-unsuspend)
    ("config_get" . emacs-anki-elisp--config-get)
    ("deck_create" . emacs-anki-elisp--deck-create)
    ("deck_set_current" . emacs-anki-elisp--deck-set-current)
    ("deck_tree_flat" . emacs-anki-elisp--deck-tree-flat)
    ("ir_all_cards" . emacs-anki-elisp--ir-all-cards)
    ("ir_due_cards" . emacs-anki-elisp--ir-due-cards)
    ("media_write_batch" . emacs-anki-elisp--media-write-batch)
    ("media_write_file" . emacs-anki-elisp--media-write-file)
    ("note_create" . emacs-anki-elisp--note-create)
    ("note_tags_add" . emacs-anki-elisp--note-tags-add)
    ("note_tags_remove" . emacs-anki-elisp--note-tags-remove)
    ("note_type_ensure" . emacs-anki-elisp--note-type-ensure)
    ("note_type_fields" . emacs-anki-elisp--note-type-fields)
    ("note_types_list" . emacs-anki-elisp--note-types-list)
    ("note_update" . emacs-anki-elisp--note-update)
    ("notes_can_add" . emacs-anki-elisp--notes-can-add)
    ("notes_create_batch" . emacs-anki-elisp--notes-create-batch)
    ("notes_delete" . emacs-anki-elisp--notes-delete)
    ("notes_info" . emacs-anki-elisp--notes-info)
    ("notes_update_batch" . emacs-anki-elisp--notes-update-batch)
    ("stats_report" . emacs-anki-elisp--stats-report)
    ("study_answer" . emacs-anki-elisp--study-answer)
    ("study_next" . emacs-anki-elisp--study-next)
    ("study_undo" . emacs-anki-elisp--study-undo)
    ("sync_login" . emacs-anki-elisp--sync-login)
    ("sync_run" . emacs-anki-elisp--sync-run)
    ("sync_start" . emacs-anki-elisp--sync-run))
  "API names this backend serves, and the function that serves each.
Everything else in the contract refuses until it is added here.")

(defun emacs-anki-elisp--ping (_args)
  "Answer the health check without touching a collection."
  t)

(defun emacs-anki-elisp-serves-p (api)
  "Return non-nil when this backend serves API today.

Distinct from what it is expected to serve eventually: a caller deciding
whether to offer a command needs to know what works now, not what is planned."
  (and (assoc api emacs-anki-elisp--implemented) t))

(defun emacs-anki-elisp-dispatch (api &optional args timeout)
  "Serve API with ARGS from Emacs alone.

Signals `emacs-anki-unsupported' naming API when this backend does not serve
it, whether because it never will or because it does not yet."
  (ignore timeout)
  (let ((handler (cdr (assoc api emacs-anki-elisp--implemented))))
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

(defconst emacs-anki-elisp--search-states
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

(defun emacs-anki-elisp--search-refuse (term)
  "Refuse search TERM by name.

Named rather than dropped.  A dropped term answers a different question than
the one asked and reports it as success: the caller gets a plausible result
set with no way to tell it is the wrong one."
  (signal 'emacs-anki-unsupported
          (list "browser_search"
                (format "the pure Emacs backend cannot compile `%s' in a search"
                        term))))

(defun emacs-anki-elisp--search-escape (text)
  "Escape TEXT for use inside a SQL LIKE pattern.
Without this a tag or word containing % or _ would match more than itself."
  (replace-regexp-in-string "[\\%_]" "\\\\\\&" text))

(defun emacs-anki-elisp--search-wildcard-pattern (term)
  "Return a SQL LIKE pattern for TERM, with `*' as Anki's own wildcard.

Escapes the three characters SQL LIKE already treats specially (`\\',
`%', `_', via `emacs-anki-elisp--search-escape') first, so a literal
`%'/`_'/`\\' in TERM stays literal; only THEN replaces every remaining
(now-guaranteed-literal) `*' with SQL's own `%' -- the escape step
never introduces a `*', so this order has no ambiguity.  Quoting TERM
does not suppress this (ELISP-SEARCH-WILDCARD-1): measured against the
bundled Anki, `\"alph*\"' still wildcards, matching Anki's own grammar;
only a backslash immediately before `*' suppresses it there, which
this function does not parse (documented, deferred divergence -- see
the design doc's Non-goals)."
  (replace-regexp-in-string
   "\\*" "%" (emacs-anki-elisp--search-escape term)))

(defun emacs-anki-elisp--search-tokens (query)
  "Split QUERY into (TEXT . QUOTED-P) pairs, keeping double-quoted runs whole.

A quoted phrase split on its spaces would quietly become several independent
terms and match fewer notes than were asked for, so quoting is honoured here.
An unclosed quote is refused rather than guessed at.

QUOTED-P is non-nil when the token was written inside double quotes --
even the literal word `OR' (MAJOR-R10-2: quoting makes it a text term,
not the `OR' combinator `emacs-anki-elisp--search-split-or' looks for,
the same as Anki's own search grammar; without this flag a quoted
`\"OR\"' read back indistinguishable from a bare combinator once the
quote marks were stripped).

QUOTED-P describes the whole token, not any one character in it
(MAJOR-R2-1, round-2 review): a token can hold quoted and unquoted
spans back to back, e.g. `deck:\"JP (Core 2k)\"(alpha)' -- the closing
quote and the opening `(' sit with no space between them, so both
spans land in the same token.  If that token also holds a paren
consumed while NOT inside an active quote, the whole token is refused
by name here rather than handed on as quoted: downstream
`emacs-anki-elisp--search-term' only sees the final QUOTED-P bit, with
no way to tell that one of the parens inside was never actually
quoted, and would otherwise treat that trailing, genuinely-unquoted
paren as literal -- silently compiling it away instead of refusing
the structural group this module still has no representation for."
  (let ((tokens nil) (current nil) (current-quoted nil) (quoted nil)
        (current-loose-paren nil)
        (i 0) (n (length query)))
    (while (< i n)
      (let ((ch (aref query i)))
        (cond
         ((eq ch ?\")
          (setq quoted (not quoted))
          (setq current-quoted t)
          (unless current (setq current "")))
         ((and (memq ch '(?\s ?\t ?\n)) (not quoted))
          (when current
            (when (and current-quoted current-loose-paren)
              (emacs-anki-elisp--search-refuse current))
            (push (cons current current-quoted) tokens)
            (setq current nil current-quoted nil current-loose-paren nil)))
         (t
          (when (and (not quoted) (memq ch '(?\( ?\))))
            (setq current-loose-paren t))
          (setq current (concat (or current "") (char-to-string ch))))))
      (cl-incf i))
    (when quoted
      (emacs-anki-elisp--search-refuse (concat "\"" (or current ""))))
    (when current
      (when (and current-quoted current-loose-paren)
        (emacs-anki-elisp--search-refuse current))
      (push (cons current current-quoted) tokens))
    (nreverse tokens)))

(defun emacs-anki-elisp--search-deck-ids (db name)
  "Return the id of the deck called NAME in DB and of every deck beneath it.

Anki matches a deck term against the whole subtree, so `deck:JP' finds cards
filed under `JP::Core'.  Comparison is case-insensitive, as deck names are."
  (let ((want (downcase name)) (ids nil))
    (dolist (entry (emacs-anki-elisp-db-decks db))
      (let ((deck-name (downcase (or (alist-get 'name (cdr entry)) ""))))
        (when (or (equal deck-name want)
                  (string-prefix-p (concat want "::") deck-name))
          (push (alist-get 'id (cdr entry)) ids))))
    ids))

(defconst emacs-anki-elisp--search-deck-space
  "\t\n\^K\f\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000"
  "White space of any script, as Rust reads it, as the body of a character class.")

(defconst emacs-anki-elisp--search-deck-trimmed
  (concat "[" emacs-anki-elisp--search-deck-space ":]")
  "A character Anki trims from either end of a deck name's component.
White space of any script, and the colon.")

(defun emacs-anki-elisp--search-deck-components (parts)
  "Split PARTS, a glob's parts, at every `::', each component a list of parts.
Left to right and not overlapping, as Anki splits a deck name: `A:::B' is `A'
and `:B'."
  (let ((components nil) (current nil))
    (while parts
      (if (and (eq (car parts) ?:) (eq (cadr parts) ?:))
          (setq components (cons (nreverse current) components)
                current nil
                parts (cddr parts))
        (push (pop parts) current)))
    (nreverse (cons (nreverse current) components))))

(defun emacs-anki-elisp--search-deck-component (parts)
  "Return PARTS, one component of a deck pattern, as Anki normalises a name's.
A control character is dropped, except tab to carriage return; white space of
any script inside the component is one ordinary space, as Anki reads a pattern
(a name holding a no-break space is found by neither it nor a plain space);
white space and colons are trimmed from both ends, and a component left empty
becomes `blank', as it does in a deck's own name."
  (let* ((kept (mapcar (lambda (part)
                         (if (and (characterp part)
                                  (string-match-p (concat "[" emacs-anki-elisp--search-deck-space "]")
                                                  (string part)))
                             ?\s
                           part))
                       (seq-remove (lambda (part)
                                     (and (characterp part)
                                          (or (and (< part 32) (not (<= 9 part 13)))
                                              (= part 127))))
                                   parts)))
         (trimmable (lambda (part)
                      (and (characterp part)
                           (string-match-p emacs-anki-elisp--search-deck-trimmed
                                           (string part)))))
         (trimmed (nreverse (seq-drop-while
                             trimmable
                             (nreverse (seq-drop-while trimmable kept))))))
    (or trimmed (string-to-list "blank"))))

(defun emacs-anki-elisp--search-deck-regexp (parts)
  "Return the regexp matching the deck names, in native form, PARTS selects.
Anki compares a name in its native form, where `::' is the one character
\\037: so a `_' or `*' in the pattern can match the separator, and the
pattern is the start of the name up to its end or a separator.  Match with
`case-fold-search' on, as deck names are."
  (concat "\\`"
          (mapconcat (lambda (component)
                       (emacs-anki-elisp--search-glob-parts-regexp
                        component (lambda (char) (regexp-quote (string char)))))
                     (mapcar #'emacs-anki-elisp--search-deck-component
                             (emacs-anki-elisp--search-deck-components parts))
                     "\037")
          "\\(?:\\'\\|\037\\)"))

(defun emacs-anki-elisp--search-deck (db value term)
  "Compile `deck:VALUE' for TERM into a (SQL . PARAMS) cons, as Anki reads it.

`*' alone is every card and `filtered' is every card held in a filtered deck.
`current' is the current deck, taken literally (`emacs-anki-elisp--current-deck'
says which that is), and finds nothing when there is none.  Any other VALUE is
a glob on a deck's full name -- `*' a run, `_' one character, a backslash an
escape as in a field search -- that selects a deck and every deck beneath it,
case folded as deck names are (see `--search-deck-regexp' for how names are
compared).  A card
is found under the deck it is in and under the deck it came from, which differ
for a card held in a filtered deck; negation selects the rest.  A name no deck
has is an empty result, not an error."
  (cond
   ((equal value "*") (cons "1" nil))
   ((equal value "filtered") (cons "c.odid != 0" nil))
   ((and (equal value "current") (null (emacs-anki-elisp--current-deck db)))
    (cons "0" nil))
   (t
    (let* ((parts (if (equal value "current")
                      (string-to-list
                       (or (alist-get 'name (emacs-anki-elisp--current-deck db)) ""))
                    (emacs-anki-elisp--search-glob-parts
                     (ucs-normalize-NFC-string value) term)))
           (regexp (emacs-anki-elisp--search-deck-regexp parts))
           (case-fold-search t)
           (ids nil))
      (dolist (entry (emacs-anki-elisp-db-decks db))
        (when (string-match-p regexp (replace-regexp-in-string
                                      "::" "\037"
                                      (or (alist-get 'name (cdr entry)) "")))
          (push (alist-get 'id (cdr entry)) ids)))
      (if ids
          (let ((list (mapconcat #'number-to-string ids ", ")))
            (cons (format "(c.did in (%s) or c.odid in (%s))" list list) nil))
        (cons "0" nil))))))

(defconst emacs-anki-elisp--search-keys
  ;; Every prefix Anki's search parser gives a meaning of its own, found by
  ;; sending each one a value it cannot accept and seeing which answered with a
  ;; parse error, plus those that answer a result no field search would.  A
  ;; term with any other prefix is a field search.
  '("added" "edited" "rated" "introduced" "resched" "flag" "mid" "cid" "nid" "prop"
    "dupe" "did" "card" "preset" "has-cd" "re" "nc" "w" "deck" "tag" "is" "note")
  "The prefixes of a search term that are not the name of a field.")

(defun emacs-anki-elisp--search-glob-char (char)
  "Return a regexp matching CHAR, either case when it is an ASCII letter."
  (if (or (<= ?a char ?z) (<= ?A char ?Z))
      (format "[%c%c]" (downcase char) (upcase char))
    (regexp-quote (string char))))

(defun emacs-anki-elisp--search-glob-parts (text term)
  "Return TEXT, an Anki glob, as its parts, in order.
A part is the symbol `run' for `*', which is any run of characters, newlines
included; `one' for `_', which is one character; or the character itself.  A
backslash makes the next character itself, for the eight Anki defines it for --
`\\', `\"', `*', `_', `:', `(', `)', `-' -- and any other escape, or one with
nothing after it, refuses TERM by name as Anki refuses it."
  (let ((i 0) (n (length text)) (parts nil))
    (while (< i n)
      (let ((ch (aref text i)))
        (cond
         ((eq ch ?\\)
          (let ((next (and (< (1+ i) n) (aref text (1+ i)))))
            (unless (memq next '(?\\ ?\" ?* ?_ ?: ?\( ?\) ?-))
              (emacs-anki-elisp--search-refuse term))
            (push next parts)
            (setq i (1+ i))))
         ((eq ch ?*) (push 'run parts))
         ((eq ch ?_) (push 'one parts))
         (t (push ch parts))))
      (setq i (1+ i)))
    (nreverse parts)))

(defun emacs-anki-elisp--search-glob-parts-regexp (parts literal)
  "Return the regexp, not anchored, matching what PARTS, a glob's parts, match.
LITERAL gives the regexp of a character that stands for itself."
  (mapconcat (lambda (part)
               (pcase part
                 ('run "[^z-a]*")
                 ('one "[^z-a]")
                 (_ (funcall literal part))))
             parts ""))

(defun emacs-anki-elisp--search-glob-parts-match-p (parts text)
  "Return non-nil when PARTS, a vector of a glob's parts, match all of TEXT.
The same reading as the regexp `--search-glob' makes: ASCII letters fold, `one'
is any one character, `run' any run, and the end of TEXT must be reached.  A
`run' that cannot end where it first tried is stretched by one character and
the rest tried again, so the work is at most the product of the two lengths and
nothing is compiled."
  (let ((pattern 0) (at 0) (star nil) (resume 0)
        (size (length parts)) (end (length text)))
    (cl-flet ((fold (char) (if (<= ?A char ?Z) (+ char 32) char)))
      (catch 'done
        (while (< at end)
          (let ((part (and (< pattern size) (aref parts pattern))))
            (cond
             ((eq part 'run)
              (setq star pattern resume at pattern (1+ pattern)))
             ((and part (or (eq part 'one) (eq (fold part) (fold (aref text at)))))
              (setq pattern (1+ pattern) at (1+ at)))
             (star
              (setq resume (1+ resume) at resume pattern (1+ star)))
             (t (throw 'done nil)))))
        (while (and (< pattern size) (eq (aref parts pattern) 'run))
          (setq pattern (1+ pattern)))
        (= pattern size)))))

(defun emacs-anki-elisp--search-glob-matcher (parts)
  "Return a function of a text that is non-nil when PARTS match all of it."
  (let ((vector (vconcat parts)))
    (lambda (text) (emacs-anki-elisp--search-glob-parts-match-p vector text))))

(defun emacs-anki-elisp--search-glob (text term)
  "Return what matches exactly what TEXT, an Anki glob, matches.
That is an Emacs regexp, for use with `--search-glob-match-p'.  Emacs refuses
to compile one past a few thousand characters (`Regular expression too big'),
and Anki answers a glob of tens of thousands, so a glob too big for a regexp is
answered by a function of the text instead, which `--search-glob-match-p' takes
as well.

A character that stands for itself is `--search-glob-char' (ASCII case
folded).  See `--search-glob-parts' for the glob's syntax.

Case is folded for ASCII letters only: measured, `front:école' does not find
`ÉCOLE' in Anki, so a Unicode fold here would find more than Anki does."
  (let* ((parts (emacs-anki-elisp--search-glob-parts text term))
         (regexp (concat "\\`"
                         (emacs-anki-elisp--search-glob-parts-regexp
                          parts #'emacs-anki-elisp--search-glob-char)
                         "\\'")))
    (condition-case nil
        (progn (string-match-p regexp "") regexp)
      (invalid-regexp (emacs-anki-elisp--search-glob-matcher parts)))))

(defconst emacs-anki-elisp--search-like-limit 1000
  "The longest SQL LIKE pattern a search narrows by.
SQLite takes a LIKE pattern of 50,000 bytes at most, and past that
`sqlite-select' does not signal: it answers nil, as if no row matched.  A
narrowing pattern that long would lose every note without a word, so none is
made past this much shorter limit, and the notes are matched against the glob
itself instead.  (Anki refuses a field glob that long, and `--search-field'
refuses it first; the limit keeps the narrowing safe without relying on that.)")

(defconst emacs-anki-elisp--search-anki-like-limit 50000
  "The longest LIKE pattern, in bytes, SQLite takes.
Anki's field search passes SQLite a pattern two bytes longer than the glob's
own LIKE form, and fails past this limit.")

(defun emacs-anki-elisp--search-glob-like (text term)
  "Return a SQL LIKE pattern that every field matching TEXT, an Anki glob, fits.

The pattern matches any text that holds a match of the glob, so a note none of
whose fields hold the glob's literal characters has no field the glob matches
and need not be read.  It may match more than the glob does -- `*' there is
`%' here, which also crosses the field separator -- and never less.  LIKE folds
ASCII letters and nothing else, as the glob does.  Answers nil when the glob
holds no literal character to narrow by, or would make a pattern past
`--search-like-limit'.  The pattern is for a LIKE whose escape is a backslash."
  (let ((parts (emacs-anki-elisp--search-glob-parts text term)))
    (when (cl-some #'characterp parts)
      (let ((like (format "%%%s%%"
                          (mapconcat (lambda (part)
                                       (pcase part
                                         ('run "%")
                                         ('one "_")
                                         (_ (emacs-anki-elisp--search-escape
                                             (string part)))))
                                     parts ""))))
        (when (<= (length like) emacs-anki-elisp--search-like-limit)
          like)))))

(defun emacs-anki-elisp--search-glob-too-long-p (parts)
  "Return non-nil when Anki cannot search a field for PARTS, a glob's parts.
The LIKE form of the glob, in bytes, is one for `*' and `_', and a character's
UTF-8 length, doubled when LIKE reads it as its own: Anki's search fails with
`LIKE or GLOB pattern too complex' past `--search-anki-like-limit'."
  (> (+ 2 (cl-loop for part in parts
                   sum (pcase part
                         ((or 'run 'one) 1)
                         (_ (+ (string-bytes (string part))
                               (if (memq part '(?\\ ?% ?_)) 1 0))))))
     emacs-anki-elisp--search-anki-like-limit))

(defun emacs-anki-elisp--search-glob-match-p (regexp text)
  "Return non-nil when REGEXP, from `--search-glob', matches all of TEXT.
REGEXP is a function of the text instead when the glob was too big to compile."
  (if (functionp regexp)
      (funcall regexp text)
    (let ((case-fold-search nil))
      (string-match-p regexp text))))

(defun emacs-anki-elisp--search-ids-clause (ids)
  "Return the (SQL . PARAMS) selecting the notes with IDS, or `0' for none.
Passed as one JSON array rather than a placeholder each, which SQLite caps."
  (if ids
      (cons "n.id in (select value from json_each(?))"
            (list (json-serialize (vconcat ids))))
    (cons "0" nil)))

(defun emacs-anki-elisp--search-note-type (db glob term)
  "Compile `note:GLOB' for TERM: the notes whose note type's name GLOB matches."
  (let* ((regexp (emacs-anki-elisp--search-glob (ucs-normalize-NFC-string glob) term))
         (mids (delq nil
                     (mapcar (lambda (entry)
                               (and (emacs-anki-elisp--search-glob-match-p
                                     regexp (or (alist-get 'name (cdr entry)) ""))
                                    (alist-get 'id (cdr entry))))
                             (emacs-anki-elisp-db-models db)))))
    (if mids
        (cons (format "n.mid in (%s)" (mapconcat (lambda (_) "?") mids ", "))
              mids)
      (cons "0" nil))))

(defun emacs-anki-elisp--search-field (db name-glob value-glob term)
  "Compile `NAME-GLOB:VALUE-GLOB' for TERM: notes with a field NAME-GLOB names
holding exactly what VALUE-GLOB matches.

The field name is a glob too, and a note type without such a field has no
match.  The value is matched against the whole raw field -- markup and all --
so `front:dog' does not find `<b>dog</b>'.  The notes are chosen here, a note
type at a time, rather than in SQL: the field wanted is the Nth of a text
column, and SQL's own case folding is not Anki's for anything but ASCII.  SQL
only narrows the notes read to those whose fields hold the glob's literal
text (`--search-glob-like'); the glob alone decides which of them match.
`re:' and `nc:' at the start of the value mean a regex and a no-combining
match in Anki, and are refused rather than read as text."
  (when (string-match-p "\\`\\(?:re\\|nc\\):" (downcase value-glob))
    (emacs-anki-elisp--search-refuse term))
  (when (emacs-anki-elisp--search-glob-too-long-p
         (emacs-anki-elisp--search-glob-parts
          (ucs-normalize-NFC-string value-glob) term))
    (emacs-anki-elisp--search-refuse term))
  (let* ((name-regexp (emacs-anki-elisp--search-glob
                       (ucs-normalize-NFC-string name-glob) term))
         (value-regexp (emacs-anki-elisp--search-glob
                        (ucs-normalize-NFC-string value-glob) term))
         (like (emacs-anki-elisp--search-glob-like
                (ucs-normalize-NFC-string value-glob) term))
         (ids nil))
    (dolist (entry (emacs-anki-elisp-db-models db))
      (let* ((model (cdr entry))
             (indices (let ((at -1))
                        (delq nil (mapcar
                                   (lambda (field-name)
                                     (setq at (1+ at))
                                     (and (emacs-anki-elisp--search-glob-match-p
                                           name-regexp field-name)
                                          at))
                                   (emacs-anki-elisp-note--field-names model))))))
        (when indices
          (dolist (row (sqlite-select
                        (emacs-anki-elisp-db-handle db)
                        (concat "select id, cast(flds as blob) from notes where mid = ?"
                                (and like " and flds like ? escape '\\'"))
                        (cons (alist-get 'id model) (and like (list like)))))
            (let ((fields (split-string (emacs-anki-elisp-db-text (nth 1 row))
                                        (string 31))))
              (when (cl-some (lambda (index)
                               (and (nth index fields)
                                    (emacs-anki-elisp--search-glob-match-p
                                     value-regexp (nth index fields))))
                             indices)
                (push (nth 0 row) ids)))))))
    (emacs-anki-elisp--search-ids-clause ids)))

(defun emacs-anki-elisp--search-keyed-term (db term key value)
  "Compile TERM, `KEY:VALUE', which is `note:', another term of Anki's, or a field.
Another prefix Anki gives a meaning to is refused by name in any case -- the
exact-case ones this backend compiles are matched before this is reached -- so
`Deck:x' is never read as a field called `Deck'.  So is an empty key."
  (let ((lowered (downcase key)))
    (cond
     ((equal lowered "note") (emacs-anki-elisp--search-note-type db value term))
     ((or (string-empty-p key) (member lowered emacs-anki-elisp--search-keys))
      (emacs-anki-elisp--search-refuse term))
     (t (emacs-anki-elisp--search-field db key value term)))))

(defun emacs-anki-elisp--search-term (db term &optional quoted)
  "Compile one search TERM against DB into a (SQL . PARAMS) cons.

QUOTED is non-nil when TERM came from a quoted token (see
`emacs-anki-elisp--search-tokens'); a paren inside a quoted term is a
literal character, not a structural group (CRITICAL-1, round-1
review: `deck:\"JP (Core 2k)\"' is exactly what the browser builds for
a deck whose real name has parens, `emacs-anki.el' and
`emacs-anki-ir.el', and the unconditional refusal below broke it)."
  (cond
   ;; Checked first, ahead of every prefix branch below: an UNQUOTED term
   ;; like `deck:(x)' also matches `deck:''s own prefix check, and would
   ;; otherwise fall into that branch, look up a deck literally named
   ;; "(x)", find none, and silently return an empty result instead of
   ;; refusing the parenthesized group by name (ELISP-SEARCH-WILDCARD-1).
   ;; This module has no representation for real nested precedence.
   ((and (not quoted) (string-match-p "[()]" term))
    (emacs-anki-elisp--search-refuse term))
   ((string-prefix-p "deck:" term)
    (emacs-anki-elisp--search-deck db (substring term 5) term))
   ;; CRITICAL-R9-1: `emacs-anki--org-sync-batch-fetch-import-hashes' asks
   ;; for exactly this term, combined with `OR' (see
   ;; `emacs-anki-elisp--compile-query'), to resolve a whole sync batch's
   ;; note ids in one round trip.  Refusing it left that round trip failing
   ;; for every note under this backend, not just the ones actually
   ;; ambiguous or unresolvable -- the M6 conflict check then had no fresh
   ;; hash to compare against and fell back to treating every update as an
   ;; unconfirmed conflict, forever.  A non-numeric or unmatched id is an
   ;; empty result, the same as a deck name nothing holds above.
   ((string-prefix-p "nid:" term)
    (let ((id (string-to-number (substring term 4))))
      (cons "c.nid = ?" (list id))))
   ((string-prefix-p "tag:" term)
    ;; Schema 11 stores tags space-padded on both sides.  Matching with those
    ;; spaces included is what keeps `tag:kan' from matching `kanji'.
    (cons "n.tags like ? escape '\\'"
          (list (format "%% %s %%"
                        (emacs-anki-elisp--search-escape (substring term 4))))))
   ((string-prefix-p "is:" term)
    (let* ((state (substring term 3))
           (condition (cdr (assoc state emacs-anki-elisp--search-states))))
      (cond
       (condition (cons condition nil))
       ((equal state "due")
        (cons "((c.queue in (2, 3) and c.due <= ?) or (c.queue = 1 and c.due <= ?))"
              (list (emacs-anki-elisp-db-today db)
                    (emacs-anki-elisp-db-learn-cutoff db))))
       (t (emacs-anki-elisp--search-refuse term)))))
   ((string-match "\\`\\([^:]*\\):" term)
    (emacs-anki-elisp--search-keyed-term
     db term (match-string 1 term) (substring term (match-end 0))))
   (t
    (cons "n.flds like ? escape '\\'"
          (list (format "%%%s%%" (emacs-anki-elisp--search-wildcard-pattern term)))))))

(defun emacs-anki-elisp--search-split-or (tokens)
  "Split TOKENS -- (TEXT . QUOTED-P) pairs from
`emacs-anki-elisp--search-tokens' -- into text-only groups on a bare,
UNQUOTED `OR' keyword, matched case-insensitively (MAJOR-R11-2): Anki's
own search grammar reads `or' and `OR' the same way, and this function
matched only the exact string `OR' until now, so a lowercase `alpha or
delta' silently compiled `or' as a third AND'd text term instead of
splitting into two groups -- fewer notes than the query asked for, with
no error to say so.

Each group is AND-joined on its own and the groups themselves are OR'd
together, the same as Anki's own search grammar reads `A OR B'.  A query
with no `OR' in it -- the common case -- comes back as the single group
it always was.  A QUOTED token spelled `OR' (in any case) is never
treated as this combinator (MAJOR-R10-2) -- only its own QUOTED-P flag,
not a second guess at the text, decides that.

A bare, UNQUOTED `AND' (in any case) is refused by name instead of
falling through to the plain-text branch (MAJOR-R11-2): `AND' is
already Anki's implicit within-group join here, so compiling it as a
literal text term would silently search for the word \"AND\" itself and
return fewer notes than a query like `tag:kanji AND deck:JP::Core'
described, the same over-narrow silent-wrong-answer failure mode this
module already refuses everything else it cannot compile against
\(`emacs-anki-elisp--search-refuse').

A group's members stay full (TEXT . QUOTED-P) pairs, not just TEXT
\(CRITICAL-1, round-1 review): dropping QUOTED-P here left
`emacs-anki-elisp--compile-and-group' with no way to pass it on to
`emacs-anki-elisp--search-term', so a quoted literal paren and an
unquoted structural one compiled identically -- both refused."
  (let (groups current)
    (dolist (token tokens)
      (let ((downcased (and (not (cdr token)) (downcase (car token)))))
        (cond
         ((equal downcased "or")
          (push (nreverse current) groups) (setq current nil))
         ((equal downcased "and")
          (emacs-anki-elisp--search-refuse (car token)))
         (t (push token current)))))
    (push (nreverse current) groups)
    (nreverse groups)))

(defun emacs-anki-elisp--compile-and-group (db tokens)
  "Compile TOKENS -- one `OR' group of (TEXT . QUOTED-P) pairs -- into a
\(SQL . PARAMS) cons.

Terms are joined with AND, as Anki joins them within a group, and a term
may be negated with a leading `-'.  Anything this backend cannot compile
is refused by name.  QUOTED-P travels with its term into
`emacs-anki-elisp--search-term' even across a leading `-' (CRITICAL-1,
round-1 review): negation only strips the `-' from TEXT, it never
changes whether the term itself was quoted."
  (let ((clauses nil) (params nil))
    (dolist (token tokens)
      (let* ((text (car token))
             (quoted (cdr token))
             (negated (and (> (length text) 1) (string-prefix-p "-" text)))
             (body (if negated (substring text 1) text))
             (compiled (emacs-anki-elisp--search-term db body quoted)))
        (push (if negated (format "not (%s)" (car compiled)) (car compiled))
              clauses)
        (setq params (append params (cdr compiled)))))
    (cons (if clauses (mapconcat #'identity (nreverse clauses) " and ") "1")
          params)))

(defun emacs-anki-elisp--compile-nid-or-chain (groups)
  "Return (SQL . PARAMS) compiling GROUPS as `c.nid in (...)', or nil.

Only when GROUPS came from an actual `OR' split (more than one group)
and EVERY group is exactly one un-negated `nid:' term -- the shape
`emacs-anki--org-sync-batch-fetch-import-hashes' builds
\(`nid:A OR nid:B OR ...', CRITICAL-R9-1) to resolve a whole sync
batch's ids in one round trip.

MAJOR-R10-4 (reviewer probe-e.el): compiled the ordinary way, an
`OR' chain becomes N-1 nested boolean `or's in one SQL expression, and
SQLite's own parser refuses an expression tree deeper than 1000 -- a
chunk size well under 1000 notes (`emacs-anki-org-create-chunk-size'
is a `defcustom' a user can raise, and
`emacs-anki--org-sync-run-entries' is itself a public entry point the
parity tests call directly) still failed outright, and CRITICAL-R10-1's
\"a failed prefetch reads as nothing needed re-fetching\" turned that
into every note in the batch refusing forever.  An `in' list is flat,
not nested, and carries no such limit no matter how many ids it holds.

CRITICAL-1 (round-1 review): a group's one token is now a (TEXT .
QUOTED-P) pair, not a bare string (`--search-split-or' keeps QUOTED-P
for `--search-term' to see), so the shape check reads TEXT via `caar'
instead of `car'.

MAJOR-1 (round-1 review): also refuses a `nid:' term that itself
contains a paren, e.g. `nid:(1) OR nid:(2)' -- without this, this fast
path ran ahead of `emacs-anki-elisp--search-term's own paren refusal
and silently compiled `c.nid in (0, 0)': the same lone `nid:(1)' that
`--search-term' refuses by name compiled clean once wrapped in `OR',
a self-contradiction (reviewer probe1.el)."
  (when (and (cdr groups)
             (cl-every (lambda (group)
                         (and (= (length group) 1)
                              (string-prefix-p "nid:" (caar group))
                              (not (string-match-p "[()]" (caar group)))))
                       groups))
    (let ((ids (mapcar (lambda (group)
                         (string-to-number (substring (caar group) 4)))
                       groups)))
      (cons (format "c.nid in (%s)" (mapconcat (lambda (_) "?") ids ", "))
            ids))))

(defun emacs-anki-elisp--compile-query (db query)
  "Compile QUERY against DB into a (SQL . PARAMS) cons for the where clause.

A bare `OR' between two terms splits QUERY into that many AND-groups
\(`emacs-anki-elisp--compile-and-group'), each compiled on its own and
then OR'd together -- the one boolean combinator
`emacs-anki--org-sync-batch-fetch-import-hashes' needs to resolve more
than one note's `nid:' in a single round trip (CRITICAL-R9-1: `nid:A OR
nid:B OR ...'). A query with no `OR' in it stays a single AND-group, as
it always was.

MAJOR-R10-2: a QUERY that DOES split on `OR' but leaves an empty group
on one side -- a leading, trailing, doubled, or otherwise dangling `OR'
-- is refused by name instead of silently compiling that empty group to
`emacs-anki-elisp--compile-and-group's unconditional-true SQL literal,
which OR'd with anything is still unconditional-true (reviewer
probe-a-search.el, scenarios A4/A6/A7; Anki itself treats a dangling
`OR' as a syntax error).  A QUERY with no `OR' at all -- including the
empty string, meaning \"everything\" -- still reaches
`--compile-and-group' with its single, un-split group exactly as
before: only a group that came from an actual split can be dangling.

MAJOR-R10-4: before either of the above, a pure `nid:' OR-chain
compiles as one flat `in' list instead
\(`emacs-anki-elisp--compile-nid-or-chain') -- see that function's
docstring for why a large one cannot compile the ordinary,
nested-`or' way at all."
  (let* ((groups (emacs-anki-elisp--search-split-or
                  (emacs-anki-elisp--search-tokens (or query ""))))
         (split-p (cdr groups)))
    (when (and split-p (seq-some #'null groups))
      (emacs-anki-elisp--search-refuse "OR"))
    (or (emacs-anki-elisp--compile-nid-or-chain groups)
        (let* ((compiled
                (mapcar (lambda (group)
                          (emacs-anki-elisp--compile-and-group db group))
                        groups)))
          (if (cdr compiled)
              (cons (mapconcat (lambda (c) (format "(%s)" (car c)))
                               compiled " or ")
                    (apply #'append (mapcar #'cdr compiled)))
            (car compiled))))))

(defun emacs-anki-elisp--browser-search (args)
  "Answer `browser_search' for ARGS in the shape the browser reads.

`total' counts every match and the rows are the requested page of them, as
the bridge does, so a browser paging through a large result sees the same
numbers under either backend."
  (let* ((db (emacs-anki-elisp--db))
         (handle (emacs-anki-elisp-db-handle db))
         (compiled (emacs-anki-elisp--compile-query db (alist-get 'query args)))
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
                (format "select c.id, c.nid, c.did, c.queue, c.due, cast(n.flds as blob), \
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
                                            (emacs-anki-elisp-db-deck db (nth 2 row)))
                                 ""))
                    (front . ,(car (split-string
                                    (or (emacs-anki-elisp-db-text (nth 5 row)) "")
                                    "\037")))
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

(provide 'emacs-anki-elisp)
;;; emacs-anki-elisp.el ends here
