;;; emacs-anki-connect.el --- An AnkiConnect-shaped local endpoint -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium (ConnectShim)
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Task 7)
;;
;; Everything else absorbed from the addon world moves capability inwards.
;; This file points the other way: dictionary tools -- Yomichan and its
;; relatives -- already speak AnkiConnect, and they speak it to the Anki
;; desktop application, which has to be running for them to work at all.
;; Answering on that endpoint from Emacs is what lets them work without it.
;;
;; It is a shim and not a reimplementation.  Every answer is fetched through
;; `emacs-anki--rpc\=', so whichever backend is configured is the one that
;; serves the request, and `emacs-anki-backend-supports-p\=' decides beforehand
;; whether that backend serves it at all.  Four of AnkiConnect's forty-seven
;; actions are implemented here, and an action outside those four -- or one
;; inside them whose backend cannot serve it -- is refused by name.  Refusing
;; is the point: a caller handed an empty list instead of a refusal concludes
;; the collection is empty, and writes a duplicate of every note in it.
;;
;; Security: this endpoint has no authentication, exactly as AnkiConnect's
;; does not, and it can both read the collection and write notes to it.  What
;; makes that defensible is the address.  `emacs-anki-connect-host\=' defaults
;; to the loopback interface, so only programs already running on this
;; machine can reach it.  Pointing it anywhere else hands the collection to
;; whoever can reach that address.

;;; Code:

(require 'emacs-anki-backend)
(require 'seq)

(defgroup emacs-anki-connect nil
  "An AnkiConnect-shaped endpoint served from Emacs."
  :group 'emacs-anki)

(defconst emacs-anki-connect-api-version 6
  "The AnkiConnect API level this shim answers `version' with.

Six is the level current clients send and the one whose reply carries both
`result' and `error'.  Levels four and below drop the `error' field, so a
refusal cannot be expressed in them, and this shim does not speak them.")

