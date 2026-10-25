;;; emacs-anki-loopback-guard-test.el --- The guard that keeps tests on loopback -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;;
;; No test may send a credential beyond this machine.  The guard refuses the
;; connection; these tests show it refuses, that it does not refuse loopback,
;; and that the sync transport and the io-llm request, pointed at AnkiWeb or
;; any other host, send nothing and report it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-loopback-guard)
(require 'emacs-anki-elisp-sync)
(require 'emacs-anki-io-llm)

(ert-deftest emacs-anki-loopback-guard-test-names-on-this-machine-are-loopback ()
  (dolist (host '("localhost" "LOCALHOST" "127.0.0.1" "127.0.0.2" "127.1.2.3" "127.255.255.255"
                  "127.0.0.0" "::1" "[::1]"))
    (should (emacs-anki-loopback-guard-host-p host)))
  (dolist (host '("sync.example.invalid" "example.invalid" "10.0.0.1" "128.0.0.1" "0.0.0.0"
                  "127.0.0.1.evil.test" "evil.test" "::2" "localhost.evil.test"
                  "localhost." "127.0.0.1." "127.0.0.256" "127.0.0.08" "127.999.999.999"
                  "127.0.0" "127.0.0.1.1" "127.0.0.-1"))
    (should-not (emacs-anki-loopback-guard-host-p host))))

(ert-deftest emacs-anki-loopback-guard-test-a-connection-beyond-loopback-is-refused-and-recorded ()
  (let ((emacs-anki-loopback-guard-refusals nil))
    (should-error (open-network-stream "guarded" nil "sync.example.invalid" 443)
                  :type 'emacs-anki-loopback-guard-refused)
    (should-error (make-network-process :name "guarded" :host "example.invalid" :service 80)
                  :type 'emacs-anki-loopback-guard-refused)
    (should-error (network-lookup-address-info "sync.example.invalid")
                  :type 'emacs-anki-loopback-guard-refused)
    (should (equal emacs-anki-loopback-guard-refusals
                   '("sync.example.invalid" "example.invalid" "sync.example.invalid")))))

(ert-deftest emacs-anki-loopback-guard-test-a-remote-address-beyond-loopback-is-refused ()
  (let ((emacs-anki-loopback-guard-refusals nil))
    (should-error (make-network-process :name "guarded" :remote [10 0 0 1 80])
                  :type 'emacs-anki-loopback-guard-refused)
    (should-error (make-network-process :name "guarded" :remote [0 0 0 0 0 0 0 2 80])
                  :type 'emacs-anki-loopback-guard-refused)
    (should (equal emacs-anki-loopback-guard-refusals
                   '("[0 0 0 0 0 0 0 2 80]" "10.0.0.1")))
    (should (emacs-anki-loopback-guard-host-p
             (emacs-anki-loopback-guard--remote-host [127 0 0 1 80])))
    (should (emacs-anki-loopback-guard-host-p
             (emacs-anki-loopback-guard--remote-host [0 0 0 0 0 0 0 1 80])))))

(ert-deftest emacs-anki-loopback-guard-test-a-test-that-swallows-a-refusal-is-failed ()
  "The runner reports a failure for a test that passed while something was refused."
  (let* ((emacs-anki-loopback-guard-refusals nil)
         (swallowing (make-ert-test
                      :name 'emacs-anki-loopback-guard-test--swallowing
                      :body (lambda ()
                              (ignore-errors
                                (open-network-stream "guarded" nil "sync.example.invalid" 443)))))
         (clean (make-ert-test
                 :name 'emacs-anki-loopback-guard-test--clean :body (lambda () nil))))
    (should (ert-test-failed-p (ert-run-test swallowing)))
    (setq emacs-anki-loopback-guard-refusals nil)
    (should (ert-test-passed-p (ert-run-test clean)))))

(ert-deftest emacs-anki-loopback-guard-test-loopback-and-servers-are-not-refused ()
  (let ((emacs-anki-loopback-guard-refusals nil)
        (server (make-network-process :name "guard-server" :server t :host "127.0.0.1"
                                      :service t :family 'ipv4 :noquery t)))
    (unwind-protect
        (let ((client (make-network-process
                       :name "guard-client" :host "127.0.0.1" :family 'ipv4 :noquery t
                       :service (process-contact server :service))))
          (delete-process client)
          (should-not emacs-anki-loopback-guard-refusals))
      (delete-process server))))

(ert-deftest emacs-anki-loopback-guard-test-the-sync-transport-sends-nothing-beyond-loopback ()
  "The transport pointed at a host beyond loopback gets no connection: the
answer is status 0, and the refusal is on the record.  The names here end in
`.invalid', which no resolver answers, so that a guard that failed would send
nothing anywhere: these tests are not themselves a way to reach a real host."
  (let ((emacs-anki-loopback-guard-refusals nil)
        (emacs-anki-sync-endpoint "https://sync.example.invalid/")
        (emacs-anki-elisp-sync--timeout 3))
    (should (equal (emacs-anki-elisp-sync--url-transport
                    "https://sync.example.invalid/sync/hostKey" (copy-sequence "CREDENTIAL"))
                   '(0)))
    (should (member "sync.example.invalid" emacs-anki-loopback-guard-refusals))))

(ert-deftest emacs-anki-loopback-guard-test-the-io-llm-request-sends-nothing-to-a-host-beyond-loopback ()
  (let ((emacs-anki-loopback-guard-refusals nil))
    (cl-letf (((symbol-function 'auth-source-search)
               (lambda (&rest _) (list (list :secret (lambda () "KEY"))))))
      (should (equal (emacs-anki-io-llm--post "https://api.example.invalid/v1" 'anthropic
                                              "{}" 2)
                     '(0 . "emacs-anki-loopback-guard-refused"))))
    (should (member "api.example.invalid" emacs-anki-loopback-guard-refusals))))

(ert-deftest emacs-anki-loopback-guard-test-a-test-fails-when-something-was-refused ()
  (let ((emacs-anki-loopback-guard-refusals nil))
    (should-error (emacs-anki-loopback-guard-ensure-clean
                    (push "sync.example.invalid" emacs-anki-loopback-guard-refusals))
                  :type 'ert-test-failed)
    (setq emacs-anki-loopback-guard-refusals nil)
    (emacs-anki-loopback-guard-ensure-clean nil)))

(provide 'emacs-anki-loopback-guard-test)
;;; emacs-anki-loopback-guard-test.el ends here
