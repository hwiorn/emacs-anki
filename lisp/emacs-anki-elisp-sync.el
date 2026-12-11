;;; emacs-anki-elisp-sync.el --- Sync a collection from Emacs alone -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-13-sync-path-plan.md
;;
;; This talks to AnkiWeb -- the current, live sync server.  What is old here is
;; not the server but the shape of the request.
;;
;; Anki's current client speaks sync version 11, which compresses every request
;; and response with zstd.  Emacs cannot do that: it decompresses gzip and
;; compresses nothing at all, not even zlib.  Version 11 is therefore closed to
;; a pure Emacs Lisp client.
;;
;; The server still answers an older shape.  A request carrying no `anki-sync'
;; header is read as multipart/form-data, where the field `c' set to "0" says
;; the body is uncompressed.  The server pins such a request to sync version 10
;; and, because version 10 predates the schema 18 collection format, hands back
;; a **schema 11** collection -- the schema `emacs-anki-elisp-db.el' already
;; owns, in which decks, notetypes and config are plain JSON rather than
;; protobuf blobs.  One decision buys both: nothing to compress, nothing to
;; decode.
;;
;; That the server accepts it is not a guess.  `SYNC_VERSION_MIN' is 8 in
;; Anki's own source, and measured 2026-09-13 against Anki 26.8.1's bundled
;; sync server: `hostKey', `meta' and `download' all answered over this path
;; uncompressed, and the downloaded file was 151,552 bytes of schema-11 SQLite.
;;
;; Whether *production AnkiWeb* still answers it cannot be settled from here --
;; it is closed source and free to drop old clients.
;; `scripts/verify-ankiweb-sync-path.el' settles it against a real account,
;; and until it has, this module sends AnkiWeb nothing.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'url)
(require 'url-domsuf)
(require 'url-http)
(require 'gnutls)
(require 'emacs-anki-elisp-db)

(defgroup emacs-anki-sync nil
  "Talking to a sync server from Emacs alone."
  :group 'emacs-anki)

(define-error 'emacs-anki-sync-failed "A sync step did not complete")

(defconst emacs-anki-elisp-sync-version 10
  "Legacy v10 sync protocol version constant (kept for compatibility).")

(defcustom emacs-anki-elisp-sync-protocol 'v11
  "Sync protocol version used by the pure Emacs backend.

`v11' uses Anki's modern Direct POST transport with the `anki-sync' JSON
header and optional `zstd' compression (when the `zstd' binary is on PATH).
`v10' uses the legacy uncompressed multipart (`c=0') transport."
  :type '(choice (const :tag "Sync v11 (Direct POST + zstd, modern Anki)" v11)
                 (const :tag "Sync v10 (Legacy uncompressed multipart)" v10))
  :group 'emacs-anki-sync)

