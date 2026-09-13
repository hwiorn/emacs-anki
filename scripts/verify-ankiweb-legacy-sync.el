;;; verify-ankiweb-legacy-sync.el --- Does AnkiWeb still accept legacy sync? -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;;
;; The planned pure-Emacs backend (`emacs-anki-backend' set to `emacs-anki')
;; depends on one fact that cannot be settled from source code: whether the
;; production AnkiWeb server still accepts the legacy sync protocol.
;;
;; What is already known from source:
;;
;;   * Anki's current `rslib/src/sync/version.rs' declares
;;     SYNC_VERSION_MIN = 8, and `collection_schema()' hands schema 11 to any
;;     client below version 11.  The reference server therefore accepts it.
;;   * A request without the `anki-sync' header falls back to multipart, where
;;     the form field `c' set to "0" means the body is NOT compressed.  That
;;     escape hatch is what lets Emacs sync without a zstd implementation,
;;     which Emacs has no way to provide in Lisp.
;;
;; What is NOT known: sync.ankiweb.net is closed source.  It is reasonable but
;; unproven that it runs the same code.  Only a real account can settle it.
;;
;; This script settles it, and at the same time proves that Emacs `url.el' can
;; issue the exact multipart request the protocol needs.  It is read-only: it
;; asks for a host key and then for sync metadata.  It never uploads, never
;; downloads a collection, and never modifies anything on the server or on disk.
;;
;; Usage:
;;
;;   emacs -Q --batch -l scripts/verify-ankiweb-legacy-sync.el
;;
;; Credentials, in order of preference:
;;
;;   1. auth-source, e.g. a line in ~/.authinfo.gpg:
;;        machine ankiweb.net login you@example.com password secret
;;   2. an interactive prompt (the password is not echoed)
;;
;; The password is held only for the duration of the request, is never written
;; to disk, and is never printed.  Set EMACS_ANKI_VERIFY_USER to skip the
;; username prompt only.

;;; Code:

(require 'url)
(require 'json)
(require 'auth-source)
(require 'cl-lib)

;; A batch Emacs prints a backtrace on an unhandled error, and a backtrace
;; prints the arguments of every frame.  The request body passed through this
;; script contains the account password, so a backtrace here would put it on
;; stdout -- and the likeliest trigger is simply being offline.  Every error
;; path below is handled, and this disables the printer as well, because the
;; promise this script makes about the password has to hold even if a later
;; edit introduces an error path that was not anticipated.
(setq backtrace-on-error-noninteractive nil)

(defconst verify-ankiweb--base "https://sync.ankiweb.net/sync/"
  "Legacy sync endpoint.  Newer clients are redirected from here by the server.")

(defconst verify-ankiweb--sync-version 9
  "Protocol version to claim.  9 is the version the last pure-Python Anki used.")

(defconst verify-ankiweb--boundary "Anki-sync-boundary"
  "Boundary literal used by Anki's own legacy client.")

(defun verify-ankiweb--multipart (vars payload)
  "Build a legacy multipart body from VARS alist and PAYLOAD string.
PAYLOAD is sent uncompressed, which is what the form field \"c\" set to \"0\"
tells the server to expect."
  (let ((bdry (concat "--" verify-ankiweb--boundary))
        (parts nil))
    (dolist (kv vars)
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

(defun verify-ankiweb--post (method vars payload)
  "POST PAYLOAD to METHOD with form VARS.  Return (STATUS . BODY).
STATUS is 0 when the request could not be made at all.  PAYLOAD may hold a
credential: the assembled request body is wiped before returning, the reply
buffer is killed on every path, and no error carrying the body escapes."
  (let* ((body-bytes (verify-ankiweb--multipart vars payload))
         (url-request-method "POST")
         (url-request-extra-headers
          `(("Content-Type" . ,(concat "multipart/form-data; boundary="
                                       verify-ankiweb--boundary))))
         (url-request-data body-bytes)
         (url-show-status nil)
         (buf nil)
         (status 0)
         (body nil))
    (unwind-protect
        (progn
          ;; A failure here must not propagate: the signal's frames would
          ;; carry the request body.  Offline, DNS failure and timeout all
          ;; land on a nil buffer rather than an error, so check for both.
          (setq buf (condition-case nil
                        (url-retrieve-synchronously
                         (concat verify-ankiweb--base method) t t 30)
                      (error nil)))
          (when (buffer-live-p buf)
            (with-current-buffer buf
              (goto-char (point-min))
              (setq status (if (re-search-forward "^HTTP/[0-9.]+ \\([0-9]+\\)" nil t)
                               (string-to-number (match-string 1))
                             0))
              (goto-char (point-min))
              (when (re-search-forward "\r?\n\r?\n" nil t)
                (setq body (buffer-substring-no-properties (point) (point-max)))))))
      (when (buffer-live-p buf) (kill-buffer buf))
      (ignore-errors (clear-string body-bytes)))
    (cons status body)))

(defun verify-ankiweb--credentials ()
  "Return (USER . PASSWORD), preferring auth-source over prompting."
  (let* ((found (car (auth-source-search :host '("ankiweb.net" "sync.ankiweb.net")
                                         :max 1 :require '(:user :secret))))
         (user (or (plist-get found :user)
                   (getenv "EMACS_ANKI_VERIFY_USER")
                   (read-string "AnkiWeb email: ")))
         (secret (plist-get found :secret))
         (pass (cond ((functionp secret) (funcall secret))
                     (secret secret)
                     (t (read-passwd "AnkiWeb password (not stored, not echoed): ")))))
    (when found
      (message "Using credentials from auth-source for %s" user))
    (cons user pass)))

(defun verify-ankiweb--report (label ok detail)
  (princ (format "  %-34s %s%s\n" label (if ok "PASS" "FAIL")
                 (if detail (concat " -- " detail) ""))))

(defun verify-ankiweb-run ()
  "Ask AnkiWeb whether it still speaks the legacy protocol."
  (princ "\nAnkiWeb legacy sync probe\n")
  (princ (format "  endpoint      %s\n" verify-ankiweb--base))
  (princ (format "  sync version  %d (multipart, uncompressed body)\n\n"
                 verify-ankiweb--sync-version))
  (let* ((creds (verify-ankiweb--credentials))
         (hostkey nil)
         (verdict 'unknown))
    ;; Step 1 -- hostKey. 403 here means the credentials were rejected, which
    ;; is a different answer from the protocol being rejected.
    (let* ((payload (json-encode `((u . ,(car creds)) (p . ,(cdr creds)))))
           (res (unwind-protect
                    (verify-ankiweb--post "hostKey" '(("c" . "0")) payload)
                  ;; The password has served its only purpose; do not leave it
                  ;; readable in this process for the rest of the run.
                  (ignore-errors (clear-string payload))
                  (ignore-errors (clear-string (cdr creds)))
                  (setcdr creds nil)))
           (status (car res))
           (body (cdr res)))
      (cond
       ((= status 0)
        (verify-ankiweb--report "hostKey (legacy multipart)" nil
                                "no reply -- offline, DNS failure, or timeout")
        (setq verdict 'unreachable))
       ((= status 200)
        (setq hostkey (condition-case nil
                          (alist-get 'key (json-parse-string body :object-type 'alist))
                        (error nil)))
        (verify-ankiweb--report "hostKey (legacy multipart)" hostkey
                                (if hostkey "host key issued"
                                  "200 but no key field in body")))
       ((= status 403)
        (verify-ankiweb--report "hostKey (legacy multipart)" nil
                                "403 -- credentials rejected, protocol unproven")
        (setq verdict 'bad-credentials))
       (t
        (verify-ankiweb--report "hostKey (legacy multipart)" nil
                                (format "HTTP %d" status))
        (setq verdict 'rejected))))
    ;; Step 2 -- meta. This is the real test: the server has to answer a
    ;; protocol call, not just an auth call.
    (when hostkey
      (let* ((res (verify-ankiweb--post
                   "meta"
                   `(("c" . "0") ("k" . ,hostkey) ("s" . "emacsankiprobe"))
                   (json-encode `((v . ,verify-ankiweb--sync-version)
                                  (cv . "ankidesktop,2.1.16,emacs-anki-probe")))))
             (status (car res))
             (body (cdr res))
             (meta (and (= status 200)
                        (condition-case nil
                            (json-parse-string body :object-type 'alist)
                          (error nil)))))
        (verify-ankiweb--report "meta (protocol call)" meta
                                (if meta "server answered"
                                  (format "HTTP %d" status)))
        (when meta
          (setq verdict 'accepted)
          (princ (format "\n  server reported: scm=%s usn=%s mod=%s cont=%s\n"
                         (alist-get 'scm meta) (alist-get 'usn meta)
                         (alist-get 'mod meta) (alist-get 'cont meta)))
          (when (eq (alist-get 'cont meta) :false)
            (princ (format "  server refused to continue: %s\n"
                           (or (alist-get 'msg meta) "no reason given")))
            (setq verdict 'refused)))))
    ;; Verdict
    (princ "\nVerdict: ")
    (pcase verdict
      ('accepted
       (princ "AnkiWeb ACCEPTS legacy sync.\n")
       (princ "  The pure-Emacs backend can sync without zstd and without protobuf.\n"))
      ('refused
       (princ "AnkiWeb answered but declined to continue.\n")
       (princ "  Read the reason above before choosing a backend strategy.\n"))
      ('bad-credentials
       (princ "INCONCLUSIVE -- credentials were rejected.\n")
       (princ "  Re-run with a working AnkiWeb login; the protocol was never exercised.\n"))
      ('rejected
       (princ "AnkiWeb REJECTS legacy sync.\n")
       (princ "  The pure-Emacs backend then needs sync version 11, which means an\n")
       (princ "  external zstd binary, because Emacs cannot compress in Lisp.\n"))
      ('unreachable
       (princ "INCONCLUSIVE -- the server never answered.\n")
       (princ "  Nothing was learned about the protocol. Check connectivity and re-run.\n"))
      (_
       (princ "INCONCLUSIVE.\n")))
    (princ "\nNothing was uploaded, downloaded, or modified.\n\n")))

(verify-ankiweb-run)

(provide 'verify-ankiweb-legacy-sync)
;;; verify-ankiweb-legacy-sync.el ends here
