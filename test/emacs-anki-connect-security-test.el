;;; emacs-anki-connect-security-test.el --- Who may reach the endpoint -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium (ConnectShim,
;;           the rules added 2026-09-15)
;;
;; Review reproduced a note written into the collection by a web page: a plain
;; `text/plain' POST from `Origin: https://evil.example' was answered 200 and
;; reached `note_create'.  Loopback is not a boundary against the browser,
;; because the browser runs on this machine too.
;;
;; AnkiConnect's own answer, read from plugin/web.py and plugin/util.py, is an
;; Origin allowlist defaulting to `http://localhost' -- which also admits
;; 127.0.0.1 and browser-extension origins -- a 403 for anything else, CORS
;; headers on what it admits, and an optional API key.  These tests are that
;; behaviour, so the clients that already work with AnkiConnect work here and
;; a web page does not.
;;
;; The client here writes raw HTTP, because the point is which headers arrive.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-connect)

(defconst emacs-anki-connect-security-test--deadline 5.0
  "Seconds to wait for the endpoint to answer or hang up.")

(defun emacs-anki-connect-security-test--raw (port request)
  "Send the raw bytes REQUEST to PORT; return (STATUS HEADERS BODY) or nil.

STATUS is the numeric status, HEADERS the header block downcased, and BODY
the text after it.  Nil means the endpoint closed without replying."
  (let* ((reply "")
         (closed nil)
         (proc (make-network-process
                :name "emacs-anki-connect-security-client"
                :host "127.0.0.1" :service port :family 'ipv4
                :coding 'binary :noquery t
                :filter (lambda (_p chunk) (setq reply (concat reply chunk)))
                :sentinel (lambda (_p _e) (setq closed t))))
         (deadline (+ (float-time) emacs-anki-connect-security-test--deadline)))
    (unwind-protect
        (progn
          (process-send-string proc request)
          (while (and (not closed) (< (float-time) deadline))
            (accept-process-output proc 0.05))
          (when (string-match "\\`HTTP/1\\.1 \\([0-9]+\\)" reply)
            (let* ((status (string-to-number (match-string 1 reply)))
                   (split (string-match "\r\n\r\n" reply)))
              (list status
                    (downcase (substring reply 0 (or split (length reply))))
                    (if split (substring reply (+ split 4)) "")))))
      (when (process-live-p proc) (delete-process proc)))))

