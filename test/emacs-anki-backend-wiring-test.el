;;; emacs-anki-backend-wiring-test.el --- Backend reachability and ownership -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;;
;; Three review lenses each found the same shape of defect: the code exists and
;; nothing reaches it.  These tests are about reachability and ownership rather
;; than about what any single function computes.
;;
;; The ownership ones matter more than they look.  Nothing writes through the
;; native backend yet, so a stale handle cannot corrupt anything today.  It can
;; the moment Phase 4 lands, and by then the missing release is old code that
;; looks deliberate.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-elisp-fixture)
(require 'emacs-anki-loopback-guard)

;;; Reachability

(ert-deftest emacs-anki-backend-wiring-test-absorbed-modules-are-reachable ()
  "Loading `emacs-anki' is enough to reach every module absorbed into it.

A module that is written, tested and never required is a feature that exists
in its own test file and nowhere a user can get to it.  Each of these arrived
as its own slice, and each one is reachable only because `emacs-anki' pulls
it in -- an autoload cookie does nothing for someone who loaded this package
from a directory rather than installing it."
  ;; What a user types.
  (dolist (command '(emacs-anki-palace-open
                     emacs-anki-palace-bind-at-point
                     emacs-anki-connect-start
                     emacs-anki-connect-stop
                     emacs-anki-ir-lookup
                     emacs-anki-study-uncover-next
                     emacs-anki-study-uncover-answer))
    (should (fboundp command))
    (should (commandp command)))
  ;; What the study path calls.  Not a command -- nobody invokes a reveal
  ;; record by hand -- but just as dead if `emacs-anki' does not pull it in.
  (dolist (fn '(emacs-anki-ovcloze-record-reveal
                emacs-anki-ovcloze-revealed-ordinals))
    (should (fboundp fn))))

