;;; emacs-anki-loopback-guard.el --- No test may reach a host beyond this machine -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; The sync library and the io-llm module send credentials.  A test that calls
;; them without a stub or an explicit loopback endpoint would send a real one
;; to a real host: a review once sent two throwaway-credential logins to
;; https://sync.ankiweb.net/ that way.
;;
;; Loading this file makes this Emacs refuse, for as long as it runs, to open a
;; client connection -- or resolve a name for one -- to anything but a
;; loopback address, whoever asks.  Every refusal is signalled and also
;; recorded, because url.el and the sync library turn a failed connection
;; into a status 0 that a test might not look at: any ERT test during which
;; something was refused is marked failed, and the wire fixtures and the
;; live sync test also check it themselves.
;;
;; What it does not cover: a child process (the live test's Anki client, a
;; `curl') makes its own connections, so the live test checks its endpoint
;; with `emacs-anki-loopback-guard-host-p' before handing it on.
;;
;; The file lives here rather than in one test file because a test file that
;; requires another test file cannot be loaded alongside it: ERT refuses a
;; test defined twice.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'subr-x)

(define-error 'emacs-anki-loopback-guard-refused
  "A test tried to reach a host beyond this machine")

(defvar emacs-anki-loopback-guard-refusals nil
  "The hosts that were refused, newest first.")

(defun emacs-anki-loopback-guard--ipv4-loopback-p (name)
  "Return non-nil when NAME is a canonical 127.a.b.c dotted address.
Each octet is 0-255 without a leading zero: the resolver reads `127.0.0.08'
and `127.0.0.256' as names to look up, not as addresses."
  (and (string-match "\\`127\\.\\([0-9]+\\)\\.\\([0-9]+\\)\\.\\([0-9]+\\)\\'" name)
       (cl-every (lambda (octet)
                   (and (<= (string-to-number octet) 255)
                        (or (equal octet "0") (not (string-prefix-p "0" octet)))))
                 (list (match-string 1 name) (match-string 2 name)
                       (match-string 3 name)))))

(defun emacs-anki-loopback-guard-host-p (host)
  "Return non-nil when HOST names this machine's loopback.
A trailing dot makes a name a lookup, so it is not loopback."
  (let ((name (downcase (string-trim host "\\[" "\\]"))))
    (or (equal name "localhost")
        (equal name "::1")
        (emacs-anki-loopback-guard--ipv4-loopback-p name))))

(defun emacs-anki-loopback-guard--remote-host (remote)
  "Return REMOTE, a :remote address vector, as a host string the guard can judge."
  (cond ((and (vectorp remote) (= (length remote) 5))
         (mapconcat #'number-to-string (cl-subseq remote 0 4) "."))
        ((and (vectorp remote) (= (length remote) 9)
              (cl-every #'zerop (cl-subseq remote 0 7))
              (= (aref remote 7) 1))
         "::1")
        ((stringp remote) "remote-address-not-loopback")
        (t (format "%S" remote))))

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
    (emacs-anki-loopback-guard--check (plist-get arguments :host))
    (when (plist-get arguments :remote)
      (emacs-anki-loopback-guard--check
       (emacs-anki-loopback-guard--remote-host (plist-get arguments :remote))))))

(defun emacs-anki-loopback-guard--lookup (name &rest _)
  "Refuse to resolve NAME, a host beyond loopback."
  (emacs-anki-loopback-guard--check name))

(advice-add 'open-network-stream :before
            #'emacs-anki-loopback-guard--open-network-stream)
(advice-add 'make-network-process :before
            #'emacs-anki-loopback-guard--make-network-process)
(advice-add 'network-lookup-address-info :before
            #'emacs-anki-loopback-guard--lookup)

;; A refusal inside a test that swallowed the error must still fail the test.
;; `ert-run-test' stores the result that the runner reports afterwards, so a
;; test that passed while the refusal list grew is replaced by a failed one.
(defun emacs-anki-loopback-guard--run-test (run test)
  "Call RUN on TEST, then fail TEST if the guard refused something meanwhile."
  (let ((before emacs-anki-loopback-guard-refusals))
    (funcall run test)
    (let ((new (cl-ldiff emacs-anki-loopback-guard-refusals before)))
      (when (and new (ert-test-passed-p (ert-test-most-recent-result test)))
        (setf (ert-test-most-recent-result test)
              (make-ert-test-failed
               :condition (cons 'emacs-anki-loopback-guard-refused (reverse new))
               :backtrace nil :infos nil))))
    (ert-test-most-recent-result test)))

(advice-add 'ert-run-test :around #'emacs-anki-loopback-guard--run-test)

(defmacro emacs-anki-loopback-guard-ensure-clean (&rest body)
  "Run BODY, then fail the test if the guard refused anything meanwhile."
  (declare (indent 0))
  (let ((before (make-symbol "before")))
    `(let ((,before emacs-anki-loopback-guard-refusals))
       (unwind-protect (progn ,@body)
         (should (eq ,before emacs-anki-loopback-guard-refusals))))))

(provide 'emacs-anki-loopback-guard)
;;; emacs-anki-loopback-guard.el ends here
