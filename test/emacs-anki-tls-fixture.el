;;; emacs-anki-tls-fixture.el --- A TLS server whose certificate nobody trusts -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Two test files need to show that a request carrying a credential is not
;; sent to a TLS server it cannot verify.  The server lives here rather than
;; in one of them because a test file that requires another test file cannot
;; be loaded alongside it: ERT refuses a test defined twice.
;;
;; The server is `openssl s_server' with a self-signed certificate, which
;; prints what it receives, so what it was sent is what its buffer holds.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'url)
(require 'nsm)
(require 'gnutls)

(defun emacs-anki-tls-fixture--free-port ()
  "Return a localhost port nothing is listening on."
  (let ((probe (make-network-process
                :name "probe" :server t :host "127.0.0.1" :service t
                :family 'ipv4 :noquery t)))
    (prog1 (process-contact probe :service) (delete-process probe))))

(defun emacs-anki-tls-fixture--accepting-p (port)
  "Return non-nil when something on localhost accepts a connection on PORT."
  (condition-case nil
      (progn (delete-process (make-network-process
                              :name "ready" :host "127.0.0.1" :service port
                              :family 'ipv4 :noquery t))
             t)
    (error nil)))

(defun emacs-anki-tls-fixture-available-p ()
  "Return non-nil when the tools the server needs are installed."
  (and (executable-find "openssl") (executable-find "stdbuf")))

(defun emacs-anki-tls-fixture-start ()
  "Start the server; return (PORT RECEIVED SERVER DIRECTORY COMPLAINTS).
RECEIVED is the buffer holding what the server has printed, COMPLAINTS the one
holding what it has said on its error output."
  (let* ((dir (make-temp-file "emacs-anki-tls" t))
         (key (expand-file-name "key.pem" dir))
         (certificate (expand-file-name "certificate.pem" dir))
         (port (emacs-anki-tls-fixture--free-port))
         (received (generate-new-buffer " *tls-server-received*"))
         (complaints (generate-new-buffer " *tls-server-complaints*")))
    (unless (zerop (call-process
                    "openssl" nil nil nil "req" "-x509" "-newkey" "ec"
                    "-pkeyopt" "ec_paramgen_curve:prime256v1" "-nodes"
                    "-keyout" key "-out" certificate
                    "-subj" "/CN=127.0.0.1" "-days" "1"))
      (error "openssl could not make a certificate"))
    (let ((server (make-process
                   :name "tls-server" :buffer received
                   :stderr complaints
                   :noquery t
                   :command (list "stdbuf" "-o0" "openssl" "s_server"
                                  "-accept" (number-to-string port)
                                  "-cert" certificate "-key" key)))
          (until (+ (float-time) 5)))
      (while (and (< (float-time) until)
                  (not (emacs-anki-tls-fixture--accepting-p port)))
        (accept-process-output nil 0.05))
      (list port received server dir complaints))))

(defun emacs-anki-tls-fixture-stop (started)
  "Stop what `emacs-anki-tls-fixture-start' returned STARTED, and clean up."
  (pcase-let ((`(,_port ,received ,server ,dir ,complaints) started))
    (when (process-live-p server) (delete-process server))
    (mapc #'kill-buffer (list received complaints))
    (delete-directory dir t)))

(defconst emacs-anki-tls-fixture--control-body "CONTROL-BODY-IN-THE-CLEAR"
  "What the positive control sends, and the server must then have printed.")

(defun emacs-anki-tls-fixture--control (port received)
  "Show that the server on PORT prints what a client that trusts it sends.
Without this, a server that printed nothing at all would pass every test that
asserts a body never arrived.  RECEIVED returns what the server has printed.
The client here skips verification, which the code under test must not."
  (let ((network-security-level 'low)
        (gnutls-verify-error nil)
        (url-request-method "POST")
        (url-request-data emacs-anki-tls-fixture--control-body)
        (until (+ (float-time) 5))
        (buffer nil))
    (setq buffer (url-retrieve (format "https://127.0.0.1:%d/control" port)
                               #'ignore nil t t))
    (unwind-protect
        (while (and (< (float-time) until)
                    (not (string-search emacs-anki-tls-fixture--control-body
                                        (funcall received))))
          (accept-process-output nil 0.05))
      (when (buffer-live-p buffer)
        (let ((process (get-buffer-process buffer))
              (kill-buffer-query-functions nil))
          (when process
            (set-process-sentinel process #'ignore)
            (delete-process process))
          (kill-buffer buffer))))
    (should (string-search emacs-anki-tls-fixture--control-body (funcall received)))))

(defmacro emacs-anki-tls-fixture-with-server (vars &rest body)
  "Run BODY with the TLS server running, binding VARS, then stop it.
VARS is (PORT RECEIVED): the port it listens on, and a function of no
arguments returning what it has been sent so far.  A positive control runs
first, and fails the test unless the server printed what it was sent."
  (declare (indent 1))
  (let ((started (make-symbol "started")))
    `(let ((,started (emacs-anki-tls-fixture-start)))
       (unwind-protect
           (let ((,(nth 0 vars) (car ,started))
                 (,(nth 1 vars) (lambda () (with-current-buffer (cadr ,started)
                                             (buffer-string)))))
             (emacs-anki-tls-fixture--control ,(nth 0 vars) ,(nth 1 vars))
             ,@body)
         (emacs-anki-tls-fixture-stop ,started)))))

(provide 'emacs-anki-tls-fixture)
;;; emacs-anki-tls-fixture.el ends here
