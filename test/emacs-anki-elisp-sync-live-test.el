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
(defconst emacs-anki-elisp-sync-live-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name)))))
  "Repository root, captured at load time.
`load-file-name' is nil while a test runs, so a test needing the root -- to
find the bundled Anki, say -- has to take it here.")
(when (file-directory-p (expand-file-name "lisp" emacs-anki-elisp-sync-live-test--root))
  (add-to-list 'load-path
               (expand-file-name "lisp" emacs-anki-elisp-sync-live-test--root)))
(require 'emacs-anki-elisp-sync)
(require 'url-parse)
(require 'emacs-anki-loopback-guard)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki)
(require 'emacs-anki-elisp)

(defun emacs-anki-elisp-sync-live-test--endpoint ()
  "Return the test server's endpoint, or nil when none was configured.
Anki's own client, a child process, connects to it too, where the loopback
guard cannot see: refuse an endpoint that is not on this machine."
  (let ((v (getenv "EMACS_ANKI_TEST_SYNC_ENDPOINT")))
    (when (and v (not (string-empty-p v)))
      (unless (emacs-anki-loopback-guard-host-p (url-host (url-generic-parse-url v)))
        (error "EMACS_ANKI_TEST_SYNC_ENDPOINT must name this machine, not %s" v))
      v)))

(defmacro emacs-anki-elisp-sync-live-test--with (&rest body)
  "Run BODY against the configured test server, or skip.

With EMACS_ANKI_REQUIRE_LIVE_SYNC set, a missing server fails instead of
skipping.  A skipped test is green, which makes this file useless as a
release gate unless something can insist it actually ran -- and there is no
CI here to insist on its own.  The test fails if the loopback guard refused a
host meanwhile: the endpoint is the test server's, never AnkiWeb."
  (declare (indent 0))
  `(let ((endpoint (emacs-anki-elisp-sync-live-test--endpoint)))
     (if (getenv "EMACS_ANKI_REQUIRE_LIVE_SYNC")
         (should endpoint)
       (skip-unless endpoint))
     (let ((emacs-anki-sync-endpoint endpoint))
       (emacs-anki-loopback-guard-ensure-clean ,@body))))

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

