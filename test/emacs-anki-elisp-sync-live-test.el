;;; emacs-anki-elisp-sync-live-test.el --- Sync against a real server -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-13-legacy-sync-plan.md
;;
;; The stubbed tests fix the shapes; these prove a real Anki server accepts
;; them.  They need Anki's own sync server, which the bundle can run:
;;
;;   SYNC_USER1=probe:probe SYNC_BASE=<dir> SYNC_HOST=127.0.0.1 SYNC_PORT=28451 \
;;     PYTHONPATH=refs/anki-linux/app_packages \
;;     refs/anki-linux/python/bin/python3 \
;;     -c 'from anki.syncserver import run_sync_server; run_sync_server()'
;;
;; and the endpoint in EMACS_ANKI_TEST_SYNC_ENDPOINT.  With no server they
;; skip, so the suite stays green offline -- but a skipped run does not
;; satisfy the plan's review gate.  No AnkiWeb account is involved: the
;; credentials are the throwaway pair the local server was started with.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-elisp-sync)

(defun emacs-anki-elisp-sync-live-test--endpoint ()
  "Return the test server's endpoint, or nil when none was configured."
  (let ((v (getenv "EMACS_ANKI_TEST_SYNC_ENDPOINT")))
    (and v (not (string-empty-p v)) v)))

(defmacro emacs-anki-elisp-sync-live-test--with (&rest body)
  "Run BODY against the configured test server, or skip."
  (declare (indent 0))
  `(let ((endpoint (emacs-anki-elisp-sync-live-test--endpoint)))
     (skip-unless endpoint)
     (let ((emacs-anki-sync-endpoint endpoint))
       ,@body)))

(ert-deftest emacs-anki-elisp-sync-live-test-server-accepts-the-uncompressed-path ()
  "A real Anki server answers a multipart request with no compression.

This is the fact the whole backend rests on.  If it stops being true, Emacs
cannot sync at all without an external compressor, and this test is where
that shows up rather than in a user's failed sync."
  (emacs-anki-elisp-sync-live-test--with
    (let ((reply (emacs-anki-elisp-sync--post-json
                  "hostKey" nil "{\"u\":\"probe\",\"p\":\"probe\"}")))
      (should (stringp (alist-get 'key reply)))
      (should (> (length (alist-get 'key reply)) 0)))))

(ert-deftest emacs-anki-elisp-sync-live-test-meta-has-the-documented-shape ()
  "The server's meta carries the fields the sync decision reads.
Including the two spellings in one object -- `hostNum' and `media_usn' --
which is the kind of detail a hand-written client gets wrong silently."
  (emacs-anki-elisp-sync-live-test--with
    (let* ((key (alist-get 'key (emacs-anki-elisp-sync--post-json
                                 "hostKey" nil "{\"u\":\"probe\",\"p\":\"probe\"}")))
           (meta (emacs-anki-elisp-sync--post-json
                  "meta" `(("k" . ,key) ("s" . "emacsankitest"))
                  (format "{\"v\":%d,\"cv\":\"emacs-anki,0.1,linux\"}"
                          emacs-anki-elisp-sync-version))))
      (dolist (field '(mod scm usn ts msg cont empty media_usn))
        (should (assq field meta)))
      (should (eq (alist-get 'cont meta) t)))))

(ert-deftest emacs-anki-elisp-sync-live-test-download-is-schema-eleven ()
  "A full download over this path is a schema-11 collection, byte-intact.

Schema 11 is what `emacs-anki-elisp-db.el' opens.  Were the server to answer
with schema 18 the file would arrive fine and then be refused by version, so
checking the bytes here is what distinguishes a protocol change from a bug."
  (emacs-anki-elisp-sync-live-test--with
    (let* ((key (alist-get 'key (emacs-anki-elisp-sync--post-json
                                 "hostKey" nil "{\"u\":\"probe\",\"p\":\"probe\"}")))
           (body (emacs-anki-elisp-sync--post
                  "download" `(("k" . ,key) ("s" . "emacsankitest")) "{}"))
           (path (make-temp-file "emacs-anki-live" nil ".anki2")))
      (unwind-protect
          (progn
            (should-not (multibyte-string-p body))
            (should (string-prefix-p "SQLite format 3" body))
            (let ((coding-system-for-write 'binary))
              (write-region body nil path nil :silent))
            (let ((db (sqlite-open path)))
              (unwind-protect
                  (should (= (caar (sqlite-select db "select ver from col")) 11))
                (sqlite-close db))))
        (delete-file path)))))

(provide 'emacs-anki-elisp-sync-live-test)
;;; emacs-anki-elisp-sync-live-test.el ends here