(defcustom emacs-anki-elisp-sync-use-zstd t
  "When non-nil and `zstd' is available, compress Sync v11 payloads with zstd."
  :type 'boolean
  :group 'emacs-anki-sync)

(defcustom emacs-anki-elisp-sync-zstd-min-bytes 256
  "Minimum payload byte size before spawning `zstd' for Sync v11 requests.
Tiny control payloads (such as `{}` for `chunk'/`finish') are faster and
smaller uncompressed (`c=0') than spawning an external `zstd' process."
  :type 'integer
  :group 'emacs-anki-sync)

(defvar emacs-anki-elisp-sync--request-headers nil
  "When non-nil, overrides `url-request-extra-headers' for the current sync POST.")

(defun emacs-anki-elisp-sync--active-version ()
  "Return the numeric sync protocol version (11 or 10) currently configured."
  (if (eq emacs-anki-elisp-sync-protocol 'v11) 11 emacs-anki-elisp-sync-version))

(defun emacs-anki-elisp-sync--zstd-magic-p (bytes)
  "Return non-nil when BYTES begins with the 4-byte Zstandard frame magic."
  (and (stringp bytes)
       (>= (length bytes) 4)
       (= (aref bytes 0) #x28)
       (= (aref bytes 1) #xb5)
       (= (aref bytes 2) #x2f)
       (= (aref bytes 3) #xfd)))

(defun emacs-anki-elisp-sync--zstd-run (args bytes)
  "Pipe unibyte BYTES through `zstd' with ARGS and return unibyte output."
  (let ((zstd (executable-find "zstd")))
    (unless zstd
      (signal 'emacs-anki-sync-failed
              (list "The `zstd' command is required for compressed Sync v11 payloads")))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert (if (multibyte-string-p bytes)
                  (encode-coding-string bytes 'utf-8)
                bytes))
      (let* ((coding-system-for-read 'binary)
             (coding-system-for-write 'binary)
             (rc (apply #'call-process-region (point-min) (point-max)
                        zstd t '(t nil) nil args)))
        (unless (eq rc 0)
          (signal 'emacs-anki-sync-failed
                  (list (format "zstd %S failed with exit status %s" args rc))))
        (buffer-string)))))

(defun emacs-anki-elisp-sync--zstd-compress (bytes)
  "Compress BYTES using Zstandard and return unibyte compressed bytes."
  (emacs-anki-elisp-sync--zstd-run '("-q" "-c") bytes))

(defun emacs-anki-elisp-sync--zstd-decompress (bytes)
  "Decompress Zstandard-framed BYTES and return unibyte output."
  (emacs-anki-elisp-sync--zstd-run '("-q" "-d" "-c") bytes))

(defun emacs-anki-elisp-sync--v11-header (vars compressed)
  "Build the JSON value for the Sync v11 `anki-sync' HTTP header.
VARS is the alist of form variables (`k', `s'); COMPRESSED is non-nil when
the request body is zstd-compressed (`c=1')."
  (let ((hkey (or (cdr (assoc "k" vars)) ""))
        (skey (or (cdr (assoc "s" vars)) "")))
    (json-serialize `((v . 11)
                      (k . ,hkey)
                      (c . ,(if compressed 1 0))
                      (s . ,skey)))))

(defconst emacs-anki-elisp-sync--boundary "Anki-sync-boundary"
  "Multipart boundary.  Anki's own older client used this literal.")

(defcustom emacs-anki-sync-endpoint "https://sync.ankiweb.net/"
  "Base URL of the sync server.

The default is AnkiWeb.  Point this at a self-hosted server -- Anki ships one,
runnable as

  python -c \"from anki.syncserver import run_sync_server; run_sync_server()\"

with SYNC_USER1, SYNC_BASE, SYNC_HOST and SYNC_PORT in the environment -- to
sync without AnkiWeb at all.

An endpoint that is not AnkiWeb is not subject to
`emacs-anki-sync-ankiweb-verified': it is the server the user chose, and its
behaviour is theirs to know."
  :type 'string
  :group 'emacs-anki-sync)

(defcustom emacs-anki-elisp-sync-redirect-hosts nil
  "Host names a sync request may be redirected to, besides the usual ones.

A 307 or 308 reply makes the request go again, body and credential included,
to the host it names, so few hosts are followed: the endpoint's own, a sibling
under the same parent domain (sync1.ankiweb.net to sync2.ankiweb.net -- the
endpoint's host without its first label, unless that is a public suffix such
as co.uk) and anything under ankiweb.net.  A redirect to any other host is
refused with an error naming it, and nothing is sent there.  List here, by
exact name, a host a server you trust redirects to.

Whatever the host, the redirect must be to https, or to http when the
endpoint is itself http on a loopback address and so is the host."
  :type '(repeat string)
  :group 'emacs-anki-sync)

(defun emacs-anki-elisp-sync--multipart (vars payload)
  "Assemble VARS and PAYLOAD into the multipart body the older path expects.

VARS is an alist of form field names to values; PAYLOAD becomes the `data'
field.  The field `c' is added, set to \"0\", which is what tells the server
the payload is not compressed -- the single fact that makes syncing from
Emacs possible at all.

The result is unibyte.  What travels here is SQLite, not text, and bytes
handed to a coding system would come back as a corrupt collection rather than
as an error."
  (let ((bdry (concat "--" emacs-anki-elisp-sync--boundary))
        (parts nil))
    (dolist (kv (cons '("c" . "0") vars))
      (push (format "%s\r\nContent-Disposition: form-data; name=\"%s\"\r\n\r\n%s\r\n"
                    bdry (car kv) (cdr kv))
            parts))
    (when payload
      (push (concat bdry "\r\n"
                    "Content-Disposition: form-data; name=\"data\"; filename=\"data\"\r\n"
                    "Content-Type: application/octet-stream\r\n\r\n"
                    payload "\r\n")
            parts))
    (push (concat bdry "--\r\n") parts)
    (encode-coding-string (apply #'concat (nreverse parts)) 'binary t)))

(defvar emacs-anki-elisp-sync--timeout 60
  "Seconds one sync request is waited for before it is given up.")

(defconst emacs-anki-elisp-sync--poll 0.005
  "Seconds the wait for a reply sleeps between looks at the request.
Measured on loopback, a poll of 0.05 added about 40 ms to every request on a
connection of its own (median 11.5 ms on a kept one, 51.5 ms on a new one);
0.005 gives about 6 ms.")

(defun emacs-anki-elisp-sync--abandon (buffer)
  "Stop the request filling BUFFER and kill BUFFER, whatever state it is in.
The process's sentinel and filter are silenced before it is deleted:
`url-http-end-of-document-sentinel' answers a closed connection by sending
the request again.  `url-http-process', local to BUFFER, names the connection
even after url.el has detached it to keep for reuse, so it goes too -- unless
another live buffer has taken it since, as a redirect to the same host takes
the connection the first request used.  url.el has also listed the connection
as free in its pool, which is cleaned only by the sentinel being silenced here,
so the connection is removed from the pool first (`url-http-idle-sentinel'),
and nothing else in the pool is touched."
  (when (buffer-live-p buffer)
    (let ((process (or (get-buffer-process buffer)
                       (and (local-variable-p 'url-http-process buffer)
                            (buffer-local-value 'url-http-process buffer))))
          (kill-buffer-query-functions nil))
      (when (and (processp process)
                 (let ((owner (process-buffer process)))
                   (or (eq owner buffer) (not (buffer-live-p owner)))))
        (url-http-idle-sentinel process "")
        (set-process-sentinel process #'ignore)
        (set-process-filter process #'ignore)
        (delete-process process))
      (kill-buffer buffer))))

(defun emacs-anki-elisp-sync--guard-sentinel (buffer)
  "Keep what url.el's sentinel signals after BUFFER's request ended from escaping.
url.el writes the body from the sentinel of the request's process, and that
write waits for the socket to take it, running timers, the deadline's among
them.  The deadline ends the request there, deleting the process under the
write, and the write then signals `Output file descriptor of HOST is closed'
from inside the sentinel.  Nothing is waiting for that error: Emacs reports it
as `error in process sentinel', and a batch Emacs prints a backtrace, request
and credential included, and exits.  So the sentinel is wrapped, and an error
raised once BUFFER is gone is dropped; one raised while the request lives is
signalled as it was."
  (let ((process (and (buffer-live-p buffer) (get-buffer-process buffer))))
    (when (and (processp process) (process-sentinel process))
      (let ((sentinel (process-sentinel process)))
        (set-process-sentinel
         process
         (lambda (process event)
           (condition-case err
               (funcall sentinel process event)
             (error (when (buffer-live-p buffer)
                      (signal (car err) (cdr err)))))))))))

(defun emacs-anki-elisp-sync--request-buffers (body)
  "Return the live url.el request buffers that are sending BODY.
They are found by the string itself, which url.el keeps, as it was given, in
the buffer-local `url-http-data' from the moment it creates the buffer.  That
is how the deadline reaches a request `url-retrieve' has not returned yet,
whose buffer the caller does not hold, and it names no other request's."
  (cl-remove-if-not
   (lambda (buffer)
     (and (buffer-live-p buffer)
          (local-variable-p 'url-http-data buffer)
          (eq (buffer-local-value 'url-http-data buffer) body)))
   (buffer-list)))

(defun emacs-anki-elisp-sync--failed-p (buffer)
  "Return non-nil when the connection filling BUFFER failed to open.
A TLS handshake that gnutls refuses -- the certificate is not trusted --
leaves the process `failed' and never calls url.el's sentinel, so nothing
else would end the wait before its deadline."
  (let ((process (get-buffer-process buffer)))
    (and process (eq (process-status process) 'failed))))

(defconst emacs-anki-elisp-sync--max-redirects 5
  "Redirects one sync request follows before it is given up.")

(defun emacs-anki-elisp-sync--host-name (host)
  "Return HOST in lower case, without a trailing dot or IPv6 brackets."
  (let ((name (string-remove-suffix "." (downcase (or host "")))))
    (if (string-match "\\`\\[\\(.*\\)\\]\\'" name) (match-string 1 name) name)))

(defun emacs-anki-elisp-sync--loopback-host-p (host)
  "Return non-nil when the normalized HOST is a loopback name or address."
  (or (member host '("localhost" "::1"))
      (string-match-p "\\`127\\.[0-9]+\\.[0-9]+\\.[0-9]+\\'" host)))

(defun emacs-anki-elisp-sync--parent-domain (host)
  "Return the domain HOST shares with its siblings, or nil.
That is HOST without its first label, when HOST is a name and what remains has
two labels at least and is not a public suffix: a sibling of example.co.uk
may not be any host under co.uk."
  (when (and (not (string-search ":" host))
             (not (string-match-p "\\`[0-9.]+\\'" host))
             (string-match "\\`[^.]+\\.\\(.+\\)\\'" host))
    (let ((parent (match-string 1 host)))
      (and (string-search "." parent)
           (condition-case nil (url-domsuf-cookie-allowed-p parent) (error nil))
           parent))))

(defconst emacs-anki-elisp-sync--host-syntax
  "\\`\\(?:\\(?:[a-z0-9-]+\\.\\)*[a-z0-9-]+\\|\\[[0-9a-f:.]+\\]\\)\\'"
  "What a host may be to be sent a redirected request: dot-separated labels of
letters, digits and hyphens, none empty, or a bracketed IPv6 literal.  Anything
else -- a character that was a percent-escape, a control, a space, a character
of another script, an empty label -- is refused, however it parses, because
it is not certain that what is judged is what the connection is made to.  A
trailing dot is refused too: the resolver takes `127.0.0.1.' for a name, not
the address the policy compared with the endpoint's.  A redirect to a
fully qualified `sync2.ankiweb.net.' is therefore refused; AnkiWeb names no
host that way.  `emacs-anki-elisp-sync--ankiweb-p' still reads a trailing dot
away, so a gate that is shut for `sync.ankiweb.net' stays shut for the name
with a dot.")

(defun emacs-anki-elisp-sync--redirect-allowed-p (target endpoint)
  "Return non-nil when a request to ENDPOINT may be redirected to TARGET.
Both are URLs.  TARGET must be https, or http when ENDPOINT is http on loopback
and TARGET is on loopback too -- the credential is not sent in the clear to
anywhere else -- and its host must be ENDPOINT's, a sibling of it, one under
ankiweb.net, or one of `emacs-anki-elisp-sync-redirect-hosts'.  The host is
what `url-generic-parse-url' reads, after any user name, from TARGET encoded
as `url-retrieve' encodes it (it decodes percent-escapes, `%23' and `%40'
among them, so the host read before encoding is not always the one connected
to), so https://sync.ankiweb.net@evil.com/ is evil.com.  It must also be
plainly a host (`emacs-anki-elisp-sync--host-syntax')."
  (let* ((to (url-generic-parse-url (url-encode-url target)))
         (from (url-generic-parse-url endpoint))
         (host (emacs-anki-elisp-sync--host-name (url-host to)))
         (home (emacs-anki-elisp-sync--host-name (url-host from))))
    (and (not (string-empty-p host))
         (string-match-p emacs-anki-elisp-sync--host-syntax (downcase (url-host to)))
         (pcase (url-type to)
           ("https" t)
           ("http" (and (equal (url-type from) "http")
                        (emacs-anki-elisp-sync--loopback-host-p home)
                        (emacs-anki-elisp-sync--loopback-host-p host))))
         (or (equal host home)
             (member host (mapcar #'emacs-anki-elisp-sync--host-name
                                  emacs-anki-elisp-sync-redirect-hosts))
             (string-suffix-p ".ankiweb.net" host)
             (let ((parent (emacs-anki-elisp-sync--parent-domain home)))
               (and parent (string-suffix-p (concat "." parent) host)))))))

(defun emacs-anki-elisp-sync--url-request (url body deadline)
  "POST BODY to URL as multipart, once.  Return (STATUS REPLY-BODY LOCATION).

STATUS is 0 when the request could not be made or was not answered by the
float-time DEADLINE, which is a different answer from a server saying no.
LOCATION is the reply's Location header, or nil.  A redirect is not followed
here (`url-max-redirections' is 0 in the request's own buffer, which leaves
the 3xx reply there): what a redirect may be sent to is for
`emacs-anki-elisp-sync--url-transport' to decide.  BODY may carry a credential
and is left as it is.  The reply buffer and the request's connection are ended
on every path, and no error escapes carrying the request.

The request is made with `url-retrieve' and waited for here, not with
`url-retrieve-synchronously', for these reasons.  The method, headers and body
are bound around the `url-retrieve' call alone -- url.el copies them into the
request buffer there -- because waiting runs timers and process filters, and
any other url.el request started meanwhile would otherwise carry the body and
its credential to its own host.  The same holds for the connection: it is a new
one, opened without waiting for it (`url-asynchronous' stays t), and never one
url.el kept from an earlier request (`url-http-open-connections' is an empty
table around the call).  On a kept connection url.el writes the body inside
`url-retrieve', where a body the socket cannot hold keeps Emacs in the write,
running timers, with those bindings still in force; and when the server closes
a kept connection it sends the request again from a sentinel nothing guards.
On a new connection url.el writes the body from its own sentinel, after the
bindings are gone, and does not send it again; resolving and connecting are
bounded by the deadline.  The connection is deleted with the reply buffer,
since a connection of its own is of no use to the next request.
`url-max-redirections' is not bound for the wait, because every other url.el
request would then stop following redirects too: url.el reads it in the
request's own buffer, so it is set there as soon as `url-retrieve' returns.  It
is also bound around the call, as a precaution for a connection that does open
while the call waits, whose reply would be read inside it; no test makes one.
And `url-retrieve-synchronously' gives up at its timeout without ending the
request, so a reply arriving later, a redirect say, was followed and the body
sent on.  Here a timeout, an error or a quit ends the request, its process and
its buffer, whether or not `url-retrieve' had returned it; a timer ends it at
the deadline even while the body is still being written, and a connection that
failed to open ends the wait at once.  The timer is armed before `url-retrieve'
is called and finds the request's buffer, which the caller may not hold yet, by
the body it holds (`emacs-anki-elisp-sync--request-buffers')."
  (let ((url-show-status nil)
        ;; A certificate problem is a refusal here, not a warning or a
        ;; prompt.  `gnutls-verify-error' is nil by default, and what travels
        ;; on this connection is an AnkiWeb password.  Left alone for plain
        ;; HTTP, which is how Anki's own sync server runs on a loopback
        ;; address: demanding a certificate there would refuse a server that
        ;; has none to offer.  Which one this is, is what url.el reads --
        ;; HTTPS://host is https -- not the spelling of the URL.
        (gnutls-verify-error (if (equal (url-type (url-generic-parse-url (url-encode-url url)))
                                        "http")
                                 gnutls-verify-error
                               t))
        (buf nil)
        (answered nil)
        (expiry nil)
        (status 0)
        (reply nil)
        (location nil))
    (unwind-protect
        (progn
          (setq expiry (run-at-time
                        (max 0 (- deadline (float-time))) nil
                        (lambda ()
                          (mapc #'emacs-anki-elisp-sync--abandon
                                (emacs-anki-elisp-sync--request-buffers body)))))
          (setq buf (let ((url-request-method "POST")
                          (url-request-extra-headers
                           (or emacs-anki-elisp-sync--request-headers
                               `(("Content-Type" . ,(concat "multipart/form-data; boundary="
                                                            emacs-anki-elisp-sync--boundary)))))
                          (url-request-data body)
                          (url-max-redirections 0)
                          (url-http-open-connections (make-hash-table :test 'equal)))
                      (condition-case nil
                          (url-retrieve url (lambda (_events) (setq answered t))
                                        nil t t)
                        (error nil))))
          (when (buffer-live-p buf)
            (with-current-buffer buf (setq-local url-max-redirections 0))
            (emacs-anki-elisp-sync--guard-sentinel buf))
          (condition-case nil
              (while (and (buffer-live-p buf)
                          (not answered)
                          (< (float-time) deadline)
                          (not (emacs-anki-elisp-sync--failed-p buf)))
                (accept-process-output nil emacs-anki-elisp-sync--poll))
            (error nil))
          (when (and answered (buffer-live-p buf))
            (with-current-buffer buf
              (set-buffer-multibyte nil)
              (goto-char (point-min))
              (setq status (if (re-search-forward "^HTTP/[0-9.]+ \\([0-9]+\\)" nil t)
                               (string-to-number (match-string 1))
                             0))
              (goto-char (point-min))
              (when (re-search-forward "\r?\n\r?\n" nil t)
                (let ((head-end (match-beginning 0))
                      (case-fold-search t))
                  (setq reply (buffer-substring-no-properties (point) (point-max)))
                  (goto-char (point-min))
                  (when (re-search-forward "^Location:[ \t]*\\(.*[^ \t\r\n]\\)" head-end t)
                    (setq location (match-string 1))))))))
      (when expiry (cancel-timer expiry))
      (emacs-anki-elisp-sync--abandon buf)
      (mapc #'emacs-anki-elisp-sync--abandon
            (emacs-anki-elisp-sync--request-buffers body)))
    (list status reply location)))

(defun emacs-anki-elisp-sync--url-transport (url body)
  "POST BODY to URL as multipart.  Return (STATUS . REPLY-BODY).

STATUS is 0 when the request could not be made at all, which is a different
answer from a server saying no.  BODY may carry a credential: it is cleared
before returning, and no error is allowed to escape carrying it in its frames.

A 307 or 308 reply is followed here, not by url.el, because it makes the
request go again with its body, and the credential in it, to the host named:
only to one `emacs-anki-elisp-sync--redirect-allowed-p' allows, at most
`emacs-anki-elisp-sync--max-redirects' times, and the whole chain within one
`emacs-anki-elisp-sync--timeout'.  Any other target, or one hop too many,
signals `emacs-anki-sync-failed' naming it, after the body has been cleared.
Other 3xx statuses are returned as they are: a 301, 302 or 303 turns a POST
into a GET, and resending the body is not what the server asked for."
  (let ((deadline (+ (float-time) emacs-anki-elisp-sync--timeout))
        (hops 0)
        (result nil)
        (refusal nil))
    (unwind-protect
        (progn
          (setq result (emacs-anki-elisp-sync--url-request url body deadline))
          (while (and (not refusal) (memq (car result) '(307 308)) (nth 2 result))
            (let* ((target (url-expand-file-name (nth 2 result) url))
                   (host (url-host (url-generic-parse-url target))))
              (cond
               ((>= hops emacs-anki-elisp-sync--max-redirects)
                (setq refusal (format "The sync server redirected the request more than %d times"
                                      emacs-anki-elisp-sync--max-redirects)))
               ((not (emacs-anki-elisp-sync--redirect-allowed-p
                      target emacs-anki-sync-endpoint))
                (setq refusal
                      (format "The sync server redirected the request to %s, which is not the configured server, a sibling of it or an AnkiWeb host, or is not https; nothing was sent there.  Add the host to `emacs-anki-elisp-sync-redirect-hosts' to allow it"
                              (if (and host (not (string-empty-p host)))
                                  (format "%s://%s" (url-type (url-generic-parse-url target)) host)
                                "an address with no host"))))
               (t (cl-incf hops)
                  (setq url target
                        result (emacs-anki-elisp-sync--url-request url body deadline)))))))
      (ignore-errors (clear-string body)))
    (when refusal
      (signal 'emacs-anki-sync-failed (list refusal)))
    (cons (car result) (cadr result))))

(defvar emacs-anki-elisp-sync--transport #'emacs-anki-elisp-sync--url-transport
  "Function performing one POST.
Called as (URL BODY); returns (STATUS . REPLY).

Indirect so the protocol can be tested without a server.  The shapes on the
wire are fixed by Anki's source; a test that needs a network is a test that
gets skipped.")

(defun emacs-anki-elisp-sync-endpoint-url (method)
  "Return the URL for sync METHOD on the configured endpoint.
Shared with the probe script so the two cannot build different URLs for the
same call."
  (concat (file-name-as-directory emacs-anki-sync-endpoint) "sync/" method))

(defun emacs-anki-elisp-sync--post (method vars payload)
  "Send PAYLOAD to sync METHOD with form VARS.  Return the reply body.

Uses Sync v11 Direct POST (`anki-sync' JSON header + optional `zstd') when
`emacs-anki-elisp-sync-protocol' is `v11', or legacy v10 multipart when `v10'.
Automatically decompresses zstd-framed server replies.

Signals `emacs-anki-sync-failed' carrying the server's own words when the
server refuses -- contract rule `reports-refusal-reason' -- and a distinct
message when nothing was reached at all, because a user told the server
refused would go looking at their account instead of their network."
  (let* ((url (emacs-anki-elisp-sync-endpoint-url method))
         (use-v11 (eq emacs-anki-elisp-sync-protocol 'v11))
         (compress (and use-v11
                        emacs-anki-elisp-sync-use-zstd
                        (>= (length (or payload ""))
                            emacs-anki-elisp-sync-zstd-min-bytes)
                        (> (length (or payload "")) 0)
                        (executable-find "zstd")))
         (raw-bytes (if (multibyte-string-p (or payload ""))
                        (encode-coding-string payload 'utf-8)
                      (or payload "")))
         (wire-body nil)
         (result nil))
    (unwind-protect
        (progn
          (setq wire-body (if use-v11
                              (if compress
                                  (emacs-anki-elisp-sync--zstd-compress raw-bytes)
                                raw-bytes)
                            (emacs-anki-elisp-sync--multipart vars payload)))
          (let ((emacs-anki-elisp-sync--request-headers
                 (if use-v11
                     `(("Content-Type" . "application/octet-stream")
                       ("anki-sync" . ,(emacs-anki-elisp-sync--v11-header vars compress)))
                   nil)))
            (setq result (funcall emacs-anki-elisp-sync--transport url wire-body))))
      (when (equal method "hostKey")
        (when (stringp raw-bytes) (ignore-errors (clear-string raw-bytes)))
        (when (stringp wire-body) (ignore-errors (clear-string wire-body)))))
    (let* ((status (car result))
           (raw-reply (cdr result))
           (reply (if (emacs-anki-elisp-sync--zstd-magic-p raw-reply)
                      (emacs-anki-elisp-sync--zstd-decompress raw-reply)
                    raw-reply)))
      (cond
       ((eq status 0)
        (signal 'emacs-anki-sync-failed
                (list (format "The sync server could not be reached at %s" url))))
       ((/= status 200)
        (signal 'emacs-anki-sync-failed
                (list (format "The sync server refused `%s' with HTTP %d: %s"
                              method status
                              (if (and reply (> (length reply) 0))
                                  (string-trim reply)
                                "no message")))))
       (t reply)))))

(defun emacs-anki-elisp-sync--post-json (method vars payload &optional faithful)
  "Send PAYLOAD to sync METHOD and parse the reply as JSON.

By default `null\=' and `false\=' both come back as nil, which is what makes
`cont\=' and `done\=' testable with an ordinary conditional.

With FAITHFUL they come back as `:null\=' and `:false\=' instead.  That is
required for anything headed for the collection: nil is also the empty list,
so storing a decoded reply that used it turns every `false\=' into `null\=' on
the way back out -- a different value, with different behaviour, and only on
the entries the server sent.

A reply that is not JSON names METHOD.  A bare parse error from inside a
multi-step protocol leaves no way to tell which of the steps produced it."
  (let ((reply (emacs-anki-elisp-sync--post method vars payload)))
    (condition-case nil
        (if faithful
            (json-parse-string reply :object-type 'alist
                               :null-object :null :false-object :false)
          (json-parse-string reply :object-type 'alist :null-object nil
                             :false-object nil))
      (error
       (signal 'emacs-anki-sync-failed
               (list (format "The sync server's answer to `%s' was not JSON: %s"
                             method
                             (truncate-string-to-width (string-trim reply) 120
                                                       nil nil t))))))))

;;; Login

(defmacro emacs-anki-elisp-sync-with-credentials (&rest body)
  "Run BODY with backtraces suppressed, because its frames carry a password.

Emacs prints a backtrace on an unhandled error, and a backtrace carries every
frame\='s arguments.  A login\='s argument is the password: measured, one crash
put it on stdout five times.  The errors this module raises are written to be
safe to show; the frames behind them are not, and no amount of care in the
messages changes that.

The backend exists to run where Anki cannot be installed, which is often a
shared or logged machine.  A password in a crash dump outlives the session it
was typed in, so debugging output is the thing that gives way here."
  (declare (indent 0) (debug t))
  `(let ((backtrace-on-error-noninteractive nil)
         (debug-on-error nil)
         (debug-on-signal nil))
     ,@body))

(defconst emacs-anki-elisp-sync--max-clock-drift 300
  "Seconds of clock difference the server tolerates before refusing a sync.
Anki's own limit.  Checked here so the reason given is the clock rather than
whatever the server says when it gives up.")

(defun emacs-anki-elisp-sync-session-key ()
  "Return a fresh session key.

The server uses it to tell one client's sync from another's, and rejects a
request that carries none.  Anki generates a random number and writes it in
base 62; the alphabet matters less than that it is short and URL-safe."
  (let ((alphabet "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        (key ""))
    (dotimes (_ 8)
      (setq key (concat key (string (aref alphabet (random 62))))))
    key))

(defun emacs-anki-elisp-sync-login (username password)
  "Exchange USERNAME and PASSWORD for a host key.

The host key is what every later request carries, so this is the only step
that touches the password.  It takes the credentials as arguments rather than
reading them from anywhere: the function that handles a password should have
no second reason to exist, and where it came from is the caller's business.

Nothing raised from here carries the password.  The pure Emacs backend exists
to run where Anki cannot be installed, which is often a shared or logged
machine, and a password in a backtrace outlives the session it was typed in."
  (let ((payload (json-serialize `((u . ,username) (p . ,password)))))
    (unwind-protect
        (let ((reply (emacs-anki-elisp-sync--post-json "hostKey" nil payload)))
          (or (alist-get 'key reply)
              (signal 'emacs-anki-sync-failed
                      (list "The sync server accepted the login but returned no key"))))
      (ignore-errors (clear-string payload)))))

;;; Meta, and the decision it drives

(defun emacs-anki-elisp-sync-meta (host-key session-key)
  "Ask the server for its collection metadata.

Signals `emacs-anki-sync-failed' when the server says not to continue,
carrying its own sentence, and when the clocks differ by more than
`emacs-anki-elisp-sync--max-clock-drift'.  The server would refuse that sync
anyway; naming the clock is the difference between a user fixing it in a
minute and a user filing a bug."
  (let* ((payload (json-serialize
                   `((v . ,(emacs-anki-elisp-sync--active-version))
                     (cv . ,(format "emacs-anki,%s,%s"
                                    (or (ignore-errors emacs-version) "?")
                                    (symbol-name system-type))))))
         (meta (emacs-anki-elisp-sync--post-json
                "meta" `(("k" . ,host-key) ("s" . ,session-key)) payload)))
    (unless (alist-get 'cont meta)
      (signal 'emacs-anki-sync-failed
              (list (let ((msg (alist-get 'msg meta)))
                      (if (and msg (> (length msg) 0))
                          (format "The sync server stopped the sync: %s" msg)
                        "The sync server stopped the sync without saying why")))))
    ;; The decision ahead reads these.  A reply missing one compares nil
    ;; against a missing local stamp, which comes out as "nothing to do" --
    ;; so a machine holding no collection would be told there is nothing to
    ;; fetch.
    (dolist (field '(mod scm ts))
      (unless (integerp (alist-get field meta))
        (signal 'emacs-anki-sync-failed
                (list (format "The sync server's metadata has no `%s', so there is no way to tell what this sync needs" field)))))
    (let ((drift (abs (- (alist-get 'ts meta) (truncate (float-time))))))
      (when (> drift emacs-anki-elisp-sync--max-clock-drift)
        (signal 'emacs-anki-sync-failed
                (list (format "This machine's clock is %d seconds from the server's; \
Anki refuses to sync past %d.  Fix the clock and try again"
                              drift emacs-anki-elisp-sync--max-clock-drift)))))
    meta))

(defun emacs-anki-elisp-sync--decide (meta local-mod local-scm local-empty)
  "Return what the sync needs, given META and the local stamps.

LOCAL-MOD and LOCAL-SCM are the collection's own modification and schema
times; LOCAL-EMPTY says whether it holds any cards.  One of:

  `no-changes'          the two sides already agree
  `full-download'       the schemas differ and there is nothing local to lose
  `full-sync-required'  the schemas differ and both sides hold content, so
                        which copy wins is the user's decision, not this
                        backend's
  `normal-sync-required' the usual incremental exchange

Anki decides this the same way, from the same two stamps."
  (cond
   ((equal (alist-get 'mod meta) local-mod) 'no-changes)
   ((not (equal (alist-get 'scm meta) local-scm))
    (if local-empty 'full-download 'full-sync-required))
   (t 'normal-sync-required)))

;;; Full download

(defconst emacs-anki-elisp-sync--sqlite-magic "SQLite format 3\0"
  "The first sixteen bytes of every SQLite file.")

(defun emacs-anki-elisp-sync--check-collection (path)
  "Signal unless PATH holds a collection this backend can open.

Checked before the file is installed, never after.  Writing a collection the
backend then refuses by version on every open would leave the user with a
file and no way back, and an error page written over a real collection is the
one unrecoverable mistake available on this path."
  (let ((version
         (condition-case err
             (let ((db (sqlite-open path)))
               (unwind-protect
                   (caar (sqlite-select db "select ver from col"))
                 (sqlite-close db)))
           (error
            (signal 'emacs-anki-sync-failed
                    (list (format "The downloaded file is not a readable collection: %s"
                                  (error-message-string err))))))))
    (unless (equal version emacs-anki-elisp-db-schema-version)
      (signal 'emacs-anki-sync-failed
              (list (format "The server sent a schema %s collection; this backend \
owns schema %d.  Sync version %d should have produced schema %d -- the server may \
have stopped serving it"
                            version emacs-anki-elisp-db-schema-version
                            emacs-anki-elisp-sync-version
                            emacs-anki-elisp-db-schema-version))))))

(defun emacs-anki-elisp-sync--assert-replaceable (path)
  "Signal unless PATH is absent or holds a collection this backend owns.

`emacs-anki-collection-path' is set by hand, and a path that points at
something else -- a typo, a reused variable, a directory someone keeps notes
in -- would otherwise have that file silently become a collection.  There is
no undo for that and no warning before it.

Checked before the request goes out, not after: a download that cannot be
installed should not be made."
  (when (file-exists-p path)
    (condition-case nil
        (emacs-anki-elisp-sync--check-collection path)
      (emacs-anki-sync-failed
       (signal 'emacs-anki-sync-failed
               (list (format "%s exists and is not a collection this backend owns, so it will not be replaced.  Point `emacs-anki-collection-path' at a new file, or move that one aside" path)))))))

(defun emacs-anki-elisp-sync-download (host-key session-key path)
  "Download the server's collection and install it at PATH.

Written to a temporary file beside PATH and renamed into place, so an
interrupted transfer cannot leave half a collection where a whole one was.
`ls' is set to `mod' afterwards, as Anki does, so the next sync knows what
point this copy started from.

This replaces PATH entirely.  It is the caller's job to have established that
losing what is there is what the user wants."
  (emacs-anki-elisp-sync--assert-replaceable (expand-file-name path))
  (let ((body (emacs-anki-elisp-sync--post
               "download" `(("k" . ,host-key) ("s" . ,session-key)) "{}")))
    (unless (and body (string-prefix-p emacs-anki-elisp-sync--sqlite-magic body))
      (signal 'emacs-anki-sync-failed
              (list (format "The server's reply was not a collection file (%d bytes)"
                            (length (or body ""))))))
    (let* ((full (expand-file-name path))
           ;; Expanded, because `file-name-directory' answers nil for a bare
           ;; filename and the download would land in the system temporary
           ;; directory.  The rename would then cross filesystems, becoming a
           ;; copy -- and a copy that fails partway has already destroyed what
           ;; was there, which is the failure the rename was chosen to avoid.
           (temp (make-temp-file (concat (file-name-directory full) "download-")
                                 nil ".anki2")))
      (unwind-protect
          (progn
            (let ((coding-system-for-write 'binary))
              (write-region body nil temp nil :silent))
            (emacs-anki-elisp-sync--check-collection temp)
            (let ((db (sqlite-open temp)))
              (unwind-protect
                  (sqlite-execute db "update col set ls = mod")
                (sqlite-close db)))
            ;; Keep what is being replaced.  Every judgement ahead of this
            ;; one can be wrong, and there is no undo; Anki keeps a backup
            ;; before a full download for the same reason.
            (when (file-exists-p full)
              (rename-file full (format "%s.pre-sync-%s" full
                                        (format-time-string "%Y%m%dT%H%M%S"))
                           t))
            (rename-file temp full t)
            full)
        ;; No flag to clear: a successful rename leaves nothing at `temp\=',
        ;; so the same guard covers both outcomes.
        (when (file-exists-p temp) (delete-file temp))))))

;;; The AnkiWeb gate

(defcustom emacs-anki-sync-ankiweb-verified nil
  "Whether AnkiWeb has been shown to accept the uncompressed sync path.

Left nil, this backend sends AnkiWeb nothing.  The path it must use is known
to work against Anki's own sync server -- measured -- and unknown against
AnkiWeb, which is closed source and may have stopped serving older clients.
Sending a password to find out is the wrong way round.

Settle it by running

  emacs -Q --batch -l scripts/verify-ankiweb-sync-path.el

which asks AnkiWeb for a host key and then for metadata, changes nothing on
the server or on disk, and never stores or prints the password.  Set this
only if it passes.

A server that is not AnkiWeb is unaffected: choosing it already answered the
question this gate asks."
  :type 'boolean
  :group 'emacs-anki-sync)

(defconst emacs-anki-elisp-sync--ankiweb-host "sync.ankiweb.net"
  "Host whose behaviour on the uncompressed path is unverified.")

(defun emacs-anki-elisp-sync--ankiweb-p (endpoint)
  "Return non-nil when ENDPOINT names AnkiWeb.

Matched on the host, normalised, so a trailing slash, a different scheme, a
port, credentials in the URL, or the trailing dot of a fully qualified name
are all still AnkiWeb.  Comparing the spelling let `sync.ankiweb.net.\=' --
the same host, resolving to the same addresses -- disable the gate with one
character."
  (let ((host (url-host (url-generic-parse-url endpoint))))
    (and host
         (string-equal-ignore-case
          (replace-regexp-in-string "\\.+\\'" "" host)
          emacs-anki-elisp-sync--ankiweb-host))))

(defun emacs-anki-elisp-sync--assert-endpoint-usable ()
  "Signal unless the configured endpoint may be contacted.  Return t otherwise."
  (when (and (emacs-anki-elisp-sync--ankiweb-p emacs-anki-sync-endpoint)
             (not emacs-anki-sync-ankiweb-verified))
    (signal 'emacs-anki-sync-failed
            (list "AnkiWeb has not been shown to accept the uncompressed sync \
path this backend must use.  Run `emacs -Q --batch -l \
scripts/verify-ankiweb-sync-path.el' against your account, and set \
`emacs-anki-sync-ankiweb-verified' if it passes.  Nothing has been sent")))
  t)

;;; The incremental exchange
;;
;; Seven steps.  The shapes below were measured on 2026-09-14 from Anki
;; 26.8.1 talking to its own sync server through a proxy that decompressed
;; the traffic, so they are observed rather than inferred -- including two
;; details that appear in no document: `chunk' and `finish' send
;; {"_pad":null} rather than {}, and a chunk with nothing in it omits its
;; arrays entirely rather than sending empty ones.

(defconst emacs-anki-elisp-sync--empty-request "{\"_pad\":null}"
  "Body for the steps that take no arguments.

Not \"{}\".  This is what the real client sends, and a shape the server does
not expect is the kind of difference that surfaces as an unexplained failure
halfway through a sync rather than at the start.")

(defun emacs-anki-elisp-sync-start (host-key session-key min-usn &optional newer)
  "Begin the exchange from MIN-USN.  Return the deletions the server has.

MIN-USN is the update number this collection last received; the server sends
back what changed after it.  NEWER says this collection is the newer of the
two, which is what `lnewer' carries, and it decides whose configuration wins.

`graves' is null in both directions.  Deletions travel in the step after this
one: a client with two of them pending still sent null here."
  (emacs-anki-elisp-sync--post-json
   "start" `(("k" . ,host-key) ("s" . ,session-key))
   (json-serialize `((minUsn . ,min-usn)
                     (lnewer . ,(if newer t :false))
                     (graves . nil))
                   :null-object nil :false-object :false)))

(defun emacs-anki-elisp-sync-send-graves (host-key session-key graves)
  "Send GRAVES, the deletions made here, to the server.

GRAVES are the notes and cards removed here since the last sync, which
`notes_delete' records and `emacs-anki-elisp-sync-collect-graves' gathers.  A
sync with none pending skips this step, as a real client does: it goes straight
from `start' to `applyChanges'."
  (emacs-anki-elisp-sync--post
   "applyGraves" `(("k" . ,host-key) ("s" . ,session-key))
   (json-serialize `((chunk . ,graves)) :null-object nil :false-object :false)))

(defun emacs-anki-elisp-sync-exchange-changes (host-key session-key &optional changes)
  "Exchange notetypes, decks and tags.  Return what the server sent.

CHANGES is what this collection offers, already in the shape the protocol
carries.  Nil offers nothing, which is what a collection with no local
changes has.  `conf' and `crt' belong in CHANGES only when this side is the
newer one; whoever builds it decides that, because it is the same judgement
that sets `lnewer' in the step before."
  (emacs-anki-elisp-sync--post-json
   "applyChanges" `(("k" . ,host-key) ("s" . ,session-key))
   ;; The offer is collection JSON, read with null as `:null' -- a note type
   ;; made here has `did' null and every deck Anki writes has five -- so it
   ;; is written with the reader's markers, as `emacs-anki-elisp-db-set-col-json'
   ;; writes it.
   (json-serialize `((changes . ,(or changes '((models . [])
                                               (decks . [[] []])
                                               (tags . [])))))
                   :null-object :null :false-object :false)
   ;; Faithful: what comes back is stored, so `false\=' has to survive as
   ;; `false\=' rather than collapsing into the same nil that means null.
   :faithful))

(defconst emacs-anki-elisp-sync-chunk-limit 10000
  "Most chunks one sync will accept before giving up.

A chunk carries at most 250 rows, so this is room for two and a half million
of them -- past any real collection and short of for ever.  Without a bound a
server answering `done' false repeatedly, whether through a bug on its end or
a proxy repeating a cached reply, loops until something else breaks.")

(defun emacs-anki-elisp-sync-chunks (host-key session-key)
  "Collect every chunk the server has, oldest first.

Fetched before the collection is opened for writing.  Each request would
otherwise be time the collection is locked against everything else, and how
many there are is the server's decision rather than this side's.

Signals when the server passes `emacs-anki-elisp-sync-chunk-limit' without
saying it is done."
  (let ((chunks nil)
        (done nil)
        (asked 0))
    (while (not done)
      (when (> (cl-incf asked) emacs-anki-elisp-sync-chunk-limit)
        (signal 'emacs-anki-sync-failed
                (list (format "The server never said it was done sending, after \
%d chunks.  The sync was stopped rather than left running"
                              emacs-anki-elisp-sync-chunk-limit))))
      (let ((chunk (emacs-anki-elisp-sync-chunk host-key session-key)))
        (push chunk chunks)
        (setq done (and (alist-get 'done chunk) t))))
    (nreverse chunks)))

(defun emacs-anki-elisp-sync-chunk (host-key session-key)
  "Ask for the next chunk of cards, notes and review history.

A chunk carries `done', and carries `cards', `notes' or `revlog' only when it
has some -- so an absent key means none, not an error."
  (emacs-anki-elisp-sync--post-json
   "chunk" `(("k" . ,host-key) ("s" . ,session-key))
   emacs-anki-elisp-sync--empty-request))

(defun emacs-anki-elisp-sync-send-chunk (host-key session-key chunk)
  "Send CHUNK, rows of this collection's own, to the server.

CHUNK carries `done' and whatever rows it holds, in one object -- which is
how the capture shows it, rather than as a separate acknowledgement.  Only
the last chunk says done; the server keeps listening until then.

A collection with nothing to send still makes one call saying done, because
the server is waiting to be told."
  (emacs-anki-elisp-sync--post
   "applyChunk" `(("k" . ,host-key) ("s" . ,session-key))
   (json-serialize `((chunk . ,chunk)) :null-object nil :false-object :false)))

(defun emacs-anki-elisp-sync-sanity-check (host-key session-key counts)
  "Ask the server whether COUNTS match its own.  Signal when they do not.

COUNTS is (CARDS NOTES REVLOG GRAVES MODELS DECKS DECK-CONFIG).  The due
counts the protocol carries first are sent as zeroes: the server overwrites
them with its own before comparing, so they decide nothing.

A disagreement means this collection is not what the server believes it to
be, and the writes that would follow would land on top of that."
  (let ((reply (emacs-anki-elisp-sync--post-json
                "sanityCheck2" `(("k" . ,host-key) ("s" . ,session-key))
                (json-serialize
                 `((client . ,(vconcat (list [0 0 0]) counts)))
                 :null-object nil :false-object :false))))
    (unless (equal (alist-get 'status reply) "ok")
      (signal 'emacs-anki-sync-failed
              (list (format "The server does not agree about what this collection \
holds (it counted %s, this counted %s).  The two have diverged, so a full download \
is needed rather than an incremental sync"
                            (alist-get 's reply) (alist-get 'c reply)))))
    t))

(defun emacs-anki-elisp-sync-finish (host-key session-key)
  "Close the exchange.  Return the modification time the server assigned.

The reply is a bare JSON number rather than an object, which is why it is
read here rather than through the usual parse."
  (let ((reply (emacs-anki-elisp-sync--post
                "finish" `(("k" . ,host-key) ("s" . ,session-key))
                emacs-anki-elisp-sync--empty-request)))
    (let ((value (string-to-number (string-trim reply))))
      (when (zerop value)
        (signal 'emacs-anki-sync-failed
                (list (format "The server's answer to `finish' was not a timestamp: %s"
                              (truncate-string-to-width (string-trim reply) 80
                                                        nil nil t)))))
      value)))

;;; Media

;; A second endpoint family, `<base>/msync/<method>', carrying the same
;; uncompressed request this backend already sends -- probed against Anki
;; 26.8.1's own sync server rather than assumed, because the collection
;; endpoints negotiating a version says nothing about these.
;;
;; Every media reply but one is wrapped: {"data": <answer>, "err": ""}.  The
;; server answers 200 and puts a refusal in `err', so a client checking only
;; the status code reads a refusal as a success.

(defconst emacs-anki-elisp-sync-media-batch 25
  "How many files one `downloadFiles' may ask for.

Anki's own limit.  A server handed more answers with an archive it will not
build, and the sync stops having downloaded nothing.")

(defun emacs-anki-elisp-sync-media-url (method)
  "Return the URL for media METHOD on the configured endpoint."
  (concat (file-name-as-directory emacs-anki-sync-endpoint) "msync/" method))

(defun emacs-anki-elisp-sync--media-post (method vars payload)
  "Send PAYLOAD to media METHOD with form VARS.  Return the reply bytes."
  (let* ((url (emacs-anki-elisp-sync-media-url method))
         (result (funcall emacs-anki-elisp-sync--transport
                          url (emacs-anki-elisp-sync--multipart vars payload)))
         (status (car result))
         (reply (cdr result)))
    (cond
     ((eq status 0)
      (signal 'emacs-anki-sync-failed
              (list (format "The media server could not be reached at %s" url))))
     ((/= status 200)
      (signal 'emacs-anki-sync-failed
              (list (format "The media server refused `%s' with HTTP %d: %s"
                            method status
                            (if (and reply (> (length reply) 0))
                                (string-trim reply)
                              "no message")))))
     (t reply))))

(defun emacs-anki-elisp-sync--media-json (method vars payload)
  "Send PAYLOAD to media METHOD and return what the reply wrapped.

Signals with the server's own words when the reply carries one, which is the
`reports-refusal-reason' rule applied to this endpoint family."
  (let* ((body (emacs-anki-elisp-sync--media-post method vars payload))
         (reply (condition-case nil
                    (json-parse-string body :object-type 'alist
                                       :array-type 'list :null-object nil)
                  (error (signal 'emacs-anki-sync-failed
                                 (list (format "The media server's answer to \
`%s' was not JSON" method))))))
         (message (alist-get 'err reply)))
    (when (and message (not (string-empty-p message)))
      (signal 'emacs-anki-sync-failed
              (list (format "The media server refused `%s': %s" method message))))
    (alist-get 'data reply)))

(defun emacs-anki-elisp-sync-media-begin (host-key session-key)
  "Open the media exchange.  Return the server's media update number."
  (let ((data (emacs-anki-elisp-sync--media-json
               "begin" `(("k" . ,host-key) ("s" . ,session-key))
               (json-serialize `((v . ,(format "emacs-anki,%s,%s"
                                               emacs-anki-elisp-sync-version
                                               system-type)))))))
    (or (alist-get 'usn data) 0)))

(defun emacs-anki-elisp-sync-media-changes (host-key session-key last-usn)
  "Return what changed on the server after LAST-USN.

Each change is (NAME USN CHECKSUM), and a nil checksum means the file was
deleted -- which has to stay distinguishable from a file whose checksum has
not arrived, or a deletion reads as something to download."
  (emacs-anki-elisp-sync--media-json
   "mediaChanges" `(("k" . ,host-key) ("s" . ,session-key))
   (json-serialize `((lastUsn . ,last-usn)))))

(defun emacs-anki-elisp-sync-media-download (host-key session-key names)
  "Return the archive holding NAMES.

The one media reply that is not wrapped in JSON: it is the archive itself."
  (emacs-anki-elisp-sync--media-post
   "downloadFiles" `(("k" . ,host-key) ("s" . ,session-key))
   (json-serialize `((files . ,(vconcat names))))))

(defun emacs-anki-elisp-sync-media-sanity (host-key session-key local)
  "Ask whether LOCAL, the number of files held here, matches the server's."
  (emacs-anki-elisp-sync--media-json
   "mediaSanity" `(("k" . ,host-key) ("s" . ,session-key))
   (json-serialize `((local . ,local)))))

(defun emacs-anki-elisp-sync-media-upload (host-key session-key archive)
  "Send ARCHIVE, holding files this machine has and the server does not.

Returns (PROCESSED . USN): how many files the server took, and the update
number it is now at.  The archive is the request body, the way the download
answer is the reply body -- media moves as archives in both directions."
  (let ((data (emacs-anki-elisp-sync--media-json
               "uploadChanges" `(("k" . ,host-key) ("s" . ,session-key))
               archive)))
    (cons (or (nth 0 data) 0) (or (nth 1 data) 0))))

(provide 'emacs-anki-elisp-sync)
;;; emacs-anki-elisp-sync.el ends here