(ert-deftest emacs-anki-elisp-sync-live-test-incremental-pulls-a-real-change ()
  "A note added by another client arrives here without a full download.

The round trip that matters: download a collection, have Anki's own client
push a new note to the same server, then sync incrementally and find the note
locally.  Everything before this test proves the shapes; this proves the
exchange."
  (emacs-anki-elisp-sync-live-test--with
    ;; Needs the bundled Anki to play the other client.
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-incr" t))
           (path (expand-file-name "collection.anki2" dir))
           (marker (format "pulled-%d" (random 100000))))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            ;; Establish the server first.  Against an empty one Anki's client
            ;; answers "full sync required" and uploads its whole collection,
            ;; which replaces the server's schema stamp -- so the next sync is
            ;; a full one and there is no incremental exchange to test.  The
            ;; case that matters is the ordinary one: a server that already
            ;; holds a collection, and a change arriving into it.
            (should (zerop (emacs-anki-elisp-sync-live-test--push-note "seed")))
            ;; Start from the server's copy.
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            ;; Anki's own client adds a note to the same server.
            (should (zerop (emacs-anki-elisp-sync-live-test--push-note marker)))
            ;; Pull it, incrementally.
            (cl-letf (((symbol-function 'emacs-anki--sync-credentials)
                       (lambda (&rest _) (list "probe" (copy-sequence "probe") nil)))
                      ((symbol-function 'display-buffer) #'ignore))
              (let ((reply (emacs-anki-elisp-dispatch
                            "sync_run" '((email . "probe") (password . "probe")))))
                (should (member (alist-get 'status reply) '("synced" "no-changes")))))
            ;; And it is here, readable through the ordinary search.
            (let ((found (emacs-anki-elisp-dispatch
                          "browser_search" `((query . ,marker)))))
              (should (> (alist-get 'total found) 0)))
            (emacs-anki-elisp-close))
        (delete-directory dir t)))))

(defun emacs-anki-elisp-sync-live-test--push-note (marker)
  "Have Anki's own client add a note carrying MARKER to the test server.
Returns the child process's exit status.  Uses the bundled interpreter, so it
needs no Anki installed on the machine running the tests."
  (let* ((root emacs-anki-elisp-sync-live-test--root)
         (python (expand-file-name "refs/anki-linux/python/bin/python3" root))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (endpoint (emacs-anki-elisp-sync-live-test--endpoint))
         (dir (make-temp-file "emacs-anki-live-push" t))
         (script (expand-file-name "push.py" dir)))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert (format "import os\nfrom anki.collection import Collection\n"))
            (insert (format "col = Collection(%S)\n"
                            (expand-file-name "collection.anki2" dir)))
            (insert (format "auth = col.sync_login('probe', 'probe', %S)\n" endpoint))
            ;; Take the server's copy if it has one; an empty server leaves
            ;; this client with its own fresh collection, which the upload
            ;; below then establishes.
            (insert "try:\n")
            (insert "    col.full_upload_or_download(auth=auth, server_usn=None, upload=False)\n")
            (insert "except Exception:\n")
            (insert "    pass\n")
            (insert "col.close()\n")
            (insert (format "col = Collection(%S)\n"
                            (expand-file-name "collection.anki2" dir)))
            (insert "auth = col.sync_login('probe', 'probe', " (format "%S" endpoint) ")\n")
            (insert "m = col.models.by_name('Basic')\n")
            (insert "n = col.new_note(m)\n")
            (insert (format "n['Front'] = %S\n" marker))
            (insert "n['Back'] = 'back'\n")
            (insert "col.add_note(n, col.decks.id('Pulled'))\n")
            ;; A server holding nothing answers "full sync required", and the
            ;; note would never arrive -- which made this test pass only when
            ;; something else had populated the server first.
            (insert "out = col.sync_collection(auth, True)\n")
            (insert "if out.required != 0:\n")
            (insert "    col.full_upload_or_download(auth=auth, server_usn=None, upload=True)\n")
            (insert "col.close()\n"))
          (let ((process-environment
                 (cons (concat "PYTHONPATH=" packages) process-environment)))
            (call-process python nil nil nil script)))
      (delete-directory dir t))))

(defun emacs-anki-elisp-sync-live-test--server-summary ()
  "Return what a second client finds on the test server, as a string.

A fresh client takes the server's whole collection and reports what is in it.
That is the assertion an upload actually needs: a request the server accepted
and data that arrived are different claims, and only another client can tell
them apart."
  (emacs-anki-elisp-sync-live-test--server-report
   (concat "print('revlog=%d cards=%d notes=%d'\n"
           "      % (col.db.scalar('select count(*) from revlog'),\n"
           "         col.db.scalar('select count(*) from cards'),\n"
           "         col.db.scalar('select count(*) from notes')))\n"
           "rows = col.db.all('select ease, factor from revlog')\n"
           "print('reviews=%s' % rows)\n")))

(defun emacs-anki-elisp-sync-live-test--server-report (report)
  "Download the test server's collection into a fresh client and run REPORT.
REPORT is Python run with `col' open on the downloaded collection; return
what it printed."
  (let* ((root emacs-anki-elisp-sync-live-test--root)
         (python (expand-file-name "refs/anki-linux/python/bin/python3" root))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (endpoint (emacs-anki-elisp-sync-live-test--endpoint))
         (dir (make-temp-file "emacs-anki-live-pull" t))
         (script (expand-file-name "pull.py" dir))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "from anki.collection import Collection\n")
            (insert (format "col = Collection(%S)\n" path))
            (insert (format "auth = col.sync_login('probe', 'probe', %S)\n" endpoint))
            (insert "col.full_upload_or_download(auth=auth, server_usn=None, upload=False)\n")
            (insert "col.close()\n")
            (insert (format "col = Collection(%S)\n" path))
            (insert report)
            (insert "col.close()\n"))
          (with-temp-buffer
            (let ((process-environment
                   (cons (concat "PYTHONPATH=" packages) process-environment)))
              (call-process python nil t nil script))
            (buffer-string)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-live-test-a-review-studied-here-reaches-the-server ()
  "A card answered in Emacs is on the server afterwards, and another client sees it.

This is the round trip the upload half exists for.  Before it, studying left
a collection that could not be synced at all.

The assertion is deliberately made from the other side.  `sync_run' reporting
that it sent three rows says only that this process believes it did; a second
client downloading the server's collection and finding the review there is
the thing a user actually depends on."
  (emacs-anki-elisp-sync-live-test--with
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-up" t))
           (path (expand-file-name "collection.anki2" dir)))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            ;; A server that already holds a collection, so there is an
            ;; incremental exchange to have.
            (should (zerop (emacs-anki-elisp-sync-live-test--push-note "seed")))
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            ;; Nothing of ours has reached the server yet.
            (should (string-match-p "revlog=0"
                                    (emacs-anki-elisp-sync-live-test--server-summary)))
            ;; Study one card here.  That is what makes rows nobody has.
            (let ((card (emacs-anki-elisp-dispatch "study_next" '((deckName . "")))))
              (should card)
              (emacs-anki-elisp-dispatch
               "study_answer" `((cardId . ,(alist-get 'cardId card)) (ease . 3))))
            (should (> (emacs-anki-elisp--pending-local-changes-p) 0))
            ;; Send it.
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should (equal (alist-get 'status reply) "synced"))
              (should (> (alist-get 'sent reply) 0)))
            ;; Nothing is waiting here any more.
            (should (null (emacs-anki-elisp--pending-local-changes-p)))
            (emacs-anki-elisp-close)
            ;; And the other side has it.
            (let ((summary (emacs-anki-elisp-sync-live-test--server-summary)))
              (should-not (string-match-p "revlog=0" summary))
              ;; The ease factor travelled too: a review carrying 0 there is
              ;; one written before the column was measured.
              ;; Ease 3 is the button that was pressed, and the factor is the
              ;; card's difficulty rescaled -- a review carrying 0 there is
              ;; one written before that column was measured.
              (should (string-match-p "reviews=\\[\\[3, [1-9][0-9]*\\]\\]" summary)))
            ;; And again, which is where the update-number bookkeeping shows.
            ;; The rows just sent carry the server's number; if they had been
            ;; left at -1 they would go up twice, and if they had been given
            ;; the next number instead this sync would skip the new review.
            (let ((card (emacs-anki-elisp-dispatch "study_next" '((deckName . "")))))
              (should card)
              (emacs-anki-elisp-dispatch
               "study_answer" `((cardId . ,(alist-get 'cardId card)) (ease . 4))))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should (equal (alist-get 'status reply) "synced"))
              ;; Exactly what the second answer touched: the card and its
              ;; review, and not the rows the first sync already sent.
              (should (= (alist-get 'sent reply) 2)))
            (emacs-anki-elisp-close)
            (should (string-match-p "revlog=2"
                                    (emacs-anki-elisp-sync-live-test--server-summary))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-sync-live-test-a-note-type-made-here-reaches-another-client ()
  "A note type created and used here arrives on the server with its note.

`note_type_ensure' writes the note type into the collection JSON with an
unsent update number; this checks the other end of that: a second client
downloads the server's collection and finds the note type with its fields,
templates and css, and the note filed under it."
  (emacs-anki-elisp-sync-live-test--with
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-nt" t))
           (path (expand-file-name "collection.anki2" dir))
           (spec '((name . "Live Palace")
                   (fields . ["Locus" "Item"])
                   (templates . [((name . "Card 1") (qfmt . "{{Locus}}")
                                  (afmt . "{{FrontSide}}<hr id=answer>{{Item}}"))])
                   (css . ".live {}"))))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (should (zerop (emacs-anki-elisp-sync-live-test--push-note "nt-seed")))
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            (emacs-anki-elisp-dispatch
             "note_create" `((deck . "Live") (noteTypeSpec . ,spec)
                             (fields . (("Locus" . "live-door") ("Item" . "apple")))))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should (equal (alist-get 'status reply) "synced")))
            (emacs-anki-elisp-close)
            (let ((report (emacs-anki-elisp-sync-live-test--server-report
                           (concat
                            "m = col.models.by_name('Live Palace')\n"
                            "print('MODEL', m and ([f['name'] for f in m['flds']],"
                            " [t['name'] for t in m['tmpls']], m['css']))\n"
                            "print('NOTE', col.db.list(\"select n.mid = ? from notes n"
                            " where n.sfld = 'live-door'\", m['id'] if m else 0))\n"))))
              (should (string-search "MODEL (['Locus', 'Item'], ['Card 1'], '.live {}')"
                                     report))
              (should (string-search "NOTE [1]" report))))
        (delete-directory dir t)))))

(defconst emacs-anki-elisp-sync-live-test--png-hex
  (concat "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
          "0000000a49444154789c6360000002000100ffff03000006000557bfabd4"
          "0000000049454e44ae426082")
  "A real one-pixel PNG, as hex.

Written by the pushing client and compared against afterwards.  A real image
rather than a text file on purpose: every interesting byte in it is above
127, which is where a reader that lets the archive through a character
decoder goes wrong while still producing a file.")

(defun emacs-anki-elisp-sync-live-test--png-bytes ()
  "Return the test image's bytes."
  (let ((hex emacs-anki-elisp-sync-live-test--png-hex)
        (out nil))
    (dotimes (i (/ (length hex) 2))
      (push (string-to-number (substring hex (* i 2) (+ (* i 2) 2)) 16) out))
    (apply #'unibyte-string (nreverse out))))

(defun emacs-anki-elisp-sync-live-test--push-media (marker)
  "Have Anki's own client put a note and an image on the test server.
Returns the child process's exit status."
  (let* ((root emacs-anki-elisp-sync-live-test--root)
         (python (expand-file-name "refs/anki-linux/python/bin/python3" root))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (endpoint (emacs-anki-elisp-sync-live-test--endpoint))
         (dir (make-temp-file "emacs-anki-live-media" t))
         (script (expand-file-name "push.py" dir)))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "import time\nfrom anki.collection import Collection\n")
            (insert (format "col = Collection(%S)\n"
                            (expand-file-name "collection.anki2" dir)))
            (insert (format "auth = col.sync_login('probe', 'probe', %S)\n" endpoint))
            (insert (format "open(col.media.dir() + '/%s.png', 'wb').write(bytes.fromhex(%S))\n"
                            marker emacs-anki-elisp-sync-live-test--png-hex))
            (insert "m = col.models.by_name('Basic')\n")
            (insert "n = col.new_note(m)\n")
            (insert (format "n['Front'] = '<img src=\"%s.png\">'\n" marker))
            (insert "n['Back'] = 'back'\n")
            (insert "col.add_note(n, col.decks.id('Pictures'))\n")
            (insert "out = col.sync_collection(auth, True)\n")
            (insert "if out.required != 0:\n")
            (insert "    col.full_upload_or_download(auth=auth, server_usn=None, upload=True)\n")
            (insert "col.sync_media(auth)\n")
            (insert "for _ in range(60):\n")
            (insert "    if not col.media_sync_status().active:\n")
            (insert "        break\n")
            (insert "    time.sleep(0.25)\n")
            (insert "col.close()\n"))
          (let ((process-environment
                 (cons (concat "PYTHONPATH=" packages) process-environment)))
            (call-process python nil nil nil script)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-live-test-an-image-arrives-with-its-bytes ()
  "An image on the server is on disk here afterwards, byte for byte.

Present is not the same as correct.  A reader that drops the last byte of
every entry, or that lets the archive through a character decoder, passes
`the file exists' and fails only when somebody looks at the picture -- so the
comparison is against the bytes the other client wrote, not against the
filename."
  (emacs-anki-elisp-sync-live-test--with
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-pic" t))
           (path (expand-file-name "collection.anki2" dir))
           (marker (format "pic%d" (random 100000))))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (should (zerop (emacs-anki-elisp-sync-live-test--push-media marker)))
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            ;; The collection is current and the image is not here: exactly
            ;; the case a media sync exists for.
            (should-not (file-exists-p
                         (expand-file-name (concat "collection.media/" marker ".png")
                                           dir)))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should-not (alist-get 'mediaError reply))
              (should (> (alist-get 'mediaDownloaded reply) 0)))
            (emacs-anki-elisp-close)
            (let ((file (expand-file-name (concat "collection.media/" marker ".png")
                                          dir)))
              (should (file-exists-p file))
              (with-temp-buffer
                (set-buffer-multibyte nil)
                (insert-file-contents-literally file)
                (should (equal (buffer-string)
                               (emacs-anki-elisp-sync-live-test--png-bytes))))))
        (delete-directory dir t)))))

(defun emacs-anki-elisp-sync-live-test--media-on-the-server (name)
  "Return the SHA-1 of NAME as Anki's own client finds it, or \"missing\".

A fresh client takes the server's collection and its media, then reports what
it has.  That is the assertion an upload needs: a request the server accepted
and a file another device can open are different claims."
  (let* ((root emacs-anki-elisp-sync-live-test--root)
         (python (expand-file-name "refs/anki-linux/python/bin/python3" root))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (endpoint (emacs-anki-elisp-sync-live-test--endpoint))
         (dir (make-temp-file "emacs-anki-live-mpull" t))
         (script (expand-file-name "pull.py" dir))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "import hashlib, os, time\n")
            (insert "from anki.collection import Collection\n")
            (insert (format "col = Collection(%S)\n" path))
            (insert (format "auth = col.sync_login('probe', 'probe', %S)\n" endpoint))
            (insert "col.full_upload_or_download(auth=auth, server_usn=None, upload=False)\n")
            (insert "col.close()\n")
            (insert (format "col = Collection(%S)\n" path))
            (insert (format "auth = col.sync_login('probe', 'probe', %S)\n" endpoint))
            (insert "col.sync_media(auth)\n")
            (insert "for _ in range(80):\n")
            (insert "    if not col.media_sync_status().active:\n")
            (insert "        break\n")
            (insert "    time.sleep(0.25)\n")
            (insert (format "p = os.path.join(col.media.dir(), %S)\n" name))
            (insert "if os.path.exists(p):\n")
            (insert "    print(hashlib.sha1(open(p,'rb').read()).hexdigest())\n")
            (insert "else:\n")
            (insert "    print('missing')\n")
            (insert "col.close()\n"))
          (with-temp-buffer
            (let ((process-environment
                   (cons (concat "PYTHONPATH=" packages) process-environment)))
              (call-process python nil t nil script))
            (string-trim (car (last (split-string (buffer-string) "\n" t))))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-live-test-an-image-put-here-reaches-the-server ()
  "A file copied into this backend's media folder reaches the other devices.

The mirror of the download test, and the case media upload exists for:
nothing here creates an image, so a user puts one in by hand.  The assertion
is made from Anki's side -- its own client pulls the media down and the file
it ends up with hashes to the same thing this one wrote."
  (emacs-anki-elisp-sync-live-test--with
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-up-pic" t))
           (path (expand-file-name "collection.anki2" dir))
           (name (format "sent%d.png" (random 100000)))
           (bytes (emacs-anki-elisp-sync-live-test--png-bytes)))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (should (zerop (emacs-anki-elisp-sync-live-test--push-note "seed")))
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            ;; The user copies an image in.
            (let ((media-dir (expand-file-name "collection.media" dir))
                  (coding-system-for-write 'binary))
              (make-directory media-dir t)
              (with-temp-file (expand-file-name name media-dir)
                (set-buffer-multibyte nil)
                (insert bytes)))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should-not (alist-get 'mediaError reply))
              (should (= (alist-get 'mediaUploaded reply) 1)))
            (emacs-anki-elisp-close)
            ;; And Anki has it, with the bytes this side wrote.
            (should (equal (emacs-anki-elisp-sync-live-test--media-on-the-server name)
                           (secure-hash 'sha1 bytes))))
        (delete-directory dir t)))))

(ert-deftest emacs-anki-elisp-sync-live-test-a-file-too-big-for-the-socket-put-here-reaches-the-server ()
  "A media upload whose body the socket cannot hold reaches the server whole.
The request is opened without waiting and url.el writes the body from its own
sentinel, which blocks while the socket is full; 5 MiB is more than the 4 MiB
a loopback socket's send buffer takes.  The server's own client then finds the
file, byte for byte."
  (emacs-anki-elisp-sync-live-test--with
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-up-big" t))
           (path (expand-file-name "collection.anki2" dir))
           (name (format "big%d.png" (random 100000)))
           (block (apply #'unibyte-string (cl-loop repeat 4096 collect (random 256))))
           (bytes (apply #'concat (make-list (* 5 256) block))))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (should (zerop (emacs-anki-elisp-sync-live-test--push-note "seed")))
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            (let ((media-dir (expand-file-name "collection.media" dir))
                  (coding-system-for-write 'binary))
              (make-directory media-dir t)
              (with-temp-file (expand-file-name name media-dir)
                (set-buffer-multibyte nil)
                (insert bytes)))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should-not (alist-get 'mediaError reply))
              (should (= (alist-get 'mediaUploaded reply) 1)))
            (emacs-anki-elisp-close)
            (should (equal (emacs-anki-elisp-sync-live-test--media-on-the-server name)
                           (secure-hash 'sha1 bytes))))
        (delete-directory dir t)))))

(defun emacs-anki-elisp-sync-live-test--push-bulk-media (marker count size)
  "Have Anki's own client put COUNT random files of SIZE bytes on the test server.
The files are named MARKER-N.png.  Return an alist of (NAME . SHA1) for what
was written, or nil when the child failed."
  (let* ((root emacs-anki-elisp-sync-live-test--root)
         (python (expand-file-name "refs/anki-linux/python/bin/python3" root))
         (packages (expand-file-name "refs/anki-linux/app_packages" root))
         (endpoint (emacs-anki-elisp-sync-live-test--endpoint))
         (dir (make-temp-file "emacs-anki-live-bulk" t))
         (script (expand-file-name "push.py" dir)))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "import hashlib, os, time\nfrom anki.collection import Collection\n")
            (insert (format "col = Collection(%S)\n" (expand-file-name "collection.anki2" dir)))
            (insert (format "auth = col.sync_login('probe', 'probe', %S)\n" endpoint))
            (insert (format "for n in range(%d):\n" count))
            (insert (format "    data = os.urandom(%d)\n" size))
            (insert (format "    name = '%s-%%d.png' %% n\n" marker))
            (insert "    open(col.media.dir() + '/' + name, 'wb').write(data)\n")
            (insert "    print(name, hashlib.sha1(data).hexdigest())\n")
            (insert "m = col.models.by_name('Basic')\n")
            (insert "n = col.new_note(m)\n")
            (insert "n['Front'] = 'bulk'\n")
            (insert "n['Back'] = 'back'\n")
            (insert "col.add_note(n, col.decks.id('Pictures'))\n")
            (insert "out = col.sync_collection(auth, True)\n")
            (insert "if out.required != 0:\n")
            (insert "    col.full_upload_or_download(auth=auth, server_usn=None, upload=True)\n")
            (insert "col.sync_media(auth)\n")
            (insert "for _ in range(240):\n")
            (insert "    if not col.media_sync_status().active:\n")
            (insert "        break\n")
            (insert "    time.sleep(0.25)\n")
            (insert "col.close()\n"))
          (with-temp-buffer
            (let ((process-environment
                   (cons (concat "PYTHONPATH=" packages) process-environment)))
              (call-process python nil (list t nil) nil script))
            (cl-loop for line in (split-string (buffer-string) "\n" t)
                     when (string-match "\\`\\(\\S-+\\.png\\) \\([0-9a-f]\\{40\\}\\)\\'" line)
                     collect (cons (match-string 1 line) (match-string 2 line)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-sync-live-test-media-too-big-for-one-archive-all-arrives ()
  "Media the server cannot send in one archive still arrives, every file.
Anki's server stops filling a `downloadFiles' archive at about 3 MiB, so a
request for six files of 1 MiB is answered with three of them.  Dropping the
whole batch after reading that archive left the other three out for good, and
the sanity check that follows failed on every sync."
  (emacs-anki-elisp-sync-live-test--with
    (skip-unless (file-executable-p
                  (expand-file-name "refs/anki-linux/python/bin/python3"
                                    emacs-anki-elisp-sync-live-test--root)))
    (let* ((dir (make-temp-file "emacs-anki-live-bulk-here" t))
           (path (expand-file-name "collection.anki2" dir))
           (marker (format "bulk%d" (random 100000)))
           (written (emacs-anki-elisp-sync-live-test--push-bulk-media marker 6 1048576)))
      (unwind-protect
          (let ((emacs-anki-backend 'emacs-anki)
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (should (= (length written) 6))
            (let ((key (emacs-anki-elisp-sync-login "probe" "probe")))
              (emacs-anki-elisp-sync-download
               key (emacs-anki-elisp-sync-session-key) path))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "probe") (password . "probe")))))
              (should-not (alist-get 'mediaError reply))
              (should (>= (alist-get 'mediaDownloaded reply) 6)))
            (emacs-anki-elisp-close)
            (pcase-dolist (`(,name . ,sha1) written)
              (let ((file (expand-file-name (concat "collection.media/" name) dir)))
                (should (file-exists-p file))
                (with-temp-buffer
                  (set-buffer-multibyte nil)
                  (insert-file-contents-literally file)
                  (should (equal (secure-hash 'sha1 (buffer-string)) sha1))))))
        (delete-directory dir t)))))

(provide 'emacs-anki-elisp-sync-live-test)
;;; emacs-anki-elisp-sync-live-test.el ends here
