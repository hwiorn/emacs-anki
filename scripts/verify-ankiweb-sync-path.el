;;; verify-ankiweb-sync-path.el --- Does AnkiWeb accept the uncompressed path? -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;;
;; The pure Emacs backend (`emacs-anki-backend' set to `emacs-anki') depends on
;; one fact that cannot be settled from source code: whether the production
;; AnkiWeb server still accepts the older, uncompressed shape of sync request.
;;
;; What is known, and measured:
;;
;;   * Anki's `rslib/src/sync/version.rs' declares SYNC_VERSION_MIN = 8, and
;;     `collection_schema()' hands schema 11 to any client below version 11.
;;   * A request without the `anki-sync' header is read as multipart, where
;;     the field `c' set to "0" means the body is not compressed.  That escape
;;     hatch is what lets Emacs sync at all: Emacs decompresses gzip and
;;     compresses nothing, so sync version 11's zstd is out of reach.
;;   * Anki 26.8.1's own sync server answers this path.  Measured 2026-09-13:
;;     hostKey, meta and download all worked, and the downloaded collection
;;     was schema 11.
;;
;; What is NOT known: sync.ankiweb.net is closed source.  It is reasonable but
;; unproven that it runs the same code, and it is free to drop old clients.
;; Only a real account can settle it, which is why this script exists and why
;; the backend refuses to talk to AnkiWeb until it has been run.
;;
;; The requests here are built and sent by the backend's own transport, so a
;; pass means the code that will do the syncing works -- not that some
;; look-alike in a script does.
;;
;; It is read-only.  It asks for a host key and then for metadata.  It never
;; uploads, never downloads a collection, and never modifies anything on the
;; server or on disk.
;;
;; Usage:
;;
;;   emacs -Q --batch -l scripts/verify-ankiweb-sync-path.el
;;
;; Credentials come from auth-source if a matching entry exists, otherwise
;; from an unechoed prompt.  The password is never written to disk, never
;; printed, and is cleared from memory as soon as the login is done.

;;; Code:

;; Batch Emacs prints a backtrace on an unhandled error, and those backtraces
;; include the arguments of every frame.  A request body carrying a password is
;; exactly such an argument.  Off, before anything can raise.
(setq backtrace-on-error-noninteractive nil)

(require 'auth-source)
(require 'json)

(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (add-to-list 'load-path (expand-file-name "lisp" root)))
(require 'emacs-anki-elisp-sync)

(defconst verify-ankiweb--base "https://sync.ankiweb.net/"
  "Endpoint to probe.  This script exists to ask about this host specifically.")

(defconst verify-ankiweb--sync-version emacs-anki-elisp-sync-version
  "Protocol version to claim.

Taken from the backend rather than chosen here.  A probe that declares a
different version than the backend proves that AnkiWeb accepts a request
nobody sends.")

(defun verify-ankiweb--post (method vars payload)
  "POST PAYLOAD to METHOD with form VARS.  Return (STATUS . BODY).

Built and sent by `emacs-anki-elisp-sync', so this exercises the transport
that will do the real syncing.  STATUS is 0 when the request could not be
made at all.

PAYLOAD may hold a credential.  The backend's transport clears the assembled
body, kills the reply buffer on every path, and lets no error escape carrying
the request in its frames."
  (let ((emacs-anki-sync-endpoint verify-ankiweb--base))
    (funcall emacs-anki-elisp-sync--transport
             (emacs-anki-elisp-sync-endpoint-url method)
             (emacs-anki-elisp-sync--multipart vars payload))))

