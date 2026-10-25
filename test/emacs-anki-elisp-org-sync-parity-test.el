;;; emacs-anki-elisp-org-sync-parity-test.el --- Backend parity gate -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/specs/2026-09-15-org-anki-sync-state-design.md
;;
;; CRITICAL-R9-1 (round 9 independent review): every other org-sync test in
;; this suite drives `emacs-anki--org-sync-run-entries' through a hand-rolled
;; RPC mock that answers `notes_info' with nothing more than "unexpected
;; matrix rpc" -- so none of them ever noticed that the pure Emacs backend
;; (`emacs-anki-backend' = `emacs-anki') does not implement `notes_info' or
;; `browser_card' at all.  The M6 conflict check
;; (`emacs-anki--org-sync-entry-anki-conflict-p') fails safe when it cannot
;; re-fetch a note's current Anki-side hash, which is the right call for a
;; genuinely unconfirmable check -- but under the pure Emacs backend that
;; check was NEVER confirmable, so every update after a note's first sync
;; was refused as an unresolved conflict forever, on a backend where nothing
;; on the Anki side had actually changed.
;;
;; This file is the "backend parity gate" the round 9 review asked for: it
;; runs the create -> update -> conflict-refuse round trip through the REAL
;; `emacs-anki-elisp-dispatch', against a real schema-11 collection, using
;; only the RPCs `emacs-anki-elisp--implemented' actually serves -- no RPC
;; mock stands between this test and the backend, so a gap like the one
;; above cannot hide behind a mock that answers a question the real backend
;; was never asked.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-org-sync-parity-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-org-sync-parity-test--root)))
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)
(require 'emacs-anki-loopback-guard)

(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))

