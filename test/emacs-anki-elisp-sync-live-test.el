;;; emacs-anki-elisp-sync-live-test.el --- Sync against a real server -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;; Plan:     docs/plans/2026-09-13-sync-path-plan.md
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
;; skip, so the suite stays green offline.  A skipped run is not evidence, so
;; set EMACS_ANKI_REQUIRE_LIVE_SYNC as well when running the review gate:
;; these then fail rather than skip, and "the gate ran" becomes checkable
;; instead of being a sentence in a commit message.  No AnkiWeb account is involved: the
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
(require 'emacs-anki-elisp-db)
(require 'emacs-anki)
(require 'emacs-anki-elisp)

(defun emacs-anki-elisp-sync-live-test--endpoint ()
  "Return the test server's endpoint, or nil when none was configured."
  (let ((v (getenv "EMACS_ANKI_TEST_SYNC_ENDPOINT")))
    (and v (not (string-empty-p v)) v)))

(defmacro emacs-anki-elisp-sync-live-test--with (&rest body)
  "Run BODY against the configured test server, or skip.

With EMACS_ANKI_REQUIRE_LIVE_SYNC set, a missing server fails instead of
skipping.  A skipped test is green, which makes this file useless as a
release gate unless something can insist it actually ran -- and there is no
CI here to insist on its own."
  (declare (indent 0))
  `(let ((endpoint (emacs-anki-elisp-sync-live-test--endpoint)))
     (if (getenv "EMACS_ANKI_REQUIRE_LIVE_SYNC")
         (should endpoint)
       (skip-unless endpoint))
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

(ert-deftest emacs-anki-elisp-sync-live-test-login-and-meta-work-together ()
  "The production login and meta functions work against a real server.

The stubbed tests fix the shapes this code expects; this one proves a real
Anki server produces them -- including `cont\=' being a true value that
survives `json-parse-string\=', which is the kind of thing a stub can get
wrong in the same direction as the code."
  (emacs-anki-elisp-sync-live-test--with
    (let* ((key (emacs-anki-elisp-sync-login "probe" "probe"))
           (meta (emacs-anki-elisp-sync-meta key (emacs-anki-elisp-sync-session-key))))
      (should (stringp key))
      (should (integerp (alist-get 'mod meta)))
      (should (integerp (alist-get 'scm meta)))
      ;; A fresh server holds nothing, so the decision is to take its copy
      ;; only once there is a local collection to compare; with none, the
      ;; caller downloads.
      (should (memq (emacs-anki-elisp-sync--decide meta 0 0 t)
                    '(no-changes full-download))))))

(ert-deftest emacs-anki-elisp-sync-live-test-download-produces-an-openable-collection ()
  "A real download lands as a collection the backend can actually open.

This is the end of the line the whole backend was missing: before this it
could read a collection but had no way to obtain one, so effectively nobody
could use it.  The check is not that bytes arrived but that
`emacs-anki-elisp-db-open\=' accepts what arrived."
  (emacs-anki-elisp-sync-live-test--with
    (let* ((key (emacs-anki-elisp-sync-login "probe" "probe"))
           (skey (emacs-anki-elisp-sync-session-key))
           (dir (make-temp-file "emacs-anki-live-dir" t))
           (path (expand-file-name "collection.anki2" dir)))
      (unwind-protect
          (progn
            (emacs-anki-elisp-sync-download key skey path)
            (let ((db (emacs-anki-elisp-db-open path)))
              (unwind-protect
                  (progn
                    (should (emacs-anki-elisp-db-handle db))
                    ;; A real collection from a real server has real decks.
                    (should (emacs-anki-elisp-db-deck-names db)))
                (emacs-anki-elisp-db-close db))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-sync-live-test-the-user-command-completes ()
  "`emacs-anki-sync\\=' finishes against a real server and leaves nothing behind.

The path a user actually takes, end to end: the command downloads, the
collection is readable through the RPC layer immediately afterwards, no poll
timer is left running, and a second sync is not refused as already running.
Every one of those was broken while the download itself worked, which is why
this is asserted here rather than only in a stub."
  (emacs-anki-elisp-sync-live-test--with
    (let* ((dir (make-temp-file "emacs-anki-live-e2e" t))
           (path (expand-file-name "collection.anki2" dir)))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki--sync-running nil)
                (emacs-anki--sync-poll-timer nil))
            (cl-letf (((symbol-function 'emacs-anki--sync-credentials)
                       (lambda (&rest _) (list "probe" (copy-sequence "probe") nil)))
                      ((symbol-function 'display-buffer) #'ignore))
              (should (equal (emacs-anki-sync-start) "downloaded"))
              (should (file-exists-p path))
              (should-not emacs-anki--sync-running)
              (should-not emacs-anki--sync-poll-timer)
              ;; Usable at once, through the same dispatch every screen uses.
              (should (emacs-anki--rpc "deck_tree_flat"))
              ;; And syncing again is allowed, rather than refused as running.
              (should (equal (emacs-anki-sync-start) "no-changes"))
              (emacs-anki-elisp-close)))
        (delete-directory dir t)))))

(provide 'emacs-anki-elisp-sync-live-test)
;;; emacs-anki-elisp-sync-live-test.el ends here
