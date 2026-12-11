;;; emacs-anki-elisp-sync-test.el --- Legacy sync protocol -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-13-sync-path-plan.md
;;
;; Every test here runs through a stubbed transport.  The protocol is worth
;; testing without a server: the shapes are fixed by Anki's source, and a test
;; that needs the network is a test that gets skipped.  The live counterpart
;; lives in emacs-anki-elisp-sync-live-test.el.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-elisp-sync)
(require 'emacs-anki-loopback-guard)
(require 'emacs-anki-elisp-zip)

;;; The body on the wire

(ert-deftest emacs-anki-elisp-sync-test-multipart-shape ()
  "The body is Anki's own legacy multipart, and says the payload is uncompressed.

`c' set to \"0\" is the whole reason this backend can sync at all: it tells the
server the body is not compressed, and Emacs has no way to compress anything."
  (let ((body (emacs-anki-elisp-sync--multipart '(("k" . "KEY")) "{\"v\":10}")))
    (should-not (multibyte-string-p body))
    (should (string-match-p "name=\"c\"\r\n\r\n0\r\n" body))
    (should (string-match-p "name=\"k\"\r\n\r\nKEY\r\n" body))
    (should (string-match-p "name=\"data\"" body))
    (should (string-match-p "{\"v\":10}" body))
    (should (string-suffix-p "--\r\n" body))))

(ert-deftest emacs-anki-elisp-sync-test-multipart-carries-bytes-unchanged ()
  "A payload with high bytes survives assembly.
The collection that comes back is SQLite, not text, and a body mangled by a
coding system would be a corrupt collection rather than an error."
  (let* ((payload (apply #'unibyte-string (number-sequence 128 255)))
         (body (emacs-anki-elisp-sync--multipart nil payload)))
    (should-not (multibyte-string-p body))
    (should (string-match-p (regexp-quote payload) body))))

;;; Failures carry the server's words

(ert-deftest emacs-anki-elisp-sync-test-server-message-reaches-the-user ()
  "A refusal carries the server's own words, not a generic failure.

Contract rule `reports-refusal-reason'.  \"Sync failed\" tells the user
nothing they can act on; \"your client is too old\" tells them exactly what
happened."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _) (cons 403 "your client is too old"))))
    (let ((err (should-error (emacs-anki-elisp-sync--post "meta" nil "{}")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "too old" (format "%s" err)))
      (should (string-match-p "403" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-unreachable-server-is-not-a-refusal ()
  "A request that never completed is reported as that, not as a server answer.
Status 0 is what the transport returns when it could not reach anything; a
message saying the server refused would send the user looking at their
account instead of their network."
  (let ((emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 0 nil))))
    (let ((err (should-error (emacs-anki-elisp-sync--post "meta" nil "{}")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "could not be reached" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-json-reply-is-parsed ()
  "A successful reply comes back as parsed JSON, as an alist."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _) (cons 200 "{\"key\":\"abc\",\"n\":3}"))))
    (let ((reply (emacs-anki-elisp-sync--post-json "hostKey" nil "{}")))
      (should (equal (alist-get 'key reply) "abc"))
      (should (= (alist-get 'n reply) 3)))))

(ert-deftest emacs-anki-elisp-sync-test-unparsable-reply-names-the-method ()
  "A reply that is not JSON says which step produced it.
A bare parse error from inside a six-step protocol leaves the user with no
way to tell which request went wrong."
  (let ((emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 "<html>"))))
    (let ((err (should-error (emacs-anki-elisp-sync--post-json "meta" nil "{}")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "meta" (format "%s" err))))))

;;; Login

(ert-deftest emacs-anki-elisp-sync-test-login-returns-the-host-key ()
  "A successful login yields the key the rest of the protocol carries."
  (let (sent)
    (let ((emacs-anki-elisp-sync--transport
           (lambda (_url body)
             (setq sent (emacs-anki-elisp-sync-test--payload (copy-sequence body)))
             (cons 200 "{\"key\":\"HOSTKEY\"}"))))
      (should (equal (emacs-anki-elisp-sync-login "someone@example.com" "pw") "HOSTKEY"))
      ;; The credentials go in the payload, as the protocol requires.
      (should (string-match-p "someone@example.com" sent)))))

(ert-deftest emacs-anki-elisp-sync-test-login-rejection-says-so ()
  "Wrong credentials are reported as that, and yield no key.

The server answers a bad login with HTTP 403, so the message the user sees
comes from the server rather than from a guess about what went wrong."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _) (cons 403 "invalid username or password"))))
    (let ((err (should-error (emacs-anki-elisp-sync-login "a@b.c" "wrong")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "invalid username or password" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-login-keeps-the-password-out-of-errors ()
  "No error raised by a login carries the password.

The whole point of the pure Emacs backend is that it runs where Anki cannot
be installed -- often a shared or logged machine.  A password in a backtrace
outlives the session it was typed in."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _) (cons 500 "internal error"))))
    (let ((err (should-error (emacs-anki-elisp-sync-login "a@b.c" "hunter2")
                             :type 'emacs-anki-sync-failed)))
      (should-not (string-match-p "hunter2" (format "%S" err))))))

;;; Meta, and the decision it drives

(defun emacs-anki-elisp-sync-test--meta-transport (meta)
  "Return a transport answering every request with META, a JSON string."
  (lambda (&rest _) (cons 200 meta)))

(ert-deftest emacs-anki-elisp-sync-test-meta-is-read ()
  "Meta comes back with the fields the decision needs."
  (let ((emacs-anki-elisp-sync--transport
         (emacs-anki-elisp-sync-test--meta-transport
          ;; `ts' must be near now: the clock check is real, and a fixture
          ;; frozen at some past second would trip it.
          (format "{\"mod\":5,\"scm\":7,\"usn\":2,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                  (truncate (float-time))))))
    (let ((meta (emacs-anki-elisp-sync-meta "KEY" "SKEY")))
      (should (= (alist-get 'mod meta) 5))
      (should (= (alist-get 'scm meta) 7))
      (should (eq (alist-get 'cont meta) t)))))

(ert-deftest emacs-anki-elisp-sync-test-server-can-stop-the-sync ()
  "`cont\=' false stops with the server\='s own message.
The server uses this to turn away clients it will not serve, and its sentence
is the only explanation there is."
  (let ((emacs-anki-elisp-sync--transport
         (emacs-anki-elisp-sync-test--meta-transport
          (format "{\"mod\":0,\"scm\":0,\"usn\":0,\"ts\":%d,\"msg\":\"Please upgrade your client\",\"cont\":false,\"empty\":true,\"media_usn\":0}"
                  (truncate (float-time))))))
    (let ((err (should-error (emacs-anki-elisp-sync-meta "KEY" "SKEY")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "Please upgrade your client" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-clock-drift-is-named ()
  "A clock more than five minutes out stops, saying so.

The server rejects such a sync anyway.  Naming the clock is the difference
between a user fixing it in a minute and a user filing a bug."
  (let ((emacs-anki-elisp-sync--transport
         (emacs-anki-elisp-sync-test--meta-transport
          (format "{\"mod\":0,\"scm\":0,\"usn\":0,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":true,\"media_usn\":0}"
                  (+ (truncate (float-time)) 4000)))))
    (let ((err (should-error (emacs-anki-elisp-sync-meta "KEY" "SKEY")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "clock" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-decides-what-the-sync-needs ()
  "The local and server stamps decide which of the four cases this is."
  ;; Same modification time: nothing to do.
  (should (eq (emacs-anki-elisp-sync--decide '((mod . 5) (scm . 7) (empty . nil))
                                             5 7 nil)
              'no-changes))
  ;; Different schema stamp and nothing local: the server's copy is taken.
  (should (eq (emacs-anki-elisp-sync--decide '((mod . 9) (scm . 8) (empty . nil))
                                             5 7 t)
              'full-download))
  ;; Different schema stamp with local content: a full sync either way, and
  ;; which way is the user's decision, not this backend's.
  (should (eq (emacs-anki-elisp-sync--decide '((mod . 9) (scm . 8) (empty . nil))
                                             5 7 nil)
              'full-sync-required))
  ;; Same schema, different mod: incremental, which is not implemented.
  (should (eq (emacs-anki-elisp-sync--decide '((mod . 9) (scm . 7) (empty . nil))
                                             5 7 nil)
              'normal-sync-required)))

;;; Full download

(defun emacs-anki-elisp-sync-test--schema-11-bytes ()
  "Return the bytes of a minimal schema-11 collection."
  (let ((path (make-temp-file "emacs-anki-sync" nil ".anki2")))
    (let ((db (sqlite-open path)))
      (sqlite-execute db "create table col (id integer primary key, crt integer, \
mod integer, scm integer, ver integer, dty integer, usn integer, ls integer, \
conf text, models text, decks text, dconf text, tags text)")
      (sqlite-execute db "insert into col values (1,0,42,7,11,0,0,0,'{}','{}','{}','{}','{}')")
      (sqlite-close db))
    (unwind-protect
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (let ((coding-system-for-read 'binary))
            (insert-file-contents-literally path))
          (buffer-substring-no-properties (point-min) (point-max)))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-sync-test-download-writes-the-collection ()
  "A downloaded collection lands at the configured path, at schema 11.
Anki sets `ls' to `mod' after a download so the next sync knows where it
started; this does the same."
  (let* ((bytes (emacs-anki-elisp-sync-test--schema-11-bytes))
         (dir (make-temp-file "emacs-anki-sync-dir" t))
         (path (expand-file-name "collection.anki2" dir))
         (emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
    (unwind-protect
        (progn
          (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
          (should (file-exists-p path))
          (let ((db (sqlite-open path)))
            (unwind-protect
                (progn
                  (should (= (caar (sqlite-select db "select ver from col")) 11))
                  (should (= (caar (sqlite-select db "select ls from col"))
                             (caar (sqlite-select db "select mod from col")))))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-test-download-refuses-a-non-collection ()
  "A reply that is not a collection leaves the existing one untouched.

A truncated transfer or an error page written over someone's collection is
the one unrecoverable mistake available here, so the bytes are checked before
anything is replaced."
  (let* ((dir (make-temp-file "emacs-anki-sync-dir" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'binary))
            (write-region "ORIGINAL" nil path nil :silent))
          (dolist (reply (list "<html>error</html>" "" "SQLite format 3 but truncated"))
            (let ((emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 reply))))
              (should-error (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
                            :type 'emacs-anki-sync-failed))
            (with-temp-buffer
              (insert-file-contents-literally path)
              (should (equal (buffer-string) "ORIGINAL")))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-test-download-refuses-a-foreign-schema ()
  "A collection at a schema this backend cannot open is refused before install.

Writing it would leave the user with a file the backend then rejects by
version on every subsequent open, with no way back."
  (let* ((path18 (make-temp-file "emacs-anki-sync18" nil ".anki2"))
         (bytes (progn
                  (let ((db (sqlite-open path18)))
                    (sqlite-execute db "create table col (id integer primary key, \
mod integer, ver integer, ls integer)")
                    (sqlite-execute db "insert into col values (1,42,18,0)")
                    (sqlite-close db))
                  (with-temp-buffer
                    (set-buffer-multibyte nil)
                    (let ((coding-system-for-read 'binary))
                      (insert-file-contents-literally path18))
                    (buffer-substring-no-properties (point-min) (point-max)))))
         (dir (make-temp-file "emacs-anki-sync-dir" t))
         (path (expand-file-name "collection.anki2" dir))
         (emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
    (unwind-protect
        (let ((err (should-error (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
                                 :type 'emacs-anki-sync-failed)))
          (should (string-match-p "18" (format "%s" err)))
          (should-not (file-exists-p path)))
      (delete-file path18)
      (delete-directory dir t))))

;;; The AnkiWeb gate

(ert-deftest emacs-anki-elisp-sync-test-ankiweb-needs-the-probe-first ()
  "With AnkiWeb unverified, nothing is sent -- not even the login.

Contract rule `refuses-unverified-server'.  The uncompressed path is known to
work against Anki's own server and unknown against AnkiWeb, which is closed
source and free to have dropped old clients.  Sending a password to find out
is the wrong order: the probe script settles it without this code guessing."
  (let ((sent nil))
    (let ((emacs-anki-sync-endpoint "https://sync.ankiweb.net/")
          (emacs-anki-sync-ankiweb-verified nil)
          (emacs-anki-elisp-sync--transport
           (lambda (&rest _) (setq sent t) (cons 200 "{}"))))
      (let ((err (should-error (emacs-anki-elisp-sync--assert-endpoint-usable)
                               :type 'emacs-anki-sync-failed)))
        (should (string-match-p "verify-ankiweb-sync-path" (format "%s" err)))))
    (should-not sent)))

(ert-deftest emacs-anki-elisp-sync-test-verified-ankiweb-proceeds ()
  "Once the probe has been recorded, AnkiWeb is allowed."
  (let ((emacs-anki-sync-endpoint "https://sync.ankiweb.net/")
        (emacs-anki-sync-ankiweb-verified t))
    (should (emacs-anki-elisp-sync--assert-endpoint-usable))))

(ert-deftest emacs-anki-elisp-sync-test-other-servers-are-not-gated ()
  "A server the user chose is not subject to a gate about AnkiWeb.

Someone running Anki's own sync server has already settled the question the
gate exists to ask, by choosing the server."
  (let ((emacs-anki-sync-endpoint "http://127.0.0.1:28451/")
        (emacs-anki-sync-ankiweb-verified nil))
    (should (emacs-anki-elisp-sync--assert-endpoint-usable))))

(ert-deftest emacs-anki-elisp-sync-test-ankiweb-is-recognised-by-host ()
  "The gate matches the host, not the exact string.
A trailing slash or an http:// spelling is still AnkiWeb."
  (dolist (endpoint '("https://sync.ankiweb.net/" "https://sync.ankiweb.net"
                      "http://sync.ankiweb.net/" "https://SYNC.ANKIWEB.NET/"))
    (let ((emacs-anki-sync-endpoint endpoint)
          (emacs-anki-sync-ankiweb-verified nil))
      (should-error (emacs-anki-elisp-sync--assert-endpoint-usable)
                    :type 'emacs-anki-sync-failed))))

(ert-deftest emacs-anki-elisp-sync-test-download-refuses-to-replace-a-stranger ()
  "A file at the target path that is not a collection is never replaced.

`emacs-anki-collection-path' is set by hand, and a path that points at
something else -- a typo, a reused variable, a directory the user keeps notes
in -- would otherwise have that file silently become a collection.  There is
no undo for it and no warning before it.  An empty collection is a thing the
backend may replace; a stranger is not."
  (let* ((bytes (emacs-anki-elisp-sync-test--schema-11-bytes))
         (dir (make-temp-file "emacs-anki-sync-dir" t))
         (path (expand-file-name "important-notes.txt" dir))
         (emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
    (unwind-protect
        (progn
          (write-region "MY IRREPLACEABLE NOTES" nil path nil :silent)
          (let ((err (should-error (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
                                   :type 'emacs-anki-sync-failed)))
            (should (string-match-p "not a collection" (format "%s" err))))
          (with-temp-buffer
            (insert-file-contents-literally path)
            (should (equal (buffer-string) "MY IRREPLACEABLE NOTES"))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-test-download-replaces-a-collection ()
  "A collection this backend owns is replaced, which is the whole point."
  (let* ((bytes (emacs-anki-elisp-sync-test--schema-11-bytes))
         (dir (make-temp-file "emacs-anki-sync-dir" t))
         (path (expand-file-name "collection.anki2" dir))
         (emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'binary))
            (write-region bytes nil path nil :silent))
          (should (emacs-anki-elisp-sync-download "KEY" "SKEY" path))
          (should (file-exists-p path)))
      (delete-directory dir t))))

;;; Transport security

(ert-deftest emacs-anki-elisp-sync-test-https-verifies-the-certificate ()
  "Over HTTPS a bad certificate fails the request rather than warning.

`gnutls-verify-error' is nil by default, which turns a certificate problem
into a prompt or a warning rather than a refusal.  What travels here is an
AnkiWeb password, so the answer to an unverifiable server has to be no."
  (let (seen)
    (cl-letf (((symbol-function 'url-retrieve)
               (lambda (&rest _) (setq seen gnutls-verify-error) nil)))
      (emacs-anki-elisp-sync--url-transport "https://sync.ankiweb.net/sync/meta"
                                            (copy-sequence "body")))
    (should (eq seen t))))

(ert-deftest emacs-anki-elisp-sync-test-the-connection-is-opened-without-waiting ()
  "`url-asynchronous' is left alone around `url-retrieve'.
A blocking open writes the whole body inside `url-retrieve', and a body the
socket cannot hold keeps Emacs in that write while timers run with the request
bound; the wire test `a-body-too-big-for-the-socket-...' shows the leak."
  (let (seen)
    (cl-letf (((symbol-function 'url-retrieve)
               (lambda (&rest _) (setq seen (list url-asynchronous gnutls-verify-error)) nil)))
      (emacs-anki-elisp-sync--url-transport "https://sync.ankiweb.net/sync/meta"
                                            (copy-sequence "body")))
    (should (equal seen '(t t)))))

(ert-deftest emacs-anki-elisp-sync-test-abandon-leaves-a-connection-another-request-has-taken ()
  "A request's `url-http-process' still names its connection after url.el has
detached it for reuse, and a request made since may be using it: a redirect
to the same host takes the connection the first request used.  Abandoning
the first request must end only a connection that is still its own or nobody's."
  (let (processes buffers)
    (dolist (owner '(self other none))
      (let* ((buffer (generate-new-buffer " *abandoned*"))
             (other (generate-new-buffer " *other request*"))
             (process (make-pipe-process
                       :name "connection" :noquery t
                       :buffer (pcase owner ('self buffer) ('other other)))))
        (when (eq owner 'none) (set-process-buffer process nil))
        (with-current-buffer buffer
          (setq-local url-http-process process))
        (set-process-sentinel process #'always)
        (push process processes)
        (push other buffers)
        (emacs-anki-elisp-sync--abandon buffer)
        (should-not (buffer-live-p buffer))
        (should (eq (and (process-live-p process) t) (eq owner 'other)))
        (should (eq (eq (process-sentinel process) #'ignore) (not (eq owner 'other))))))
    (mapc #'delete-process processes)
    (mapc #'kill-buffer buffers)))

(ert-deftest emacs-anki-elisp-sync-test-redirect-targets ()
  "Which hosts a redirected sync request may be sent to.
Each row is (ENDPOINT TARGET ALLOWED).  The request carries the AnkiWeb
credential, so the target must be the endpoint's own host, a sibling shard
\(the same suffix after the first label, unless that suffix is a public one),
or anything under ankiweb.net, over https -- or over http only when the
endpoint is itself http on loopback and so is the target."
  (let ((emacs-anki-elisp-sync-redirect-hosts nil))
    (pcase-dolist (`(,endpoint ,target ,allowed)
                   '(;; AnkiWeb
                     ("https://sync.ankiweb.net/" "https://sync.ankiweb.net/sync/meta" t)
                     ("https://sync.ankiweb.net/" "https://sync1.ankiweb.net/" t)
                     ("https://sync.ankiweb.net/" "https://SYNC2.AnkiWeb.NET/" t)
                     ("https://sync.ankiweb.net/" "https://sync2.ankiweb.net./" nil)
                     ("https://sync.ankiweb.net/" "https://x.y.ankiweb.net:8443/" t)
                     ("https://sync.ankiweb.net/" "https://ankiweb.net/" nil)
                     ("https://sync.ankiweb.net/" "http://sync1.ankiweb.net/" nil)
                     ("https://sync.ankiweb.net/" "https://evilankiweb.net/" nil)
                     ("https://sync.ankiweb.net/" "https://sync.ankiweb.net.evil.com/" nil)
                     ("https://sync.ankiweb.net/" "https://evil.com/" nil)
                     ("https://sync.ankiweb.net/" "https://sync.ankiweb.net@evil.com/" nil)
                     ("https://sync.ankiweb.net/" "https://evil.com/sync.ankiweb.net" nil)
                     ("https://sync.ankiweb.net/" "ftp://sync1.ankiweb.net/" nil)
                     ("https://sync.ankiweb.net/" "https:///sync/meta" nil)
                     ("https://sync.ankiweb.net/" "" nil)
                     ;; a self-hosted server on a name
                     ("https://sync.example.org/" "https://sync.example.org:9000/" t)
                     ("https://sync.example.org/" "https://shard2.example.org/" t)
                     ("https://sync.example.org/" "https://example.org/" nil)
                     ("https://sync.example.org/" "https://evil.org/" nil)
                     ("https://sync.example.org/" "https://sync1.ankiweb.net/" t)
                     ;; a name with no registrable parent to share
                     ("https://example.com/" "https://example.com/x" t)
                     ("https://example.com/" "https://www.example.com/" nil)
                     ("https://example.com/" "https://other.com/" nil)
                     ("https://a.example.co.uk/" "https://b.example.co.uk/" t)
                     ("https://a.example.co.uk/" "https://other.co.uk/" nil)
                     ("https://example.co.uk/" "https://evil.co.uk/" nil)
                     ;; loopback, as the tests and Anki's own server run
                     ("http://127.0.0.1:8080/" "http://127.0.0.1:9/sync/meta" t)
                     ("http://127.0.0.1:8080/" "https://127.0.0.1:9/" t)
                     ("http://127.0.0.1:8080/" "http://127.0.0.2/" nil)
                     ("http://127.0.0.1:8080/" "http://localhost/" nil)
                     ("http://127.0.0.1:8080/" "http://sync1.ankiweb.net/" nil)
                     ("http://localhost:8080/" "http://localhost:9/" t)
                     ("http://[::1]:8080/" "http://[::1]:9/" t)
                     ;; an address has no siblings
                     ("https://10.1.2.3/" "https://99.1.2.3/" nil)
                     ("https://10.1.2.3/" "https://10.1.2.3:8443/" t)
                     ;; http is for loopback only
                     ("http://sync.example.org/" "http://sync.example.org/x" nil)
                     ("http://sync.example.org/" "https://sync.example.org/x" t)))
      (should (eq (and (emacs-anki-elisp-sync--redirect-allowed-p target endpoint) t)
                  allowed)))))

(ert-deftest emacs-anki-elisp-sync-test-redirect-targets-with-unusual-hosts ()
  "The host the policy judges is the host url.el connects to.
Each row is (ENDPOINT TARGET HOST ALLOWED): HOST is the host url.el opens the
connection to, which it reads from TARGET after `url-retrieve' has encoded it
(`url-encode-url') and parsed it, and is written out here from the URL's
syntax, not computed.  A percent-escape, a NUL, a user name, a backslash, a
fragment or a query must not make the host look like an AnkiWeb one while the
connection goes elsewhere, nor the other way round.  The first three rows are
what a review found judged on a host different from the one connected to:
`%23', `%40' and `%00' in a host, decoded by the parser."
  (let ((emacs-anki-elisp-sync-redirect-hosts nil))
    (pcase-dolist (`(,endpoint ,target ,host ,allowed)
                   '(("https://sync.ankiweb.net/"
                      "https://evil.test%23.ankiweb.net/" "evil.test" nil)
                     ("https://sync.ankiweb.net/"
                      "https://evil.test%40.ankiweb.net/" ".ankiweb.net" nil)
                     ("https://sync.ankiweb.net/"
                      "https://evil.test%00.ankiweb.net/" "evil.test\0.ankiweb.net" nil)
                     ("https://sync.ankiweb.net/"
                      "https://[sync2.ankiweb.net]/" "[sync2.ankiweb.net]" nil)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net./" "sync2.ankiweb.net." nil)
                     ("http://127.0.0.1:8080/"
                      "http://127.0.0.1.:9/" "127.0.0.1." nil)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net%2f@evil.test/" "evil.test" nil)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net%00.evil.test/"
                      "sync2.ankiweb.net\0.evil.test" nil)
                     ("https://sync.ankiweb.net/"
                      "https://sync2%2eankiweb.net/" "sync2%2eankiweb.net" nil)
                     ("https://sync.ankiweb.net/"
                      "https://[::1%25lo]/" "[::1%lo]" nil)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net:443@evil.test" "evil.test" nil)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net\\@evil.test" "evil.test" nil)
                     ("https://sync.ankiweb.net/"
                      "https://evil.test#@sync2.ankiweb.net" "evil.test" nil)
                     ("https://sync.ankiweb.net/"
                      "https://evil.test?@sync2.ankiweb.net/" "evil.test" nil)
                     ;; the same forms with an allowed host, where they are fine
                     ("https://sync.ankiweb.net/"
                      "https://evil.test@sync2.ankiweb.net/" "sync2.ankiweb.net" t)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net#@evil.test" "sync2.ankiweb.net" t)
                     ("https://sync.ankiweb.net/"
                      "https://sync2.ankiweb.net?@evil.test/" "sync2.ankiweb.net" t)
                     ;; loopback
                     ("http://127.0.0.1:8080/"
                      "http://evil.test@127.0.0.1:9/" "127.0.0.1" t)
                     ("http://127.0.0.1:8080/"
                      "http://127.0.0.1:9#@evil.test/" "127.0.0.1" t)
                     ("http://127.0.0.1:8080/"
                      "http://127.0.0.1:9?@evil.test/" "127.0.0.1" t)
                     ("http://127.0.0.1:8080/"
                      "http://127.0.0.1:9\\@evil.test/" "evil.test" nil)
                     ("http://127.0.0.1:8080/"
                      "http://127.0.0.1%2f@evil.test/" "evil.test" nil)
                     ("http://127.0.0.1:8080/"
                      "http://127.0.0.1%00.evil.test/" "127.0.0.1\0.evil.test" nil)
                     ("http://127.0.0.1:8080/"
                      "http://[::1%25lo]:9/" "[::1%lo]" nil)))
      (should (equal (url-host (url-generic-parse-url (url-encode-url target))) host))
      (should (eq (and (emacs-anki-elisp-sync--redirect-allowed-p target endpoint) t)
                  allowed)))))

(ert-deftest emacs-anki-elisp-sync-test-redirect-hosts-add-exact-hosts ()
  (let ((emacs-anki-elisp-sync-redirect-hosts '("Shard.Example.NET" "127.0.0.2")))
    (should (emacs-anki-elisp-sync--redirect-allowed-p
             "https://shard.example.net/" "https://sync.ankiweb.net/"))
    (should-not (emacs-anki-elisp-sync--redirect-allowed-p
                 "http://shard.example.net/" "https://sync.ankiweb.net/"))
    (should-not (emacs-anki-elisp-sync--redirect-allowed-p
                 "https://other.example.net/" "https://sync.ankiweb.net/"))
    (should-not (emacs-anki-elisp-sync--redirect-allowed-p
                 "https://x.shard.example.net/" "https://sync.ankiweb.net/"))
    (should (emacs-anki-elisp-sync--redirect-allowed-p
             "http://127.0.0.2/" "http://127.0.0.1:8080/"))))

(ert-deftest emacs-anki-elisp-sync-test-redirect-hosts-default-is-empty ()
  (should (null (default-value 'emacs-anki-elisp-sync-redirect-hosts))))

(ert-deftest emacs-anki-elisp-sync-test-plain-http-is-left-alone ()
  "A plain-HTTP endpoint is not given a TLS setting it cannot use.

Anki's own sync server runs over HTTP on a loopback address, which is how
this project tests; forcing a certificate check there would refuse a server
that has no certificate to check."
  (let (seen)
    (cl-letf (((symbol-function 'url-retrieve)
               (lambda (&rest _) (setq seen (list :bound gnutls-verify-error)) nil)))
      (emacs-anki-elisp-sync--url-transport "http://127.0.0.1:28451/sync/meta"
                                            (copy-sequence "body")))
    (should (equal seen '(:bound nil)))))

(ert-deftest emacs-anki-elisp-sync-test-the-certificate-is-checked-for-every-spelling-of-https ()
  "url.el reads the scheme without regard to case, so the check must.
Each row is (URL CHECKED): whether `gnutls-verify-error' is on while the
request to URL is made.  Only a scheme url.el reads as plain http leaves it
as the user set it."
  (pcase-dolist (`(,url ,checked)
                 '(("https://sync.example.org/sync/meta" t)
                   ("HTTPS://sync.example.org/sync/meta" t)
                   ("hTTpS://sync.example.org/sync/meta" t)
                   ("http://127.0.0.1:28451/sync/meta" nil)
                   ("HTTP://127.0.0.1:28451/sync/meta" nil)
                   ("Http://127.0.0.1:28451/sync/meta" nil)))
    (let (seen (gnutls-verify-error nil))
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (&rest _) (setq seen (list :bound gnutls-verify-error)) nil)))
        (emacs-anki-elisp-sync--url-transport url (copy-sequence "body")))
      (should (equal seen (list :bound checked))))))

(ert-deftest emacs-anki-elisp-sync-test-the-sentinel-guard-drops-only-what-follows-the-end-of-the-request ()
  "An error from url.el's sentinel is dropped once the request's buffer is gone,
which is when the deadline ended the request under the write that signalled it,
and is signalled as it was while the request lives: a failure nothing else
reports must not be hidden by the guard."
  (let* ((buffer (generate-new-buffer " *guarded-request*"))
         (process (make-pipe-process :name "guarded-request" :buffer buffer :noquery t))
         (events nil))
    (unwind-protect
        (progn
          (set-process-sentinel process
                                (lambda (_process event)
                                  (push event events)
                                  (error "Output file descriptor of 127.0.0.1 is closed")))
          (emacs-anki-elisp-sync--guard-sentinel buffer)
          (should-error (funcall (process-sentinel process) process "open\n")
                        :type 'error)
          (set-process-buffer process nil)
          (kill-buffer buffer)
          (should-not (funcall (process-sentinel process) process "finished\n"))
          (should (equal (nreverse events) '("open\n" "finished\n"))))
      (delete-process process))))

;;; Defects the review found

(ert-deftest emacs-anki-elisp-sync-test-gate-survives-host-spellings ()
  "A trailing dot does not get past the gate.

`sync.ankiweb.net.' is a fully qualified name for the same host and resolves
to the same addresses.  Comparing the spelling let one character disable the
gate entirely, which would have sent a real password to AnkiWeb over a
protocol nobody had shown it accepts."
  (dolist (endpoint '("https://sync.ankiweb.net/" "https://sync.ankiweb.net./"
                      "https://SYNC.ANKIWEB.NET./" "https://sync.ankiweb.net.:443/"
                      "https://user:pw@sync.ankiweb.net./"))
    (let ((emacs-anki-sync-endpoint endpoint)
          (emacs-anki-sync-ankiweb-verified nil))
      (should-error (emacs-anki-elisp-sync--assert-endpoint-usable)
                    :type 'emacs-anki-sync-failed))))

(ert-deftest emacs-anki-elisp-sync-test-meta-must-carry-its-stamps ()
  "A meta reply without the stamps the decision needs is refused.

Without `mod' the comparison was nil against nil for a machine holding no
collection, which came out as `no-changes' -- so the user with nothing was
told there was nothing to fetch."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _)
           (cons 200 (format "{\"usn\":0,\"ts\":%d,\"msg\":\"\",\"cont\":true}"
                             (truncate (float-time)))))))
    (let ((err (should-error (emacs-anki-elisp-sync-meta "K" "S")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "mod" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-download-keeps-the-previous-collection ()
  "The collection being replaced is kept, so a wrong decision is recoverable.

Every judgement ahead of this one can be wrong, and the operation has no
undo.  Anki keeps a backup before a full download; so does this."
  (let* ((bytes (emacs-anki-elisp-sync-test--schema-11-bytes))
         (dir (make-temp-file "emacs-anki-backup" t))
         (path (expand-file-name "collection.anki2" dir))
         (emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'binary))
            (write-region bytes nil path nil :silent))
          (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
          (let ((kept (directory-files dir nil "\\.pre-sync-")))
            (should kept)
            ;; And what was kept is a collection, not a fragment.
            (let ((db (sqlite-open (expand-file-name (car kept) dir))))
              (unwind-protect
                  (should (= (caar (sqlite-select db "select ver from col")) 11))
                (sqlite-close db)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-test-download-stays-on-one-filesystem ()
  "The temporary file is created beside the target even for a relative path.

`file-name-directory' answers nil for a bare filename, which put the download
in the system temporary directory.  The rename across filesystems is then a
copy, and a copy that fails partway has already destroyed what was there --
the exact failure the rename was chosen to avoid."
  (let* ((dir (make-temp-file "emacs-anki-rel" t))
         (default-directory (file-name-as-directory dir))
         (bytes (emacs-anki-elisp-sync-test--schema-11-bytes))
         (seen nil))
    (unwind-protect
        (cl-letf* ((real (symbol-function 'make-temp-file))
                   ((symbol-function 'make-temp-file)
                    (lambda (prefix &rest args)
                      (setq seen prefix)
                      (apply real prefix args)))
                   ((symbol-function 'emacs-anki-elisp-sync--transport)
                    (lambda (&rest _) (cons 200 bytes))))
          (let ((emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
            (emacs-anki-elisp-sync-download "KEY" "SKEY" "collection.anki2"))
          (should (file-name-absolute-p seen))
          (should (string-prefix-p (expand-file-name dir) (expand-file-name seen))))
      (delete-directory dir t))))

;;; What the mutation survivors were hiding

(ert-deftest emacs-anki-elisp-sync-test-failed-download-leaves-no-temporary ()
  "A refused download leaves nothing behind beside the collection.
Deleting the cleanup entirely left every test passing, so a failed sync could
have littered a user's collection directory with partial downloads."
  (let* ((dir (make-temp-file "emacs-anki-temp" t))
         (path (expand-file-name "collection.anki2" dir))
         ;; Valid SQLite, wrong schema: gets far enough to write the temporary
         ;; file, then fails.  A non-SQLite body fails before that and cannot
         ;; exercise the cleanup at all.
         (bytes (let ((p18 (make-temp-file "s18" nil ".anki2")))
                  (let ((db (sqlite-open p18)))
                    (sqlite-execute db "create table col (id integer primary key, \
mod integer, ver integer, ls integer)")
                    (sqlite-execute db "insert into col values (1,42,18,0)")
                    (sqlite-close db))
                  (prog1 (with-temp-buffer
                           (set-buffer-multibyte nil)
                           (let ((coding-system-for-read 'binary))
                             (insert-file-contents-literally p18))
                           (buffer-substring-no-properties (point-min) (point-max)))
                    (delete-file p18)))))
    (unwind-protect
        (let ((emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
          (should-error (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
                        :type 'emacs-anki-sync-failed)
          (should-not (directory-files dir nil "\\`download-")))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-test-clock-check-is-symmetric-and-bounded ()
  "The clock check catches a server behind as well as ahead, at the stated limit.

Only a server 4000 seconds ahead was tested, so removing `abs' passed, and so
did moving the limit from 300 to 3000 -- while the docstring and the message
to the user both promise five minutes."
  (cl-flet ((drift (seconds)
              (let ((emacs-anki-elisp-sync--transport
                     (lambda (&rest _)
                       (cons 200 (format "{\"mod\":1,\"scm\":1,\"usn\":0,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":true,\"media_usn\":0}"
                                         (+ (truncate (float-time)) seconds))))))
                (condition-case err
                    (progn (emacs-anki-elisp-sync-meta "K" "S") nil)
                  (emacs-anki-sync-failed (format "%s" err))))))
    ;; Behind, not only ahead.
    (should (string-match-p "clock" (drift -4000)))
    ;; Inside the limit, both directions.
    (should-not (drift 290))
    (should-not (drift -290))
    ;; Outside it, just.
    (should (string-match-p "clock" (drift 400)))))

(ert-deftest emacs-anki-elisp-sync-test-session-keys-differ ()
  "Session keys are the length and alphabet the server expects, and vary.

Nothing tested this, so a key of eight identical characters -- or an empty
one, which the server rejects outright -- would have shipped, and the user
would have seen the server's refusal with no hint that the cause was here."
  (let ((keys (cl-loop repeat 20 collect (emacs-anki-elisp-sync-session-key))))
    (dolist (key keys)
      (should (= (length key) 8))
      (should (string-match-p "\\`[a-zA-Z0-9]+\\'" key)))
    ;; Twenty draws from 62^8 landing on one value would be a broken generator.
    (should (> (length (delete-dups (copy-sequence keys))) 1))))

(ert-deftest emacs-anki-elisp-sync-test-valid-sqlite-that-is-not-a-collection ()
  "A well-formed SQLite file that is not a collection is refused by name.

The magic-byte check and the schema check both reject the obvious cases, so
weakening either left the suite green.  This case separates them: it passes
the magic bytes and has to be caught by reading the collection."
  (let* ((dir (make-temp-file "emacs-anki-sqlite" t))
         (path (expand-file-name "collection.anki2" dir))
         (other (make-temp-file "other" nil ".db"))
         (bytes (progn
                  (let ((db (sqlite-open other)))
                    (sqlite-execute db "create table unrelated (x integer)")
                    (sqlite-close db))
                  (with-temp-buffer
                    (set-buffer-multibyte nil)
                    (let ((coding-system-for-read 'binary))
                      (insert-file-contents-literally other))
                    (buffer-substring-no-properties (point-min) (point-max))))))
    (unwind-protect
        (let ((emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 bytes))))
          (should (string-prefix-p "SQLite format 3" bytes))
          (let ((err (should-error (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
                                   :type 'emacs-anki-sync-failed)))
            (should (string-match-p "not a readable collection" (format "%s" err))))
          (should-not (file-exists-p path)))
      (delete-file other)
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-test-magic-check-earns-its-place ()
  "A body that starts like SQLite but is not is refused before anything is written.

Both the magic bytes and the schema read reject an HTML error page, so
weakening either left the suite green.  This is the case only the magic check
sees: the prefix is close enough to pass a loose comparison, and the message
has to be the one about the reply not being a collection file -- naming the
size, which is what tells a user their proxy returned something short."
  (let* ((dir (make-temp-file "emacs-anki-magic" t))
         (path (expand-file-name "collection.anki2" dir))
         (body "SQLite format 2\0 not really")
         (emacs-anki-elisp-sync--transport (lambda (&rest _) (cons 200 body))))
    (unwind-protect
        (let ((err (should-error (emacs-anki-elisp-sync-download "KEY" "SKEY" path)
                                 :type 'emacs-anki-sync-failed)))
          (should (string-match-p "not a collection file" (format "%s" err)))
          (should (string-match-p (number-to-string (length body))
                                  (format "%s" err)))
          ;; Refused before a temporary file was written for it.
          (should-not (directory-files dir nil "\\`download-")))
      (delete-directory dir t))))

;;; The incremental steps

(defun emacs-anki-elisp-sync-test--recording (replies)
  "Return a transport answering from REPLIES and recording what it was sent.
REPLIES maps a method name to a reply body.  The recorder is the car of the
returned cons; the transport is the cdr."
  (let ((seen nil))
    (cons (lambda () (nreverse seen))
          (lambda (url body)
            (let ((method (file-name-nondirectory url)))
              (push (cons method (emacs-anki-elisp-sync-test--payload body)) seen)
              (cons 200 (or (cdr (assoc method replies)) "null")))))))

(defun emacs-anki-elisp-sync-test--payload (body)
  "Return the payload of BODY, decoding Sync v11 zstd or v10 multipart."
  (cond
   ((emacs-anki-elisp-sync--zstd-magic-p body)
    (emacs-anki-elisp-sync--zstd-decompress body))
   ((string-match "name=\"data\"[^\0]*?\r\n\r\n\\(\\(?:.\\|\n\\)*?\\)\r\n--" body)
    (match-string 1 body))
   (t body)))

(ert-deftest emacs-anki-elisp-sync-test-start-asks-from-the-right-point ()
  "`start\\=' names the update number to start from and who is newer.

Measured from a real client: {\"minUsn\":2,\"lnewer\":false,\"graves\":null}.
`lnewer\\=' decides whose configuration wins.  `graves\\=' stays null in both
directions -- deletions travel in the step after this one, and a client with
two of them pending still sent null here."
  (let* ((rec (emacs-anki-elisp-sync-test--recording
               '(("start" . "{\"cards\":[1],\"decks\":[2],\"notes\":[3]}"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (let ((graves (emacs-anki-elisp-sync-start "K" "S" 7)))
      (should (equal (alist-get 'cards graves) [1]))
      (should (equal (alist-get 'notes graves) [3])))
    (let ((wire (cdr (car (funcall (car rec))))))
      ;; Asserted on the bytes: `false' and `null' are what the server reads,
      ;; and a parse with different conventions would hide a wrong one.
      (should (string-match-p "\"minUsn\":7" wire))
      (should (string-match-p "\"lnewer\":false" wire))
      (should (string-match-p "\"graves\":null" wire)))))

(ert-deftest emacs-anki-elisp-sync-test-start-can-say-this-side-is-newer ()
  "`lnewer\\=' goes out true when this collection is the newer one.

It was hardcoded false while the backend could only download.  A client with
local changes sends true, and `applyChanges\\=' then carries its configuration
as well."
  (let* ((rec (emacs-anki-elisp-sync-test--recording '(("start" . "{}"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (emacs-anki-elisp-sync-start "K" "S" 7 t)
    (should (string-match-p "\"lnewer\":true" (cdr (car (funcall (car rec))))))))

(ert-deftest emacs-anki-elisp-sync-test-apply-graves-wraps-and-tolerates-null ()
  "`applyGraves\\=' wraps its payload and accepts the server's bare null reply."
  (let* ((rec (emacs-anki-elisp-sync-test--recording '(("applyGraves" . "null"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (emacs-anki-elisp-sync-send-graves "K" "S" '((cards . []) (decks . []) (notes . [])))
    (let ((sent (json-parse-string (cdr (car (funcall (car rec))))
                                   :object-type 'alist :null-object nil)))
      (should (assq 'chunk sent)))))

(ert-deftest emacs-anki-elisp-sync-test-apply-changes-offers-nothing-of-its-own ()
  "`applyChanges\\=' with nothing to offer sends empties and no `conf\\=' or `crt\\='.

Those two travel only from whichever side is newer."
  (let* ((rec (emacs-anki-elisp-sync-test--recording
               '(("applyChanges" . "{\"models\":[],\"decks\":[[],[]],\"tags\":[\"t\"]}"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (let ((reply (emacs-anki-elisp-sync-exchange-changes "K" "S")))
      (should (equal (alist-get 'tags reply) ["t"])))
    (let* ((sent (json-parse-string (cdr (car (funcall (car rec))))
                                    :object-type 'alist :null-object nil))
           (changes (alist-get 'changes sent)))
      (should changes)
      (should-not (assq 'conf changes))
      (should-not (assq 'crt changes)))))

(ert-deftest emacs-anki-elisp-sync-test-apply-changes-carries-what-it-is-given ()
  "`applyChanges\\=' sends the payload it was handed, `conf\\=' and `crt\\=' included."
  (let* ((rec (emacs-anki-elisp-sync-test--recording
               '(("applyChanges" . "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (emacs-anki-elisp-sync-exchange-changes
     "K" "S" '((models . []) (decks . [[] []]) (tags . ["korean"])
               (conf . ((fsrs . t))) (crt . 1789326000)))
    (let ((wire (cdr (car (funcall (car rec))))))
      (should (string-match-p "\"tags\":\\[\"korean\"\\]" wire))
      (should (string-match-p "\"crt\":1789326000" wire))
      (should (string-match-p "\"fsrs\":true" wire)))))

(ert-deftest emacs-anki-elisp-sync-test-apply-changes-carries-json-null ()
  "`applyChanges\\=' sends a JSON null that came out of the collection as null.

The collection's JSON is read with null as `:null' -- a note type made here
has `did' null, and every deck Anki writes has five nulls -- so serializing
the offer with nil as null signalled on the first of them, and a collection
holding a new note type could not be synced at all."
  (let* ((rec (emacs-anki-elisp-sync-test--recording
               '(("applyChanges" . "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (emacs-anki-elisp-sync-exchange-changes
     "K" "S" '((models . [((id . 5) (did . :null) (usn . 9))])
               (decks . [[((id . 2) (reviewLimit . :null))] []]) (tags . [])))
    (let ((wire (cdr (car (funcall (car rec))))))
      (should (string-search "\"did\":null" wire))
      (should (string-search "\"reviewLimit\":null" wire)))))

(ert-deftest emacs-anki-elisp-sync-test-apply-chunk-carries-rows ()
  "`applyChunk\\=' sends rows and `done\\=' in one object, as the capture shows.

A chunk that is not the last says done false, so the server keeps listening."
  (let* ((rec (emacs-anki-elisp-sync-test--recording
               '(("applyChunk" . "null") ("applyChunk" . "null"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (emacs-anki-elisp-sync-send-chunk
     "K" "S" '((done . :false) (cards . [[1 2 3]])))
    (emacs-anki-elisp-sync-send-chunk "K" "S" '((done . t)))
    (let ((sent (mapcar #'cdr (funcall (car rec)))))
      (should (string-match-p "\"done\":false" (nth 0 sent)))
      (should (string-match-p "\"cards\":\\[\\[1,2,3\\]\\]" (nth 0 sent)))
      (should (string-match-p "\"chunk\"" (nth 0 sent)))
      (should (string-match-p "\"done\":true" (nth 1 sent))))))

(ert-deftest emacs-anki-elisp-sync-test-chunk-request-is-padded ()
  "`chunk\\=' sends {\"_pad\":null}, which is what the real client sends.
Not `{}\\=': measured.  A shape the server does not expect is the kind of
difference that shows up as an unexplained 400 halfway through a sync."
  (let* ((rec (emacs-anki-elisp-sync-test--recording '(("chunk" . "{\"done\":true}"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (let ((chunk (emacs-anki-elisp-sync-chunk "K" "S")))
      (should (eq (alist-get 'done chunk) t))
      ;; Empty arrays are omitted by the server, so absent means none.
      (should-not (alist-get 'cards chunk)))
    (should (equal (cdr (car (funcall (car rec)))) "{\"_pad\":null}"))))

(ert-deftest emacs-anki-elisp-sync-test-finish-parses-a-bare-number ()
  "`finish\\=' answers with a JSON number, not an object."
  (let* ((rec (emacs-anki-elisp-sync-test--recording '(("finish" . "1789313154849"))))
         (emacs-anki-elisp-sync--transport (cdr rec)))
    (should (= (emacs-anki-elisp-sync-finish "K" "S") 1789313154849))
    (should (equal (cdr (car (funcall (car rec)))) "{\"_pad\":null}"))))

(ert-deftest emacs-anki-elisp-sync-test-sanity-check-reports-disagreement ()
  "A sanity check the server calls bad is a failure, carrying both counts.

The server compares its own row counts with the client\\='s.  When they differ
the collection here is not what the server thinks it is, and continuing would
write on top of that."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _)
           (cons 200 "{\"status\":\"bad\",\"c\":[[0,0,0],5,5,0,0,6,6,1],\"s\":[[0,0,0],4,4,0,0,6,6,1]}"))))
    (let ((err (should-error (emacs-anki-elisp-sync-sanity-check
                              "K" "S" '(5 5 0 0 6 6 1))
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "full download" (format "%s" err)))))
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _) (cons 200 "{\"status\":\"ok\",\"c\":null,\"s\":null}"))))
    (should (emacs-anki-elisp-sync-sanity-check "K" "S" '(5 5 0 0 6 6 1)))))

(ert-deftest emacs-anki-elisp-sync-test-media-goes-to-its-own-endpoints ()
  "Media steps are addressed under `msync/', not `sync/'.

A different endpoint family, measured: `<base>/msync/<method>'.  Sending a
media call to the collection endpoint reaches a handler that does not know
the shape and answers with something that parses."
  (let* ((seen nil)
         (emacs-anki-sync-endpoint "http://example.invalid/")
         (emacs-anki-elisp-sync--transport
          (lambda (url _body)
            (push url seen)
            (cons 200 "{\"data\":{\"usn\":4,\"sk\":\"K\"},\"err\":\"\"}"))))
    (emacs-anki-elisp-sync-media-begin "K" "S")
    (should (equal (car seen) "http://example.invalid/msync/begin"))))

(ert-deftest emacs-anki-elisp-sync-test-media-replies-are-unwrapped ()
  "Every media reply is wrapped, and the wrapper is taken off.

Measured: {\"data\": <what was asked for>, \"err\": \"\"}.  A caller handed
the wrapper would read the usn as nil and start again from zero on every
sync."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (emacs-anki-elisp-sync--transport
          (lambda (_url _body)
            (cons 200 "{\"data\":{\"usn\":7,\"sk\":\"K\"},\"err\":\"\"}"))))
    (should (= (emacs-anki-elisp-sync-media-begin "K" "S") 7))))

(ert-deftest emacs-anki-elisp-sync-test-a-media-error-is-the-servers-words ()
  "`err' carrying a message is raised as that message.

The server answers 200 and puts the refusal in the body, so a client checking
only the status code treats a refusal as a success."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (emacs-anki-elisp-sync--transport
          (lambda (_url _body)
            (cons 200 "{\"err\":\"media db locked\"}"))))
    (let ((err (should-error (emacs-anki-elisp-sync-media-begin "K" "S")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "media db locked" (format "%s" err))))))

(ert-deftest emacs-anki-elisp-sync-test-media-changes-come-as-triples ()
  "`mediaChanges' answers with name, update number and checksum.

A null checksum is a deletion, and it has to survive as something other than
a missing entry -- otherwise a deleted file reads as a file with no checksum
yet and gets downloaded."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (emacs-anki-elisp-sync--transport
          (lambda (_url _body)
            (cons 200 "{\"data\":[[\"a.png\",1,\"abc\"],[\"b.png\",2,null]],\"err\":\"\"}"))))
    (let ((changes (emacs-anki-elisp-sync-media-changes "K" "S" 0)))
      (should (equal (nth 0 changes) '("a.png" 1 "abc")))
      (should (equal (nth 1 changes) '("b.png" 2 nil))))))

(ert-deftest emacs-anki-elisp-sync-test-media-downloads-ask-in-batches ()
  "`downloadFiles' asks for at most twenty-five names at a time.

Anki's own limit.  A server handed more answers with an archive it will not
build, and the sync stops with nothing downloaded."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (asked nil)
         (emacs-anki-elisp-sync--transport
          (lambda (_url body)
            (push body asked)
            (cons 200 "PK\005\006"))))
    (emacs-anki-elisp-sync-media-download
     "K" "S" (mapcar (lambda (i) (format "f%d.png" i)) (number-sequence 1 3)))
    (let ((sent (car asked)))
      (should (string-match-p "f1\\.png" sent))
      (should (string-match-p "f3\\.png" sent)))
    (should (= emacs-anki-elisp-sync-media-batch 25))))

(ert-deftest emacs-anki-elisp-sync-test-a-media-archive-comes-back-as-bytes ()
  "`downloadFiles' answers with an archive, not with JSON.

The one media reply that is not wrapped, measured.  Parsing it as JSON would
fail on the first byte and report a protocol error for a perfectly good
archive."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (emacs-anki-elisp-sync--transport
          (lambda (_url _body) (cons 200 (unibyte-string 80 75 3 4 137)))))
    (let ((archive (emacs-anki-elisp-sync-media-download "K" "S" '("a.png"))))
      (should (equal (substring archive 0 2) "PK"))
      (should (= (aref archive 4) 137)))))

(ert-deftest emacs-anki-elisp-sync-test-media-sanity-answers-a-word ()
  "`mediaSanity' answers `OK' or names what it found instead."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (emacs-anki-elisp-sync--transport
          (lambda (_url _body) (cons 200 "{\"data\":\"OK\",\"err\":\"\"}"))))
    (should (equal (emacs-anki-elisp-sync-media-sanity "K" "S" 2) "OK"))))

(ert-deftest emacs-anki-elisp-sync-test-media-upload-carries-the-archive ()
  "`uploadChanges' sends the archive as its body and reads back two numbers.

Measured: {\"data\":[<files processed>, <server usn>],\"err\":\"\"}."
  (let* ((emacs-anki-sync-endpoint "http://example.invalid/")
         (sent nil)
         (emacs-anki-elisp-sync--transport
          (lambda (url body)
            (should (string-suffix-p "/msync/uploadChanges" url))
            (setq sent body)
            (cons 200 "{\"data\":[2,7],\"err\":\"\"}"))))
    (let ((answer (emacs-anki-elisp-sync-media-upload
                   "K" "S" (emacs-anki-elisp-zip-write '(("0" . "xy"))))))
      (should (= (car answer) 2))
      (should (= (cdr answer) 7)))
    ;; The archive really travelled: its own signature is in the body.
    (should (string-match-p "PK\003\004" sent))))

(provide 'emacs-anki-elisp-sync-test)
;;; emacs-anki-elisp-sync-test.el ends here
