;;; emacs-anki-elisp-sync-wire-test.el --- The sync transport on real sockets -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;;
;; `emacs-anki-elisp-sync--url-transport' is the one function that reaches
;; url.el for sync.  What it does while it waits -- what another request in
;; the same Emacs inherits, what is left behind by a timeout or a quit, what a
;; late reply does -- is only visible on the wire.  These tests run it against
;; servers listening on 127.0.0.1 inside the test process; no real sync server
;; and no AnkiWeb is involved.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'nsm)
(require 'emacs-anki-elisp-sync)
(require 'emacs-anki-tls-fixture)
(require 'emacs-anki-batch-fixture)
(require 'emacs-anki-loopback-guard)

(defconst emacs-anki-elisp-sync-wire-test--body "CREDENTIAL-IN-THE-BODY"
  "What a sync request carries that no other request may see.")

(defvar emacs-anki-elisp-sync-wire-test--log nil
  "Newest-first (NAME . REQUEST) for every whole request a stub server saw.")

(defvar emacs-anki-elisp-sync-wire-test--processes nil
  "Every server and accepted connection the stub servers own.")

(defun emacs-anki-elisp-sync-wire-test--take-request (client)
  "Return the first whole request CLIENT has received and drop it, or nil."
  (let* ((buffered (process-get client :request))
         (head-end (string-search "\r\n\r\n" buffered)))
    (when head-end
      (let* ((length (if (string-match "^Content-Length: *\\([0-9]+\\)" buffered)
                         (string-to-number (match-string 1 buffered))
                       0))
             (end (+ head-end 4 length)))
        (when (>= (length buffered) end)
          (process-put client :request (substring buffered end))
          (substring buffered 0 end))))))

(defun emacs-anki-elisp-sync-wire-test--serve (name handler &optional on-connect host)
  "Listen on a free port of loopback address HOST as NAME; return the URL.
HOST is 127.0.0.1 unless given.  HANDLER is called with (CLIENT REQUEST) for
every whole request; ON-CONNECT, when given, with (CLIENT) as each connection
is accepted."
  (let ((server (make-network-process
                 :name (symbol-name name) :server t :host (or host "127.0.0.1") :service t
                 :family (unless (equal host "localhost") 'ipv4) :noquery t :coding 'binary
                 :log (lambda (_server client _message)
                        (push client emacs-anki-elisp-sync-wire-test--processes)
                        (process-put client :request "")
                        (when on-connect (funcall on-connect client)))
                 :filter (lambda (client chunk)
                           (process-put client :request
                                        (concat (process-get client :request) chunk))
                           (let (request)
                             (while (setq request
                                          (emacs-anki-elisp-sync-wire-test--take-request client))
                               (push (cons name request) emacs-anki-elisp-sync-wire-test--log)
                               (funcall handler client request)))))))
    (push server emacs-anki-elisp-sync-wire-test--processes)
    (format "http://%s:%d/sync/meta" (or host "127.0.0.1") (process-contact server :service))))

(defmacro emacs-anki-elisp-sync-wire-test--with-wire (bindings &rest body)
  "Run BODY with stub servers started from BINDINGS, then stop them all.
BINDINGS is a list of (URL-VAR NAME HANDLER [ON-CONNECT [HOST]]); URL-VAR is
bound in order, so a later HANDLER can name an earlier server's URL.  The test
fails if the loopback guard refused a host meanwhile."
  (declare (indent 1))
  `(let ((emacs-anki-elisp-sync-wire-test--log nil)
         (emacs-anki-elisp-sync-wire-test--processes nil))
     (unwind-protect
         (let* ,(mapcar (lambda (binding)
                          `(,(nth 0 binding)
                            (emacs-anki-elisp-sync-wire-test--serve
                             ',(nth 1 binding) ,(nth 2 binding) ,(nth 3 binding)
                             ,(nth 4 binding))))
                        bindings)
           (emacs-anki-loopback-guard-ensure-clean ,@body))
       (mapc #'delete-process emacs-anki-elisp-sync-wire-test--processes))))

(defun emacs-anki-elisp-sync-wire-test--reply (client status &optional headers body)
  "Send CLIENT an HTTP/1.1 reply: STATUS line text, HEADERS alist, BODY."
  (process-send-string
   client
   (concat "HTTP/1.1 " status "\r\n"
           (mapconcat (lambda (header) (format "%s: %s\r\n" (car header) (cdr header)))
                      headers "")
           (format "Content-Length: %d\r\n\r\n" (length (or body "")))
           (or body ""))))

(defun emacs-anki-elisp-sync-wire-test--idle (seconds)
  "Let timers and sockets run for SECONDS, as an idle Emacs does."
  (let ((until (+ (float-time) seconds)))
    (while (< (float-time) until)
      (accept-process-output nil 0.05))))

(defun emacs-anki-elisp-sync-wire-test--seen (name)
  "Return the requests server NAME saw, oldest first."
  (nreverse (cl-loop for (who . request) in emacs-anki-elisp-sync-wire-test--log
                     when (eq who name) collect request)))

(defun emacs-anki-elisp-sync-wire-test--clients ()
  "Return the connections the stub servers accepted, not the servers."
  (cl-remove-if (lambda (process) (process-contact process :server))
                emacs-anki-elisp-sync-wire-test--processes))

(defun emacs-anki-elisp-sync-wire-test--stray-processes (processes)
  "Return live processes created since PROCESSES that are not stub servers'."
  (cl-remove-if-not
   #'process-live-p
   (cl-set-difference (cl-set-difference (process-list) processes)
                      emacs-anki-elisp-sync-wire-test--processes)))

(defun emacs-anki-elisp-sync-wire-test--stray-buffers (buffers)
  "Return url.el's request buffers created since BUFFERS."
  (cl-remove-if-not
   (lambda (buffer) (string-prefix-p " *http" (buffer-name buffer)))
   (cl-set-difference (buffer-list) buffers)))

(defun emacs-anki-elisp-sync-wire-test--post (url &optional timeout body)
  "Run the transport against URL with BODY, waiting TIMEOUT seconds.
BODY is the test body unless given.  URL is the configured sync endpoint, as
it is when sync makes the request."
  (let ((emacs-anki-elisp-sync--timeout (or timeout 5))
        (emacs-anki-sync-endpoint (replace-regexp-in-string "/sync/meta\\'" "/" url)))
    (emacs-anki-elisp-sync--url-transport
     url (or body (copy-sequence emacs-anki-elisp-sync-wire-test--body)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-reply-is-read-and-no-buffer-is-left ()
  (let ((buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "the-reply"))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "the-reply")))
      (let ((request (car (emacs-anki-elisp-sync-wire-test--seen 'a))))
        (should (string-prefix-p "POST /sync/meta HTTP/1.1" request))
        (should (string-search "multipart/form-data" request))
        (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body request)))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-refusal-keeps-its-status ()
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-elisp-sync-wire-test--reply client "403 Forbidden" nil "no"))))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(403 . "no")))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-refused-connection-is-status-zero ()
  (let ((port (let ((probe (make-network-process
                            :name "probe" :server t :host "127.0.0.1" :service t
                            :family 'ipv4 :noquery t)))
                (prog1 (process-contact probe :service) (delete-process probe))))
        (started (float-time)))
    (should (eq (car (emacs-anki-elisp-sync-wire-test--post
                      (format "http://127.0.0.1:%d/sync/meta" port)))
                0))
    (should (< (- (float-time) started) 3))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-is-still-followed ()
  "AnkiWeb answers a sync request with a redirect to the shard that holds the
account; url.el's own handling of it is part of how sync works and is kept.
The first server closes its connection after redirecting and the second takes
a moment to answer, so a wait that watched only the first request's process
would give up on a request that is still alive."
  (let ((buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (run-at-time 0.3 nil
                                 (lambda ()
                                   (when (process-live-p client)
                                     (emacs-anki-elisp-sync-wire-test--reply
                                      client "200 OK" nil "from-b"))))))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply
                   client "308 Permanent Redirect"
                   `(("Location" . ,b-url) ("Connection" . "close")))
                  (delete-process client))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "from-b")))
      (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body
                               (car (emacs-anki-elisp-sync-wire-test--seen 'b))))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-to-the-same-host-on-a-kept-alive-connection-is-answered ()
  "The server redirects to its own address and keeps the connection open, so the
redirected request is made on the connection the first one used, and its reply
comes after a moment.  Ending the first request's connection from under the
second made this wait out its timeout."
  (let ((buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((url a (lambda (client request)
                  (if (string-prefix-p "POST /sync/meta " request)
                      (emacs-anki-elisp-sync-wire-test--reply
                       client "307 Temporary Redirect"
                       `(("Location" . ,(progn
                                          (string-match "^Host: \\(.*\\)\r\n" request)
                                          (concat "http://" (match-string 1 request)
                                                  "/sync/second")))))
                    (run-at-time 0.5 nil
                                 (lambda ()
                                   (when (process-live-p client)
                                     (emacs-anki-elisp-sync-wire-test--reply
                                      client "200 OK" nil "final"))))))))
      (let ((started (float-time)))
        (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "final")))
        (should (< (- (float-time) started) 2)))
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 2))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(defun emacs-anki-elisp-sync-wire-test--location (request path)
  "Return an absolute URL for PATH on the host REQUEST was addressed to."
  (string-match "^Host: \\(.*\\)\r\n" request)
  (concat "http://" (match-string 1 request) path))

(defun emacs-anki-elisp-sync-wire-test--redirect (client status location &optional header)
  "Answer CLIENT with a STATUS redirect to LOCATION, on a connection kept open.
HEADER names the header, Location unless given: header names are not case
sensitive."
  (emacs-anki-elisp-sync-wire-test--reply
   client status `((,(or header "Location") . ,location))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-to-a-foreign-host-is-refused-and-sends-nothing ()
  "A 307 resends the body, credential included, to the host it names; a host
that is neither the endpoint's nor an AnkiWeb one is refused with its name, and
is never connected to.  url.el's own redirect handling, which follows up to
thirty, is off: with it on this reached the second host."
  (let ((buffers (buffer-list)) (connections 0)
        (body (copy-sequence emacs-anki-elisp-sync-wire-test--body)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "from-b"))
                (lambda (_client) (cl-incf connections))
                "localhost")
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--redirect client "307 Temporary Redirect" b-url))))
      (let ((failure (should-error (emacs-anki-elisp-sync-wire-test--post url nil body)
                                   :type 'emacs-anki-sync-failed)))
        (should (string-search "localhost" (error-message-string failure)))
        (should-not (string-search emacs-anki-elisp-sync-wire-test--body
                                   (format "%S" failure)))
        (should (string-match-p "\\`\0+\\'" body)))
      (emacs-anki-elisp-sync-wire-test--idle 0.3)
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 1))
      (should-not (emacs-anki-elisp-sync-wire-test--seen 'b))
      (should (= connections 0))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-goes-to-the-host-the-policy-judged ()
  "A Location the policy allows because of the host it reads must connect to
that host.  Each of these spells a loopback host after a user name, a fragment
or a query, with another name where a careless reading would find the host; the
request must reach the loopback server, addressed as such."
  (dolist (spelling '("http://evil.test@127.0.0.1:%d/sync/second"
                      "http://evil.test%%40127.0.0.1:%d/sync/second"
                      "http://127.0.0.1:%d#@evil.test/sync/second"
                      "http://127.0.0.1:%d?@evil.test/sync/second"))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "from-b")))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--redirect
                   client "307 Temporary Redirect"
                   (format spelling (url-port (url-generic-parse-url b-url)))))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "from-b")))
      (let ((request (car (emacs-anki-elisp-sync-wire-test--seen 'b))))
        (should (string-match
                 (format "^Host: 127\\.0\\.0\\.1:%d\r\n"
                         (url-port (url-generic-parse-url b-url)))
                 request))
        (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body request))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-whose-host-is-another-is-refused-however-it-is-spelled ()
  "These Locations put a loopback address where a careless reading would find
the host, and name another host where url.el finds it.  Each is refused, and
the loopback server, which the server that answered the first request names,
is not sent the body."
  (dolist (spelling '("http://127.0.0.1:%d\\@evil.test/sync/second"
                      "http://127.0.0.1%%2f@evil.test:%d/sync/second"
                      "http://127.0.0.1%%00.evil.test:%d/sync/second"
                      "http://%%00127.0.0.1:%d/sync/second"
                      "http://127.0.0.1%%09:%d/sync/second"))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "from-b")))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--redirect
                   client "307 Temporary Redirect"
                   (format spelling (url-port (url-generic-parse-url b-url)))))))
      (should-error (emacs-anki-elisp-sync-wire-test--post url)
                    :type 'emacs-anki-sync-failed)
      (emacs-anki-elisp-sync-wire-test--idle 0.2)
      (should-not (emacs-anki-elisp-sync-wire-test--seen 'b)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-to-a-host-the-user-listed-is-followed ()
  (let ((emacs-anki-elisp-sync-redirect-hosts '("localhost")))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "from-b"))
                nil "localhost")
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--redirect client "308 Permanent Redirect" b-url))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "from-b")))
      (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body
                               (car (emacs-anki-elisp-sync-wire-test--seen 'b)))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-relative-location-stays-on-the-server ()
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client request)
                (if (string-prefix-p "POST /sync/meta " request)
                    (emacs-anki-elisp-sync-wire-test--redirect
                     client "308 Permanent Redirect" "/sync/second" "location")
                  (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "final")))))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "final")))
    (let ((second (cadr (emacs-anki-elisp-sync-wire-test--seen 'a))))
      (should (string-prefix-p "POST /sync/second " second))
      (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body second)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-loop-ends-after-five-hops ()
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client request)
                (emacs-anki-elisp-sync-wire-test--redirect
                 client "307 Temporary Redirect"
                 (emacs-anki-elisp-sync-wire-test--location request "/sync/meta")))))
    (let ((failure (should-error (emacs-anki-elisp-sync-wire-test--post url)
                                 :type 'emacs-anki-sync-failed)))
      (should (string-match-p "more than 5" (error-message-string failure))))
    (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 6))))

(ert-deftest emacs-anki-elisp-sync-wire-test-only-a-redirect-that-keeps-the-method-is-followed ()
  "A 301, 302 or 303 turns a POST into a GET for a browser; resending the body
is not what the server asked for, so the status is handed back as it is."
  (dolist (status '("301 Moved Permanently" "302 Found" "303 See Other"))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "from-b")))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--redirect client status b-url))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url)
                     (cons (string-to-number status) "")))
      (emacs-anki-elisp-sync-wire-test--idle 0.2)
      (should-not (emacs-anki-elisp-sync-wire-test--seen 'b)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-the-whole-chain-of-redirects-shares-one-deadline ()
  "Each server takes 0.4 s; the deadline is 0.6 s.  A deadline per hop would
let a chain run for as long as the server cares to keep redirecting."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((b-url b (lambda (client _request)
                  (run-at-time 0.4 nil
                               (lambda ()
                                 (when (process-live-p client)
                                   (emacs-anki-elisp-sync-wire-test--reply
                                    client "200 OK" nil "from-b"))))))
       (url a (lambda (client _request)
                (run-at-time 0.4 nil
                             (lambda ()
                               (when (process-live-p client)
                                 (emacs-anki-elisp-sync-wire-test--redirect
                                  client "307 Temporary Redirect" b-url)))))))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.6) '(0)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-timeout-after-a-redirect-ends-the-redirected-request ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (&rest _) nil))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply
                   client "308 Permanent Redirect"
                   `(("Location" . ,b-url) ("Connection" . "close")))
                  (delete-process client))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.5) '(0)))
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'b)) 1))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
      (emacs-anki-elisp-sync-wire-test--idle 0.4)
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'b)) 1))
      (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients))))))

(defun emacs-anki-elisp-sync-wire-test--pooled (url)
  "Return the processes url.el's global pool holds for the host and port of URL.
url.el marks a finished connection free more than once, so each is listed once.
Supports both Emacs 29/30 `(HOST . PORT)' keys and Emacs 31+ `(HOST PORT THREAD)'
keys in `url-http-open-connections'."
  (let* ((parsed (url-generic-parse-url url))
         (host (url-host parsed))
         (port (url-port parsed))
         (procs nil))
    (maphash (lambda (key val)
               (when (or (equal key (cons host port))
                         (and (listp key)
                              (equal (car key) host)
                              (equal (cadr key) port)))
                 (setq procs (append procs (copy-sequence val)))))
             url-http-open-connections)
    (delete-dups procs)))

(ert-deftest emacs-anki-elisp-sync-wire-test-requests-leave-no-dead-connection-in-the-global-pool ()
  "url.el marks a connection free in the pool that is current when the reply is
handled, which is the global one, since the request's own table is bound only
around the call.  The request's connection is deleted afterwards with its
sentinel silenced, so url.el's own cleanup never ran and each request left
dead entries in the global pool, for the life of the session.  After several
requests there are none for the server, and another caller's live connection
to another server, which is in that pool, is still there."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((other-url other (lambda (client _request)
                          (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "other")))
       (url a (lambda (client _request)
                (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "ok"))))
    (kill-buffer (url-retrieve-synchronously other-url t t 5))
    (let ((foreign (emacs-anki-elisp-sync-wire-test--pooled other-url)))
      (should (= (length foreign) 1))
      (dotimes (_ 5)
        (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "ok"))))
      (emacs-anki-elisp-sync-wire-test--idle 0.2)
      (should-not (emacs-anki-elisp-sync-wire-test--pooled url))
      (should (equal (emacs-anki-elisp-sync-wire-test--pooled other-url) foreign))
      (should (process-live-p (car foreign))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-request-to-a-quick-server-is-quick ()
  "A connection of its own per request must not cost a sleep per request.  The
wait slept a poll of 0.05 s, which on loopback took the median request from
11.5 ms on a kept connection to 51.5 ms on a new one, and a media sync does
hundreds.  It is now about 6 ms; the bound is a median under 30 ms, far from
both."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "ok"))))
    (emacs-anki-elisp-sync-wire-test--post url)
    (let ((samples nil))
      (dotimes (_ 15)
        (let ((started (float-time)))
          (emacs-anki-elisp-sync-wire-test--post url)
          (push (- (float-time) started) samples)))
      (should (< (nth 7 (sort samples #'<)) 0.03)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-an-answered-request-takes-its-connection-with-it ()
  "Each request has a connection of its own and ends it with the reply.  One
url.el kept for the next request would have the next body written inside
`url-retrieve', with the request's bindings in force while Emacs runs timers."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "ok"))))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "ok")))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "ok")))
    (emacs-anki-elisp-sync-wire-test--idle 0.2)
    (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 2))
    (should (= (length (emacs-anki-elisp-sync-wire-test--clients)) 2))
    (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-another-request-started-while-waiting-gets-nothing-of-this-one ()
  "A timer's own request, made in the middle of the wait, goes out as url.el's
defaults would send it: not a POST, with no multipart header and no body.
The method, headers and body used to stay bound for the whole wait, so the
other request carried the credential to its own host."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((b-url b (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "{}")))
       (url a (lambda (client _request)
                (run-at-time 0.5 nil
                             (lambda ()
                               (when (process-live-p client)
                                 (emacs-anki-elisp-sync-wire-test--reply
                                  client "200 OK" nil "the-reply")))))))
    (run-at-time 0.2 nil
                 (lambda ()
                   (url-retrieve (concat b-url "/poll")
                                 (lambda (_events) (kill-buffer (current-buffer)))
                                 nil t t)))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "the-reply")))
    (emacs-anki-elisp-sync-wire-test--idle 0.3)
    (let ((polls (emacs-anki-elisp-sync-wire-test--seen 'b)))
      (should (= (length polls) 1))
      (should (string-prefix-p "GET /sync/meta/poll HTTP/1.1" (car polls)))
      (should-not (string-search emacs-anki-elisp-sync-wire-test--body (car polls)))
      (should-not (string-match-p "^Content-Type:\\|^Content-Length:" (car polls))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-another-request-started-while-waiting-follows-its-own-redirects ()
  "A timer's own request, made in the middle of the wait, is redirected as it
would be without a sync: the sync's refusal to follow redirects is for the
sync's request, not for every url.el request Emacs makes meanwhile.
`url-max-redirections' used to be bound to 0 for the whole wait, so that
request stopped at a 302 with `http-redirect-limit'."
  (let (events)
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((final-url final (lambda (client _request)
                            (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "final")))
         (hop-url hop (lambda (client _request)
                        (emacs-anki-elisp-sync-wire-test--redirect
                         client "302 Found" (concat final-url "/elsewhere"))))
         (url a (lambda (client _request)
                  (run-at-time 0.5 nil
                               (lambda ()
                                 (when (process-live-p client)
                                   (emacs-anki-elisp-sync-wire-test--reply
                                    client "200 OK" nil "the-reply")))))))
      (run-at-time 0.2 nil
                   (lambda ()
                     (url-retrieve (concat hop-url "/poll")
                                   (lambda (reply-events)
                                     (setq events reply-events)
                                     (kill-buffer (current-buffer)))
                                   nil t t)))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "the-reply")))
      (emacs-anki-elisp-sync-wire-test--idle 0.5)
      (should events)
      (should-not (plist-get events :error))
      (should (plist-get events :redirect))
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'final)) 1)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-answered-while-the-body-is-still-being-written-is-not-followed ()
  "A server that answers a request with a 307 before it has read the body has
the answer read while url.el is still writing the body.  It must not be
followed under url.el's defaults, to a host the sync never approved, with the
body and the credential in it."
  (let ((connections 0) (answers (list 0))
        (body (concat emacs-anki-elisp-sync-wire-test--body
                      (make-string (* 16 1024 1024) ?x))))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "from-b"))
                (lambda (_client) (cl-incf connections))
                "localhost")
         (url a (lambda (&rest _) nil)
              (lambda (client)
                (set-process-filter
                 client
                 (lambda (client chunk)
                   (if (= (car answers) 0)
                       (progn
                         (process-put client :request
                                      (concat (process-get client :request) chunk))
                         (when (emacs-anki-elisp-sync-wire-test--take-request client)
                           (cl-incf (car answers))
                           (emacs-anki-elisp-sync-wire-test--reply
                            client "200 OK" nil "first")))
                     (unless (process-get client :redirected)
                       (process-put client :redirected t)
                       (emacs-anki-elisp-sync-wire-test--redirect
                        client "307 Temporary Redirect" b-url))))))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "first")))
      (let ((emacs-anki-elisp-sync--timeout 30)
            (emacs-anki-sync-endpoint (replace-regexp-in-string "/sync/meta\\'" "/" url)))
        (should-error (emacs-anki-elisp-sync--url-transport url body)
                      :type 'emacs-anki-sync-failed))
      (emacs-anki-elisp-sync-wire-test--idle 0.3)
      (should (= connections 0))
      (should-not (emacs-anki-elisp-sync-wire-test--seen 'b)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-body-too-big-for-the-socket-is-not-written-under-the-request-bindings ()
  "A body larger than the socket can hold goes out while Emacs waits, and a
timer firing then makes its own request to another host.  The reader starts
a second after the connection, so the write is blocked meanwhile.  When the
body was written inside `url-retrieve', which opened the connection with
Emacs waiting for it, that wait ran the timer with the request's method,
headers and body still bound, and the host it polled received the body and
the credential in it.  Written from url.el's own sentinel, the body goes out
after the bindings are gone."
  (let ((body (concat emacs-anki-elisp-sync-wire-test--body
                      (make-string (* 16 1024 1024) ?x)))
        (poller nil))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (&rest _) nil)
                ;; B answers on the first chunk and keeps only that, because a
                ;; request that carried the body would be 16 MB to collect.
                (lambda (client)
                  (set-process-filter
                   client
                   (lambda (client chunk)
                     (unless (process-get client :answered)
                       (process-put client :answered t)
                       (push (cons 'b chunk) emacs-anki-elisp-sync-wire-test--log)
                       (emacs-anki-elisp-sync-wire-test--reply
                        client "200 OK" nil "{}"))))))
         (url a (lambda (&rest _) nil)
              (lambda (client)
                (let ((expected nil) (got 0))
                  (set-process-filter client t)
                  (run-at-time
                   1.0 nil
                   (lambda ()
                     (when (process-live-p client)
                       (set-process-filter
                        client
                        (lambda (client chunk)
                          (unless expected
                            (string-match "Content-Length: *\\([0-9]+\\)" chunk)
                            (setq expected (+ (string-search "\r\n\r\n" chunk) 4
                                              (string-to-number (match-string 1 chunk)))))
                          (cl-incf got (length chunk))
                          (when (= got expected)
                            (emacs-anki-elisp-sync-wire-test--reply
                             client "200 OK" nil "the-reply")))))))))))
      (setq poller (run-at-time 0.1 0.1
                                (lambda ()
                                  (url-retrieve (concat b-url "/poll")
                                                (lambda (_events) (kill-buffer (current-buffer)))
                                                nil t t))))
      (unwind-protect
          (let ((emacs-anki-elisp-sync--timeout 30))
            (should (equal (emacs-anki-elisp-sync--url-transport url body)
                           '(200 . "the-reply"))))
        (cancel-timer poller))
      (emacs-anki-elisp-sync-wire-test--idle 0.3)
      (let ((polls (emacs-anki-elisp-sync-wire-test--seen 'b)))
        (should polls)
        (dolist (poll polls)
          (should (string-prefix-p "GET /sync/meta/poll HTTP/1.1" poll))
          (should-not (string-search emacs-anki-elisp-sync-wire-test--body poll)))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-server-that-stops-reading-ends-the-request-at-the-deadline ()
  "A body too big for the socket, to a server that never reads it, keeps the
write blocked.  The deadline ends the request all the same, and no process or
buffer outlives it.  The guard timer only stops a failing run from hanging."
  (let ((processes (process-list)) (buffers (buffer-list))
        (started (float-time)) (guard nil) (result nil))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((url a (lambda (&rest _) nil)
              (lambda (client) (set-process-filter client t))))
      (setq guard (run-at-time 8 nil (lambda () (signal 'quit nil))))
      (unwind-protect
          (setq result (condition-case nil
                           (let ((emacs-anki-elisp-sync--timeout 1))
                             (emacs-anki-elisp-sync--url-transport
                              url (make-string (* 16 1024 1024) ?x)))
                         (quit 'hung)))
        (cancel-timer guard))
      (should (equal result '(0)))
      (should (< (- (float-time) started) 4))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-deadline-in-the-middle-of-the-body-is-no-error-in-a-batch-emacs ()
  "The deadline can fall while url.el's sentinel is writing the body, and
ending the request there made the write signal `Output file descriptor of
127.0.0.1 is closed' inside the sentinel.  ERT binds `debug-on-error', which
hides that, so the scenario runs in a child `emacs -Q --batch': there the error
printed a backtrace holding the whole request, credential included, exited 255,
and returned after the deadline had long passed."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (&rest _) nil)
            (lambda (client) (set-process-filter client t))))
    (pcase-let ((`(,exit ,stdout ,stderr)
                 (emacs-anki-batch-fixture-run
                  `(progn
                     (require 'emacs-anki-elisp-sync)
                     (let* ((emacs-anki-elisp-sync--timeout 1)
                            (emacs-anki-sync-endpoint ,(replace-regexp-in-string
                                                        "/sync/meta\\'" "/" url))
                            (started (float-time))
                            (result (emacs-anki-elisp-sync--url-transport
                                     ,url (concat ,emacs-anki-elisp-sync-wire-test--body
                                                  (make-string (* 16 1024 1024) ?x)))))
                       (princ (format "%S %.2f" result (- (float-time) started))))))))
      (should (eq exit 0))
      (dolist (stream (list stdout stderr))
        (should-not (string-search "Backtrace" stream))
        (should-not (string-search "Error" stream))
        (should-not (string-search emacs-anki-elisp-sync-wire-test--body stream)))
      (should (string-match "\\`(0) \\([0-9.]+\\)" stdout))
      (should (< (string-to-number (match-string 1 stdout)) 2)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-server-that-stops-reading-after-an-answered-request-is-cut-off-at-the-deadline ()
  "After an answered request, the next one sends a 16 MB body to a server that
has stopped reading.  With a connection url.el kept, that body is written
inside `url-retrieve', before a deadline timer armed after it returns exists:
a 1 s deadline was still blocked after 12 s.  The request now has a new
connection, and the timer is armed first all the same.  It runs in a child
`emacs -Q --batch', where an error escaping to the top is not hidden by ERT:
the result must be `(0)' within the deadline plus a second, with no backtrace,
no credential on either stream, and no process or request buffer left."
  (let ((answered 0))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((url a (lambda (&rest _) nil)
              (lambda (client)
                (if (> answered 0)
                    (set-process-filter client t)
                  (set-process-filter
                   client
                   (lambda (client chunk)
                     (process-put client :request
                                  (concat (process-get client :request) chunk))
                     (when (emacs-anki-elisp-sync-wire-test--take-request client)
                       (cl-incf answered)
                       (emacs-anki-elisp-sync-wire-test--reply
                        client "200 OK" nil "first"))))))))
      (pcase-let ((`(,exit ,stdout ,stderr)
                   (emacs-anki-batch-fixture-run
                    `(progn
                       (require 'cl-lib)
                       (require 'emacs-anki-elisp-sync)
                       (let* ((emacs-anki-sync-endpoint ,(replace-regexp-in-string
                                                          "/sync/meta\\'" "/" url))
                              (first (emacs-anki-elisp-sync--url-transport
                                      ,url (copy-sequence "first")))
                              (emacs-anki-elisp-sync--timeout 1)
                              (started (float-time))
                              (result (emacs-anki-elisp-sync--url-transport
                                       ,url (concat ,emacs-anki-elisp-sync-wire-test--body
                                                    (make-string (* 16 1024 1024) ?x)))))
                         (princ (format "%S %S %.2f %d %d" first result
                                        (- (float-time) started)
                                        (length (cl-remove-if-not #'process-live-p
                                                                  (process-list)))
                                        (length (cl-remove-if-not
                                                 (lambda (buffer)
                                                   (string-prefix-p " *http"
                                                                    (buffer-name buffer)))
                                                 (buffer-list))))))))))
        (should (eq exit 0))
        (dolist (stream (list stdout stderr))
          (should-not (string-search "Backtrace" stream))
          (should-not (string-search "Error" stream))
          (should-not (string-search emacs-anki-elisp-sync-wire-test--body stream)))
        (should (string-match "\\`(200 \\. \"first\") (0) \\([0-9.]+\\) \\([0-9]+\\) \\([0-9]+\\)"
                              stdout))
        (should (< (string-to-number (match-string 1 stdout)) 2))
        (should (equal (match-string 2 stdout) "0"))
        (should (equal (match-string 3 stdout) "0"))))))

(defun emacs-anki-elisp-sync-wire-test--slow-reader (answers)
  "Return an ON-CONNECT function for a server slow to read after each answer.
ANSWERS is a cons whose car counts the requests answered so far.  The first
request is read and answered at once with \"first\".  After every answer, the
connection that carried it -- a reused one included -- stops reading for a
second, and so does every connection opened after the first answer; then it
reads a request whole and answers it \"second\".  A reply into a connection the
client has reset is dropped."
  (lambda (client)
    (cl-labels ((reader ()
                  (set-process-filter
                   client
                   (lambda (client chunk)
                     ;; Only the head is kept: a 16 MB body concatenated chunk
                     ;; by chunk takes seconds, and is not what is tested.
                     (unless (process-get client :expected)
                       (process-put client :expected
                                    (+ (string-search "\r\n\r\n" chunk) 4
                                       (if (string-match "Content-Length: *\\([0-9]+\\)" chunk)
                                           (string-to-number (match-string 1 chunk))
                                         0))))
                     (process-put client :got (+ (or (process-get client :got) 0)
                                                 (length chunk)))
                     (when (>= (process-get client :got) (process-get client :expected))
                       (cl-incf (car answers))
                       (process-put client :expected nil)
                       (process-put client :got 0)
                       (ignore-errors
                         (emacs-anki-elisp-sync-wire-test--reply
                          client "200 OK" nil (if (= (car answers) 1) "first" "second")))
                       (stall)))))
                (stall ()
                  (set-process-filter client t)
                  (run-at-time 1.0 nil
                               (lambda () (when (process-live-p client) (reader))))))
      (if (> (car answers) 0) (stall) (reader)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-another-request-started-during-a-slow-write-gets-nothing-of-this-one ()
  "A request after one whose connection url.el kept used to have its body
written inside `url-retrieve', with the method, headers, body and
`url-max-redirections' still bound, while the server did not read.  A timer's
request to another host, made then, went out as a POST with the credential, and
its 302 was not followed.  Each request now has a connection of its own, never
one another request left in url.el's pool, and url.el writes the body from its
sentinel after the bindings are gone.  The first request here is another
caller's, which leaves its connection to the server in the pool."
  (let ((answers (list 0)) events
        (caller-buf (current-buffer))
        (body (concat emacs-anki-elisp-sync-wire-test--body
                      (make-string (* 16 1024 1024) ?x))))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((final-url final (lambda (client _request)
                            (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "final"))
                    nil "127.0.0.1")
         (hop-url hop (lambda (client _request)
                        (emacs-anki-elisp-sync-wire-test--redirect
                         client "302 Found" (concat final-url "/elsewhere")))
                  nil "127.0.0.1")
         (url a (lambda (&rest _) nil)
              (emacs-anki-elisp-sync-wire-test--slow-reader answers)))
      (with-current-buffer (url-retrieve-synchronously url t t 5)
        (should (string-search "first" (buffer-string)))
        (kill-buffer))
      (run-at-time 0.3 nil
                   (lambda ()
                     (with-current-buffer caller-buf
                       (url-retrieve (concat hop-url "/poll")
                                     (lambda (reply-events)
                                       (setq events reply-events)
                                       (kill-buffer (current-buffer)))
                                     nil t t))))
      (let ((emacs-anki-elisp-sync--timeout 30)
            (emacs-anki-sync-endpoint (replace-regexp-in-string "/sync/meta\\'" "/" url)))
        (should (equal (emacs-anki-elisp-sync--url-transport url body)
                       '(200 . "second"))))
      (emacs-anki-elisp-sync-wire-test--idle 0.5)
      (let ((polls (emacs-anki-elisp-sync-wire-test--seen 'hop)))
        (should (= (length polls) 1))
        (should (string-prefix-p "GET /sync/meta/poll HTTP/1.1" (car polls)))
        (should-not (string-search emacs-anki-elisp-sync-wire-test--body (car polls)))
        (should-not (string-match-p "^Content-Type:\\|^Content-Length:" (car polls))))
      (should events)
      (should-not (plist-get events :error))
      (should (plist-get events :redirect))
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'final)) 1)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-connection-closed-before-the-reply-is-not-retried ()
  "After the first request is answered, the server reads every later request
whole and closes the connection without replying.  On a connection url.el kept,
it then sent that request again on a new connection from a sentinel nothing
guarded: the server saw the request twice, and a deadline falling while the
retry's body was written made a batch Emacs print a backtrace holding the
credential and exit 255.  Each request now has a connection of its own, which
url.el does not retry.  This runs in a child `emacs -Q --batch' and must exit
0 with no backtrace and no credential on either stream, and the server must
have seen the second request exactly once."
  (let ((answered 0) (copies 0))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((url a (lambda (&rest _) nil)
              (lambda (client)
                (set-process-filter
                 client
                 (lambda (client chunk)
                   (if (= answered 0)
                       (progn
                         (process-put client :request
                                      (concat (process-get client :request) chunk))
                         (when (emacs-anki-elisp-sync-wire-test--take-request client)
                           (cl-incf answered)
                           (emacs-anki-elisp-sync-wire-test--reply
                            client "200 OK" nil "first")))
                     (unless (process-get client :expected)
                       (process-put client :expected
                                    (+ (string-search "\r\n\r\n" chunk) 4
                                       (if (string-match "Content-Length: *\\([0-9]+\\)" chunk)
                                           (string-to-number (match-string 1 chunk))
                                         0))))
                     (process-put client :got (+ (or (process-get client :got) 0)
                                                 (length chunk)))
                     (when (>= (process-get client :got) (process-get client :expected))
                       (cl-incf copies)
                       (delete-process client))))))))
      (pcase-let ((`(,exit ,stdout ,stderr)
                   (emacs-anki-batch-fixture-run
                    `(progn
                       (require 'emacs-anki-elisp-sync)
                       (let* ((emacs-anki-sync-endpoint ,(replace-regexp-in-string
                                                          "/sync/meta\\'" "/" url))
                              (first (emacs-anki-elisp-sync--url-transport
                                      ,url (copy-sequence "first")))
                              (emacs-anki-elisp-sync--timeout 3)
                              (started (float-time))
                              (result (emacs-anki-elisp-sync--url-transport
                                       ,url (concat ,emacs-anki-elisp-sync-wire-test--body
                                                    (make-string (* 16 1024 1024) ?x)))))
                         (princ (format "%S %S %.2f" first result
                                        (- (float-time) started))))))))
        (emacs-anki-elisp-sync-wire-test--idle 0.5)
        (should (eq exit 0))
        (dolist (stream (list stdout stderr))
          (should-not (string-search "Backtrace" stream))
          (should-not (string-search "Error" stream))
          (should-not (string-search emacs-anki-elisp-sync-wire-test--body stream)))
        (should (string-match "\\`(200 \\. \"first\") (0) \\([0-9.]+\\)" stdout))
        (should (< (string-to-number (match-string 1 stdout)) 3))
        (should (= copies 1))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-quit-or-error-inside-url-retrieve-leaves-no-request-alive ()
  "A quit or an error raised after url.el has created the request but before
`url-retrieve' returns left the request alive: the buffer was unknown to the
caller and the timer that would have found it was cancelled.  url.el then sent
it in the background, outside every binding.  Nothing may be alive afterwards,
and the server is not sent the request at all: the request is ended before
its body is written, and url.el's background resend never happens."
  (dolist (failure '((quit) (error "boom")))
    (let ((processes (process-list)) (buffers (buffer-list)))
      (emacs-anki-elisp-sync-wire-test--with-wire
          ((url a (lambda (&rest _) nil)))
        (cl-letf (((symbol-function 'url-retrieve)
                   (let ((original (symbol-function 'url-retrieve)))
                     (lambda (&rest arguments)
                       (apply original arguments)
                       (signal (car failure) (cdr failure))))))
          (condition-case nil
              (emacs-anki-elisp-sync-wire-test--post url 1)
            (quit nil)))
        (emacs-anki-elisp-sync-wire-test--idle 0.5)
        (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
        (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
        (should-not (emacs-anki-elisp-sync-wire-test--seen 'a))
        (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients)))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-the-deadline-leaves-a-request-with-an-equal-body-alone ()
  "The deadline finds its request by the very string it sent, `eq', not by an
equal one: another request that happens to carry the same text is not its to
end."
  (let ((other nil))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (&rest _) nil))
         (url a (lambda (&rest _) nil)))
      (run-at-time 0.1 nil
                   (lambda ()
                     (let ((url-request-method "POST")
                           (url-request-data (copy-sequence "EQUAL-BODY")))
                       (setq other (url-retrieve (concat b-url "/other")
                                                 #'ignore nil t t)))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.5 (copy-sequence "EQUAL-BODY"))
                     '(0)))
      (unwind-protect
          (progn
            (should (buffer-live-p other))
            (should (process-live-p (get-buffer-process other))))
        (when (buffer-live-p other)
          (emacs-anki-elisp-sync--abandon other))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-the-sync-library-declares-the-connection-pool-it-binds ()
  "A `let' of `url-http-open-connections' binds it dynamically only where the
variable is known to be special.  Compiled without `url-http' loaded it was a
lexical variable, and the binding that gives each request a connection of its
own did nothing.  A fresh Emacs that has loaded only the sync library must
know the variable."
  (pcase-let ((`(,exit ,stdout ,_stderr)
               (emacs-anki-batch-fixture-run
                '(progn (require 'emacs-anki-elisp-sync)
                        (princ (format "%S" (special-variable-p
                                             'url-http-open-connections)))))))
    (should (eq exit 0))
    (should (string-prefix-p "t" stdout))))

(ert-deftest emacs-anki-elisp-sync-wire-test-the-wait-ends-at-the-deadline-without-its-timer ()
  "The timer ends a request at the deadline even while the body is being
written, but the wait must not depend on it alone: with the timer gone the
loop used to wait for a reply that never came.  The guard only stops a failing
run from hanging."
  (let ((processes (process-list)) (buffers (buffer-list))
        (started (float-time)) (guard nil) (result nil))
    (emacs-anki-elisp-sync-wire-test--with-wire ((url a (lambda (&rest _) nil)))
      (setq guard (run-at-time 8 nil (lambda () (signal 'quit nil))))
      (unwind-protect
          (setq result (condition-case nil
                           (cl-letf (((symbol-function 'run-at-time) (lambda (&rest _) nil)))
                             (emacs-anki-elisp-sync-wire-test--post url 0.5))
                         (quit 'hung)))
        (cancel-timer guard))
      (should (equal result '(0)))
      (should (< (- (float-time) started) 3))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(defmacro emacs-anki-elisp-sync-wire-test--with-untrusted-tls (vars &rest body)
  "Run BODY with a TLS server whose certificate is not trusted, binding VARS.
VARS is (PORT RECEIVED), as `emacs-anki-tls-fixture-with-server' binds them.

`network-security-level' is `low' so that `nsm', which judges the connection
afterwards and would also refuse in a batch run, cannot be what keeps the
body back."
  (declare (indent 1))
  `(progn
     (skip-unless (emacs-anki-tls-fixture-available-p))
     (emacs-anki-tls-fixture-with-server ,vars
       (let ((network-security-level 'low))
         ,@body))))

(defun emacs-anki-elisp-sync-wire-test--refused-at-once (url)
  "Run the transport against URL; it must fail at once, not at the timeout.
A TLS handshake gnutls refuses leaves the process `failed' and url.el's
sentinel never runs, so only the transport's own check ends the wait."
  (let ((started (float-time)))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(0)))
    (should (< (- (float-time) started) 2))))

(ert-deftest emacs-anki-elisp-sync-wire-test-https-sends-nothing-to-a-server-whose-certificate-is-not-trusted ()
  "The request is opened without Emacs waiting, so the certificate is judged
by gnutls under the `gnutls-verify-error' bound around `url-retrieve'.  A
server with a self-signed certificate must not see the body or the credential
in it, and the refusal must end the request then, not at the timeout:
the process is left `failed' and url.el's sentinel never runs."
  (emacs-anki-elisp-sync-wire-test--with-untrusted-tls (port received)
    (emacs-anki-elisp-sync-wire-test--refused-at-once
     (format "https://127.0.0.1:%d/sync/meta" port))
    (emacs-anki-elisp-sync-wire-test--idle 0.3)
    (should-not (string-search emacs-anki-elisp-sync-wire-test--body
                               (funcall received)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-the-scheme-of-the-endpoint-is-read-without-regard-to-case ()
  "url.el opens HTTPS://host as https, so the certificate must be checked for it.
The check was switched on by a case-sensitive test of the URL's spelling, which
left an endpoint configured as HTTPS:// talking to any server that answered."
  (dolist (scheme '("HTTPS" "HtTpS" "Https"))
    (emacs-anki-elisp-sync-wire-test--with-untrusted-tls (port received)
      (emacs-anki-elisp-sync-wire-test--refused-at-once
       (format "%s://127.0.0.1:%d/sync/meta" scheme port))
      (emacs-anki-elisp-sync-wire-test--idle 0.3)
      (should-not (string-search emacs-anki-elisp-sync-wire-test--body
                                 (funcall received))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-the-scheme-of-a-redirect-is-read-without-regard-to-case ()
  "A redirect to HTTPS://host passes the redirect policy, which reads the
scheme as url.el does, so the connection it opens must be verified as well:
the credential followed it to a server with an untrusted certificate when the
verification was decided from the spelling.  The lower-case row is the control
that the refusal is the verification's."
  (dolist (scheme '("https" "HTTPS" "hTTpS"))
    (emacs-anki-elisp-sync-wire-test--with-untrusted-tls (port received)
      (emacs-anki-elisp-sync-wire-test--with-wire
          ((url a (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--redirect
                     client "307 Temporary Redirect"
                     (format "%s://127.0.0.1:%d/sync/meta" scheme port)))))
        (emacs-anki-elisp-sync-wire-test--refused-at-once url)
        (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 1)))
      (emacs-anki-elisp-sync-wire-test--idle 0.3)
      (should-not (string-search emacs-anki-elisp-sync-wire-test--body
                                 (funcall received))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-timeout-leaves-no-process-or-buffer-behind ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire ((url a (lambda (&rest _) nil)))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.3) '(0)))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
      (emacs-anki-elisp-sync-wire-test--idle 0.4)
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 1))
      (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-late-redirect-after-the-timeout-never-reaches-the-second-host ()
  "The reproduction of the credential following a redirect that arrived after
the timeout: `url-retrieve-synchronously' gives up without ending the request,
and a 307 arriving later was followed, body and headers included."
  (let (late-reply-sent)
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "{}")))
         (url a (lambda (client _request)
                  (run-at-time
                   0.9 nil
                   (lambda ()
                     (when (process-live-p client)
                       (setq late-reply-sent t)
                       (emacs-anki-elisp-sync-wire-test--reply
                        client "307 Temporary Redirect" `(("Location" . ,b-url)))))))))
      (let ((started (float-time)))
        (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.2) '(0)))
        (should (< (- (float-time) started) 0.7)))
      (emacs-anki-elisp-sync-wire-test--idle 1.5)
      (should-not late-reply-sent)
      (should-not (emacs-anki-elisp-sync-wire-test--seen 'b)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-quit-while-waiting-cleans-up ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire ((url a (lambda (&rest _) nil)))
      (run-at-time 0.2 nil (lambda () (signal 'quit nil)))
      (should (eq (condition-case nil
                      (emacs-anki-elisp-sync-wire-test--post url)
                    (quit 'quit))
                  'quit))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
      (emacs-anki-elisp-sync-wire-test--idle 0.4)
      (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients))))))

(provide 'emacs-anki-elisp-sync-wire-test)
;;; emacs-anki-elisp-sync-wire-test.el ends here
