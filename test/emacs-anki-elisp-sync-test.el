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

(provide 'emacs-anki-elisp-sync-test)
;;; emacs-anki-elisp-sync-test.el ends here