(defun emacs-anki-connect-security-test--post (port document &rest headers)
  "POST DOCUMENT to PORT with extra HEADERS, each a \"Name: value\" string."
  (let ((body (encode-coding-string document 'utf-8 t)))
    (emacs-anki-connect-security-test--raw
     port
     (concat "POST / HTTP/1.1\r\n"
             (format "Host: 127.0.0.1:%d\r\n" port)
             (mapconcat (lambda (h) (concat h "\r\n")) headers "")
             (format "Content-Length: %d\r\n" (length body))
             "\r\n" body))))

(defmacro emacs-anki-connect-security-test--with-shim (writes &rest body)
  "Run BODY with the endpoint up, `port' bound, and WRITES collecting RPCs.

Every backend call is recorded rather than served, so a test can assert that
a refused request never reached the collection -- which is the claim, and a
refusal that still wrote would otherwise pass."
  (declare (indent 1) (debug t))
  `(let ((,writes nil)
         (emacs-anki-connect-port t))
     (cl-letf (((symbol-function 'emacs-anki-backend-supports-p) (lambda (&rest _) t))
               ((symbol-function 'emacs-anki--rpc)
                (lambda (api &optional args &rest _)
                  (push (cons api args) ,writes)
                  (pcase api
                    ("deck_tree_flat" '(((fullname . "Default"))))
                    ("note_create" '((noteId . 42) (deckId . 1)))
                    ("notes_can_add" (list '((canAdd . t) (error . nil))))
                    (_ nil)))))
       (unwind-protect
           (progn
             (emacs-anki-connect-start)
             (let ((port (cdr (emacs-anki-connect-address))))
               ,@body))
         (emacs-anki-connect-stop)))))

(defconst emacs-anki-connect-security-test--add-note
  (concat "{\"action\":\"addNote\",\"version\":6,\"params\":{\"note\":"
          "{\"deckName\":\"PWNED\",\"modelName\":\"Basic\","
          "\"fields\":{\"Front\":\"x\",\"Back\":\"y\"}}}}")
  "The request review used to write a note from a web page.")

;;; refuses-a-foreign-origin

(ert-deftest emacs-anki-connect-security-test-refuses-a-foreign-origin ()
  "A page's POST is refused with 403 and never reaches the backend.

The exact request review reproduced: text/plain, so no preflight, from a
foreign origin."
  (emacs-anki-connect-security-test--with-shim writes
    (let ((reply (emacs-anki-connect-security-test--post
                  port emacs-anki-connect-security-test--add-note
                  "Origin: https://evil.example"
                  "Content-Type: text/plain")))
      (should (equal (nth 0 reply) 403))
      (should-not (assoc "note_create" writes)))))

(ert-deftest emacs-anki-connect-security-test-refuses-a-foreign-origin-for-store-media-file ()
  "The Yomitan write action with the largest body is gated the same way.

`storeMediaFile' carries the biggest payload any action here sends (a
base64-encoded file), so it is the one most worth confirming explicitly
rather than trusting that every new action shares the gate by
construction alone."
  (emacs-anki-connect-security-test--with-shim writes
    (let ((reply (emacs-anki-connect-security-test--post
                  port (concat "{\"action\":\"storeMediaFile\",\"version\":6,"
                               "\"params\":{\"filename\":\"pwned.png\","
                               "\"data\":\"aGVsbG8=\"}}")
                  "Origin: https://evil.example")))
      (should (equal (nth 0 reply) 403))
      (should-not (assoc "media_write_file" writes)))))

(ert-deftest emacs-anki-connect-security-test-refuses-a-foreign-origin-reading ()
  "A foreign origin cannot read either -- deck names are the collection's."
  (emacs-anki-connect-security-test--with-shim writes
    (let ((reply (emacs-anki-connect-security-test--post
                  port "{\"action\":\"deckNames\",\"version\":6}"
                  "Origin: https://evil.example")))
      (should (equal (nth 0 reply) 403))
      (should-not (string-search "Default" (nth 2 reply)))
      (should-not writes))))

;;; admits-native-clients-and-extensions

(ert-deftest emacs-anki-connect-security-test-admits-a-request-with-no-origin ()
  "A local script sends no Origin, and is served as AnkiConnect serves it."
  (emacs-anki-connect-security-test--with-shim writes
    (let ((reply (emacs-anki-connect-security-test--post
                  port "{\"action\":\"deckNames\",\"version\":6}")))
      (should (equal (nth 0 reply) 200))
      (should (string-search "Default" (nth 2 reply))))))

(ert-deftest emacs-anki-connect-security-test-admits-a-browser-extension ()
  "A dictionary extension's origin is admitted while localhost is allowed.

Yomitan runs as `chrome-extension://...' or `moz-extension://...', and
AnkiConnect admits those under its default allowlist.  Refusing them would
refuse the client this endpoint exists for."
  (emacs-anki-connect-security-test--with-shim writes
    (dolist (origin '("chrome-extension://abcdefghijklmnop"
                      "moz-extension://1234-5678"
                      "safari-web-extension://XYZ"
                      "http://localhost"
                      "http://127.0.0.1:3000"))
      (let ((reply (emacs-anki-connect-security-test--post
                    port "{\"action\":\"deckNames\",\"version\":6}"
                    (concat "Origin: " origin))))
        (should (equal (list origin (nth 0 reply)) (list origin 200)))))))

(ert-deftest emacs-anki-connect-security-test-an-emptied-allowlist-admits-no-origin ()
  "With the allowlist empty, even an extension is refused; only no-Origin is served."
  (let ((emacs-anki-connect-cors-origins nil))
    (emacs-anki-connect-security-test--with-shim writes
      (should (equal (nth 0 (emacs-anki-connect-security-test--post
                             port "{\"action\":\"deckNames\",\"version\":6}"
                             "Origin: chrome-extension://abc"))
                     403))
      (should (equal (nth 0 (emacs-anki-connect-security-test--post
                             port "{\"action\":\"deckNames\",\"version\":6}"))
                     200)))))

;;; lets-allowed-callers-read-replies

(ert-deftest emacs-anki-connect-security-test-names-the-allowed-origin ()
  "An allowed origin's reply names it in Access-Control-Allow-Origin.

Without the header a browser-based caller is served and cannot read the
answer -- which is what the endpoint did before, extensions included."
  (emacs-anki-connect-security-test--with-shim writes
    (let ((reply (emacs-anki-connect-security-test--post
                  port "{\"action\":\"deckNames\",\"version\":6}"
                  "Origin: chrome-extension://abc")))
      (should (string-search "access-control-allow-origin: chrome-extension://abc"
                             (nth 1 reply))))))

(ert-deftest emacs-anki-connect-security-test-answers-a-preflight ()
  "A preflight from an allowed origin is answered; from a foreign one, refused."
  (emacs-anki-connect-security-test--with-shim writes
    (let ((ok (emacs-anki-connect-security-test--raw
               port (concat "OPTIONS / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                            "Origin: chrome-extension://abc\r\n"
                            "Access-Control-Request-Method: POST\r\n\r\n")))
          (bad (emacs-anki-connect-security-test--raw
                port (concat "OPTIONS / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                             "Origin: https://evil.example\r\n"
                             "Access-Control-Request-Method: POST\r\n\r\n"))))
      (should (equal (nth 0 ok) 200))
      (should (string-search "access-control-allow-origin: chrome-extension://abc"
                             (nth 1 ok)))
      (should (equal (nth 0 bad) 403))
      (should-not writes))))

;;; requires-the-key-once-one-is-set

(ert-deftest emacs-anki-connect-security-test-requires-the-key-once-one-is-set ()
  "With a key configured, a request without it or with another is refused."
  (let ((emacs-anki-connect-api-key "s3cret"))
    (emacs-anki-connect-security-test--with-shim writes
      (dolist (document '("{\"action\":\"deckNames\",\"version\":6}"
                          "{\"action\":\"deckNames\",\"version\":6,\"key\":\"wrong\"}"))
        (let ((reply (emacs-anki-connect-security-test--post port document)))
          (should (string-search "api key" (downcase (nth 2 reply))))
          (should-not (string-search "Default" (nth 2 reply)))))
      (should-not writes)
      (let ((reply (emacs-anki-connect-security-test--post
                    port "{\"action\":\"deckNames\",\"version\":6,\"key\":\"s3cret\"}")))
        (should (equal (nth 0 reply) 200))
        (should (string-search "Default" (nth 2 reply)))))))

