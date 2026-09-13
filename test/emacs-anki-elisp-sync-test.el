;;; emacs-anki-elisp-sync-test.el --- Legacy sync protocol -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-13-legacy-sync-plan.md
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
           (lambda (_url body) (setq sent body) (cons 200 "{\"key\":\"HOSTKEY\"}"))))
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
        (should (string-match-p "verify-ankiweb-legacy-sync" (format "%s" err)))))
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
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (&rest _) (setq seen gnutls-verify-error) nil)))
      (emacs-anki-elisp-sync--url-transport "https://sync.ankiweb.net/sync/meta"
                                            (copy-sequence "body")))
    (should (eq seen t))))

(ert-deftest emacs-anki-elisp-sync-test-plain-http-is-left-alone ()
  "A plain-HTTP endpoint is not given a TLS setting it cannot use.

Anki's own sync server runs over HTTP on a loopback address, which is how
this project tests; forcing a certificate check there would refuse a server
that has no certificate to check."
  (let (seen)
    (cl-letf (((symbol-function 'url-retrieve-synchronously)
               (lambda (&rest _) (setq seen (list :bound gnutls-verify-error)) nil)))
      (emacs-anki-elisp-sync--url-transport "http://127.0.0.1:28451/sync/meta"
                                            (copy-sequence "body")))
    (should (equal seen '(:bound nil)))))

(provide 'emacs-anki-elisp-sync-test)
;;; emacs-anki-elisp-sync-test.el ends here