(defcustom emacs-anki-connect-host "127.0.0.1"
  "IPv4 address the endpoint listens on.

The endpoint has no authentication: anything that can open a socket to this
address can read the collection and add notes to it.  The default is the
loopback interface, which is what keeps that reachable only from programs
already running on this machine.  Any other value publishes the collection
to everything that can route to that address."
  :type 'string
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-port 8765
  "Port the endpoint listens on, or t to accept any free one.

8765 is the port AnkiConnect uses, so clients configured for Anki find this
without being told.  Choosing t is useful when something else already holds
that port; ask `emacs-anki-connect-address' where the endpoint ended up."
  :type '(choice (integer :tag "Port number")
                 (const :tag "Any free port" t))
  :group 'emacs-anki-connect)

(define-error 'emacs-anki-connect-unsupported
  "This emacs-anki endpoint does not serve that AnkiConnect action")

;;; The actions served

(defconst emacs-anki-connect--actions
  '(("version"   nil              emacs-anki-connect--version)
    ("deckNames" "deck_tree_flat" emacs-anki-connect--deck-names)
    ("findNotes" "browser_search" emacs-anki-connect--find-notes)
    ("addNote"   "note_create"    emacs-anki-connect--add-note))
  "Each action served, the RPC API it needs, and the function answering it.

Four of AnkiConnect's forty-seven, because these four are the conversation a
dictionary add-on actually has: ask what the endpoint is, list the decks to
offer, look for a note that already holds the term, and add one when there
is none.  An API of nil means the action is about this shim rather than
about a collection, so no backend is consulted.

Growing this list means adding an action whose API the contract in
`emacs-anki-backend--api-names' already carries.  Anything else would be a
name no backend has ever served.")

(defconst emacs-anki-connect--page-size 500
  "Cards fetched per `browser_search' call while answering `findNotes'.")

(defun emacs-anki-connect--version (_params)
  "Answer `version' with the API level this endpoint speaks."
  emacs-anki-connect-api-version)

(defun emacs-anki-connect--deck-names (_params)
  "Answer `deckNames' with every deck name, as AnkiConnect does.

`deck_tree_flat' already reports the tree flattened with full names, which
is the shape AnkiConnect answers in, so only the names are taken."
  (vconcat (delq nil (mapcar (lambda (deck) (alist-get 'fullname deck))
                             (emacs-anki--rpc "deck_tree_flat")))))

(defun emacs-anki-connect--find-notes (params)
  "Answer `findNotes' with the note ids matching the query in PARAMS.

`browser_search' answers a page of cards and the total number of them, so
the pages are walked and the cards folded onto their notes: a note with
three cards is one match, which is what asking for notes means.

A page that answers nothing while the total claims more would otherwise
spin here, so that case stops and reports what was found.  Reporting fewer
notes than exist is bad; never answering at all is worse."
  (let ((query (alist-get 'query params))
        (seen (make-hash-table :test #'eql))
        (ids nil) (offset 0) (total nil))
    (unless (stringp query)
      (user-error "findNotes needs a query string"))
    (while (or (null total) (< offset total))
      (let* ((page (emacs-anki--rpc "browser_search"
                                    `((query . ,query)
                                      (offset . ,offset)
                                      (limit . ,emacs-anki-connect--page-size))))
             (rows (alist-get 'rows page)))
        (setq total (or (alist-get 'total page) 0))
        (dolist (row rows)
          (let ((note-id (alist-get 'noteId row)))
            (when (and note-id (not (gethash note-id seen)))
              (puthash note-id t seen)
              (push note-id ids))))
        (setq offset (if rows (+ offset (length rows)) total))))
    (vconcat (nreverse ids))))

(defun emacs-anki-connect--add-note (params)
  "Answer `addNote' by creating the note PARAMS describes.

AnkiConnect answers null when a note could not be added.  A refusal from the
backend arrives here as an error instead and is reported with its own
message, because null tells the caller nothing about what went wrong -- and
a dictionary add-on that cannot tell a duplicate from a missing note type
retries the request that will never work.

Media members -- `audio', `video', `picture' -- are not read.  A note
referring to a file this endpoint never stored would render as a broken
link, so the fields are taken as given and nothing is fetched."
  (let* ((note (alist-get 'note params))
         (deck (alist-get 'deckName note))
         (model (alist-get 'modelName note))
         (fields (alist-get 'fields note))
         (tags (alist-get 'tags note)))
    (unless (and (stringp deck) (not (string-empty-p deck)))
      (user-error "addNote needs a non-empty deckName"))
    (unless (and (stringp model) (not (string-empty-p model)))
      (user-error "addNote needs a non-empty modelName"))
    (unless (consp fields)
      (user-error "addNote needs at least one field"))
    (let ((created (emacs-anki--rpc
                    "note_create"
                    `((deck . ,deck)
                      (noteType . ,model)
                      ;; String keys: that is the shape every other caller of
                      ;; `note_create' in this tree sends, and the bridge
                      ;; matches field names against the note type by string.
                      (fields . ,(mapcar (lambda (field)
                                           (cons (format "%s" (car field))
                                                 (cdr field)))
                                         fields))
                      ,@(when tags (list (cons 'tags tags)))))))
      (or (alist-get 'noteId created)
          (error "The backend added the note but reported no identifier")))))

;;; Dispatch

(defun emacs-anki-connect--refuse (action reason)
  "Signal that ACTION is not served, naming it and giving REASON."
  (signal 'emacs-anki-connect-unsupported
          (list (format "unsupported action: %s (%s)" action reason))))

(defun emacs-anki-connect--serve (action params)
  "Return what ACTION answers for PARAMS.

Signals `emacs-anki-connect-unsupported', naming ACTION, when this shim does
not implement it or the active backend does not serve the API behind it.
The second check happens before the call rather than after the failure, so a
backend that cannot do the work is reported as such instead of as whatever
error it raised on the way down."
  (let ((entry (assoc action emacs-anki-connect--actions)))
    (unless entry
      (emacs-anki-connect--refuse (if (stringp action) action "(none given)")
                                  "not implemented by this endpoint"))
    (let ((api (nth 1 entry)))
      (when (and api (not (emacs-anki-backend-supports-p api)))
        (emacs-anki-connect--refuse
         action (format "the active backend does not serve %s" api)))
      (funcall (nth 2 entry) params))))

(defun emacs-anki-connect--answer (request)
  "Return the reply object for REQUEST, an AnkiConnect request object.

Every failure becomes an `error' string in the reply rather than an escaping
signal: a caller is owed an answer it can read, and a dropped connection
looks to it like the endpoint is gone."
  (condition-case err
      `((result . ,(emacs-anki-connect--serve (alist-get 'action request)
                                              (alist-get 'params request)))
        (error . :null))
    (emacs-anki-connect-unsupported
     `((result . :null) (error . ,(cadr err))))
    (error
     `((result . :null) (error . ,(error-message-string err))))))

(defun emacs-anki-connect--answer-body (body)
  "Return the reply object for BODY, the bytes of one request document."
  (condition-case err
      (let ((request (json-parse-string
                      (decode-coding-string body 'utf-8)
                      :object-type 'alist :array-type 'array
                      :null-object nil :false-object nil)))
        (unless (and request (listp request))
          (error "A request must be a JSON object"))
        (emacs-anki-connect--answer request))
    (error `((result . :null)
             (error . ,(format "unreadable request: %s"
                               (error-message-string err)))))))

;;; The HTTP surface

(defvar emacs-anki-connect--server nil
  "The listening process, or nil while the endpoint is stopped.")

(defvar emacs-anki-connect--connections nil
  "Accepted connections still open, so stopping can close every one.")

(defun emacs-anki-connect--content-length (head)
  "Return the Content-Length HEAD declares, or nil when it declares none."
  (let ((folded (downcase head)))
    (when (string-match "^content-length:[ \t]*\\([0-9]+\\)" folded)
      (string-to-number (match-string 1 folded)))))

(defun emacs-anki-connect--respond (proc status payload)
  "Send PAYLOAD to PROC as an HTTP reply with STATUS, then close PROC.

The connection is closed rather than kept alive.  Each request is one
round trip for these callers, and a pool of idle sockets on an
unauthenticated endpoint is surface with nothing asking for it."
  (let ((body (encode-coding-string
               (json-serialize payload :null-object :null) 'utf-8 t)))
    (process-send-string
     proc (concat (format "HTTP/1.1 %s\r\n" status)
                  "Content-Type: application/json; charset=utf-8\r\n"
                  (format "Content-Length: %d\r\n" (length body))
                  "Connection: close\r\n\r\n"
                  body))
    (process-send-eof proc))
  (emacs-anki-connect--close proc))

(defun emacs-anki-connect--maybe-answer (proc)
  "Answer PROC's request once all of it has arrived.

Nothing is sent while the request is still incomplete.  A short read is not
a malformed request, and refusing one would refuse traffic that was merely
split across packets."
  (let* ((input (process-get proc 'emacs-anki-connect-input))
         (split (string-match "\r\n\r\n" input)))
    (when split
      (let* ((head (substring input 0 split))
             (body (substring input (+ split 4)))
             (declared (emacs-anki-connect--content-length head)))
        (cond
         ((not (string-prefix-p "POST " head))
          (emacs-anki-connect--respond
           proc "405 Method Not Allowed"
           '((result . :null)
             (error . "this endpoint answers POST only"))))
         ((null declared)
          (emacs-anki-connect--respond
           proc "411 Length Required"
           '((result . :null)
             (error . "a request without Content-Length cannot be read"))))
         ((>= (length body) declared)
          (emacs-anki-connect--respond
           proc "200 OK"
           (emacs-anki-connect--answer-body (substring body 0 declared)))))))))

(defun emacs-anki-connect--filter (proc chunk)
  "Collect CHUNK from PROC and answer once a whole request has arrived."
  (process-put proc 'emacs-anki-connect-input
               (concat (process-get proc 'emacs-anki-connect-input) chunk))
  (emacs-anki-connect--maybe-answer proc))

(defun emacs-anki-connect--log (_server client _message)
  "Remember CLIENT, so stopping the endpoint closes it too."
  (push client emacs-anki-connect--connections))

(defun emacs-anki-connect--sentinel (proc _event)
  "Forget PROC once it is no longer live."
  (unless (process-live-p proc)
    (setq emacs-anki-connect--connections
          (delq proc emacs-anki-connect--connections))))

(defun emacs-anki-connect--close (proc)
  "Close PROC and forget it."
  (setq emacs-anki-connect--connections
        (delq proc emacs-anki-connect--connections))
  (when (process-live-p proc)
    (delete-process proc)))

;;; Starting and stopping

(defun emacs-anki-connect-running-p ()
  "Return non-nil while the endpoint is listening."
  (process-live-p emacs-anki-connect--server))

(defun emacs-anki-connect-address ()
  "Return (HOST . PORT) the endpoint is bound to, or nil when it is stopped.

Read from the socket rather than from the options.  The options say what was
asked for; this says where the listener actually is, which is the only
answer worth having once the port has been left to the system to choose."
  (when (emacs-anki-connect-running-p)
    (let ((local (process-contact emacs-anki-connect--server :local)))
      (cons (mapconcat #'number-to-string (seq-take local 4) ".")
            (aref local 4)))))

;;;###autoload
(defun emacs-anki-connect-start ()
  "Start the AnkiConnect-shaped endpoint and return its process.

The endpoint has no authentication, so what limits who can use it is the
address it binds.  `emacs-anki-connect-host' defaults to the loopback
interface, which keeps it reachable only from this machine.

Signals if the address is already taken, rather than leaving a listener the
caller believes is theirs."
  (interactive)
  (when (emacs-anki-connect-running-p)
    (let ((address (emacs-anki-connect-address)))
      (user-error "The AnkiConnect endpoint already listens on %s:%s"
                  (car address) (cdr address))))
  (setq emacs-anki-connect--server
        (make-network-process
         :name "emacs-anki-connect"
         :server t
         :host emacs-anki-connect-host
         :service emacs-anki-connect-port
         ;; Fixed to IPv4 so the bound address is the four numbers the host
         ;; option is written in, and so a loopback default cannot become
         ;; something wider by way of a name that resolves to both.
         :family 'ipv4
         :coding 'binary
         :noquery t
         :log #'emacs-anki-connect--log
         :filter #'emacs-anki-connect--filter
         :sentinel #'emacs-anki-connect--sentinel))
  (let ((address (emacs-anki-connect-address)))
    (message "AnkiConnect endpoint listening on %s:%s, unauthenticated"
             (car address) (cdr address)))
  emacs-anki-connect--server)

;;;###autoload
(defun emacs-anki-connect-stop ()
  "Stop the endpoint and close every connection it accepted.

Accepted connections are closed too rather than left to expire on their own:
a stopped listener whose sockets still answer is not stopped.  Calling this
while nothing is running does nothing, so it is safe to use to clean up."
  (interactive)
  (mapc #'emacs-anki-connect--close
        (copy-sequence emacs-anki-connect--connections))
  (setq emacs-anki-connect--connections nil)
  (when (process-live-p emacs-anki-connect--server)
    (delete-process emacs-anki-connect--server))
  (setq emacs-anki-connect--server nil))

(provide 'emacs-anki-connect)
;;; emacs-anki-connect.el ends here