(ert-deftest emacs-anki-connect-security-test-multi-checks-each-sub-actions-own-key ()
  "A `multi' sub-action's own `key' is checked, not the outer request's.

MINOR-6: a mutation making every sub-action answer as if no key were
configured, regardless of what it actually named, survived every other
test here -- `multi's own docstring already claims each sub-action's
`key' (not the outer request's) is what its own key check consults,
but nothing exercised a sub-action naming the wrong one.  With a key
configured, the outer `multi' request itself must still carry it (the
outer request is checked once, before `multi' ever runs -- see
`emacs-anki-connect--answer'), but a sub-action naming none, or the
wrong one, must be refused for that slot alone, not silently admitted."
  (let ((emacs-anki-connect-api-key "s3cret"))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--post
                    port (concat "{\"action\":\"multi\",\"version\":6,\"key\":\"s3cret\","
                                 "\"params\":{\"actions\":["
                                 "{\"action\":\"deckNames\",\"version\":6},"
                                 "{\"action\":\"deckNames\",\"version\":6,\"key\":\"s3cret\"}"
                                 "]}}"))))
        (should (equal (nth 0 reply) 200))
        (let* ((body (json-parse-string (nth 2 reply) :array-type 'array
                                        :object-type 'alist :null-object nil
                                        :false-object nil))
               (result (alist-get 'result body))
               (first (aref result 0))
               (second (aref result 1)))
          ;; The first sub-action named no key: refused, its own error --
          ;; each sub-reply is itself enveloped, since it named version 6.
          (should (null (alist-get 'result first)))
          (should (string-search "api key" (downcase (alist-get 'error first))))
          ;; The second named the real key: served.
          (should (equal (alist-get 'result second) ["Default"]))
          (should (null (alist-get 'error second))))
        (should (equal (length (seq-filter (lambda (w) (equal (car w) "deck_tree_flat"))
                                           writes))
                       1))))))

;;; an-empty-key-counts-as-none

(ert-deftest emacs-anki-connect-security-test-an-empty-key-does-not-require-itself ()
  "An empty string key is the same as no key: a request need not carry one.

A caller handing `\"key\":\"\"' would otherwise satisfy an `equal' check
against an empty-string key, which is a key requirement in name only."
  (let ((emacs-anki-connect-api-key ""))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--post
                    port "{\"action\":\"deckNames\",\"version\":6}")))
        (should (equal (nth 0 reply) 200))
        (should (string-search "Default" (nth 2 reply)))))))

