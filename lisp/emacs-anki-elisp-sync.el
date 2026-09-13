;;; emacs-anki-elisp-sync.el --- Sync a collection from Emacs alone -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-13-legacy-sync-plan.md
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
;; `scripts/verify-ankiweb-legacy-sync.el' settles it against a real account,
;; and until it has, this module sends AnkiWeb nothing.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'url)

(defgroup emacs-anki-sync nil
  "Talking to a sync server from Emacs alone."
  :group 'emacs-anki)

(define-error 'emacs-anki-sync-failed "A sync step did not complete")

(defconst emacs-anki-elisp-sync-version 10
  "Sync protocol version this client declares.

Ten, not eleven.  Eleven is where Anki moved to zstd in both directions and
Emacs has no compressor.  Ten is the newest version reachable over the
uncompressed path, and it is at or above the server's `SYNC_VERSION_MIN' of
8, so the server does not refuse it as too old.")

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

(defun emacs-anki-elisp-sync--url-transport (url body)
  "POST BODY to URL as multipart.  Return (STATUS . REPLY-BODY).

STATUS is 0 when the request could not be made at all, which is a different
answer from a server saying no.  BODY may carry a credential: it is cleared
before returning, the reply buffer is killed on every path, and no error is
allowed to escape carrying the request in its frames."
  (let ((url-request-method "POST")
        (url-request-extra-headers
         `(("Content-Type" . ,(concat "multipart/form-data; boundary="
                                      emacs-anki-elisp-sync--boundary))))
        (url-request-data body)
        (url-show-status nil)
        (buf nil)
        (status 0)
        (reply nil))
    (unwind-protect
        (progn
          (setq buf (condition-case nil
                        (url-retrieve-synchronously url t t 60)
                      (error nil)))
          (when (buffer-live-p buf)
            (with-current-buffer buf
              (set-buffer-multibyte nil)
              (goto-char (point-min))
              (setq status (if (re-search-forward "^HTTP/[0-9.]+ \\([0-9]+\\)" nil t)
                               (string-to-number (match-string 1))
                             0))
              (goto-char (point-min))
              (when (re-search-forward "\r?\n\r?\n" nil t)
                (setq reply (buffer-substring-no-properties (point) (point-max)))))))
      (when (buffer-live-p buf) (kill-buffer buf))
      (ignore-errors (clear-string body)))
    (cons status reply)))

(defvar emacs-anki-elisp-sync--transport #'emacs-anki-elisp-sync--url-transport
  "Function performing one POST.
Called as (URL BODY); returns (STATUS . REPLY).

Indirect so the protocol can be tested without a server.  The shapes on the
wire are fixed by Anki's source; a test that needs a network is a test that
gets skipped.")

(defun emacs-anki-elisp-sync--post (method vars payload)
  "Send PAYLOAD to sync METHOD with form VARS.  Return the reply body.

Signals `emacs-anki-sync-failed' carrying the server's own words when the
server refuses -- contract rule `reports-refusal-reason' -- and a distinct
message when nothing was reached at all, because a user told the server
refused would go looking at their account instead of their network."
  (let* ((url (concat (file-name-as-directory emacs-anki-sync-endpoint)
                      "sync/" method))
         (result (funcall emacs-anki-elisp-sync--transport
                          url (emacs-anki-elisp-sync--multipart vars payload)))
         (status (car result))
         (reply (cdr result)))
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
     (t reply))))

(defun emacs-anki-elisp-sync--post-json (method vars payload)
  "Send PAYLOAD to sync METHOD and parse the reply as JSON.

A reply that is not JSON names METHOD.  A bare parse error from inside a
multi-step protocol leaves no way to tell which of the steps produced it."
  (let ((reply (emacs-anki-elisp-sync--post method vars payload)))
    (condition-case nil
        (json-parse-string reply :object-type 'alist :null-object nil
                           :false-object nil)
      (error
       (signal 'emacs-anki-sync-failed
               (list (format "The sync server's answer to `%s' was not JSON: %s"
                             method
                             (truncate-string-to-width (string-trim reply) 120
                                                       nil nil t))))))))

(provide 'emacs-anki-elisp-sync)
;;; emacs-anki-elisp-sync.el ends here