(ert-deftest emacs-anki-backend-wiring-test-lookup-has-a-key ()
  "Looking a term up while reading is bound in the mode that reads.

It was defined and bound nowhere, which is the same defect as not being
required: reachable in principle, unreachable in practice."
  (with-temp-buffer
    (emacs-anki-ir-reading-mode)
    (should (eq (key-binding (kbd "C-c i l")) #'emacs-anki-ir-lookup))))


(ert-deftest emacs-anki-backend-wiring-test-native-is-reachable ()
  "Selecting the Emacs backend reaches it, rather than reporting it absent.
Loading `emacs-anki' alone must be enough: a user who sets the option from
Customize never requires anything by hand."
  (let ((emacs-anki-backend 'emacs-anki))
    (should (emacs-anki--rpc "bridge_ping"))))

(ert-deftest emacs-anki-backend-wiring-test-offered-choices-all-work ()
  "Every backend the option offers in Customize can actually serve a request."
  (dolist (choice (cdr (get 'emacs-anki-backend 'custom-type)))
    (let ((emacs-anki-backend (car (last choice))))
      (cl-letf (((symbol-function 'emacs-anki--request) (lambda (&rest _) t)))
        ;; Must not signal "not installed": either it answers or it refuses a
        ;; specific API, but the backend itself has to exist.
        (should (condition-case err (progn (emacs-anki--rpc "bridge_ping") t)
                  (emacs-anki-unsupported
                   (not (string-match-p "not installed"
                                        (format "%s" (cdr err)))))))))))

;;; Ownership

(ert-deftest emacs-anki-backend-wiring-test-switch-releases-collection ()
  "Changing the backend releases the collection the old one held."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (let ((emacs-anki-collection-path path))
          (customize-set-variable 'emacs-anki-backend 'emacs-anki)
          (emacs-anki--rpc "config_get")
          (should (emacs-anki-elisp--db))
          (customize-set-variable 'emacs-anki-backend 'anki-native)
          (should-not emacs-anki-elisp--db))
      (customize-set-variable 'emacs-anki-backend 'anki-native)
      (delete-file path))))

(ert-deftest emacs-anki-backend-wiring-test-path-change-reopens ()
  "Pointing at another collection serves that one, not the one already held."
  (let ((a (emacs-anki-elisp-fixture-make 11))
        (b (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (let ((emacs-anki-backend 'emacs-anki))
          (let ((emacs-anki-collection-path a))
            (should (equal (alist-get 'collectionPath (emacs-anki--rpc "config_get")) a)))
          (let ((emacs-anki-collection-path b))
            (should (equal (alist-get 'collectionPath (emacs-anki--rpc "config_get")) b))))
      (emacs-anki-elisp-close)
      (delete-file a)
      (delete-file b))))

(ert-deftest emacs-anki-backend-wiring-test-bridge-not-started-for-native ()
  "A command needing a collection starts the bridge only for the bridge backend."
  (let ((started 0))
    (cl-letf (((symbol-function 'emacs-anki-start) (lambda () (cl-incf started))))
      (let ((emacs-anki-backend 'emacs-anki))
        (emacs-anki--ensure-backend-ready)
        (should (= started 0)))
      (let ((emacs-anki-backend 'anki-native))
        (emacs-anki--ensure-backend-ready)
        (should (= started 1))))))

(ert-deftest emacs-anki-backend-wiring-test-setq-path-is-enforced ()
  "Ownership holds on the assignment path the README actually recommends.
A `:set' handler only runs for `customize-set-variable'; plain `setq' walks
past it, and `setq' is what every other option in this README is set with.
Enforcement therefore has to sit where requests are served."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (let ((emacs-anki-collection-path path))
          (setq emacs-anki-backend 'emacs-anki)
          (emacs-anki--rpc "config_get")
          (should emacs-anki-elisp--db)
          ;; The bypassing assignment, then a request through the other backend.
          (setq emacs-anki-backend 'anki-native)
          (cl-letf (((symbol-function 'emacs-anki--request) (lambda (&rest _) 'ok)))
            (emacs-anki--rpc "config_get"))
          (should-not emacs-anki-elisp--db))
      (setq emacs-anki-backend 'anki-native)
      (emacs-anki-elisp-close)
      (delete-file path))))

(ert-deftest emacs-anki-backend-wiring-test-refuses-while-bridge-holds-it ()
  "The Emacs backend refuses while the bridge process still holds a collection.
Closing the bridge from inside a read would abort a sync that is in flight,
so the request is refused and the user is told what to close."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (let ((emacs-anki-backend 'emacs-anki)
              (emacs-anki-collection-path path))
          (cl-letf (((symbol-function 'emacs-anki--process-live-p) (lambda () t)))
            (let ((msg (cadr (should-error (emacs-anki--rpc "config_get")
                                           :type 'user-error))))
              (should (string-match-p "emacs-anki-stop" msg)))))
      (emacs-anki-elisp-close)
      (delete-file path))))

(ert-deftest emacs-anki-backend-wiring-test-lazy-load-survives-unbinding ()
  "A dispatch recovers when the feature is loaded but the entry point is gone.
`require' is a no-op once the feature is present, so guarding on `featurep'
would leave the backend permanently refusing after anything unbound the
function -- which `cl-letf' does on exit when the symbol started unbound."
  (require 'emacs-anki-elisp)
  (let ((emacs-anki-backend 'emacs-anki))
    (cl-letf (((symbol-function 'emacs-anki-elisp-dispatch) nil))
      (fmakunbound 'emacs-anki-elisp-dispatch)
      (should (emacs-anki--rpc "bridge_ping")))))

(ert-deftest emacs-anki-backend-wiring-test-sync-refuses-before-asking ()
  "A sync that will be refused is refused before the password is asked for.

Gating the bridge process is not enough: the command kept running and the
credential prompt sits ahead of the refusal, so the user typed an AnkiWeb
password for an operation that was never going to run.

The Emacs backend can sync now, so the refusal that still has to come first
is the endpoint gate: with AnkiWeb unverified, nothing goes out, and asking
for a password on behalf of a request that never leaves is the same defect."
  (require 'emacs-anki-elisp-sync)
  (let ((asked nil))
    (cl-letf (((symbol-function 'emacs-anki--sync-credentials)
               (lambda (&rest _) (setq asked t) (list "a@b.c" "secret" nil))))
      (let ((emacs-anki-backend 'emacs-anki)
            (emacs-anki-sync-endpoint "https://sync.ankiweb.net/")
            (emacs-anki-sync-ankiweb-verified nil))
        (should-error (emacs-anki-sync-start) :type 'emacs-anki-sync-failed)
        (should-not asked)))))

(ert-deftest emacs-anki-backend-wiring-test-menu-offers-what-works ()
  "The dashboard offers the commands the active backend can actually serve.

Asserted on the entries the help line is built from, not on a helper that
only the test calls: a helper nothing renders can stay right while the line
the user reads goes wrong."
  (let* ((keys (lambda (backend)
                 (let ((emacs-anki-backend backend))
                   (mapcar #'car (emacs-anki--menu-hint-entries
                                  'emacs-anki-home-mode)))))
         (native (funcall keys 'emacs-anki))
         (bridge (funcall keys 'anki-native)))
    (should (member "d" bridge))
    (should (member "r" bridge))
    (should (member "d" native))
    ;; Studying is served by the Emacs backend now, so it is offered.
    (should (member "r" native))
    ;; The plugin list still needs the bridge, and is not offered without it.
    (should (member "p" bridge))
    (should-not (member "p" native))
    (should (< (length native) (length bridge)))))

(ert-deftest emacs-anki-backend-wiring-test-hint-never-leaves-a-label-alone ()
  "Filtering the help line drops a key and its label together, or neither.

The hint reads `[B] browse [P] custom-study\=': strictly alternating key and
label.  Dropping the key alone leaves `custom-study\=' sitting in the line with
nothing to press, which is a worse answer than the overstatement the filter
was added to remove -- the user can no longer even tell what the word was."
  (dolist (mode '(emacs-anki-decks-mode emacs-anki-deck-mode
                  emacs-anki-study-mode emacs-anki-browser-mode
                  emacs-anki-home-mode))
    (dolist (backend '(anki-native emacs-anki))
      (let* ((emacs-anki-backend backend)
             (tokens (split-string (emacs-anki--menu-hint-for-mode mode) " " t))
             (expecting-key t))
        (dolist (token tokens)
          (if expecting-key
              (should (string-prefix-p "[" token))
            (should-not (string-prefix-p "[" token)))
          (setq expecting-key (not expecting-key)))
        ;; A trailing key with no label would also break the alternation.
        (should expecting-key)))))

(ert-deftest emacs-anki-backend-wiring-test-hint-drops-what-the-backend-refuses ()
  "A command the active backend cannot serve leaves the help line entirely."
  (let* ((emacs-anki-backend 'emacs-anki)
         (hint (emacs-anki--menu-hint-for-mode 'emacs-anki-decks-mode)))
    ;; `filtered_deck_create' is not served, so neither the key nor the word
    ;; remains.  `sync' is served now, so it does remain -- the gating is
    ;; about what the backend can do, and that changes as the backend grows.
    (should-not (string-match-p "custom-study" hint))
    (should (string-match-p "\\[y\\] sync" hint))
    ;; What the backend does serve stays, key and label together.
    (should (string-match-p "\\[d(?:ecks)?\\]\\|\\[RET\\] deck" hint))
    (should (string-match-p "\\[s\\] stats" hint)))
  (let* ((emacs-anki-backend 'anki-native)
         (hint (emacs-anki--menu-hint-for-mode 'emacs-anki-decks-mode)))
    (should (string-match-p "\\[y\\] sync" hint))
    (should (string-match-p "\\[P\\] custom-study" hint))))

(ert-deftest emacs-anki-backend-wiring-test-hint-gating-is-per-mode ()
  "A key means different things in different modes, and is gated accordingly.

`B\=' browses from the deck table and buries in the browser.  A single table
keyed on the letter alone answered `browser_search\=' for both, so the browser
offered burying on a backend that cannot bury.  The same gap left every key
absent from that table -- rating, tagging, flagging, rescheduling -- offered
unconditionally."
  (let* ((emacs-anki-backend 'emacs-anki)
         (browser (emacs-anki--menu-hint-for-mode 'emacs-anki-browser-mode))
         (decks (emacs-anki--menu-hint-for-mode 'emacs-anki-decks-mode)))
    ;; Served: searching.
    (should (string-match-p "search" browser))
    (should (string-match-p "browse" decks))
    ;; Served: tagging, which `note_tags_add\=' and `note_tags_remove\=' answer.
    (dolist (label '("tags" "mark/leech"))
      (should (string-match-p (regexp-quote label) browser)))
    ;; Served: setting a due date, suspending and unsuspending, which
    ;; incremental reading needs.  An entry is offered when any one of its
    ;; commands is served, so `sched' is here for suspending although burying
    ;; and forgetting are not.
    (dolist (label '("sched" "due"))
      (should (string-match-p (regexp-quote label) browser)))
    ;; Served: rescheduling and flagging are now implemented in pure Elisp.
    (dolist (label '("resched" "flag"))
      (should (string-match-p (regexp-quote label) browser))))
  (let* ((emacs-anki-backend 'anki-native)
         (browser (emacs-anki--menu-hint-for-mode 'emacs-anki-browser-mode)))
    ;; The bridge serves them all, so nothing is withheld.
    (dolist (label '("sched" "resched" "due" "flag" "tags" "mark/leech"))
      (should (string-match-p (regexp-quote label) browser)))))

(ert-deftest emacs-anki-backend-wiring-test-deck-counts-state-their-divergence ()
  "The deck table says how its counts differ from Anki's, on the backend that differs.

The contract requires the divergence to be recorded where a reader of the
counts will find it.  A README paragraph is not that place: the person reading
`New 40\=' is looking at the deck table, and under the Emacs backend that 40 is
a true due count where Anki would have shown the deck\='s daily limit."
  (let ((note (let ((emacs-anki-backend 'emacs-anki))
                (emacs-anki--deck-counts-caveat))))
    (should (stringp note))
    (should (string-match-p "daily limit" note)))
  (should-not (let ((emacs-anki-backend 'anki-native))
                (emacs-anki--deck-counts-caveat))))

(defun emacs-anki-backend-wiring-test--deck-rows (&rest _)
  "Stand in for `deck_tree_flat\=' with one deck that has cards due."
  '(((fullname . "JP") (newCount . 40) (lrnCount . 0) (revCount . 0))))

(ert-deftest emacs-anki-backend-wiring-test-caveat-reaches-the-deck-table ()
  "The divergence note is in the rendered deck table, not merely computable.

The first version of this set `header-line-format\=' one line before
`tabulated-list-init-header\=', which owns that variable and overwrote it -- so
the note existed, the helper returned it, a test asserting the helper passed,
and nothing ever appeared on screen.  This asserts the buffer."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             #'emacs-anki-backend-wiring-test--deck-rows))
    ;; `emacs-anki--deck-table-rows' is global rather than buffer-local, and
    ;; `emacs-anki-decks-col-sort' only seeds it when it is nil.  Leaving this
    ;; test's rows in it would silently change what a later test sorts.
    (let ((emacs-anki--deck-table-rows nil)
          (emacs-anki--deck-collapsed (make-hash-table :test 'equal))
          (emacs-anki-backend 'emacs-anki))
      (with-temp-buffer
        (emacs-anki-decks-mode)
        (emacs-anki-decks-refresh)
        (should (string-match-p "daily limit" (buffer-string)))))
    (let ((emacs-anki--deck-table-rows nil)
          (emacs-anki--deck-collapsed (make-hash-table :test 'equal))
          (emacs-anki-backend 'anki-native))
      (with-temp-buffer
        (emacs-anki-decks-mode)
        (emacs-anki-decks-refresh)
        (should-not (string-match-p "daily limit" (buffer-string)))))))

(ert-deftest emacs-anki-backend-wiring-test-caveat-reaches-the-deck-detail ()
  "The deck detail screen shows the same numbers, so it carries the same note."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             #'emacs-anki-backend-wiring-test--deck-rows)
            ((symbol-function 'pop-to-buffer) #'ignore))
    (let ((emacs-anki-backend 'emacs-anki))
      (emacs-anki-deck "JP")
      (with-current-buffer "*emacs-anki-deck*"
        (should (string-match-p "daily limit" (buffer-string)))))
    (let ((emacs-anki-backend 'anki-native))
      (emacs-anki-deck "JP")
      (with-current-buffer "*emacs-anki-deck*"
        (should-not (string-match-p "daily limit" (buffer-string)))))
    (kill-buffer "*emacs-anki-deck*")))

(ert-deftest emacs-anki-backend-wiring-test-sync-without-a-job-runner-completes ()
  "A backend that syncs synchronously does not leave the UI waiting on a job.

The bridge starts a background job and returns a `jobId' the poll timer
follows.  The Emacs backend has no job runner: it syncs and returns.  Wiring
it to the job path left `emacs-anki--sync-running' true for ever, with a
timer polling `sync_poll' that this backend does not serve -- so the first
sync appeared to hang and every later one was refused as already running."
  (require 'emacs-anki-elisp-sync)
  (let ((ran nil))
    (cl-letf (((symbol-function 'emacs-anki--sync-credentials)
               (lambda (&rest _) (list "a@b.c" "pw" nil)))
              ((symbol-function 'display-buffer) #'ignore)
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _)
                 (setq ran (cons api ran))
                 (pcase api
                   ("sync_run" '((status . "downloaded")))
                   (_ (signal 'emacs-anki-unsupported (list api))))))
              ((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (api &rest _) (member api '("sync_start" "sync_run")))))
      (let ((emacs-anki-backend 'emacs-anki)
            (emacs-anki-sync-ankiweb-verified t)
            (emacs-anki--sync-running nil)
            (emacs-anki--sync-poll-timer nil))
        (emacs-anki-sync-start)
        ;; It ran the synchronous call, not the job one.
        (should (member "sync_run" ran))
        ;; And it left nothing behind that would block the next sync.
        (should-not emacs-anki--sync-running)
        (should-not emacs-anki--sync-poll-timer)))))

(ert-deftest emacs-anki-backend-wiring-test-a-failed-sync-does-not-look-like-one-that-worked ()
  "A sync that failed reports failure, rather than returning a string saying so.

The synchronous path caught every error and returned \"failed: ...\" -- a
non-empty string, indistinguishable by truth value from \"downloaded\".  A
caller checking the return value read a failure as a success.  The buffer
still records what happened; the error still reaches the user."
  (require 'emacs-anki-elisp-sync)
  (cl-letf (((symbol-function 'emacs-anki--sync-credentials)
             (lambda (&rest _) (list "a@b.c" "pw" nil)))
            ((symbol-function 'display-buffer) #'ignore)
            ((symbol-function 'emacs-anki--rpc)
             (lambda (api &rest _)
               (if (equal api "sync_run")
                   (signal 'emacs-anki-sync-failed (list "the server said no"))
                 (signal 'emacs-anki-unsupported (list api)))))
            ((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (api &rest _) (member api '("sync_start" "sync_run")))))
    (let ((emacs-anki-backend 'emacs-anki)
          ;; Past the endpoint gate, which is a different refusal and is
          ;; tested separately.
          (emacs-anki-sync-ankiweb-verified t)
          (emacs-anki--sync-running nil)
          (emacs-anki--sync-poll-timer nil))
      (let ((err (should-error (emacs-anki-sync-start) :type 'emacs-anki-sync-failed)))
        (should (string-match-p "the server said no" (format "%s" err))))
      ;; And it still left nothing behind.
      (should-not emacs-anki--sync-running)
      ;; The buffer says what happened, as the asynchronous path's log does.
      (with-current-buffer (emacs-anki--sync-buffer)
        (should (string-match-p "the server said no" (buffer-string)))))))

(ert-deftest emacs-anki-backend-wiring-test-media-folder-follows-the-collection ()
  "The media folder is named after the collection file, as Anki names it.

Measured from Anki 26.8.1: `collection.anki2' gets `collection.media' and
`mydeck.anki2' gets `mydeck.media'.  The frontend looked for
`collection.media' whatever the collection was called, which is right only
for the default name -- and media sync writes into the folder Anki would
use, so for any other name the images arrive somewhere the cards never look."
  (let ((dir (make-temp-file "emacs-anki-media-name" t)))
    (unwind-protect
        (dolist (case '(("collection.anki2" . "collection.media")
                        ("mydeck.anki2" . "mydeck.media")))
          (let* ((path (expand-file-name (car case) dir))
                 (expected (expand-file-name (cdr case) dir)))
            (make-directory expected t)
            (with-temp-file path (insert "x"))
            (let ((emacs-anki-collection-path path)
                  (emacs-anki--collection-path-cache nil))
              (should (equal (file-name-as-directory (emacs-anki--media-dir))
                             (file-name-as-directory expected))))))
      (delete-directory dir t))))

(provide 'emacs-anki-backend-wiring-test)
;;; emacs-anki-backend-wiring-test.el ends here