(ert-deftest emacs-anki-connect-security-test-an-empty-key-does-not-unlock-publishing ()
  "An empty string key does not satisfy the non-loopback requirement either."
  (let ((emacs-anki-connect-host "0.0.0.0")
        (emacs-anki-connect-api-key "")
        (emacs-anki-connect-port t))
    (unwind-protect
        (progn
          (should-error (emacs-anki-connect-start) :type 'user-error)
          (should-not (emacs-anki-connect-running-p)))
      (emacs-anki-connect-stop))))

;;; refuses-a-key-when-none-is-configured

(ert-deftest emacs-anki-connect-security-test-refuses-a-provided-key-when-none-is-configured ()
  "No key configured refuses a request that provides a real one.

AnkiConnect's own check (plugin/__init__.py `handler') is
`key != util.setting(\\='apiKey\\=')', and unset defaults to Python
`None': a request naming no `key' decodes to `None' too, so that
compares equal and is let through -- but a request that names an actual,
non-empty `key' does not, and is refused, even with no key configured
here.  An empty-string `key' is left admitted, matching this file's own
`an-empty-key-counts-as-none' rule, rather than the accidental-looking
Python quirk of `\"\" != None' also being true."
  (let ((emacs-anki-connect-api-key nil))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--post
                    port "{\"action\":\"deckNames\",\"version\":6,\"key\":\"anything\"}")))
        (should (string-search "api key" (downcase (nth 2 reply))))
        (should-not (string-search "Default" (nth 2 reply))))
      (should-not writes))))

(ert-deftest emacs-anki-connect-security-test-admits-no-key-or-an-empty-one-when-none-is-configured ()
  "No key configured still admits a request naming no `key' or an empty one."
  (let ((emacs-anki-connect-api-key nil))
    (emacs-anki-connect-security-test--with-shim writes
      (dolist (document '("{\"action\":\"deckNames\",\"version\":6}"
                          "{\"action\":\"deckNames\",\"version\":6,\"key\":\"\"}"
                          "{\"action\":\"deckNames\",\"version\":6,\"key\":null}"))
        (let ((reply (emacs-anki-connect-security-test--post port document)))
          (should (equal (nth 0 reply) 200))
          (should (string-search "Default" (nth 2 reply))))))))

;;; compares-the-api-key-in-constant-time

(ert-deftest emacs-anki-connect-security-test-constant-time-compare-matches-equal-strings ()
  (should (emacs-anki-connect--constant-time-string-equal-p "s3cret" "s3cret"))
  (should (emacs-anki-connect--constant-time-string-equal-p "" "")))

(ert-deftest emacs-anki-connect-security-test-constant-time-compare-rejects-different-content ()
  (should-not (emacs-anki-connect--constant-time-string-equal-p "s3cret" "s3creu"))
  (should-not (emacs-anki-connect--constant-time-string-equal-p "s3cret" "S3cret")))

(ert-deftest emacs-anki-connect-security-test-constant-time-compare-rejects-different-length ()
  (should-not (emacs-anki-connect--constant-time-string-equal-p "s3cret" "s3cre"))
  (should-not (emacs-anki-connect--constant-time-string-equal-p "s3cret" "s3cretx"))
  (should-not (emacs-anki-connect--constant-time-string-equal-p "" "x")))