(defun verify-ankiweb--credentials ()
  "Return (USER . PASSWORD), preferring auth-source over prompting."
  (let* ((found (car (auth-source-search :host '("ankiweb.net" "sync.ankiweb.net")
                                         :max 1 :require '(:user :secret))))
         (user (or (plist-get found :user)
                   (getenv "EMACS_ANKI_VERIFY_USER")
                   (read-string "AnkiWeb email: ")))
         (secret (plist-get found :secret))
         ;; Copied before it is handed on.  An auth-source secret can be the
         ;; very string auth-source keeps in its own cache, and clearing that
         ;; in place would break every other consumer in this Emacs.
         (pass (copy-sequence
                (cond ((functionp secret) (funcall secret))
                      (secret secret)
                      (t (read-passwd "AnkiWeb password (not stored, not echoed): "))))))
    (when found
      (message "Using credentials from auth-source for %s" user))
    (cons user pass)))

(defun verify-ankiweb--report (label ok detail)
  (princ (format "  %-34s %s%s\n" label (if ok "PASS" "FAIL")
                 (if detail (concat " -- " detail) ""))))

(defun verify-ankiweb-run ()
  "Ask AnkiWeb whether it accepts the uncompressed sync path."
  (princ "\nAnkiWeb uncompressed-path probe\n")
  (princ (format "  endpoint      %s\n" verify-ankiweb--base))
  (princ (format "  sync version  %d (multipart, uncompressed body)\n\n"
                 verify-ankiweb--sync-version))
  (let* ((creds (verify-ankiweb--credentials))
         (hostkey nil)
         (verdict 'unknown))
    ;; Step 1 -- hostKey.  A 403 here means the credentials were rejected,
    ;; which is a different answer from the protocol being rejected.
    (let* ((payload (json-encode `((u . ,(car creds)) (p . ,(cdr creds)))))
           (res (unwind-protect
                    (verify-ankiweb--post "hostKey" nil payload)
                  ;; The password has served its only purpose; do not leave it
                  ;; readable in this process for the rest of the run.
                  (ignore-errors (clear-string payload))
                  (ignore-errors (clear-string (cdr creds)))
                  (setcdr creds nil)))
           (status (car res))
           (body (cdr res)))
      (cond
       ((= status 0)
        (verify-ankiweb--report "hostKey (uncompressed multipart)" nil
                                "no reply -- offline, DNS failure, or timeout")
        (setq verdict 'unreachable))
       ((= status 200)
        (setq hostkey (condition-case nil
                          (alist-get 'key (json-parse-string body :object-type 'alist))
                        (error nil)))
        (verify-ankiweb--report "hostKey (uncompressed multipart)" hostkey
                                (if hostkey "host key issued"
                                  "200 but no key field in body")))
       ((= status 403)
        (verify-ankiweb--report "hostKey (uncompressed multipart)" nil
                                "403 -- credentials rejected, protocol unproven")
        (setq verdict 'bad-credentials))
       (t
        (verify-ankiweb--report "hostKey (uncompressed multipart)" nil
                                (format "HTTP %d" status))
        (setq verdict 'rejected))))
    ;; Step 2 -- meta.  This is the real test: the server has to answer a
    ;; protocol call, not just an auth call.
    (when hostkey
      (let* ((res (verify-ankiweb--post
                   "meta"
                   `(("k" . ,hostkey) ("s" . ,(emacs-anki-elisp-sync-session-key)))
                   (json-encode `((v . ,verify-ankiweb--sync-version)
                                  (cv . "emacs-anki,probe,linux")))))
             (status (car res))
             (body (cdr res))
             (meta (and (= status 200)
                        (condition-case nil
                            ;; Same false convention as the backend, so `cont'
                            ;; means the same thing in both.
                            (json-parse-string body :object-type 'alist
                                               :null-object nil :false-object nil)
                          (error nil)))))
        (verify-ankiweb--report "meta (protocol call)" meta
                                (if meta "server answered"
                                  (format "HTTP %d" status)))
        (when meta
          (setq verdict 'accepted)
          (princ (format "\n  server reported: scm=%s usn=%s mod=%s cont=%s\n"
                         (alist-get 'scm meta) (alist-get 'usn meta)
                         (alist-get 'mod meta) (alist-get 'cont meta)))
          (unless (alist-get 'cont meta)
            (princ (format "  server refused to continue: %s\n"
                           (or (alist-get 'msg meta) "no reason given")))
            (setq verdict 'refused)))))
    ;; Verdict
    (princ "\nVerdict: ")
    (pcase verdict
      ('accepted
       (princ "AnkiWeb ACCEPTS the uncompressed path.\n")
       (princ "  The pure Emacs backend can sync without zstd and without protobuf.\n")
       (princ "  Set `emacs-anki-sync-ankiweb-verified' to t to allow it.\n"))
      ('refused
       (princ "AnkiWeb answered but declined to continue.\n")
       (princ "  Read the reason above before choosing a backend strategy.\n"))
      ('bad-credentials
       (princ "INCONCLUSIVE -- credentials were rejected.\n")
       (princ "  Re-run with a working AnkiWeb login; the protocol was never exercised.\n"))
      ('rejected
       (princ "AnkiWeb REJECTS the uncompressed path.\n")
       (princ "  The pure Emacs backend then needs sync version 11, which means an\n")
       (princ "  external zstd binary, because Emacs cannot compress in Lisp.\n"))
      ('unreachable
       (princ "INCONCLUSIVE -- the server never answered.\n")
       (princ "  Nothing was learned about the protocol. Check connectivity and re-run.\n"))
      (_
       (princ "INCONCLUSIVE.\n")))
    (princ "\nNothing was uploaded, downloaded, or modified.\n\n")
    verdict))

;; Run only when this file is what Emacs was asked to load, so the script can
;; be loaded and tested without contacting anything -- and read, by anyone
;; deciding whether to trust it with their password.
(when (and noninteractive
           load-file-name
           (member (expand-file-name load-file-name)
                   (mapcar #'expand-file-name command-line-args)))
  (verify-ankiweb-run))

(provide 'verify-ankiweb-sync-path)
;;; verify-ankiweb-sync-path.el ends here