(defmacro emacs-anki-elisp-org-sync-parity-test--with (var &rest body)
  "Run BODY with VAR bound to a fresh schema-11 collection path, the pure
Emacs backend selected, and no other backend's RPC mocked out: every
`emacs-anki--rpc' call BODY makes goes to the real
`emacs-anki-elisp-dispatch'."
  (declare (indent 1))
  `(let* ((,var (emacs-anki-elisp-fixture-make 11))
          (emacs-anki-backend 'emacs-anki)
          (emacs-anki-collection-path ,var)
          (emacs-anki-elisp--db nil))
     (unwind-protect (progn ,@body)
       (emacs-anki-elisp-close)
       (when (file-exists-p ,var) (delete-file ,var)))))

(defmacro emacs-anki-elisp-org-sync-parity-test--with-notes-info-fallback (var &rest body)
  "Like `--with', with the pure backend NOT serving `browser_card'.

Two tests below pin the `notes_info'-based re-fetch `emacs-anki--org-sync-fetch-
import-hash' falls back to when `browser_card' is unsupported.  They were
written when the pure backend served no `browser_card'; it serves one now, so
they say so explicitly instead of relying on a gap that has been filled.  Only
the dispatch table is narrowed -- nothing is stubbed."
  (declare (indent 1))
  `(let ((emacs-anki-elisp--implemented
          (cl-remove "browser_card" emacs-anki-elisp--implemented
                     :key #'car :test #'equal)))
     (emacs-anki-elisp-org-sync-parity-test--with ,var ,@body)))

(defun emacs-anki-elisp-org-sync-parity-test--give-basic-a-template ()
  "Give the fixture's Basic note type the template a real one always has.
`browser_card' renders the card, and the fixture's Basic has none to render."
  (sqlite-execute
   (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
   "update col set models = ?"
   (list (concat "{\"7\":{\"id\":7,\"name\":\"Basic\",\"did\":null,\"type\":0,"
                 "\"latexsvg\":false,\"css\":\"\","
                 "\"flds\":[{\"name\":\"Front\",\"ord\":0,\"sticky\":false},"
                 "{\"name\":\"Back\",\"ord\":1,\"sticky\":false}],"
                 "\"tmpls\":[{\"name\":\"Card 1\",\"ord\":0,\"qfmt\":\"{{Front}}\","
                 "\"afmt\":\"{{FrontSide}}<hr id=answer>{{Back}}\"}]}}"))))

(defun emacs-anki-elisp-org-sync-parity-test--insert-note (front back)
  (insert (format "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\n%s\n** Back\n%s\n"
                  front back)))

(defun emacs-anki-elisp-org-sync-parity-test--set-back (text)
  "Replace the `Back' subheading's body in the current buffer with TEXT."
  (goto-char (point-min))
  (re-search-forward "^\\*+ Back$")
  (forward-line 1)
  (let ((start (point)))
    (goto-char (point-max))
    (delete-region start (point))
    (insert text "\n")))

(defun emacs-anki-elisp-org-sync-parity-test--note-id ()
  (goto-char (point-min))
  (org-back-to-heading t)
  (emacs-anki--org-entry-note-id (org-entry-get (point) "ANKI_NOTE_ID")))

(ert-deftest emacs-anki-elisp-org-sync-parity-test-create-then-repeated-update-succeeds ()
  "CRITICAL-R9-1: a note synced once must still be updatable on its second,
third and fourth sync under the pure Emacs backend, with no manual
`emacs-anki-org-accept-local-state' recovery needed in between -- the
regression this pins is that it was NOT, because `notes_info' being
unimplemented left the M6 conflict check permanently unable to confirm
Anki was unchanged."
  (emacs-anki-elisp-org-sync-parity-test--with path
    (with-temp-buffer
      (org-mode)
      (emacs-anki-elisp-org-sync-parity-test--insert-note "Q" "A")
      (let ((create-result (emacs-anki--org-sync-run-entries
                            (emacs-anki--org-collect-entries 'file))))
        (should (= 1 (plist-get create-result :created)))
        (should (= 0 (plist-get create-result :failed))))
      (dotimes (i 3)
        (emacs-anki-elisp-org-sync-parity-test--set-back (format "A edit %d" i))
        (let ((result (emacs-anki--org-sync-run-entries
                       (emacs-anki--org-collect-entries 'file))))
          (should (= 1 (plist-get result :updated)))
          (should (= 0 (plist-get result :failed)))))
      (let* ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id))
             (info (car (emacs-anki-elisp-dispatch "notes_info" `((notes . (,note-id)))))))
        (should (string-search
                 "A edit 2"
                 (alist-get 'value (alist-get 'Back (alist-get 'fields info)))))))))

(ert-deftest emacs-anki-elisp-org-sync-parity-test-anki-side-edit-is-refused-not-overwritten ()
  "CRITICAL-R9-1 / M6: when the note's Anki-side fields changed since the
last agreed sync AND the org text was also edited, sync must refuse to
push -- not silently overwrite the Anki-side edit -- using only the RPCs
`emacs-anki-elisp--implemented' actually serves.  This is the
\"conflict-refuse\" leg of the backend parity gate."
  (emacs-anki-elisp-org-sync-parity-test--with path
    (with-temp-buffer
      (org-mode)
      (emacs-anki-elisp-org-sync-parity-test--insert-note "Q" "A")
      (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))
      (let ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id)))
        ;; An edit made on the Anki side, not through org -- the same as
        ;; the desktop app or a review session touching the note directly.
        (emacs-anki-elisp-dispatch
         "note_update" `((noteId . ,note-id) (fields . (("Back" . "A from Anki"))))))
      (emacs-anki-elisp-org-sync-parity-test--set-back "A edited in org too")
      (let ((result (emacs-anki--org-sync-run-entries
                     (emacs-anki--org-collect-entries 'file))))
        (should (= 0 (plist-get result :updated)))
        (should (= 1 (plist-get result :failed)))
        (should (cl-some (lambda (msg) (string-search "has changed in Anki" msg))
                         (plist-get result :errors))))
      ;; The org text itself is untouched -- the local edit was refused
      ;; from pushing, not discarded.
      (should (string-search "A edited in org too" (buffer-string)))
      ;; And Anki's own value was not clobbered by the refused push.
      (let* ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id))
             (info (car (emacs-anki-elisp-dispatch "notes_info" `((notes . (,note-id)))))))
        (should (equal (alist-get 'value (alist-get 'Back (alist-get 'fields info)))
                       "A from Anki"))))))

(ert-deftest emacs-anki-elisp-org-sync-parity-test-accept-local-state-recovers-an-anki-edited-conflict ()
  "CRITICAL-R10-1 (reviewer probe-d.el, scenario D1): `browser_card' is
unimplemented under the pure Emacs backend, so
`emacs-anki-org-accept-local-state's re-fetch of the note's current
Anki-side value used to fail every time, silently -- the surrounding
`condition-case' swallowed the resulting `emacs-anki-unsupported'
signal, and the caller treated nil the same as \"nothing needed
re-fetching\".  The command still printed \"Accepted...\" and left
`ANKI_IMPORT_HASH' exactly where it was, so the very next sync refused
again with the same `anki-edited' conflict -- forever, with no escape
the pure Emacs backend could actually take.  Now that
`emacs-anki--org-sync-fetch-import-hash' falls back to the same
`notes_info'-based re-fetch the batch prefetch already uses, the
baseline must actually move, and sync must actually converge."
  (emacs-anki-elisp-org-sync-parity-test--with-notes-info-fallback path
    (with-temp-buffer
      (org-mode)
      (emacs-anki-elisp-org-sync-parity-test--insert-note "Q" "A")
      (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))
      (let ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id)))
        (emacs-anki-elisp-dispatch
         "note_update" `((noteId . ,note-id) (fields . (("Back" . "ANKI SIDE"))))))
      (emacs-anki-elisp-org-sync-parity-test--set-back "ORG SIDE")
      (let ((refused (emacs-anki--org-sync-run-entries
                      (emacs-anki--org-collect-entries 'file))))
        (should (= 1 (plist-get refused :failed))))
      (goto-char (point-min))
      (org-back-to-heading t)
      (let ((hash-before (org-entry-get (point) "ANKI_IMPORT_HASH")))
        (call-interactively 'emacs-anki-org-accept-local-state)
        (goto-char (point-min))
        (org-back-to-heading t)
        ;; CRITICAL-R10-1's own claim: the baseline must actually have
        ;; moved to reflect Anki's real current value, not stayed put.
        (should-not (equal hash-before (org-entry-get (point) "ANKI_IMPORT_HASH"))))
      (dotimes (_ 2)
        (let ((result (emacs-anki--org-sync-run-entries
                       (emacs-anki--org-collect-entries 'file))))
          (should (= 0 (plist-get result :failed)))))
      (should (string-search "ORG SIDE" (buffer-string)))
      (let* ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id))
             (info (car (emacs-anki-elisp-dispatch "notes_info" `((notes . (,note-id)))))))
        (should (string-search
                 "ORG SIDE"
                 (alist-get 'value (alist-get 'Back (alist-get 'fields info)))))))))

(ert-deftest emacs-anki-elisp-org-sync-parity-test-accept-local-state-migrates-an-untagged-legacy-baseline ()
  "CRITICAL-R10-1 (reviewer probe-d.el, scenario D3): the MAJOR-R8-3
untagged-legacy migration path also relies on
`emacs-anki-org-accept-local-state' re-fetching a real baseline under
the pure Emacs backend -- before this fix, the same swallowed
`browser_card' failure left the baseline untagged (and every sync
still refused with `untagged-legacy') even after the command reported
success."
  (emacs-anki-elisp-org-sync-parity-test--with-notes-info-fallback path
    (with-temp-buffer
      (org-mode)
      (emacs-anki-elisp-org-sync-parity-test--insert-note "Q" "A")
      (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))
      (goto-char (point-min))
      (org-back-to-heading t)
      (let ((stored (org-entry-get (point) "ANKI_IMPORT_HASH")))
        (org-entry-put (point) "ANKI_IMPORT_HASH"
                       (replace-regexp-in-string "\\`v[0-9]+:" "" stored)))
      (emacs-anki-elisp-org-sync-parity-test--set-back "ORG EDIT")
      (let ((refused (emacs-anki--org-sync-run-entries
                      (emacs-anki--org-collect-entries 'file))))
        (should (= 1 (plist-get refused :failed))))
      (goto-char (point-min))
      (org-back-to-heading t)
      (call-interactively 'emacs-anki-org-accept-local-state)
      (goto-char (point-min))
      (org-back-to-heading t)
      (should (string-prefix-p "v2:" (org-entry-get (point) "ANKI_IMPORT_HASH")))
      (let ((result (emacs-anki--org-sync-run-entries
                     (emacs-anki--org-collect-entries 'file))))
        (should (= 0 (plist-get result :failed)))
        (should (= 1 (plist-get result :updated)))))))

(ert-deftest emacs-anki-elisp-org-sync-parity-test-accept-local-state-refuses-rather-than-silently-succeeding-when-the-note-is-gone ()
  "CRITICAL-R10-1: when a re-fetch a field edit genuinely needs is
attempted -- a numeric note id, a style the hash re-fetch supports --
and still cannot resolve the note at all (deleted in Anki, the same as
the M6 conflict check's own `unresolved' case), `accept-local-state'
must say so and leave `ANKI_IMPORT_HASH'/`ANKI_ORG_FINGERPRINT' alone,
not print \"Accepted...\" over a baseline that never moved.  This is
distinct from `field-edited' being false, or the style being one the
hash re-fetch does not support at all -- both of which correctly stay
silent, since no re-fetch was ever attempted for them."
  (emacs-anki-elisp-org-sync-parity-test--with path
    (with-temp-buffer
      (org-mode)
      (emacs-anki-elisp-org-sync-parity-test--insert-note "Q" "A")
      (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))
      (let ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id)))
        (emacs-anki-elisp-dispatch "notes_delete" `((noteIds . (,note-id)))))
      (emacs-anki-elisp-org-sync-parity-test--set-back "ORG EDIT")
      (goto-char (point-min))
      (org-back-to-heading t)
      (let ((hash-before (org-entry-get (point) "ANKI_IMPORT_HASH"))
            (fingerprint-before (org-entry-get (point) "ANKI_ORG_FINGERPRINT")))
        (should-error (call-interactively 'emacs-anki-org-accept-local-state)
                      :type 'user-error)
        (goto-char (point-min))
        (org-back-to-heading t)
        (should (equal hash-before (org-entry-get (point) "ANKI_IMPORT_HASH")))
        (should (equal fingerprint-before
                       (org-entry-get (point) "ANKI_ORG_FINGERPRINT")))))))

(ert-deftest emacs-anki-elisp-org-sync-parity-test-accept-local-state-recovers-through-browser-card ()
  "With `browser_card' served -- as it is now -- `accept-local-state' re-fetches
the note's Anki-side value through it, the baseline moves, and sync converges.
This is the path a real collection takes; the `notes_info' fallback above is
what a backend without `browser_card' takes."
  (emacs-anki-elisp-org-sync-parity-test--with path
    (emacs-anki-elisp-org-sync-parity-test--give-basic-a-template)
    (should (emacs-anki-backend-supports-p "browser_card"))
    (with-temp-buffer
      (org-mode)
      (emacs-anki-elisp-org-sync-parity-test--insert-note "Q" "A")
      (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))
      (let ((note-id (emacs-anki-elisp-org-sync-parity-test--note-id)))
        (emacs-anki-elisp-dispatch
         "note_update" `((noteId . ,note-id) (fields . (("Back" . "ANKI SIDE"))))))
      (emacs-anki-elisp-org-sync-parity-test--set-back "ORG SIDE")
      (should (= 1 (plist-get (emacs-anki--org-sync-run-entries
                               (emacs-anki--org-collect-entries 'file))
                              :failed)))
      (goto-char (point-min))
      (org-back-to-heading t)
      (let ((hash-before (org-entry-get (point) "ANKI_IMPORT_HASH")))
        (call-interactively 'emacs-anki-org-accept-local-state)
        (goto-char (point-min))
        (org-back-to-heading t)
        (should-not (equal hash-before (org-entry-get (point) "ANKI_IMPORT_HASH"))))
      (dotimes (_ 2)
        (should (= 0 (plist-get (emacs-anki--org-sync-run-entries
                                 (emacs-anki--org-collect-entries 'file))
                                :failed))))
      (should (string-search "ORG SIDE" (buffer-string))))))

(provide 'emacs-anki-elisp-org-sync-parity-test)
;;; emacs-anki-elisp-org-sync-parity-test.el ends here