(ert-deftest emacs-anki-connect-security-test-constant-time-compare-length-term-alone-catches-a-common-prefix ()
  "The length XOR itself, not just the byte loop, must reject a mismatch.

MINOR-6: a mutation dropping `(logxor alen blen)' -- starting `diff' at
a plain `0' instead -- survived every other test here.  A shorter
string that is an exact prefix of the longer one, differing only past
its own length, is the one case where the byte loop alone cannot tell
them apart: for every index past the shorter string's end, this
function reads 0 for its side, and 0 also happens to be what
`aref'-ing a NUL byte at that same index on the longer side would
read, if that byte is exactly one embedded NUL -- 0 XOR 0 leaves `diff'
untouched, so only the length term rejects it."
  (should-not (emacs-anki-connect--constant-time-string-equal-p
              "secret" (concat "secret" "\0"))))

;;; limits-concurrent-connections

(ert-deftest emacs-anki-connect-security-test-refuses-past-the-connection-limit ()
  "A connection past the configured limit is refused with 503 and closed.

AnkiConnect itself does not bound this, but an editor that keeps accepting
while sockets pile up eventually runs out of descriptors for its own work."
  (let ((emacs-anki-connect-max-connections 2))
    (emacs-anki-connect-security-test--with-shim writes
      (let (procs)
        (unwind-protect
            (progn
              (dotimes (_ 2)
                (push (make-network-process
                       :name "emacs-anki-connect-cap-client"
                       :host "127.0.0.1" :service port :family 'ipv4
                       :coding 'binary :noquery t)
                      procs)
                ;; Give the :log callback a beat to register each connection
                ;; before the next one is opened, so the count it sees is
                ;; deterministic.
                (accept-process-output nil 0.1))
              (let ((reply (emacs-anki-connect-security-test--post
                            port "{\"action\":\"deckNames\",\"version\":6}")))
                (should (equal (nth 0 reply) 503))
                (should-not writes))
              ;; And the slots come back once those connections go: a count
              ;; that never forgets a closed connection refuses everyone.
              (mapc #'delete-process procs)
              (setq procs nil)
              (let ((deadline (+ (float-time) 2.0)))
                (while (and emacs-anki-connect--connections (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (should (equal (nth 0 (emacs-anki-connect-security-test--post
                                     port "{\"action\":\"version\",\"version\":6}"))
                             200)))
          (mapc (lambda (p) (when (process-live-p p) (delete-process p)))
                procs))))))

;;; pins-the-size-limit-boundary

(ert-deftest emacs-anki-connect-security-test-admits-a-request-exactly-at-the-limit ()
  "A request whose total size equals the limit exactly is served, not refused.

The oversized-declaration and never-ending-header tests both use requests
many times past the limit, which a limit off by a wide margin would still
catch; this pins the exact boundary those cannot."
  (let* ((body (encode-coding-string "{\"action\":\"deckNames\",\"version\":6}"
                                     'utf-8 t))
         (head (concat "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                       (format "Content-Length: %d\r\n" (length body))
                       "\r\n"))
         (emacs-anki-connect-max-request-bytes (+ (length head) (length body))))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--raw port (concat head body))))
        (should (equal (nth 0 reply) 200))
        (should (string-search "Default" (nth 2 reply)))))))

(ert-deftest emacs-anki-connect-security-test-refuses-a-request-one-byte-past-the-limit ()
  "A request one byte larger than the exact limit is refused outright."
  (let* ((body (encode-coding-string "{\"action\":\"deckNames\",\"version\":6}"
                                     'utf-8 t))
         (head (concat "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                       (format "Content-Length: %d\r\n" (length body))
                       "\r\n"))
         (emacs-anki-connect-max-request-bytes
          (1- (+ (length head) (length body)))))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--raw port (concat head body))))
        (should (equal (nth 0 reply) 413))
        (should-not writes)))))

;;; refuses-to-publish-without-a-key

(ert-deftest emacs-anki-connect-security-test-refuses-to-publish-without-a-key ()
  "Listening beyond loopback is refused while no API key is configured.

Review started the endpoint on 0.0.0.0 and it bound without a question."
  (let ((emacs-anki-connect-host "0.0.0.0")
        (emacs-anki-connect-api-key nil)
        (emacs-anki-connect-port t))
    (unwind-protect
        (progn
          (should-error (emacs-anki-connect-start) :type 'user-error)
          (should-not (emacs-anki-connect-running-p)))
      (emacs-anki-connect-stop))))

(ert-deftest emacs-anki-connect-security-test-loopback-needs-no-key ()
  "Any 127.x address counts as loopback and starts without a key."
  (let ((emacs-anki-connect-host "127.0.0.1")
        (emacs-anki-connect-api-key nil)
        (emacs-anki-connect-port t))
    (unwind-protect
        (should (processp (emacs-anki-connect-start)))
      (emacs-anki-connect-stop))))

;;; refuses-a-request-it-cannot-bound

(ert-deftest emacs-anki-connect-security-test-refuses-an-oversized-declaration ()
  "A Content-Length past the limit is refused at once, not waited for."
  (let ((emacs-anki-connect-max-request-bytes 1024))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--raw
                    port (concat "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                                 "Content-Length: 100000000\r\n\r\n{"))))
        (should (equal (nth 0 reply) 413))
        (should-not writes)))))

(ert-deftest emacs-anki-connect-security-test-refuses-headers-that-never-end ()
  "Bytes with no end of headers are refused once they pass the header-only
byte limit -- `emacs-anki-connect-max-header-bytes', not the far larger
`emacs-anki-connect-max-request-bytes' meant for a whole request including
its body (MINOR-3, round 3 review; reviewer's own slowloris.py and
memrecv.py held several such connections open with tens of MiB of pending
header bytes each, well under the old 32 MiB request-wide limit, and
watched the editor's memory climb).  431 -- \"Request Header Fields Too
Large\" (RFC 6585), the status HTTP itself defines for exactly this case --
rather than 413, which is for a body too large, not headers that never
became one."
  (let ((emacs-anki-connect-max-header-bytes 1024)
        (emacs-anki-connect-max-request-bytes (* 32 1024 1024)))
    (emacs-anki-connect-security-test--with-shim writes
      (let ((reply (emacs-anki-connect-security-test--raw
                    port (make-string 4096 ?a))))
        (should (equal (nth 0 reply) 431))
        (should-not writes)))))

(ert-deftest emacs-anki-connect-security-test-closes-a-connection-that-goes-quiet ()
  "A connection that sends part of a request and stops is closed after a while.

Review held fifty such connections open with nothing to end them.  AnkiConnect
times its clients out after ten seconds."
  (let ((emacs-anki-connect-idle-seconds 0.3))
    (emacs-anki-connect-security-test--with-shim writes
      (let* ((closed nil)
             (proc (make-network-process
                    :name "emacs-anki-connect-quiet-client"
                    :host "127.0.0.1" :service port :family 'ipv4
                    :coding 'binary :noquery t
                    :sentinel (lambda (_p _e) (setq closed t))))
             (deadline (+ (float-time) 3.0)))
        (unwind-protect
            (progn
              (process-send-string proc "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n")
              (while (and (not closed) (< (float-time) deadline))
                (accept-process-output nil 0.05))
              (should closed)
              (should-not emacs-anki-connect--connections))
          (when (process-live-p proc) (delete-process proc)))))))

;;; reports-every-write

;;; the-receive-loop-does-not-do-quadratic-work-and-the-idle-timer-extends

(ert-deftest emacs-anki-connect-security-test-parses-headers-only-once-across-many-chunks ()
  "Headers are parsed once, however many chunks the request arrives in.

MAJOR-1: the old receive loop re-ran `string-match' for the header
terminator, and re-derived Content-Length/Origin/method from scratch,
on every single chunk -- O(n) work on the whole buffer so far, on every
one of O(n) chunks. This pins the fix structurally: however many chunks
a request is split into, `emacs-anki-connect--content-length' -- called
exactly once per request by the header-parsing path -- runs exactly
once, not once per chunk."
  (let ((calls 0))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) '(((fullname . "Default")))))
              ((symbol-function 'emacs-anki-connect--content-length)
               (let ((orig (symbol-function 'emacs-anki-connect--content-length)))
                 (lambda (&rest args)
                   (setq calls (1+ calls))
                   (apply orig args)))))
      (emacs-anki-connect-security-test--with-shim writes
        (let* ((body "{\"action\":\"deckNames\",\"version\":6}")
               (document (concat "POST / HTTP/1.1\r\n"
                                 (format "Host: 127.0.0.1:%d\r\n" port)
                                 (format "Content-Length: %d\r\n" (length body))
                                 "\r\n" body))
               (reply "") (closed nil)
               (proc (make-network-process
                      :name "emacs-anki-connect-chunked-client"
                      :host "127.0.0.1" :service port :family 'ipv4
                      :coding 'binary :noquery t
                      :filter (lambda (_p chunk) (setq reply (concat reply chunk)))
                      :sentinel (lambda (_p _e) (setq closed t))))
               (deadline (+ (float-time) 5.0)))
          (unwind-protect
              (progn
                ;; One byte per `process-send-string', each pumped through
                ;; before the next: as many chunks as the request has
                ;; bytes, split right across the header/body boundary too.
                (dotimes (i (length document))
                  (process-send-string proc (substring document i (1+ i)))
                  (accept-process-output nil 0.001))
                (while (and (not closed) (< (float-time) deadline))
                  (accept-process-output proc 0.05))
                (should (string-search "200" reply))
                (should (= calls 1)))
            (when (process-live-p proc) (delete-process proc))))))))

