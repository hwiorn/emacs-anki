;;; emacs-anki-loopback-guard.el --- No test may reach a host beyond this machine -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; The sync library and the io-llm module send credentials.  A test that calls
;; them without a stub or an explicit loopback endpoint would send a real one
;; to a real host: a review once sent two throwaway-credential logins to
;; https://sync.ankiweb.net/ that way.
;;
;; Loading this file makes Emacs refuse, for as long as it runs, to open a
;; client connection -- or resolve a name for one -- to anything but a
;; loopback address, whoever asks.  Every refusal is signalled and also
;; recorded, because url.el and the sync library turn a failed connection
;; into a status 0 that a test might not look at; the wire fixtures and the
;; live sync test fail their test when something was refused.
;;
;; The file lives here rather than in one test file because a test file that
;; requires another test file cannot be loaded alongside it: ERT refuses a
;; test defined twice.

;;; Code:

(require 'ert)
(require 'cl-lib)

(define-error 'emacs-anki-loopback-guard-refused
  "A test tried to reach a host beyond this machine")

(defvar emacs-anki-loopback-guard-refusals nil
  "The hosts that were refused, newest first.")

(defun emacs-anki-loopback-guard-host-p (host)
  "Return non-nil when HOST names this machine's loopback."
  (let ((name (downcase (string-remove-suffix "." (string-trim host "\\[" "\\]")))))
    (or (equal name "localhost")
        (equal name "::1")
        (string-match-p "\\`127\\.[0-9]+\\.[0-9]+\\.[0-9]+\\'" name))))

(defun emacs-anki-loopback-guard--check (host)
  "Signal, and record HOST, unless HOST is nil, not a name or on loopback."
  (when (and (stringp host) (not (emacs-anki-loopback-guard-host-p host)))
    (push host emacs-anki-loopback-guard-refusals)
    (message "LOOPBACK-GUARD refused %s" host)
    (signal 'emacs-anki-loopback-guard-refused (list host))))

(defun emacs-anki-loopback-guard--open-network-stream (_name _buffer host &rest _)
  "Refuse `open-network-stream' to a HOST beyond loopback."
  (emacs-anki-loopback-guard--check host))

(defun emacs-anki-loopback-guard--make-network-process (&rest arguments)
  "Refuse `make-network-process' to a :host beyond loopback.
A server, which listens, is not a client."
  (unless (plist-get arguments :server)
    (emacs-anki-loopback-guard--check (plist-get arguments :host))))

(defun emacs-anki-loopback-guard--lookup (name &rest _)
  "Refuse to resolve NAME, a host beyond loopback."
  (emacs-anki-loopback-guard--check name))

(advice-add 'open-network-stream :before
            #'emacs-anki-loopback-guard--open-network-stream)
(advice-add 'make-network-process :before
            #'emacs-anki-loopback-guard--make-network-process)
(advice-add 'network-lookup-address-info :before
            #'emacs-anki-loopback-guard--lookup)

(defmacro emacs-anki-loopback-guard-ensure-clean (&rest body)
  "Run BODY, then fail the test if the guard refused anything meanwhile."
  (declare (indent 0))
  (let ((before (make-symbol "before")))
    `(let ((,before emacs-anki-loopback-guard-refusals))
       (unwind-protect (progn ,@body)
         (should (eq ,before emacs-anki-loopback-guard-refusals))))))

(provide 'emacs-anki-loopback-guard)
;;; emacs-anki-loopback-guard.el ends here
