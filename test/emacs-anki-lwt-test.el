;;; emacs-anki-lwt-test.el --- Tests for the LWT reader -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;; Spec:     docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;; Plan:     docs/plans/2026-10-11-lwt-learning-with-texts-plan.md
;;
;; Tests for `lisp/emacs-anki-lwt.el'.  Task 5 ships the reader
;; and navigation; Task 6 wires the push bindings (P, 1..5) to
;; `emacs-anki-lwt-push-term' and the status-key follow-up
;; (`emacs-anki-lwt-status-update').  Both RPC and IR hooks are
;; stubbed via `cl-letf' (the established pattern in
;; `test/emacs-anki-test.el'); the hash is injected via the
;; test-only fixture installer in `emacs-anki-lwt-dict' (gated
;; by `emacs-anki-lwt-dict--test-mode'), so no real dictionary
;; file is parsed and no real Anki collection is needed.

;;; Code:

(require 'ert)
(require 'cl-lib)

;; Production-side symbols the tests reference before
;; `lisp/emacs-anki-lwt.el' (the GREEN file) defines them.
;; The defvar and declare-function lines below silence the
;; byte-compile warnings so the test file stays clean
;; throughout the RED phase.  The GREEN production file's
;; defvar is a no-op because defvar does not reassign; its
;; defun clobbers the implicit forward reference because the
;; production file is required before the tests run.
(defvar emacs-anki-lwt--notetype-registered nil
  "Test-only placeholder.  Production file redefines with a
docstring; defvar does not reassign, so the production defvar
is a no-op and the value is the one set here (nil).")
(declare-function emacs-anki-lwt-push-term "emacs-anki-lwt" ())
(declare-function emacs-anki-lwt-status-update "emacs-anki-lwt"
                  (note-id status))

(defconst emacs-anki-lwt-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory
     (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-lwt-test--root)))

(require 'emacs-anki-lwt-dict)
(require 'emacs-anki-lwt)

(defun emacs-anki-lwt-test--install-cat-fixture ()
  "Install the shared fixture: two senses of `cat' (for
multi-entry navigation), one sense of `ship' (for region
priority), and one sense of `the' (so the test that selects
`ship' can confirm `the' is NOT selected instead)."
  (let ((emacs-anki-lwt-dict--test-mode t))
    (emacs-anki-lwt-dict--install-fixture
     (list
      (cons "cat" (list (cons :word "cat")
                        (cons :reading "")
                        (cons :translation "고양이")
                        (cons :context "")))
      (cons "cat" (list (cons :word "cat")
                        (cons :reading "")
                        (cons :translation "고양이 slang")
                        (cons :context "informal")))
      (cons "ship" (list (cons :word "ship")
                         (cons :reading "/")
                         (cons :translation "배")
                         (cons :context "vessel")))
      (cons "the" (list (cons :word "the")
                        (cons :reading "")
                        (cons :translation "그")
                        (cons :context "")))))))

(defun emacs-anki-lwt-test--kill-lookup-buffer ()
  "Kill `*LWT-Lookup*' if it exists so each test starts fresh."
  (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
    (when (buffer-live-p buf)
      (kill-buffer buf))))

(defmacro emacs-anki-lwt-test--with-clean-lookup (&rest body)
  "Kill `*LWT-Lookup*' before BODY, then again after BODY returns,
so each test starts and ends with no lookup buffer present."
  `(progn
     (emacs-anki-lwt-test--kill-lookup-buffer)
     (unwind-protect
         (progn ,@body)
       (emacs-anki-lwt-test--kill-lookup-buffer))))

(ert-deftest test-lookup-at-point-shows-entries-in-dedicated-buffer ()
  "With a preloaded hash containing two entries for `cat',
calling `emacs-anki-lwt-lookup-at-point' from a buffer with
`cat' at point creates `*LWT-Lookup*', the buffer is read-only,
its `major-mode' is `emacs-anki-lwt-lookup-mode', the entries
are listed, and the buffer is the selected window's buffer."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (with-temp-buffer
     (insert "the cat sat")
     (goto-char 5)                            ; on `cat'
     (let ((transient-mark-mode nil))
       (emacs-anki-lwt-lookup-at-point))
     (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
       (should (bufferp buf))
       (with-current-buffer buf
         (should (eq major-mode 'emacs-anki-lwt-lookup-mode))
         (should buffer-read-only)
         (let ((contents (buffer-string)))
           (should (string-match-p "cat" contents))
           (should (string-match-p "고양이" contents))
           (should (string-match-p "고양이 slang" contents)))
         (should (string=
                  (buffer-name (window-buffer (selected-window)))
                  emacs-anki-lwt-lookup-buffer-name)))))))

(ert-deftest test-lookup-region-wins-over-word-at-point ()
  "When a region is active, the region text drives the lookup.
The fixture registers `ship' (translation `배'); the buffer has
both `the' and `ship'.  The test sets the region to `ship' and
asserts the lookup buffer shows `ship' / `배', not `the' / `그'."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (let ((transient-mark-mode t))
     (with-temp-buffer
       (insert "the cat sat on a ship")
       (goto-char 18)
       (set-mark 22)
       (setq mark-active t)
       (should (use-region-p))
       (emacs-anki-lwt-lookup-at-point)
       (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
         (should (bufferp buf))
         (with-current-buffer buf
           (let ((contents (buffer-string)))
             (should (string-match-p "ship" contents))
             (should (string-match-p "배" contents))
             (should (not (string-match-p "그" contents))))))))))

(ert-deftest test-lookup-buffer-supports-entry-navigation ()
  "In `*LWT-Lookup*' with two entries, `n' (and `TAB') move to
the next entry, `p' (and `S-TAB') move to the previous one,
and both wrap at the boundaries.  `l' is bound to
`emacs-anki-lwt-lookup-switch-back' on the lookup-mode map."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (with-temp-buffer
     (insert "the cat sat")
     (goto-char 5)                            ; on `cat'
     (let ((transient-mark-mode nil))
       (emacs-anki-lwt-lookup-at-point))
     (let ((lookup (current-buffer)))
       (should (string= (buffer-name lookup)
                        emacs-anki-lwt-lookup-buffer-name))
       ;; Initial: point is on entry 0.
       (should (= 0 (get-text-property (line-beginning-position)
                                       'lwt-entry)))
       ;; n -> entry 1
       (emacs-anki-lwt-lookup-next-entry)
       (should (= 1 (get-text-property (line-beginning-position)
                                       'lwt-entry)))
       ;; n at the last entry wraps to entry 0
       (emacs-anki-lwt-lookup-next-entry)
       (should (= 0 (get-text-property (line-beginning-position)
                                       'lwt-entry)))
       ;; p at the first entry wraps to entry 1
       (emacs-anki-lwt-lookup-prev-entry)
       (should (= 1 (get-text-property (line-beginning-position)
                                       'lwt-entry)))
       ;; TAB is bound to next-entry; exercise the binding.
       (execute-kbd-macro (kbd "TAB"))
       (should (= 0 (get-text-property (line-beginning-position)
                                       'lwt-entry)))
       ;; S-TAB is bound to prev-entry; exercise the binding.
       (execute-kbd-macro (kbd "<backtab>"))
       (should (= 1 (get-text-property (line-beginning-position)
                                       'lwt-entry)))
       ;; l is bound to emacs-anki-lwt-lookup-switch-back.
       (let ((map emacs-anki-lwt-lookup-mode-map))
         (should (eq (lookup-key map (kbd "l"))
                     'emacs-anki-lwt-lookup-switch-back)))))))

(ert-deftest test-lookup-buffer-shows-no-entry-message ()
  "When the surface is not in the hash, the buffer shows
`no entry for SURFACE'.  The no-entry state is also inert at
the push level: the push path's `(when entry ...)' guard
returns early when the buffer has no entries, so pressing P
or 1..5 does not fire any RPC and does not add a
`card #N created' line.  The dedicated no-entry inertness
test is `test-push-term-no-entry-is-inert' below; this test
just confirms the user-visible message."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (with-temp-buffer
     (insert "see xyzzy here")
     (goto-char 5)                            ; on `xyzzy'
     (let ((transient-mark-mode nil))
       (emacs-anki-lwt-lookup-at-point))
     (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
       (should (bufferp buf))
       (with-current-buffer buf
         (should (string-match-p "no entry for xyzzy"
                                 (buffer-string)))
         ;; In the no-entry state, pressing P must not error
         ;; and must not add a card-created line: the push
         ;; path's `(when entry ...)' guard returns early
         ;; because the buffer has no entries.
         (let ((emacs-anki-lwt-test--rpc-calls '())
               (emacs-anki-lwt-test--status-update-calls '()))
           (cl-letf (((symbol-function 'emacs-anki--rpc)
                      (lambda (api &optional args _timeout)
                        (push (list api args)
                              emacs-anki-lwt-test--rpc-calls)
                        (error "no-entry: unexpected RPC %s" api)))
                     ((symbol-function 'emacs-anki-lwt-status-update)
                      (lambda (note-id status) nil))
                     ((symbol-function 'emacs-anki-ir-register-term)
                      (lambda (note-id) nil)))
             (emacs-anki-lwt-push-term))
           (should (null emacs-anki-lwt-test--rpc-calls))
           (should (null emacs-anki-lwt-test--status-update-calls))
           (should-not (string-match-p "card #" (buffer-string)))))))))

;; ---------------------------------------------------------------------------
;; Task 6 — push to Anki (P, 1..5)
;;
;; Stub `emacs-anki--rpc' so no real collection or bridge is
;; needed.  The push path is the only Anki-side seam; every
;; consumer in the codebase calls
;; `emacs-anki--rpc "note_create" ...' directly, and LWT does
;; the same.  The IR hook (`emacs-anki-ir-register-term') is
;; also stubbed in the relevant test, and the `note_type_ensure'
;; "first-use" flag is reset to nil before each push test so
;; the stubbed RPC is guaranteed to receive both the ensure
;; and the create calls in that order.
;; ---------------------------------------------------------------------------

(defvar emacs-anki-lwt-test--rpc-calls '()
  "List of (API . ARGS) pairs captured by the test RPC stub.
Pushed in call order so test assertions can read the actual
sequence the production code issued.")

(defvar emacs-anki-lwt-test--stub-note-id 4242
  "Note id the test RPC stub returns from `note_create'.")

(defvar emacs-anki-lwt-test--status-update-calls '()
  "List of (NOTE-ID . STATUS) pairs captured by the stub
`emacs-anki-lwt-status-update'.")

(defun emacs-anki-lwt-test--reset-rpc-capture ()
  "Reset the RPC capture state to a fresh push test.
Sets the notetype-registered flag back to nil so the next
push issues `note_type_ensure' again, and clears the
RPC/status-update call lists."
  (setq emacs-anki-lwt-test--rpc-calls '()
        emacs-anki-lwt-test--status-update-calls '()
        emacs-anki-lwt--notetype-registered nil
        emacs-anki-lwt-test--stub-note-id 4242))

(defun emacs-anki-lwt-test--capture-rpc (api &optional args _timeout)
  "Capture API/ARGS for the test, then return a canned response.
`note_type_ensure' returns t (truthy, success).
`note_create' returns an alist carrying `emacs-anki-lwt-test--stub-note-id'.
ARGS is captured as a single list element so its shape (alist
or plist) is preserved; tests retrieve it with `cadr' or `cdr'."
  (push (list api args) emacs-anki-lwt-test--rpc-calls)
  (pcase api
    ("note_type_ensure" t)
    ("note_create"      `((noteId . ,emacs-anki-lwt-test--stub-note-id)))
    (_                 (error "emacs-anki-lwt-test: unexpected RPC %s" api))))

(defun emacs-anki-lwt-test--capture-status-update (note-id status)
  "Stub `emacs-anki-lwt-status-update' for the test.
Records (NOTE-ID . STATUS) and returns nil.  The full
field+tag sequence is added in Task 7; this stub is enough
to verify the LWT push path invokes the function with the
correct arguments."
  (push (cons note-id status) emacs-anki-lwt-test--status-update-calls)
  nil)

;; The push-path tests all share the same stub shape: reset the
;; capture state, then run the body with `emacs-anki--rpc',
;; `emacs-anki-lwt-status-update', and `emacs-anki-ir-register-term'
;; all replaced by capture functions.  Wrapping the shape in a
;; macro keeps each test's paren balance straightforward (no
;; inline `cl-letf' with three bindings, which is easy to get
;; wrong when adding new push tests).

(defmacro emacs-anki-lwt-test--with-push-capture (&rest body)
  "Reset the push capture state, then run BODY with the RPC
and IR seams stubbed.  The reset clears the captured-call
lists and re-arms the `note_type_ensure' first-use flag, so
the first push in BODY re-issues `note_type_ensure'."
  (declare (indent 0))
  `(progn
     (emacs-anki-lwt-test--reset-rpc-capture)
     (cl-letf (((symbol-function 'emacs-anki--rpc)
                #'emacs-anki-lwt-test--capture-rpc)
               ((symbol-function 'emacs-anki-lwt-status-update)
                #'emacs-anki-lwt-test--capture-status-update)
               ((symbol-function 'emacs-anki-ir-register-term)
                (lambda (note-id) nil)))
       ,@body)))

(ert-deftest test-push-term-calls-note-create-with-lwt-term-shape ()
  "With `P' pressed in `*LWT-Lookup*' and one entry shown, the
stubbed `emacs-anki--rpc' receives a `note_create' call whose
args carry `modelName = \"LWT-Term\"' and a `fields' alist
whose keys are exactly `Word', `Reading', `Translation',
`Context', `Status', `Session' (the documented LWT-Term field
set).  Field values come from the entry shown, and the
buffer shows a `card #N created' line."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (emacs-anki-lwt-test--with-push-capture
    (with-temp-buffer
      (insert "the cat sat")
      (goto-char 5)                          ; on `cat'
      (let ((transient-mark-mode nil))
        (emacs-anki-lwt-lookup-at-point))
      (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
        (with-current-buffer buf
          (emacs-anki-lwt-push-term)))))
   ;; Assert the create call shape.  Use `reverse' (not
   ;; `nreverse'): `nreverse' mutates the captured list's cons
   ;; cells but does not update the variable, so a second
   ;; `nreverse' on the same variable would operate on a
   ;; corrupted head.  `reverse' returns a fresh list without
   ;; touching the original; the test only inspects the
   ;; captured calls, so a non-destructive reverse is the
   ;; right tool.
   (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
          (create-args (cadr (assoc "note_create" ordered))))
     (should create-args)
     (should (equal (alist-get 'modelName create-args) "LWT-Term"))
     (let* ((fields (alist-get 'fields create-args))
            (field-keys (mapcar (lambda (k) (symbol-name (car k))) fields)))
       (should (equal (sort (copy-sequence field-keys) #'string<)
                      (sort (list "Context" "Reading" "Status"
                                  "Translation" "Word" "Session")
                            #'string<)))
       (should (equal (alist-get 'Word fields) "cat"))
       (should (equal (alist-get 'Reading fields) ""))
       (should (equal (alist-get 'Translation fields) "고양이"))
       (should (equal (alist-get 'Context fields) ""))
       (should (equal (alist-get 'Status fields) 1))))
   ;; Buffer shows the user-visible confirmation.
   (with-current-buffer (get-buffer emacs-anki-lwt-lookup-buffer-name)
     (should (string-match-p
              (format "card #%d created"
                      emacs-anki-lwt-test--stub-note-id)
              (buffer-string))))))

(ert-deftest test-push-with-status-uses-chosen-status ()
  "Pressing `3' in `*LWT-Lookup*' (instead of `P') creates the
note AND follows the create with `emacs-anki-lwt-status-update'
called with the chosen status (3) and the note id returned by
the create call, not the default of 1."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (emacs-anki-lwt-test--with-push-capture
    (with-temp-buffer
      (insert "the cat sat")
      (goto-char 5)
      (let ((transient-mark-mode nil))
        (emacs-anki-lwt-lookup-at-point))
      (let ((lookup (get-buffer emacs-anki-lwt-lookup-buffer-name)))
        (with-current-buffer lookup
          (execute-kbd-macro (kbd "3"))))))
   ;; Exactly one status update was issued.
   (should (= 1 (length emacs-anki-lwt-test--status-update-calls)))
   ;; The status is the chosen one (3), not the default (1).
   (let* ((call (car emacs-anki-lwt-test--status-update-calls))
          (status-update-note-id (car call))
          (status-update-status (cdr call)))
     (should (= status-update-status 3))
     (should (equal status-update-note-id
                    emacs-anki-lwt-test--stub-note-id)))))

(ert-deftest test-push-term-registers-notetype-on-first-use ()
  "When the LWT-Term note type has not been ensured yet (the
module's first-use flag is nil), the first push issues a
`note_type_ensure' RPC BEFORE the `note_create' RPC, in a
single user-visible action (one P press).  The spec argument
is a plist with `:name \"LWT-Term\"' and a `:fields' list
of the six documented field names."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (emacs-anki-lwt-test--with-push-capture
    (with-temp-buffer
      (insert "the cat sat")
      (goto-char 5)
      (let ((transient-mark-mode nil))
        (emacs-anki-lwt-lookup-at-point))
      (let ((lookup (get-buffer emacs-anki-lwt-lookup-buffer-name)))
        (with-current-buffer lookup
          (emacs-anki-lwt-push-term)))))
   ;; Call ordering: ensure before create.  Use `reverse' so
   ;; the captured cons cells are not modified; `nreverse'
   ;; mutates cells in place but does not update the variable,
   ;; so a second `nreverse' on the same variable would
   ;; operate on the corrupted original head and return nil.
   ;;
   ;; The two assertions (ordering + spec shape) share one
   ;; `let*' so the reversed list is computed once.  Two
   ;; separate `let*'s would each introduce their own scope
   ;; and the second would not see `ordered' from the first,
   ;; raising `void-variable ordered'.
   (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
          (first-api (car (nth 0 ordered)))
          (second-api (car (nth 1 ordered)))
          (ensure-entry (assoc "note_type_ensure" ordered))
          (ensure-args (cadr ensure-entry))
          (fields (and (consp ensure-args) (eq :name (car ensure-args))
                       (plist-get ensure-args :fields))))
     (should (string= "note_type_ensure" first-api))
     (should (string= "note_create" second-api))
     (should (equal (plist-get ensure-args :name) "LWT-Term"))
     (should (equal (sort (copy-sequence fields) #'string<)
                    (sort (list "Context" "Reading" "Status"
                                "Translation" "Word" "Session")
                          #'string<))))))

(ert-deftest test-push-term-calls-ir-hook ()
  "After a successful `note_create', the push path calls
`emacs-anki-ir-register-term' with the new note id (the
id returned by the create call).  The IR hook is the
round-trip seam from LWT to the IR priority queue
(Task 4 stub is already in place)."
  (let ((ir-registered-ids '()))
    (emacs-anki-lwt-test--with-clean-lookup
     (emacs-anki-lwt-test--install-cat-fixture)
     (emacs-anki-lwt-test--with-push-capture
      ;; The IR hook stub also captures ids into a local var; this
      ;; cl-letf must wrap the push itself, otherwise the push fires
      ;; under the no-op stub from `emacs-anki-lwt-test--with-push-capture'
      ;; and the assertions below see an empty `ir-registered-ids'.
      (cl-letf (((symbol-function 'emacs-anki-ir-register-term)
                 (lambda (note-id)
                   (push note-id ir-registered-ids)
                   nil)))
        (with-temp-buffer
          (insert "the cat sat")
          (goto-char 5)
          (let ((transient-mark-mode nil))
            (emacs-anki-lwt-lookup-at-point))
          (let ((lookup (get-buffer emacs-anki-lwt-lookup-buffer-name)))
            (with-current-buffer lookup
              (emacs-anki-lwt-push-term)))))))
     ;; Exactly one IR registration; the note id matches the create response.
     (should (= 1 (length ir-registered-ids)))
     (should (equal (car ir-registered-ids)
                    emacs-anki-lwt-test--stub-note-id))))

(ert-deftest test-push-term-no-entry-is-inert ()
  "With the lookup buffer in the `no entry for X' state (the
dict has no entry for the surface), pressing P or 1..5 is
inert: no `note_create', no `note_type_ensure', no
`note_update' call fires, and no error is signalled to
the user.  The buffer continues to show the no-entry state
and does not gain a `card #N created' line."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (emacs-anki-lwt-test--with-push-capture
    (with-temp-buffer
      (insert "see xyzzy here")
      (goto-char 5)                          ; on `xyzzy'
      (let ((transient-mark-mode nil))
        (emacs-anki-lwt-lookup-at-point))
      (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name))
            (map emacs-anki-lwt-lookup-mode-map))
        (with-current-buffer buf
          ;; Pressing P must not error and must not fire any RPC.
          (execute-kbd-macro (kbd "P"))
          ;; Same for 1..5.
          (dolist (k '("1" "2" "3" "4" "5"))
            (execute-kbd-macro (kbd k)))))))
   ;; No RPC fired.
   (should (null emacs-anki-lwt-test--rpc-calls))
   ;; No status update fired either.
   (should (null emacs-anki-lwt-test--status-update-calls))
   ;; Buffer still shows the no-entry state and no card-created line.
   (with-current-buffer (get-buffer emacs-anki-lwt-lookup-buffer-name)
     (should (string-match-p "no entry for xyzzy" (buffer-string)))
     (should-not (string-match-p "card #" (buffer-string))))))

(provide 'emacs-anki-lwt-test)
;;; emacs-anki-lwt-test.el ends here