(ert-deftest emacs-anki-connect-security-test-answers-an-8mib-body-delivered-slower-than-the-idle-window ()
  "A large body paced slower than the idle window still gets answered.

MAJOR-1: the idle timer used to start once, at connection accept, and
never move -- so a transfer taking longer than
`emacs-anki-connect-idle-seconds' in total was killed partway through
regardless of whether bytes kept arriving.  8 MiB, in 512 KiB pieces
paced past a short idle window, reproduces review's exact finding
(storeMediaFile resetting instead of answering); each piece resets the
idle timer here, so the connection survives."
  (let ((emacs-anki-connect-idle-seconds 1.0))
    (emacs-anki-connect-security-test--with-shim writes
      ;; `--with-shim' already stubs `emacs-anki-backend-supports-p' and
      ;; `emacs-anki--rpc' for the actions the other tests in this file
      ;; need; nested here (innermost wins), this extends `emacs-anki--rpc'
      ;; with `media_write_file' for `storeMediaFile', which none of them
      ;; use.
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api &rest _)
                   (pcase api
                     ("notes_can_add" (list '((canAdd . t) (error . nil))))
                     ("media_write_file" '((filename . "shot.png")))
                     (_ (error "Unexpected API %s" api))))))
        (let* ((payload (make-string (* 8 1024 1024) ?a))
               (body (concat "{\"action\":\"storeMediaFile\",\"version\":6,"
                             "\"params\":{\"filename\":\"shot.png\",\"data\":\""
                             payload "\"}}"))
               (document (concat "POST / HTTP/1.1\r\n"
                                 (format "Host: 127.0.0.1:%d\r\n" port)
                                 (format "Content-Length: %d\r\n" (length body))
                                 "\r\n" body))
               (total (length document))
               (chunk-size (* 512 1024))
               (reply "") (closed nil)
               (proc (make-network-process
                      :name "emacs-anki-connect-slow-client"
                      :host "127.0.0.1" :service port :family 'ipv4
                      :coding 'binary :noquery t
                      :filter (lambda (_p chunk) (setq reply (concat reply chunk)))
                      :sentinel (lambda (_p _e) (setq closed t))))
               (deadline (+ (float-time) 30.0))
               (started (float-time)))
          (unwind-protect
              (progn
                (let ((offset 0))
                  (while (< offset total)
                    (let ((end (min total (+ offset chunk-size))))
                      (process-send-string proc (substring document offset end))
                      (setq offset end))
                    ;; Paced past `emacs-anki-connect-idle-seconds' in total
                    ;; (16 pieces x >=0.15s real elapsed > 1.0s), so only a
                    ;; timer that extends on each piece's arrival keeps this
                    ;; alive.  `accept-process-output' alone does not
                    ;; guarantee it waits its full SECONDS argument -- it
                    ;; returns as soon as any process event is handled, not
                    ;; only this one's -- so the wait is re-run until that
                    ;; much real time has actually passed.
                    (let ((until (+ (float-time) 0.15)))
                      (while (< (float-time) until)
                        (accept-process-output nil 0.02)))))
                (while (and (not closed)
                            (not (string-match "\r\n\r\n" reply))
                            (< (float-time) deadline))
                  (accept-process-output proc 0.05))
                (should (string-search "200" reply))
                (should (string-search "shot.png" reply))
                (message "MAJOR-1: 8 MiB delivered+answered in %.2fs"
                         (- (float-time) started)))
            (when (process-live-p proc) (delete-process proc))))))))

