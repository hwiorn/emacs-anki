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
;; whether that backend serves it at all.  A fraction of AnkiConnect's forty-
;; seven actions is implemented here -- see `emacs-anki-connect--actions' for
;; the current list and count, which grows independently of this comment --
;; and an action outside that list, or one inside it whose backend cannot
;; serve it, is refused by name.  Refusing is the point: a caller handed an
;; empty list instead of a refusal concludes the collection is empty, and
;; writes a duplicate of every note in it.
;;
;; Security.  Loopback alone is not a boundary: a web page the user visits
;; runs on this machine too, and a browser will POST to 127.0.0.1 for it.  An
;; earlier version relied on the address and nothing else, and review wrote a
;; note into the collection from `Origin: https://evil.example' with a plain
;; `text/plain' POST.
;;
;; AnkiConnect itself does not have that hole, and this now does what it does
;; (plugin/web.py and plugin/util.py, read 2026-09-15): a request with no
;; Origin -- a local script, a native client -- is served; a request whose
;; Origin is on `emacs-anki-connect-cors-origins' is served and told so in
;; its CORS headers; anything else is refused with 403 before any action
;; runs.  The default allowlist is AnkiConnect's, `http://localhost', which
;; also admits 127.0.0.1 and browser-extension origins, because that is how
;; dictionary extensions reach it.  An optional API key can be required on
;; top, and listening beyond loopback is refused unless one is set.
;;
;; What this does not do is check the Host header a request carries against
;; `emacs-anki-connect-host': a page served from a name that resolves to
;; 127.0.0.1 -- an attacker's own domain pointed there, or the user's
;; resolver later repointing one already open in a tab -- reaches this
;; endpoint the same as a request actually addressed to it, which is the DNS
;; rebinding an Origin allowlist alone does not close.  The Origin check
;; above is what stands in its place, and that in turn assumes a browser
;; always attaches an Origin header to a cross-origin POST -- true of
;; `fetch' and XHR, which is how every AnkiConnect-speaking extension talks
;; to this endpoint, but not something this file verifies on its own.  A
;; request with no Origin is treated as a local program's; it is not proven
;; to be one.
;;
;; The default allowlist is also wider than reading `http://localhost' off
;; it suggests: `emacs-anki-connect--origin-allowed-p' admits
;; `http://127.0.0.1' on any port, and the three browser-extension schemes,
;; while that one entry is present -- so any local page on 127.0.0.1, not
;; only ones served from localhost, is let through too.

;;; Code:

(require 'emacs-anki-backend)
(require 'seq)

(defgroup emacs-anki-connect nil
  "An AnkiConnect-shaped endpoint served from Emacs."
  :group 'emacs-anki)

(defconst emacs-anki-connect-api-version 6
  "The AnkiConnect API level the `version' action answers with.

Six is the newest level AnkiConnect itself speaks.  It says nothing about
what shape a *reply* takes: that is decided per request, from the version
the request itself carries -- see `emacs-anki-connect--envelope-p' -- the
way AnkiConnect's own `format_success_reply' does.  Yomitan sends two.")