(ert-deftest emacs-anki-connect-security-test-closes-past-the-absolute-header-time-cap-despite-progress ()
  "Continuous small progress does not exempt a connection from the absolute
header-phase cap.

MAJOR-1's fix extends the idle timer on every byte, which by itself would
let a connection that never quite goes idle stay open forever; this
connection never finishes its headers at all, so it is
`emacs-anki-connect-max-header-seconds' -- not the far longer
`emacs-anki-connect-max-request-seconds', meant for a body already
underway -- that must bound it regardless (MINOR-2, round 3 review)."
  (let ((emacs-anki-connect-idle-seconds 5.0)
        (emacs-anki-connect-max-header-seconds 0.6)
        (emacs-anki-connect-max-request-seconds 30.0))
    (emacs-anki-connect-security-test--with-shim writes
      (let* ((closed nil)
             (proc (make-network-process
                    :name "emacs-anki-connect-trickle-client"
                    :host "127.0.0.1" :service port :family 'ipv4
                    :coding 'binary :noquery t
                    :sentinel (lambda (_p _e) (setq closed t))))
             (deadline (+ (float-time) 5.0))
             (started (float-time)))
        (unwind-protect
            (progn
              (process-send-string proc "POST / HTTP/1.1\r\n")
              ;; Never idle for as long as `emacs-anki-connect-idle-seconds'
              ;; (5s): one byte every 0.1s, well inside that window, for
              ;; longer than `emacs-anki-connect-max-header-seconds' (0.6s)
              ;; -- and the headers this never finishes, so the far longer
              ;; `emacs-anki-connect-max-request-seconds' (30s) must not be
              ;; what ends up bounding it.
              (while (and (not closed) (< (float-time) deadline))
                (process-send-string proc "x")
                (accept-process-output nil 0.1))
              (should closed)
              (should (> (- (float-time) started) 0.5))
              (should (< (- (float-time) started) 3.0)))
          (when (process-live-p proc) (delete-process proc)))))))

(ert-deftest emacs-anki-connect-security-test-closes-past-the-absolute-body-time-cap-despite-progress ()
  "Continuous small progress on an already-headered request does not exempt a
connection from the absolute body-phase cap either.

The header-phase cap above does not apply once headers are complete --
`emacs-anki-connect-max-request-seconds' still must, the same MAJOR-1
property this pins for the body phase specifically now that the two caps
differ (MINOR-2, round 3 review)."
  (let ((emacs-anki-connect-idle-seconds 5.0)
        (emacs-anki-connect-max-header-seconds 30.0)
        (emacs-anki-connect-max-request-seconds 0.6))
    (emacs-anki-connect-security-test--with-shim writes
      (let* ((closed nil)
             (proc (make-network-process
                    :name "emacs-anki-connect-body-trickle-client"
                    :host "127.0.0.1" :service port :family 'ipv4
                    :coding 'binary :noquery t
                    :sentinel (lambda (_p _e) (setq closed t))))
             (deadline (+ (float-time) 5.0))
             (started (float-time)))
        (unwind-protect
            (progn
              ;; Headers complete at once (so the header-phase cap above,
              ;; 30s, cannot be what closes this), declaring a body far
              ;; larger than what is ever actually sent.
              (process-send-string
               proc "POST / HTTP/1.1\r\nContent-Length: 100000\r\n\r\n")
              (while (and (not closed) (< (float-time) deadline))
                (process-send-string proc "x")
                (accept-process-output nil 0.1))
              (should closed)
              (should (> (- (float-time) started) 0.5))
              (should (< (- (float-time) started) 3.0)))
          (when (process-live-p proc) (delete-process proc)))))))

(ert-deftest emacs-anki-connect-security-test-reports-every-write ()
  "Adding a note through the endpoint tells the user where it went."
  (let (said)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
      (emacs-anki-connect-security-test--with-shim writes
        (let ((reply (emacs-anki-connect-security-test--post
                      port emacs-anki-connect-security-test--add-note)))
          (should (equal (nth 0 reply) 200))
          (should (assoc "note_create" writes)))))
    (should (seq-some (lambda (line) (and (string-search "PWNED" line)
                                          (string-search "42" line)))
                      said))))

(provide 'emacs-anki-connect-security-test)
;;; emacs-anki-connect-security-test.el ends here