(defcustom emacs-anki-connect-host "127.0.0.1"
  "IPv4 address the endpoint listens on.

With no `emacs-anki-connect-api-key' configured, the endpoint carries no
authentication of its own: anything that can open a socket to this address
can read the collection and add notes to it.  The default is the loopback
interface, which is what keeps that reachable only from programs already
running on this machine.  Any other value publishes the collection to
everything that can route to that address, and `emacs-anki-connect-start'
refuses it unless a key is configured first."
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

(defcustom emacs-anki-connect-cors-origins '("http://localhost")
  "Browser origins allowed to use the endpoint.

A request with no Origin header is always served, as a local program's --
assumed, not proven: browsers attach Origin to a cross-origin POST, and that
is what this rule relies on (see the file's commentary on DNS rebinding).
A request with an Origin is served only if that origin is here -- otherwise
it is refused with 403 before anything runs.

The default is AnkiConnect's own.  While \"http://localhost\" is listed,
`http://127.0.0.1' on any port, `https://127.0.0.1' and browser-extension
origins (`chrome-extension://', `moz-extension://',
`safari-web-extension://') are admitted too, which is what lets a dictionary
extension work without configuration.  \"*\" admits every origin, which
hands the collection to any page the user visits."
  :type '(repeat string)
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-api-key nil
  "Key every request must carry in its `key' member, or nil for none.
An empty string counts as none, both for requests and for the address rule.

When set, a request without the key, or with another, is refused before any
action runs.  Setting one is also what allows `emacs-anki-connect-host' to be
an address outside loopback."
  :type '(choice (const :tag "No key" nil) string)
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-max-request-bytes (* 32 1024 1024)
  "Largest request, headers and body together, the endpoint will accept.

Anything larger is refused with 413 and the connection closed.  Without a
limit a client can make the editor hold whatever it sends.

32 MiB rather than a tighter bound: `storeMediaFile' carries its payload
as base64, a third again as large as the bytes it encodes, and a
dictionary extension's screenshot or short audio clip attachment can
already be a few megabytes of PNG or audio before that overhead.  A
one-MiB default (this option's original value) refused an ordinary
screenshot with 413 before the request was even read far enough to know
which action it was.  This is still a bound, not none: raise it further
only for a caller that needs to attach something larger still.

Applies only once a connection's headers are complete -- see
`emacs-anki-connect-max-header-bytes' for the separate, much smaller cap
on the phase before that."
  :type 'integer
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-max-header-bytes (* 64 1024)
  "Largest header block -- everything before the blank line that ends
headers -- the endpoint will accept from one connection.

Separate from, and far smaller than, `emacs-anki-connect-max-request-bytes':
that limit (32 MiB by default) is sized for a request whose body may
legitimately be large, and the header-incomplete phase used to be bound by
it too, letting a connection sending nothing but header-shaped bytes --
never reaching the blank line that ends them -- hold tens of MiB of pending
data before being refused (MINOR-3, round 3 review; reviewer's own
slowloris.py and memrecv.py measured the editor's memory climbing with
several such connections open at once).  64 KiB is generous for a real
header block -- Yomitan's own requests carry only a handful of ordinary
HTTP headers -- while bounding what an unfinished one can hold to a small
fraction of the body-phase limit.  Refused with 431 \"Request Header
Fields Too Large\" (RFC 6585), the status HTTP itself defines for this
case, rather than 413, which is for a body too large, not headers that
never became one."
  :type 'integer
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-idle-seconds 10
  "Seconds a connection may go without sending any more of its request.

AnkiConnect uses ten.  Every byte received resets this: a connection
that sends part of a request and then goes quiet -- rather than merely
slowly -- is closed once this many seconds pass with nothing more
arriving.  See `emacs-anki-connect-max-request-seconds' for the
separate, absolute cap on a request that keeps trickling in forever
without ever quite going idle."
  :type 'number
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-max-request-seconds 180
  "Most seconds one connection may take to send a whole request, in total.

Independent of `emacs-anki-connect-idle-seconds', which resets on every
byte received: without this, a connection sending one byte just before
each idle timeout would never be closed at all, no matter how long it
took.  180 seconds is well above how long even a slow local transfer of
`emacs-anki-connect-max-request-bytes' (32 MiB by default) should
reasonably take -- at a conservative 256 KiB/s that is 128 seconds --
while still being a bound rather than none.  A connection open longer
than this, whether or not it is still making token progress, is closed
without an answer, the same as one that has gone idle.

Applies only once a connection's headers are complete -- see
`emacs-anki-connect-max-header-seconds' for the separate, much shorter
cap on the phase before that."
  :type 'number
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-max-header-seconds 10
  "Most seconds one connection may take to finish sending its headers.

Separate from, and far shorter than, `emacs-anki-connect-max-request-seconds':
that cap (180s by default) is sized for a large body already underway, and
a connection that never gets that far -- one trickling only header bytes,
never reaching the blank line that ends them -- used to be bound by it too,
letting it hold one of `emacs-anki-connect-max-connections' slots for up to
that long while never carrying a request the endpoint could even begin to
read (MINOR-2, round 3 review; reviewer's own slowloris.py held 32 such
connections open, refusing every legitimate request with 503, for the
entire 180-second window).  10 seconds is generous for a header block --
comparable to `emacs-anki-connect-idle-seconds' -- while bounding this
phase far below the body-phase cap.  See
`emacs-anki-connect--max-seconds-for', which selects between the two."
  :type 'number
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-max-connections 32
  "Most connections the endpoint accepts at once.

AnkiConnect does not bound this, but an editor that keeps accepting while
sockets pile up eventually runs out of descriptors for its own work.  A
connection past this limit is refused with 503 and closed at once, rather
than accepted and left to wait."
  :type 'integer
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-max-queued-requests 64
  "Most completed requests `emacs-anki-connect--enqueue-or-serve' will queue
while another is being answered.

Every request's action runs one at a time, across every connection -- see
`emacs-anki-connect--serving' -- so a request that finishes arriving while
another is still being answered waits here instead of running immediately.
At most `emacs-anki-connect-max-connections' requests can ever be queued at
once in practice, since each holds one connection and a connection is
answered at most once; 64 is headroom above that default (32) rather than a
tight fit to it, so raising the connection limit does not also require
raising this.  A request past the limit is refused with 503 at once, rather
than accepted and left to wait indefinitely behind an already-full queue."
  :type 'integer
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-multi-max-actions 1000
  "Most actions a single `multi' request may name.

AnkiConnect itself does not bound this, but Emacs is single-threaded: a
`multi' naming an unbounded number of actions blocks whatever else Emacs
is doing for as long as running every one of them takes, and each is a
full request in its own right (including, potentially, another `multi').
1000 is generous headroom above what a dictionary popup's own batched
lookups (Yomitan's real caller of `multi') ever names in one call, while
still being a bound rather than none.  A request naming more is refused
before any of them run."
  :type 'integer
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-cards-info-max-ids 200
  "Most card ids a single `cardsInfo' call may name.

Each id named is one `browser_card' RPC -- rendering both sides' HTML and
resolving audio tags -- so an unbounded `cards' array is as expensive as
opening that many cards in the browser one at a time, with nothing else to
bound how many that is (MAJOR-1, round 4 review; the reviewer's own
queue.py measured 30,000 such calls, made through `multi', taking 65.9
seconds and blocking a second, concurrent request for 74.8 seconds behind
it).  200 is generous headroom above what Yomitan's own real usage (the
reviewer's own sim.js) ever names in one call -- a handful of ids, one
note's own cards -- while still being a bound rather than none.  A request
naming more is refused before any of them run."
  :type 'integer
  :group 'emacs-anki-connect)

(defcustom emacs-anki-connect-multi-max-elements 2000
  "Most RPC-costing elements a single `multi' request's actions may total.

`emacs-anki-connect-multi-max-actions' bounds only how many actions one
`multi' names, and `emacs-anki-connect-cards-info-max-ids' bounds only one
`cardsInfo' call's own `cards' array -- neither alone stops `multi' naming
many actions each with an array just under its own per-call cap (MAJOR-1,
round 4 review; the reviewer's own queue.py: `multi[1000 x
cardsInfo(30 ids)]', 30,000 `browser_card' calls in one request, serialized
behind Emacs's single thread).  A `cardsInfo' or `addNotes' action costs
the length of its own `cards'/`notes' array; every other action costs 1,
the same as `emacs-anki-connect-multi-max-actions' already counts it.  2000
is generous headroom above Yomitan's own real usage (the reviewer's own
sim.js: two actions per `multi' call, a handful of ids per `cardsInfo')
while still bounding the worst case to a few seconds rather than a minute.
A request whose actions total more is refused before any of them run."
  :type 'integer
  :group 'emacs-anki-connect)

(define-error 'emacs-anki-connect-unsupported
  "This emacs-anki endpoint does not serve that AnkiConnect action")

(defun emacs-anki-connect--key-configured-p ()
  "Return non-nil when `emacs-anki-connect-api-key' names a real key.

An empty string counts as none: a caller could otherwise satisfy it by
sending `\"key\":\"\"', which is a key requirement in name only."
  (and (stringp emacs-anki-connect-api-key)
       (not (string-empty-p emacs-anki-connect-api-key))))

(defun emacs-anki-connect--constant-time-string-equal-p (a b)
  "Return non-nil when strings A and B hold the same text.

Every byte of both is looked at regardless of an earlier mismatch, unlike
`equal' or `string-equal', which may return as soon as they find one:
comparing an attacker-supplied key against the configured one that way
leaks, through how long the reply takes, how many leading bytes it got
right.  Encoded length -- unavoidable without hashing first -- is the
only thing here allowed to take a shortcut, and it is compared with
`logxor' rather than by branching on it, so equal-length strings and
different-length ones still take the same shape of comparison."
  (let* ((abytes (encode-coding-string a 'utf-8 t))
         (bbytes (encode-coding-string b 'utf-8 t))
         (alen (length abytes))
         (blen (length bbytes))
         (diff (logxor alen blen)))
    (dotimes (i (max alen blen))
      (setq diff (logior diff
                         (logxor (if (< i alen) (aref abytes i) 0)
                                 (if (< i blen) (aref bbytes i) 0)))))
    (zerop diff)))

;;; The actions served

(defconst emacs-anki-connect--actions
  '(("version"                    nil                       emacs-anki-connect--version)
    ("deckNames"                  ("deck_tree_flat")        emacs-anki-connect--deck-names)
    ("findNotes"                  ("browser_search")        emacs-anki-connect--find-notes)
    ("findCards"                  ("browser_search")        emacs-anki-connect--find-cards)
    ("addNote"                    ("notes_can_add" "note_type_fields" "note_create")
     emacs-anki-connect--add-note)
    ("addNotes"                   ("notes_can_add" "note_type_fields" "note_create")
     emacs-anki-connect--add-notes)
    ("updateNoteFields"           ("notes_info" "note_update")
     emacs-anki-connect--update-note-fields)
    ("modelNames"                 ("note_types_list")       emacs-anki-connect--model-names)
    ("modelFieldNames"            ("note_type_fields")      emacs-anki-connect--model-field-names)
    ("notesInfo"                  ("notes_info")            emacs-anki-connect--notes-info)
    ("canAddNotes"                ("notes_can_add")         emacs-anki-connect--can-add-notes)
    ("canAddNotesWithErrorDetail" ("notes_can_add")
     emacs-anki-connect--can-add-notes-with-error-detail)
    ("storeMediaFile"             ("media_write_file")      emacs-anki-connect--store-media-file)
    ("cardsInfo"                  ("browser_card")          emacs-anki-connect--cards-info)
    ("multi"                      nil                       emacs-anki-connect--multi))
  "Each action served, every RPC API it calls, and the function answering it.

The second column is a list: EVERY backend API the action calls, not only the
one it ends on.  `emacs-anki-connect--serve' checks all of them before the
action runs, so a backend missing any one refuses the action by name instead
of failing partway (or, for `addNotes', turning the failure into `[null]').
The pure-backend test records the APIs each action really calls and fails when
this column omits one.

Fifteen of AnkiConnect's forty-seven. The original four are the
conversation a dictionary add-on has just to add one note by hand: ask what
the endpoint is, list the decks to offer, look for a note that already
holds the term, and add one when there is none. Nine more are what
Yomitan's popup needs beyond that: pick a note type and see its fields
before adding anything (`modelNames', `modelFieldNames'), show the
duplicate badge before the user commits
(`canAddNotes'/`canAddNotesWithErrorDetail'), read back what it already
added (`notesInfo'), attach audio or a screenshot (`storeMediaFile'), and
the batch/search surface Yomitan also calls (`addNotes',
`updateNoteFields', `findCards'). The last two are what Yomitan's own
`_invokeMulti' and `cardsInfo' calls need (`multi', `cardsInfo').  A nil
list means the action is about this shim rather than about a collection,
so no backend is consulted -- true of `version' and, in a different way, of
`multi', which consults a backend once per action inside it rather than
itself.  `canAddNotes' and `canAddNotesWithErrorDetail' share one API and
one duplicate-check implementation on the backend; only how the two
answers are shaped differs.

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

(defun emacs-anki-connect--card-not-found-error-p (err)
  "Return non-nil when ERR, a Lisp error condition, means a card was not found.

The backend signals `anki.errors.NotFoundError' for a card id
`browser_card' cannot find, whose message always names what it looked
for -- \"No such card: ...\" in the bundled `anki' package, confirmed
directly against it -- which is the marker matched here.  Anything else
(a backend crash, an unsupported query) is not this, and must not be
silently turned into an empty result the way `NotFoundError' is."
  (string-search "No such card" (error-message-string err)))

(defun emacs-anki-connect--cards-info (params)
  "Answer `cardsInfo' with per-card details for PARAMS' card ids.

Built from `browser_card', one request per id, because that is the API
this endpoint already has for a single card's full detail -- unlike
`notesInfo', `notes_info' has no per-card equivalent to batch this over.
Evaluated once, ahead of time (see `emacs-anki-connect--card-not-found-
error-p's docstring for the tradeoff this implies): no lighter existing
RPC answers only `cardId'/`note'/`queue'/`flags', and `browser_card'
also renders both sides' HTML and resolves audio tags per call, so
`cardsInfo' on many ids is as expensive as opening each one in the
browser individually; a purpose-built lighter RPC would be a new
backend surface, out of scope for this fix.

A requested id `browser_card' cannot find answers `{}', matching
AnkiConnect's own `cardsInfo', which appends `{}' only on a
`NotFoundError' -- see `emacs-anki-connect--card-not-found-error-p' --
rather than dropping the slot, so the reply still lines up positionally
with the ids that were asked for; any other error refuses the whole
request instead of hiding it behind an empty-looking answer.

Not every field AnkiConnect's own `cardsInfo' answers is here -- `fields',
`css', `factor', `interval', and the rest `browser_card' has no equivalent
for are left out -- but `cardId', `note', `queue', and `flags' are, which is
what Yomitan's own normalizer (`ext/anki-connect.js's
`_normalizeCardInfoArray') reads: the first two are required, or the card is
dropped as unrecognised; the other two are read with a default when absent.

`cards' must be nil or a real JSON array (`vectorp'), and every element of
it must be an integer -- mirrors `multi's own `actions' check exactly
(MINOR-4, round 4 review): the previous container check, `(and (listp
cards) (not (stringp cards)))', also accepted a JSON object, since an
alist is `listp' and not `stringp' the same as a real array is, and let
`(append cards nil)' hand a bare cons cell to `browser_card' as if it
were a card id.  A non-integer element (a nested array, an object,
`null') is refused here, in this module's own wording, rather than
reaching the backend to fail with whatever it happens to raise for it.

More than `emacs-anki-connect-cards-info-max-ids' of them is refused
outright, before any `browser_card' call runs (MAJOR-1, round 4 review):
see that option's docstring for why."
  (let ((cards (alist-get 'cards params)))
    (unless (or (null cards) (vectorp cards))
      (user-error "cardsInfo needs an array of card ids"))
    (when (> (length cards) emacs-anki-connect-cards-info-max-ids)
      (user-error "cardsInfo named %d card ids, past the %d limit"
                  (length cards) emacs-anki-connect-cards-info-max-ids))
    (setq cards (append cards nil))
    (dolist (card-id cards)
      (unless (integerp card-id)
        (user-error "cardsInfo needs an array of card ids, not %S" card-id)))
    (vconcat
     (mapcar (lambda (card-id)
               (condition-case err
                   (let ((card (emacs-anki--rpc "browser_card" `((cardId . ,card-id)))))
                     `((cardId . ,(alist-get 'cardId card))
                       (note . ,(alist-get 'noteId card))
                       (deckName . ,(alist-get 'deck card))
                       (modelName . ,(alist-get 'noteType card))
                       (question . ,(alist-get 'front card))
                       (answer . ,(alist-get 'back card))
                       (queue . ,(alist-get 'queue card))
                       (flags . ,(or (alist-get 'flag card) 0))))
                 (error
                  (if (emacs-anki-connect--card-not-found-error-p err)
                      nil
                    (signal (car err) (cdr err))))))
             cards))))

(defun emacs-anki-connect--action-element-cost (action)
  "Return the RPC/element cost ACTION would use if it ran, without running it.

One entry of `multi's own `actions'.  `cardsInfo' costs the length of its
own `cards' array (each element is one `browser_card' call);
`addNotes' costs the length of its own `notes' array (each element is at
least one backend call); every other action costs 1, the same as
`emacs-anki-connect-multi-max-actions' already counts it (MAJOR-1, round
4 review).  ACTION need not itself be well-formed for this to answer
something reasonable -- an absent or malformed `cards'/`notes' costs 1,
the same as any other simple action; whether ACTION is well-formed enough
to actually run is `emacs-anki-connect--answer's question, asked only
once this budget has already been found to fit."
  (let ((name (alist-get 'action action))
        (params (alist-get 'params action)))
    (cond
     ((equal name "cardsInfo")
      (let ((cards (alist-get 'cards params)))
        (max 1 (length (and (vectorp cards) cards)))))
     ((equal name "addNotes")
      (let ((notes (alist-get 'notes params)))
        (max 1 (length (and (vectorp notes) notes)))))
     (t 1))))

(defun emacs-anki-connect--multi (params)
  "Answer `multi' by running each of PARAMS' `actions' as its own request.

AnkiConnect's own `multi' maps its per-request handler over the list, so
each element of `actions' is answered exactly the way a top-level request
would be: its own `key' (not the outer request's) is what its own key check
consults, and its own `version' (not the outer request's) decides whether
its reply is enveloped -- see `emacs-anki-connect--answer' and
`emacs-anki-connect--envelope-p'.

`actions' must be an array (or absent, meaning none): a string value
would otherwise be iterated by `append' as its own character codes, the
same class of bug `cardsInfo's `cards' param had.  A JSON object (an
alist, once decoded) is not an array either, even though it is also
`listp' and not `stringp' -- accepting it used to let `actions' be an
object, whose elements are then cons cells rather than request objects,
so mapping `emacs-anki-connect--answer' over them raised a Lisp-internal
`wrong-type-argument' rather than this function's own wording (MINOR-6,
round 3 review).  A real JSON array always decodes to a vector -- see
`emacs-anki-connect--answer-body's `:array-type \\='array' -- so only a
vector (or the array being absent) is accepted now.  Each element of it
must itself be an object too, for the identical reason; a non-object
element (a number, a string, `t') is refused the same way rather than
reaching `emacs-anki-connect--answer' to fail there in Lisp's own words.

More than `emacs-anki-connect-multi-max-actions' of them is refused
outright, before any run -- see that option's docstring for why.  So is
an element that is itself a `multi': `emacs-anki-connect-multi-max-actions'
bounds only this request's own `actions', and a nested `multi' checks its
own `actions' against the identical cap independently, so `multi' naming
1000 actions each themselves a `multi' naming 1000 actions ran a million
actions total while neither single check ever saw more than 1000
(MAJOR-B, round 3 review; measured against the reviewer's own nested
fanout probe, a 300x300 nesting of `deckNames' ran for 46.7 seconds).
Refused outright rather than threading a shared, total-action budget
through the recursive `emacs-anki-connect--answer' call below: Yomitan's
own `_invokeMulti' (`ext/js/comm/anki-connect.js', the only real caller
of `multi' this endpoint answers to) never nests one `multi' inside
another, so no real caller is affected by closing this off entirely.

More than `emacs-anki-connect-multi-max-elements' of total
`emacs-anki-connect--action-element-cost' is also refused outright,
before any action runs (MAJOR-1, round 4 review): the action-count cap
above bounds how many actions this names, and each `cardsInfo' action's
own cap (`emacs-anki-connect-cards-info-max-ids') bounds its own `cards'
array, but neither alone stops many actions each with an array just
under its own per-call cap -- see that option's docstring for the
reviewer's own reproduction."
  (let ((actions (alist-get 'actions params)))
    (unless (or (null actions) (vectorp actions))
      (user-error "multi needs an array of actions"))
    (setq actions (append actions nil))
    (dolist (action actions)
      (unless (consp action)
        (user-error "multi needs an array of action objects")))
    (when (> (length actions) emacs-anki-connect-multi-max-actions)
      (user-error "multi named %d actions, past the %d limit"
                  (length actions) emacs-anki-connect-multi-max-actions))
    (dolist (action actions)
      (when (equal (alist-get 'action action) "multi")
        (user-error "multi does not allow a nested multi action")))
    (let ((total (apply #'+ (mapcar #'emacs-anki-connect--action-element-cost
                                    actions))))
      (when (> total emacs-anki-connect-multi-max-elements)
        (user-error "multi named actions totaling %d elements, past the %d limit"
                    total emacs-anki-connect-multi-max-elements)))
    (vconcat (mapcar #'emacs-anki-connect--answer actions))))

(defun emacs-anki-connect--find-cards (params)
  "Answer `findCards' with the card ids matching the query in PARAMS.

Unlike `findNotes', cards are not folded onto the notes they belong to: a
note with three matching cards answers three ids here, not one, which is
what AnkiConnect's own `findCards' answers too."
  (let ((query (alist-get 'query params))
        (ids nil) (offset 0) (total nil))
    (unless (stringp query)
      (user-error "findCards needs a query string"))
    (while (or (null total) (< offset total))
      (let* ((page (emacs-anki--rpc "browser_search"
                                    `((query . ,query)
                                      (offset . ,offset)
                                      (limit . ,emacs-anki-connect--page-size))))
             (rows (alist-get 'rows page)))
        (setq total (or (alist-get 'total page) 0))
        (dolist (row rows)
          (let ((card-id (alist-get 'cardId row)))
            (when card-id (push card-id ids))))
        (setq offset (if rows (+ offset (length rows)) total))))
    (vconcat (nreverse ids))))

(defun emacs-anki-connect--stringify-field-keys (fields)
  "Return FIELDS, an alist, with every key coerced to a string.

The bridge always matches a note's field names against its note type by
string; a key that arrived as a symbol from `json-parse-string' would
otherwise fail that match even when the name itself is right."
  (mapcar (lambda (field) (cons (format "%s" (car field)) (cdr field)))
          fields))

(defun emacs-anki-connect--normalize-note-fields (model-name fields)
  "Return FIELDS matched onto MODEL-NAME's real field names.

Case-insensitively, first match wins, and a name with no match is
dropped -- mirrors AnkiConnect's own `createNote' field loop (`for name,
value in note_args[\\='fields\\='].items(): for k in an.keys(): if
name.lower() == k.lower(): an[k] = value; break'), which is also what
this file's own `notes_can_add' precheck already does on the backend.
`note_create's own field-name check is exact-case, though, and would
otherwise refuse a note the precheck already allowed for differing only
in a field name's letter case.

MODEL-NAME not resolving to a real note type is not signalled here: the
precheck already reports that case with its own wording, so this simply
answers FIELDS unchanged rather than raising a second, less specific
error ahead of it."
  (or (ignore-errors
        (let ((real-names
               (append (emacs-anki--rpc
                        "note_type_fields" `((modelName . ,model-name)))
                       nil)))
          (delq nil
                (mapcar (lambda (field)
                          (let ((match (seq-find
                                        (lambda (name)
                                          (eq t (compare-strings
                                                 name nil nil (car field) nil nil t)))
                                        real-names)))
                            (when match (cons match (cdr field)))))
                        fields))))
      fields))

(defun emacs-anki-connect--note-payload (note)
  "Convert NOTE, an AnkiConnect note object, into `note_create' args.

Unvalidated on purpose beyond the field-name normalization below: both
`addNote' and `addNotes' ask `notes_can_add' about a note before this is
ever called on it, so what reaches here has already passed that check.
`addNotes' no longer sends this through `notes_create_batch' (round two
review, MAJOR-2 -- it now calls `note_create' directly, one note at a
time, so an earlier note in the same batch is a real duplicate by the
time an identical later one is checked); the guard against whatever
`notes_can_add' does not itself catch (a backend error on write) is now
`emacs-anki-connect--add-notes' own per-note `condition-case', not
`notes_create_batch's `continueOnError' (MINOR-6, round 3 review: this
docstring had not been updated to say so)."
  (let ((model (alist-get 'modelName note)))
    `((deck . ,(alist-get 'deckName note))
      (noteType . ,model)
      (fields . ,(emacs-anki-connect--normalize-note-fields
                  model
                  (emacs-anki-connect--stringify-field-keys (alist-get 'fields note))))
      ,@(let ((tags (alist-get 'tags note))) (when tags (list (cons 'tags tags)))))))

(defun emacs-anki-connect--add-note (params)
  "Answer `addNote' by creating the note PARAMS describes.

`notes_can_add' is asked about NOTE first, and its refusal -- if any -- is
signalled verbatim rather than reaching `note_create' at all: AnkiConnect's
own `addNote' raises from `createNote' before `collection.addNote' ever
runs, on exactly the reasons `notes_can_add' already checks (unknown note
type or deck, an empty first field, a duplicate without
`options.allowDuplicate'), and that is the wording this answers with.
`note_create' itself is unchanged -- its own existing callers, and its own
willingness to write a note `notes_can_add' would refuse, still work the
way they always have; only this action's path to it now asks first.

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
         (fields (alist-get 'fields note)))
    (unless (and (stringp deck) (not (string-empty-p deck)))
      (user-error "addNote needs a non-empty deckName"))
    (unless (and (stringp model) (not (string-empty-p model)))
      (user-error "addNote needs a non-empty modelName"))
    (unless (consp fields)
      (user-error "addNote needs at least one field"))
    (let ((check (car (emacs-anki-connect--notes-can-add `((notes . ,(list note)))))))
      (unless (alist-get 'canAdd check)
        (user-error "%s" (or (alist-get 'error check)
                             "cannot create note for unknown reason"))))
    (let ((created (emacs-anki--rpc "note_create"
                                    (emacs-anki-connect--note-payload note))))
      (let ((note-id (or (alist-get 'noteId created)
                         (error "The backend added the note but reported no identifier"))))
        ;; A note written from outside Emacs is otherwise invisible to the
        ;; person whose collection it is.
        (message "AnkiConnect: added note %s to deck %s" note-id deck)
        note-id))))

(defun emacs-anki-connect--add-notes (params)
  "Answer `addNotes' with one note id, or null for a failed one, per note.

Each note is checked through `notes_can_add' and, when it survives,
created through `note_create' immediately -- one note at a time, in the
same order `addNotes' received them -- rather than checking the whole
batch first and only then creating the survivors (the previous
implementation here, and MAJOR-2 in round two review): checking every
note against `notes_can_add' before any of them were written let two
duplicates of each other in the same batch both pass the check, since
neither was in the collection yet, and both got written.  AnkiConnect's
own `addNotes' has the identical property for the identical reason: it
calls `addNote' once per note, in order, so a note written earlier in
the same batch is a real duplicate by the time an identical later one in
the batch is checked.  A refused note becomes null without ever reaching
`note_create', the same way AnkiConnect's own `addNotes' answers null
for a note whose `addNote' call raised.

Wrapped in `condition-case' per note: a note that is not itself an
object signals `wrong-type-argument' while its `notes_can_add' payload
is being built, and answering null for only that element -- rather than
letting the error escape and turn the whole batch into a refusal -- is
what AnkiConnect's own per-note `addNote' catch already gets for it
too.

`notes' itself must be an array (or absent, meaning none), checked before
any of this runs: unlike `cardsInfo's `cards' and `multi's `actions', this
had no such check at all, so a string value (`\"notes\":\"ab\"') used to be
iterated by `append' as its own character codes -- the identical bug
class those two were already guarded against (MINOR-6, round 3 review)."
  (let ((notes (alist-get 'notes params)))
    (unless (or (null notes) (vectorp notes))
      (user-error "addNotes needs an array of notes"))
    (setq notes (append notes nil))
    (vconcat
     (mapcar
      (lambda (note)
        (condition-case err
            (let ((check (car (emacs-anki-connect--notes-can-add
                               `((notes . ,(list note)))))))
              (if (alist-get 'canAdd check)
                  (or (alist-get 'noteId
                                 (emacs-anki--rpc "note_create"
                                                  (emacs-anki-connect--note-payload note)))
                      :null)
                :null))
          ;; The backend not serving an API is not a failure of this note:
          ;; null for it would hide that every note in the batch fails alike.
          (emacs-anki-unsupported (signal (car err) (cdr err)))
          (error :null)))
      notes))))

(defun emacs-anki-connect--note-field-names (note-id)
  "Return NOTE-ID's own field names, as strings, from `notes_info'.

A nonexistent NOTE-ID answers no names at all here -- `note_update' itself
still signals for that case once it is asked to write to it, from its own
`col.get_note' call, so nothing is lost by not checking it twice."
  (let ((row (car (emacs-anki--rpc "notes_info" `((notes . ,(list note-id)))))))
    (mapcar (lambda (field) (symbol-name (car field)))
            (alist-get 'fields row))))

(defun emacs-anki-connect--update-note-fields (params)
  "Answer `updateNoteFields' by writing PARAMS' note's fields onto it.

`note_update' itself is unchanged and still does exactly what it always
did (`note[key] = str(value)`, signalling for an unknown key rather than
skipping it) -- other callers of it must keep seeing that. AnkiConnect's
own `updateNoteFields' behaves differently from that, so this asks
`notes_info' for the note's real field names first and adapts the
request to match before it ever reaches `note_update': a field name the
note does not have is dropped rather than sent through to fail the whole
call (upstream's own `if name in ankiNote:' skips it the same way), and a
`null' value is sent as `\"\"' rather than the four-letter text
`str()'-ing Python's `None' would answer.

Tags are never sent to the backend: AnkiConnect's own `updateNoteFields'
does not touch them either -- tag changes are a separate action,
`updateNoteTags', which Yomitan does not call here. Media members
(`audio', `video', `picture') are not read, for the same reason `addNote'
does not read them."
  (let* ((note (alist-get 'note params))
         (note-id (alist-get 'id note))
         (fields (emacs-anki-connect--stringify-field-keys (alist-get 'fields note))))
    (unless note-id
      (user-error "updateNoteFields needs a note id"))
    (let* ((valid-names (emacs-anki-connect--note-field-names note-id))
           (safe-fields
            (mapcar (lambda (field) (cons (car field) (or (cdr field) "")))
                    (seq-filter (lambda (field) (member (car field) valid-names))
                                fields))))
      (emacs-anki--rpc "note_update"
                        `((noteId . ,note-id) (fields . ,safe-fields))))
    :null))

(defun emacs-anki-connect--model-names (_params)
  "Answer `modelNames' with every note type name the collection has."
  (vconcat (emacs-anki--rpc "note_types_list")))

(defun emacs-anki-connect--model-field-names (params)
  "Answer `modelFieldNames' with PARAMS' modelName's fields, in order."
  (let ((model-name (alist-get 'modelName params)))
    (unless (and (stringp model-name) (not (string-empty-p model-name)))
      (user-error "modelFieldNames needs a non-empty modelName"))
    (vconcat (emacs-anki--rpc "note_type_fields" `((modelName . ,model-name))))))

(defun emacs-anki-connect--notes-info (params)
  "Answer `notesInfo' with fields, tags, and cards for PARAMS' note ids.

A requested id that does not exist answers `{}' at its own position,
matching `notes_info's own contract and AnkiConnect's own `notesInfo' --
skipping it instead would shift every id after it out of position, which
is worse than answering nothing for it.  The bridge already reports that
case as an empty row, which arrives here as nil (`notes_info's `{}' and
the empty alist decode to the same Lisp value), so it is passed through
rather than turned into an object full of null fields.  `tags' and
`cards' come back from the bridge as plain Lisp lists (every JSON array
does, on this decode path); `json-serialize' only recognises a vector as
a JSON array, so each is rebuilt into one here -- `fields' is left as
the alist it already is, since that is what `json-serialize' turns into
the JSON object it needs to stay."
  (vconcat
   (mapcar (lambda (row)
             (when row
               `((noteId . ,(alist-get 'noteId row))
                 (modelName . ,(alist-get 'modelName row))
                 (tags . ,(vconcat (alist-get 'tags row)))
                 (fields . ,(alist-get 'fields row))
                 (cards . ,(vconcat (alist-get 'cards row))))))
           (emacs-anki--rpc "notes_info" `((notes . ,(alist-get 'notes params)))))))

(defun emacs-anki-connect--json-bool (value)
  "Return VALUE coerced to a JSON-serializable boolean: `t' or `:false'.

`emacs-anki--rpc's replies decode JSON `false' as plain nil, which
`json-serialize' would otherwise write back out as an empty array rather
than `false'."
  (if value t :false))

(defun emacs-anki-connect--note-can-add-payload (note)
  "Convert NOTE for `notes_can_add', stringifying its `fields' keys.

`deckName', `modelName', and `options' are AnkiConnect's own note-object
member names, which is exactly what `notes_can_add' reads -- only `fields',
whose keys are the caller's own field names, needs the same string
coercion every other field dict sent to the backend gets."
  `((deckName . ,(alist-get 'deckName note))
    (modelName . ,(alist-get 'modelName note))
    (fields . ,(emacs-anki-connect--stringify-field-keys (alist-get 'fields note)))
    ,@(let ((options (alist-get 'options note)))
        (when options (list (cons 'options options))))))

(defun emacs-anki-connect--notes-can-add (params)
  "Ask the backend which of PARAMS' notes could be added.

Answers the shared `{canAdd, error}' shape `notes_can_add' returns.
`canAddNotes' and `canAddNotesWithErrorDetail' both call this so the
duplicate-check logic is not implemented twice; only how each shapes what
comes back differs."
  (let ((notes (alist-get 'notes params)))
    (emacs-anki--rpc "notes_can_add"
                      `((notes . ,(vconcat (mapcar #'emacs-anki-connect--note-can-add-payload
                                                   notes)))))))

(defun emacs-anki-connect--can-add-notes (params)
  "Answer `canAddNotes' with one boolean per note, dropping the error text."
  (vconcat (mapcar (lambda (row)
                     (emacs-anki-connect--json-bool (alist-get 'canAdd row)))
                   (emacs-anki-connect--notes-can-add params))))

(defun emacs-anki-connect--can-add-notes-with-error-detail (params)
  "Answer `canAddNotesWithErrorDetail' with `{canAdd, error}' per note."
  (vconcat (mapcar (lambda (row)
                     `((canAdd . ,(emacs-anki-connect--json-bool
                                   (alist-get 'canAdd row)))
                       (error . ,(or (alist-get 'error row) :null))))
                   (emacs-anki-connect--notes-can-add params))))

(defun emacs-anki-connect--store-media-file (params)
  "Answer `storeMediaFile' by base64-decoding PARAMS' data and writing it.

`filename' is rejected on any path separator (`file-name-nondirectory'
disagreeing with the name itself catches both a `../' escape and an
absolute path, the same check `media_write_batch'/`media_export' already
use on the backend) or an embedded NUL, before the backend is ever asked --
matching every other refusal in this file, which never risk running the
action they refuse."
  (let ((filename (alist-get 'filename params))
        (data (alist-get 'data params)))
    (unless (and (stringp filename) (not (string-empty-p filename)))
      (user-error "storeMediaFile needs a non-empty filename"))
    (unless (string-equal (file-name-nondirectory filename) filename)
      (user-error "storeMediaFile filename must not include a path separator: %s"
                  filename))
    (when (string-search "\0" filename)
      (user-error "storeMediaFile filename must not contain a NUL byte"))
    (when (member filename '("." ".."))
      ;; Neither carries a path separator, so the check above lets both
      ;; through; `.' would name the media directory itself and `..' its
      ;; parent, and the backend's default `deleteExisting' would then act
      ;; on one of those instead of a file inside the media directory.
      (user-error "storeMediaFile filename must not be . or ..: %s" filename))
    (unless (stringp data)
      (user-error "storeMediaFile needs base64 data"))
    (alist-get 'filename
               (emacs-anki--rpc "media_write_file"
                                `((name . ,filename)
                                  (data . ,data)
                                  (encoding . "base64"))))))

;;; Dispatch

(defun emacs-anki-connect--refuse (action reason)
  "Signal that ACTION is not served, naming it and giving REASON."
  (signal 'emacs-anki-connect-unsupported
          (list (format "unsupported action: %s (%s)" action reason))))

(defun emacs-anki-connect--serve (action params)
  "Return what ACTION answers for PARAMS.

Signals `emacs-anki-connect-unsupported', naming ACTION, when this shim does
not implement it or the active backend does not serve one of the APIs behind it.
The second check happens before the call rather than after the failure, so a
backend that cannot do the work is reported as such instead of as whatever
error it raised on the way down."
  (let ((entry (assoc action emacs-anki-connect--actions)))
    (unless entry
      (emacs-anki-connect--refuse (if (stringp action) action "(none given)")
                                  "not implemented by this endpoint"))
    (let ((missing (seq-find (lambda (api) (not (emacs-anki-backend-supports-p api)))
                             (nth 1 entry))))
      (when missing
        (emacs-anki-connect--refuse
         action (format "the active backend does not serve %s" missing)))
      (funcall (nth 2 entry) params))))

(defun emacs-anki-connect--envelope-p (request)
  "Return non-nil when REQUEST's `version' calls for the wrapped reply shape.

AnkiConnect's own `format_success_reply' (plugin/web.py) bases this on the
request's `version' member, defaulting to four when the request carries
none: four and below answer the bare result, and only a higher version gets
`{result, error}'.  Yomitan sends two, and its `_invoke' throws on any
`error' member present in the reply -- even one holding `null' -- so a
version-two request answered with the envelope reads to it as a refusal.

A refusal's own shape never depends on this: `format_exception_reply'
always answers the enveloped form, so only a success reply consults it."
  (> (alist-get 'version request 4) 4))

(defun emacs-anki-connect--invalid-version-p (request)
  "Return non-nil when REQUEST names a `version' that is not an integer.

AnkiConnect's own request schema (plugin/web.py's `request_schema')
types `version' as `integer' when present -- not required, so a request
naming none is fine, and JSON `null' does not satisfy `{\"type\":
\"integer\"}' any more than a string or a float does -- and
`jsonschema.validate' refuses the whole request before its own handler,
which performs the write, ever runs when that type does not match.
Checked here for the same reason and at the same point, before
`emacs-anki-connect--serve' runs anything: the `(> (alist-get \\='version
request 4) 4)' comparison inside `emacs-anki-connect--envelope-p' would
otherwise signal `wrong-type-argument' for a non-number `version' too,
but only after the action already ran, so a malformed request could
still write to the collection and be reported as invalid only
afterward.

`assq', not `alist-get', is what makes an explicit `null' distinct from
an absent `version': `alist-get's default (4) is used only when the key
is missing from REQUEST entirely, but a key present with a `null' value
decodes to a cons whose `cdr' is already `nil' -- `alist-get' would read
that `nil' back, not fall through to its default, so a request naming
`\"version\":null' needs its own presence check rather than only a
`null' value check on what `alist-get' returns."
  (let ((cell (assq 'version request)))
    (and cell (not (integerp (cdr cell))))))

(defun emacs-anki-connect--key-mismatch-p (request)
  "Return non-nil when REQUEST's `key' does not satisfy what is configured.

Mirrors AnkiConnect's own check (`plugin/__init__.py's `handler'):
`key != util.setting(\\='apiKey\\=')', whose unset default is Python `None'.
A request naming no `key' decodes to nil here too, so it is treated the
same as `None' there, and matches an unconfigured key.  A request naming
a real, non-empty `key' does not match `None', and is refused even with
none configured here -- the same as upstream -- so a caller misconfigured
to send one is told so rather than believing it authenticated.  An
empty-string `key' is still treated as none on both sides of the
comparison, rather than reproducing the narrower, accidental-looking
Python quirk where `\"\" != None' is also true.

The two real, non-empty strings case compares in constant time -- see
`emacs-anki-connect--constant-time-string-equal-p' -- since that is the
one comparison here an attacker able to send many requests could time."
  (let ((configured (and (emacs-anki-connect--key-configured-p)
                         emacs-anki-connect-api-key))
        (provided (let ((key (alist-get 'key request)))
                    (and (stringp key) (not (string-empty-p key)) key))))
    (cond
     ((and (null configured) (null provided)) nil)
     ((or (null configured) (null provided)) t)
     (t (not (emacs-anki-connect--constant-time-string-equal-p
              configured provided))))))

(defun emacs-anki-connect--answer (request)
  "Return the reply object for REQUEST, an AnkiConnect request object.

Every failure becomes an `error' string in the enveloped `{result, error}'
reply rather than an escaping signal: a caller is owed an answer it can
read, and a dropped connection looks to it like the endpoint is gone.  A
success is enveloped the same way only when REQUEST's `version' calls for
it -- see `emacs-anki-connect--envelope-p' -- and is the bare result
otherwise."
  (condition-case err
      (progn
        (when (emacs-anki-connect--invalid-version-p request)
          (error "version must be an integer"))
        (when (emacs-anki-connect--key-mismatch-p request)
          ;; AnkiConnect's own wording, so a client that recognises it can
          ;; tell the user what to configure.
          (error "valid api key must be provided"))
        (let ((result (emacs-anki-connect--serve (alist-get 'action request)
                                                  (alist-get 'params request))))
          (if (emacs-anki-connect--envelope-p request)
              `((result . ,result) (error . :null))
            result)))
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

(defvar emacs-anki-connect--serving nil
  "Non-nil while one connection's request is being answered.

`emacs-anki--rpc' pumps Emacs's own process I/O (`accept-process-output')
while it waits on the backend, and that pump runs every process's filter,
not only the one it was called for -- so a second connection's request
completing while the first is still being answered used to be answered
right then too, interleaved with the first rather than after it: two
identical `addNote' calls each ran their own `notes_can_add' check before
either's `note_create' had landed, so both saw no duplicate yet and both
wrote one (MAJOR-A, round 3 review).  Every request's action now runs one
at a time, across every connection, by consulting this flag in
`emacs-anki-connect--enqueue-or-serve' before ever calling
`emacs-anki-connect--answer-body' -- see that function and
`emacs-anki-connect--drain-queue'.")

(defvar emacs-anki-connect--queue nil
  "FIFO of (PROC BODY ORIGIN) triples waiting their turn to be answered.

Appended to at the tail, so `pop' -- from the head -- drains them in the
order their requests finished arriving.  See
`emacs-anki-connect--serving'.")

(defun emacs-anki-connect--serve-one (proc body origin)
  "Answer PROC's BODY, from ORIGIN, closing PROC if answering does not.

The same completion contract `emacs-anki-connect--maybe-answer' always
had: a non-local exit out of answering -- `C-g' while the backend is
called, a throw -- must not leave PROC open and forgotten, holding a slot
under the connection cap for good.  A PROC that died while queued (the
client hung up, or its idle window ran out before its turn came) is
simply skipped, rather than sent an answer nothing is listening for."
  (when (process-live-p proc)
    (let ((answered nil))
      (unwind-protect
          (progn
            (emacs-anki-connect--respond
             proc "200 OK" (emacs-anki-connect--answer-body body) origin)
            (setq answered t))
        (unless answered (emacs-anki-connect--close proc))))))

(defun emacs-anki-connect--drain-queue ()
  "Serve every request in `emacs-anki-connect--queue', in arrival order.

Marks `emacs-anki-connect--serving' for the duration, and always clears it
again -- even if serving one throws, or a non-local exit unwinds through
this -- so a stuck flag can never wedge the endpoint into queuing every
request forever.  A request that finishes arriving *while* this is
draining (through the very `accept-process-output' pump a slow backend
call makes, the reentrancy MAJOR-A is about) reaches
`emacs-anki-connect--enqueue-or-serve' too, and -- since this flag is
already set -- is appended to the same queue instead of answered inline,
so the `while' below picks it up in its turn rather than this function
ever being entered a second time."
  (setq emacs-anki-connect--serving t)
  (unwind-protect
      (while emacs-anki-connect--queue
        (apply #'emacs-anki-connect--serve-one (pop emacs-anki-connect--queue)))
    (setq emacs-anki-connect--serving nil)))

(defun emacs-anki-connect--enqueue-or-serve (proc body origin)
  "Answer PROC's BODY, from ORIGIN, now, or queue it if busy.

Refused with 503 at once, rather than queued, once
`emacs-anki-connect-max-queued-requests' are already waiting -- see that
option's docstring for why an unbounded queue is not the alternative.

Appends to `emacs-anki-connect--queue' in both branches below, never
overwrites it (MINOR-3, round 4 review): the queue is empty whenever
`emacs-anki-connect--serving' is nil in the ordinary case --
`emacs-anki-connect--drain-queue's `while' only exits once it is -- but a
non-local exit out of that loop can leave entries still queued with
`--serving' already reset to nil by its own `unwind-protect'; the
previous `(setq emacs-anki-connect--queue (list (list proc body
origin)))' here would then silently drop every one of them."
  (if emacs-anki-connect--serving
      (if (>= (length emacs-anki-connect--queue)
              emacs-anki-connect-max-queued-requests)
          (emacs-anki-connect--refuse-request
           proc "503 Service Unavailable" "too many requests already queued")
        (setq emacs-anki-connect--queue
              (nconc emacs-anki-connect--queue (list (list proc body origin)))))
    (setq emacs-anki-connect--queue
          (nconc emacs-anki-connect--queue (list (list proc body origin))))
    (emacs-anki-connect--drain-queue)))

(defun emacs-anki-connect--header (head name)
  "Return the value of header NAME in HEAD, or nil when it is absent.
NAME is matched without regard to case, as HTTP requires."
  (let ((case-fold-search t))
    (when (string-match (concat "^" (regexp-quote name) ":[ \t]*\\([^\r\n]*\\)")
                        head)
      (string-trim (match-string 1 head)))))

(defun emacs-anki-connect--content-length (head)
  "Return the Content-Length HEAD declares, or nil when it declares none."
  (let ((value (emacs-anki-connect--header head "content-length")))
    (when (and value (string-match-p "\\`[0-9]+\\'" value))
      (string-to-number value))))

(defun emacs-anki-connect--origin-allowed-p (origin)
  "Return non-nil when a request from ORIGIN may be served.

ORIGIN nil means the request carried no Origin header.  Browsers send one on
a cross-origin POST, so it is served as a local program's request; that is
an assumption this rule rests on, not something it checks.

The rule is AnkiConnect's, from plugin/web.py: listed origins are allowed,
\"*\" allows all, and while \"http://localhost\" is listed the loopback
address and browser extensions are allowed too."
  (let ((allowed emacs-anki-connect-cors-origins))
    (or (null origin)
        (member "*" allowed)
        (member origin allowed)
        (and (member "http://localhost" allowed)
             (or (member origin '("http://127.0.0.1" "https://127.0.0.1"))
                 (string-prefix-p "http://127.0.0.1:" origin)
                 (string-prefix-p "chrome-extension://" origin)
                 (string-prefix-p "moz-extension://" origin)
                 (string-prefix-p "safari-web-extension://" origin))))))

(defun emacs-anki-connect--send (proc status origin body)
  "Send BODY to PROC as a reply with STATUS, then close PROC.

ORIGIN, when non-nil, is named in the CORS headers so a browser-based caller
may read the reply.  The connection is closed rather than kept alive: each
request is one round trip for these callers, and idle sockets on this
endpoint are surface with nothing asking for them.

A client that hangs up before the reply is sent would make the send signal
from inside the process filter; that is caught, because the only thing left
to do then is close."
  (condition-case nil
      (progn
        (process-send-string
         proc (concat (format "HTTP/1.1 %s\r\n" status)
                      "Content-Type: application/json; charset=utf-8\r\n"
                      (if origin
                          (concat (format "Access-Control-Allow-Origin: %s\r\n" origin)
                                  "Access-Control-Allow-Headers: *\r\n")
                        "")
                      (format "Content-Length: %d\r\n" (length body))
                      "Connection: close\r\n\r\n"
                      body))
        (process-send-eof proc))
    (error nil))
  (emacs-anki-connect--close proc))

(defun emacs-anki-connect--respond (proc status payload &optional origin)
  "Send PAYLOAD to PROC as a JSON reply with STATUS, naming ORIGIN for CORS.

PAYLOAD failing to encode -- a value `json-serialize' cannot represent
(an IEEE infinity or NaN, for instance), reaching here from a handler or
a backend reply this file did not anticipate -- still answers PROC a
reply it can read, rather than letting the error escape this function
and drop the connection with nothing sent at all: the caller would
otherwise see a network failure instead of a message telling it what
went wrong."
  (emacs-anki-connect--send
   proc status origin
   (condition-case err
       (encode-coding-string (json-serialize payload :null-object :null) 'utf-8 t)
     (error
      (encode-coding-string
       (json-serialize
        `((result . :null)
          (error . ,(format "could not encode the reply: %s"
                            (error-message-string err))))
        :null-object :null)
       'utf-8 t)))))

(defun emacs-anki-connect--refuse-request (proc status reason)
  "Refuse PROC's request with STATUS and REASON, running nothing."
  (emacs-anki-connect--respond
   proc status `((result . :null) (error . ,reason))))

(defun emacs-anki-connect--cancel-idle-timer (proc)
  "Cancel PROC's idle timer, if it still has one, and forget it.

Answering a request and going idle both end that timer's job, for different
reasons, so both call this rather than each cancelling it their own way."
  (let ((timer (process-get proc 'emacs-anki-connect-timer)))
    (when (timerp timer) (cancel-timer timer)))
  (process-put proc 'emacs-anki-connect-timer nil))

(defun emacs-anki-connect--max-seconds-for (proc)
  "Return the absolute time cap that currently applies to PROC.

While PROC's headers are still incomplete, the far shorter
`emacs-anki-connect-max-header-seconds' applies rather than
`emacs-anki-connect-max-request-seconds' -- MINOR-2, round 3 review: see
that option's docstring for why the two are not the same cap."
  (if (process-get proc 'emacs-anki-connect-header-end)
      emacs-anki-connect-max-request-seconds
    emacs-anki-connect-max-header-seconds))

(defun emacs-anki-connect--reset-idle-timer (proc)
  "Extend PROC's idle window, bounded by the overall request time cap.

Called on connection accept and again on every chunk of a request that
arrives afterward: each byte received is progress, and resets how long
PROC may go without sending any more (`emacs-anki-connect-idle-seconds')
-- unlike the single timer this endpoint used to set once at accept
time and never move, which closed a connection sending a large body
slower than that window even while bytes kept arriving (MAJOR-1).

The absolute cap this call re-derives from `emacs-anki-connect--max-
seconds-for' still bounds the total, independent of how often PROC makes
token progress: closed at once, with no further timer, once that many
seconds have passed since accept, whether or not this call would
otherwise have scheduled one."
  (emacs-anki-connect--cancel-idle-timer proc)
  (let* ((started (or (process-get proc 'emacs-anki-connect-started)
                      (float-time)))
         (remaining (- (emacs-anki-connect--max-seconds-for proc)
                      (- (float-time) started))))
    (if (<= remaining 0)
        (emacs-anki-connect--close proc)
      (process-put proc 'emacs-anki-connect-timer
                   (run-at-time (min emacs-anki-connect-idle-seconds remaining)
                                nil #'emacs-anki-connect--close proc)))))

(defun emacs-anki-connect--buffer (proc)
  "Return PROC's request accumulator buffer, creating it if needed.

A unibyte buffer rather than a growing Lisp string: appending CHUNK to a
buffer with `insert' is not a fresh copy of everything received so far
the way `concat' is, which is what made receiving a large request
quadratic in its size (MAJOR-1)."
  (or (process-get proc 'emacs-anki-connect-buffer)
      (let ((buffer (generate-new-buffer " *emacs-anki-connect-request*" t)))
        (with-current-buffer buffer
          (set-buffer-multibyte nil)
          (buffer-disable-undo))
        (process-put proc 'emacs-anki-connect-buffer buffer)
        buffer)))

(defun emacs-anki-connect--forget-buffer (proc)
  "Kill PROC's request accumulator buffer, if it has one, and forget it."
  (let ((buffer (process-get proc 'emacs-anki-connect-buffer)))
    (when (buffer-live-p buffer) (kill-buffer buffer)))
  (process-put proc 'emacs-anki-connect-buffer nil))

(defun emacs-anki-connect--find-header-end (proc buffer)
  "Search BUFFER for PROC's header terminator; return the position after it.

Resumes from wherever the last search left off (minus three bytes, since
the four-byte terminator can straddle a chunk boundary) instead of
rescanning from the start of BUFFER on every call -- the other half of
what made the header-not-yet-complete phase quadratic (MAJOR-1) once a
request is split across many chunks.  Returns nil, and remembers where
to resume, when the terminator has not arrived yet."
  (with-current-buffer buffer
    (let ((from (max (point-min)
                     (- (or (process-get proc 'emacs-anki-connect-search-from)
                            (point-min))
                        3))))
      (goto-char from)
      (if (search-forward "\r\n\r\n" nil t)
          (point)
        (process-put proc 'emacs-anki-connect-search-from (point-max))
        nil))))

(defun emacs-anki-connect--parse-head (proc buffer header-end)
  "Parse and cache PROC's request line and headers from BUFFER, once.

HEADER-END is the position `emacs-anki-connect--find-header-end' found,
right after the blank line ending the headers.  Everything this decides
-- Content-Length, Origin and whether it is allowed, the method -- is
computed here a single time and read back from the process, rather than
re-derived from the growing buffer on every chunk that arrives after
this (MAJOR-1)."
  (let* ((head (with-current-buffer buffer
                 (buffer-substring-no-properties (point-min) (- header-end 4))))
         (origin (emacs-anki-connect--header head "origin")))
    (process-put proc 'emacs-anki-connect-header-end header-end)
    (process-put proc 'emacs-anki-connect-declared
                 (emacs-anki-connect--content-length head))
    (process-put proc 'emacs-anki-connect-origin origin)
    (process-put proc 'emacs-anki-connect-origin-allowed-p
                 (emacs-anki-connect--origin-allowed-p origin))
    (process-put proc 'emacs-anki-connect-options-p
                 (string-prefix-p "OPTIONS " head))
    (process-put proc 'emacs-anki-connect-post-p
                 (string-prefix-p "POST " head))))

(defun emacs-anki-connect--ensure-header-parsed (proc buffer)
  "Return PROC's cached header end in BUFFER, parsing it once if not cached.

Memoized on `emacs-anki-connect-header-end' (MAJOR-1): a second call once
that is already set is a plain read, not a second parse.  Called from
`emacs-anki-connect--filter', before `emacs-anki-connect--reset-idle-
timer', so a chunk that completes the headers has already updated
`emacs-anki-connect-header-end' by the time the timer's cap is chosen --
see `emacs-anki-connect--max-seconds-for' -- rather than that call still
finding it unset and applying the far shorter header-phase cap's
remaining time to a connection whose headers had, in fact, just finished
(MINOR-2, round 4 review).  `emacs-anki-connect--maybe-answer' calls this
again afterward, purely as the memoized read."
  (let ((header-end (process-get proc 'emacs-anki-connect-header-end)))
    (unless header-end
      (setq header-end (emacs-anki-connect--find-header-end proc buffer))
      (when header-end
        (emacs-anki-connect--parse-head proc buffer header-end)))
    header-end))

(defun emacs-anki-connect--maybe-answer (proc)
  "Answer PROC's request once enough of it has arrived to decide.

Nothing is sent while the headers are still incomplete, since a short read is
not a malformed request.  Everything that can refuse a request -- its size,
its origin -- is decided from the headers alone, so a refused request is
never read to the end and nothing it asks for ever runs."
  (let* ((buffer (emacs-anki-connect--buffer proc))
         (limit emacs-anki-connect-max-request-bytes)
         (header-end (emacs-anki-connect--ensure-header-parsed proc buffer)))
    (cond
     ((null header-end)
      (when (> (buffer-size buffer) emacs-anki-connect-max-header-bytes)
        (emacs-anki-connect--refuse-request
         proc "431 Request Header Fields Too Large"
         "request headers exceed the header size limit")))
     (t
      (let* ((declared (process-get proc 'emacs-anki-connect-declared))
             (origin (process-get proc 'emacs-anki-connect-origin))
             (allowed (process-get proc 'emacs-anki-connect-origin-allowed-p)))
        (cond
         ((not allowed)
          (emacs-anki-connect--refuse-request
           proc "403 Forbidden" (format "origin not allowed: %s" origin)))
         ((process-get proc 'emacs-anki-connect-options-p)
          (emacs-anki-connect--send proc "200 OK" origin ""))
         ((not (process-get proc 'emacs-anki-connect-post-p))
          (emacs-anki-connect--refuse-request
           proc "405 Method Not Allowed" "this endpoint answers POST only"))
         ((null declared)
          (emacs-anki-connect--refuse-request
           proc "411 Length Required"
           "a request without Content-Length cannot be read"))
         ((> (+ (1- header-end) declared) limit)
          (emacs-anki-connect--refuse-request
           proc "413 Content Too Large" "request body exceeds the size limit"))
         ((>= (buffer-size buffer) (+ (1- header-end) declared))
          ;; The action this dispatches may call `emacs-anki--rpc', which
          ;; waits on a backend by pumping Emacs's process I/O -- including
          ;; this very connection's.  Marking it as answering, and forgetting
          ;; the accumulator buffer, is what keeps a byte that arrives
          ;; during that wait from being read as a second copy of the
          ;; request already in hand.  The idle timer is cancelled here too,
          ;; for the same reason: it would otherwise still be counting down
          ;; against a connection that is no longer idle, and a backend
          ;; slower than it would have this close the connection out from
          ;; under the very answer it is waiting to send.
          (emacs-anki-connect--cancel-idle-timer proc)
          (process-put proc 'emacs-anki-connect-responding t)
          (let ((body (with-current-buffer buffer
                        (buffer-substring-no-properties
                         header-end (+ header-end declared)))))
            (emacs-anki-connect--forget-buffer proc)
            ;; Answered now, or queued behind whatever is already being
            ;; answered -- see `emacs-anki-connect--enqueue-or-serve' and
            ;; `emacs-anki-connect--serving' (MAJOR-A).  Either way, the
            ;; eventual answer-or-close-on-non-local-exit contract is
            ;; `emacs-anki-connect--serve-one's, not this call's own.
            (emacs-anki-connect--enqueue-or-serve proc body origin)))))))))

(defun emacs-anki-connect--filter (proc chunk)
  "Collect CHUNK from PROC and answer once a whole request has arrived.

Nothing is collected once PROC is already answering a completed request --
see `emacs-anki-connect--maybe-answer' -- because a byte that arrives during
that wait belongs to whatever comes after this request, if anything, and
this connection closes as soon as the answer is sent regardless.

`emacs-anki-connect--reset-idle-timer' can close PROC synchronously, right
here, when this chunk arrives after the absolute request-time cap has
already elapsed -- and once it does, `emacs-anki-connect--close' has
already forgotten PROC's buffer.  `emacs-anki-connect--maybe-answer' must
not be called after that: it would ask `emacs-anki-connect--buffer' for
one, find none, and create a fresh one for a process that is already
dead -- one nothing will ever kill again (MINOR-1, round 3 review;
reproduces the reviewer's own leak.el).

Headers are parsed -- via `emacs-anki-connect--ensure-header-parsed' --
before the idle timer is reset, not after: `emacs-anki-connect--reset-
idle-timer' consults `emacs-anki-connect-header-end' (through
`emacs-anki-connect--max-seconds-for') to decide which absolute cap
applies, and the chunk that completes the headers must have that
decided correctly for *this* call, not merely by the next one (MINOR-2,
round 4 review; reproduces the reviewer's own edge.py)."
  (unless (process-get proc 'emacs-anki-connect-responding)
    (let ((buffer (emacs-anki-connect--buffer proc)))
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert chunk))
      (emacs-anki-connect--ensure-header-parsed proc buffer))
    (emacs-anki-connect--reset-idle-timer proc)
    (when (process-live-p proc)
      (emacs-anki-connect--maybe-answer proc))))

(defun emacs-anki-connect--log (_server client _message)
  "Remember CLIENT, so stopping the endpoint closes it too.

A connection past `emacs-anki-connect-max-connections' already open is
refused with 503 and closed at once, before any request of it is read.

Otherwise, a timer closes it if no whole request arrives within
`emacs-anki-connect-idle-seconds', extended as more of one does (see
`emacs-anki-connect--reset-idle-timer'), so a client that goes quiet
halfway through cannot hold a connection forever -- and neither can one
that never quite goes quiet, bounded by
`emacs-anki-connect-max-request-seconds' instead."
  (if (>= (length emacs-anki-connect--connections)
          emacs-anki-connect-max-connections)
      (emacs-anki-connect--refuse-request
       client "503 Service Unavailable" "too many connections")
    (push client emacs-anki-connect--connections)
    (process-put client 'emacs-anki-connect-started (float-time))
    (emacs-anki-connect--reset-idle-timer client)))

(defun emacs-anki-connect--sentinel (proc _event)
  "Forget PROC once it is no longer live, dropping any queued entry too.

`emacs-anki-connect--serve-one' already skips a dead PROC when its turn
in `emacs-anki-connect--queue' comes, but until then its entry -- up to
`emacs-anki-connect-max-request-bytes' of body -- stayed queued for as
long as it took to drain everything ahead of it, holding that memory for
a connection that will never be served (MINOR-1, round 4 review;
reviewer's own queue.py measured RSS climbing from abandoned
connections' queued bodies alone).  Removed here instead, the moment
this connection is noticed dead, rather than waiting for its turn."
  (unless (process-live-p proc)
    (setq emacs-anki-connect--connections
          (delq proc emacs-anki-connect--connections))
    (setq emacs-anki-connect--queue
          (seq-remove (lambda (entry) (eq (car entry) proc))
                      emacs-anki-connect--queue))))

(defun emacs-anki-connect--close (proc)
  "Close PROC, cancel its idle timer, forget its buffer, and forget it."
  (emacs-anki-connect--cancel-idle-timer proc)
  (emacs-anki-connect--forget-buffer proc)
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

(defun emacs-anki-connect--loopback-p (host)
  "Return non-nil when HOST names the loopback interface."
  (or (equal host "localhost")
      (string-match-p "\\`127\\.[0-9]+\\.[0-9]+\\.[0-9]+\\'" host)))

;;;###autoload
(defun emacs-anki-connect-start ()
  "Start the AnkiConnect-shaped endpoint and return its process.

With no `emacs-anki-connect-api-key' configured, the endpoint carries no
authentication of its own, so what limits who can use it is the address it
binds and the origin allowlist in `emacs-anki-connect-cors-origins'.
`emacs-anki-connect-host' defaults to the loopback interface, which keeps it
reachable only from this machine.

Signals if the address is already taken, rather than leaving a listener the
caller believes is theirs."
  (interactive)
  (when (emacs-anki-connect-running-p)
    (let ((address (emacs-anki-connect-address)))
      (user-error "The AnkiConnect endpoint already listens on %s:%s"
                  (car address) (cdr address))))
  (unless (or (emacs-anki-connect--loopback-p emacs-anki-connect-host)
              (emacs-anki-connect--key-configured-p))
    (user-error "%s" (concat (format "Refusing to listen on %s without an API key: "
                                     emacs-anki-connect-host)
                             "anything that can reach that address could read and "
                             "write the collection.  Set "
                             "`emacs-anki-connect-api-key' first")))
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
    (message "AnkiConnect endpoint listening on %s:%s (%s)"
             (car address) (cdr address)
             (if (emacs-anki-connect--key-configured-p)
                 "API key required"
               "no API key; web pages refused unless allowlisted")))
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
  ;; A queued request's PROC is one of the connections just closed above,
  ;; so `emacs-anki-connect--serve-one' would skip it on its turn anyway;
  ;; dropped here too so a later restart never inherits a stale queue or a
  ;; `--serving' flag stuck on `t' by, say, an earlier test's own bug.
  (setq emacs-anki-connect--queue nil)
  (setq emacs-anki-connect--serving nil)
  (when (process-live-p emacs-anki-connect--server)
    (delete-process emacs-anki-connect--server))
  (setq emacs-anki-connect--server nil))

(provide 'emacs-anki-connect)
;;; emacs-anki-connect.el ends here
