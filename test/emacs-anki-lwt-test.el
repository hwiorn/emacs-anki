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
;; (`emacs-anki-lwt-status-update').  Task 8 adds two more
;; reader entry points — `emacs-anki-lwt-lookup-region' and
;; `emacs-anki-lwt-lookup-minibuffer' — and the context-hint
;; line in the lookup buffer.  Task 9 adds the source-side
;; minor mode `emacs-anki-lwt-mode' (binds `C-c . l' to
;; `emacs-anki-lwt-lookup-at-point' on a per-buffer basis)
;; and `emacs-anki-lwt-session-id' (returns
;; `<file-basename>@<timestamp>').  Both RPC and IR hooks are
;; stubbed via `cl-letf' (the established pattern in
;; `test/emacs-anki-test.el'); the hash is injected via the
;; test-only fixture installer in `emacs-anki-lwt-dict' (gated
;; by `emacs-anki-lwt-dict--test-mode'), so no real dictionary
;; file is parsed and no real Anki collection is needed.
;; `read-string' is stubbed in the Task 8 minibuffer test so
;; the surface can be supplied deterministically.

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
(declare-function emacs-anki-lwt-lookup-region "emacs-anki-lwt" ())
(declare-function emacs-anki-lwt-lookup-minibuffer "emacs-anki-lwt" ())
(declare-function emacs-anki-lwt-mode "emacs-anki-lwt" (&optional arg))
(declare-function emacs-anki-lwt-session-id "emacs-anki-lwt" ())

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
priority), one sense of `the' (so the test that selects
`ship' can confirm `the' is NOT selected instead), one
sense of `machine' (for the Task 8 region tests), and one
sense of `Schadenfreude' (for the Task 8 minibuffer test).
The dict installer replaces the hash, so this single call
carries every entry the test suite needs."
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
                        (cons :context "")))
      (cons "machine" (list (cons :word "machine")
                            (cons :reading "")
                            (cons :translation "기계")
                            (cons :context "")))
      (cons "Schadenfreude"
            (list (cons :word "Schadenfreude")
                  (cons :reading "ˈʃaːdn̩ˌfʁɔʏ̯də")
                  (cons :translation "악의적 쾌락")
                  (cons :context "Schaden + Freude")))))))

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
args carry `noteType = \"LWT-Term\"' (the key both backends read;
`modelName' is ignored by them, so a push naming the note type
that way silently lands in whatever note type is current) and a
`fields' alist whose keys are exactly `Word', `Reading', `Translation',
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
     ;; Both backends resolve the note type from `noteType' /
     ;; `notetype' / `model' (scripts/emacs_anki_bridge.py
     ;; `note_create', `emacs-anki-elisp--note-create'); `modelName'
     ;; is read by neither.  The earlier assertion pinned
     ;; `modelName', which only worked while `note_type_ensure' had
     ;; just made LWT-Term the current note type.
     (should (equal (alist-get 'noteType create-args) "LWT-Term"))
     (should-not (assq 'modelName create-args))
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
is an alist with `noteTypeSpec' (the key the pure-Elisp backend
`emacs-anki-elisp--note-type-spec-from-args' reads first); the
spec itself is an alist with `name \"LWT-Term\"' and a `fields'
vector of the six documented field names."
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
          (spec (and ensure-args (alist-get 'noteTypeSpec ensure-args)))
          (name (and spec (alist-get 'name spec)))
          (fields (and spec (alist-get 'fields spec))))
     (should (string= "note_type_ensure" first-api))
     (should (string= "note_create" second-api))
     (should (equal name "LWT-Term"))
     (should (vectorp fields))
     (should (equal (sort (copy-sequence fields) #'string<)
                    (sort ["Context" "Reading" "Session" "Status"
                           "Translation" "Word"]
                          #'string<))))))

(ert-deftest test-push-term-registers-notetype-with-two-cards ()
  "On first use, the LWT-Term note type is registered with TWO
card templates: `Recognition' (front = Word, back = Translation)
and `Recall' (front = Translation, back = Word).  The Recall
template is the production-side counterpart: the user sees the
Translation and must produce the Word, so a single LWT-Term note
exercises both directions without a separate Cloze variant."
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
   (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
          (ensure-entry (assoc "note_type_ensure" ordered))
          (ensure-args (cadr ensure-entry))
          (spec (and ensure-args (alist-get 'noteTypeSpec ensure-args)))
          (templates (and spec (alist-get 'templates spec))))
     ;; Two templates, in declared order: Recognition then Recall.
     (should (vectorp templates))
     (should (= 2 (length templates)))
     (let* ((rec (aref templates 0))
            (recall (aref templates 1))
            (rec-name (alist-get 'name rec))
            (rec-qfmt (alist-get 'qfmt rec))
            (rec-afmt (alist-get 'afmt rec))
            (recall-name (alist-get 'name recall))
            (recall-qfmt (alist-get 'qfmt recall))
            (recall-afmt (alist-get 'afmt recall)))
       (should (equal rec-name "Recognition"))
       (should (equal rec-qfmt "{{Word}}"))
       (should (equal rec-afmt "{{Translation}}"))
       (should (equal recall-name "Recall"))
       (should (equal recall-qfmt "{{Translation}}"))
       (should (equal recall-afmt "{{Word}}"))))))

(ert-deftest test-push-term-retries-failed-notetype-ensure ()
  "A `note_type_ensure' that fails leaves the first-use flag unset.
The first push signals the ensure error and creates no note; a
second push issues `note_type_ensure' again and then
`note_create', instead of skipping the ensure because an earlier
attempt had already flipped the flag."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (emacs-anki-lwt-test--reset-rpc-capture)
   (let ((ensure-attempts 0))
     (cl-letf (((symbol-function 'emacs-anki--rpc)
                (lambda (api &optional args _timeout)
                  (push (list api args) emacs-anki-lwt-test--rpc-calls)
                  (pcase api
                    ("note_type_ensure"
                     (setq ensure-attempts (1+ ensure-attempts))
                     (when (= ensure-attempts 1)
                       (user-error "collection locked"))
                     t)
                    ("note_create" `((noteId . 4242))))))
               ((symbol-function 'emacs-anki-lwt-status-update)
                #'emacs-anki-lwt-test--capture-status-update)
               ((symbol-function 'emacs-anki-ir-register-term)
                (lambda (_note-id) nil)))
       (with-temp-buffer
         (insert "the cat sat")
         (goto-char 5)
         (let ((transient-mark-mode nil))
           (emacs-anki-lwt-lookup-at-point))
         (with-current-buffer (get-buffer emacs-anki-lwt-lookup-buffer-name)
           (should-error (emacs-anki-lwt-push-term) :type 'user-error)
           (should-not (assoc "note_create" emacs-anki-lwt-test--rpc-calls))
           (emacs-anki-lwt-push-term))))
     (should (= 2 ensure-attempts))
     (should (assoc "note_create" emacs-anki-lwt-test--rpc-calls)))))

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

(ert-deftest test-push-term-writes-session-id-from-source-buffer ()
  "Pushing from a `*LWT-Lookup*' that was opened from a source
buffer whose `buffer-file-name' basename is `foo.txt' writes
the `Session' field of the `note_create' call as
`foo.txt@<12-digit-timestamp>' (the format of
`emacs-anki-lwt-session-id' when called on a buffer with a
file).  The id is captured at push time on the SOURCE buffer
context, not on the lookup buffer's own context (the lookup
buffer is `*LWT-Lookup*' and has no file of its own)."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (emacs-anki-lwt-test--with-push-capture
    ;; Use a real file-backed buffer so the source portion of
    ;; the session id is the basename.  `set-visited-file-name'
    ;; with `nil' second arg sets the file without saving, so
    ;; `buffer-file-name' is non-nil and the session id path
    ;; takes the `(file-name-nondirectory ...)' branch.
    (let ((source (generate-new-buffer " *lwt-source*")))
      (unwind-protect
          (progn
            (with-current-buffer source
              (insert "the cat sat")
              (goto-char 5)                       ; on `cat'
              (set-visited-file-name "/tmp/lwt-push-session-test.txt")
              ;; `set-visited-file-name' does not enable
              ;; `buffer-read-only'; we set the lookup's source
              ;; explicitly to this buffer by calling the
              ;; lookup-at-point command under its own
              ;; `current-buffer'.
              (let ((transient-mark-mode nil))
                (emacs-anki-lwt-lookup-at-point))
              (let ((lookup (get-buffer emacs-anki-lwt-lookup-buffer-name)))
                (with-current-buffer lookup
                  (emacs-anki-lwt-push-term))))
            ;; Inspect the create call's `Session' field.
            (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
                   (create-args (cadr (assoc "note_create" ordered)))
                   (fields (and create-args
                                (alist-get 'fields create-args)))
                   (session (and fields
                                 (alist-get 'Session fields))))
              (should (stringp session))
              ;; The source portion is the file basename.
              (should (string-match-p
                       (regexp-quote "lwt-push-session-test.txt@")
                       session))
              ;; Followed by a 12-digit timestamp (`%Y%m%d%H%M%S').
              ;; Use `string-suffix-p' with a literal 12-digit
              ;; suffix to avoid regex-escape ambiguity in the
              ;; Elisp reader (the regex `\\{12\\}' form is
              ;; sensitive to how many backslashes survive the
              ;; read step).
              (should (string-suffix-p
                       (concat "@" (format-time-string "%Y%m%d%H%M%S"
                                                       (current-time)))
                       session))))
        (when (buffer-live-p source)
          (kill-buffer source)))))))

;; ---------------------------------------------------------------------------
;; Task 7 — status sync: field + tag in one call
;;
;; `emacs-anki-lwt-status-update' is the seam that converges
;; the Anki-side `Status' field and the `LWT::status::N' tag
;; for an existing LWT-Term note.  The push path calls it
;; right after a successful `note_create'; re-pushing the
;; same note (or touching its status from another tool) must
;; leave field and tag in agreement after a single call.
;;
;; The tests stub `emacs-anki--rpc' (the bridge seam) and
;; do NOT stub `emacs-anki-lwt-status-update' itself — the
;; real impl runs, so the assertions below prove its
;; behaviour.  `emacs-anki-lwt-test--note-info-response'
;; controls what `notes_info' returns; that single read is
;; how the impl sees the current field and tags before
;; issuing any write RPCs.
;; ---------------------------------------------------------------------------

(defvar emacs-anki-lwt-test--note-info-response nil
  "Alist the test RPC stub returns from `notes_info'.
Tests set this to control what current fields/tags the
`emacs-anki-lwt-status-update' implementation sees.  Default
nil means the stub returns a single empty row (empty
Status field, no tags), which the impl interprets as a
fresh note with an empty Status field and no
LWT::status::* tags.")

(defun emacs-anki-lwt-test--note-fields (status)
  "Return the `fields' of a real `notes_info' row for an LWT-Term note.
Both backends answer every field as `(NAME . ((value . V) (order . N)))'
-- not as a bare string -- with the six LWT-Term fields in note-type
order.  STATUS is the string stored in the Status field."
  (let ((order -1))
    (mapcar (lambda (name)
              (cl-incf order)
              (cons name
                    `((value . ,(if (eq name 'Status) status ""))
                      (order . ,order))))
            '(Word Reading Translation Context Status Session))))

(defun emacs-anki-lwt-test--capture-rpc-status-update (api &optional args _timeout)
  "Capture API/ARGS, then return a canned response for the
status-update tests.  The four APIs the impl uses (notes_info,
note_update, note_tags_add, note_tags_remove) all have canned
responses here; the bridge-side `note_type_ensure' and
`note_create' from the push path are NOT needed in these
tests because the status update runs against an already-existing
note.  Anything else errors so the test sees a clear failure
if the impl issues an unexpected RPC."
  (push (list api args) emacs-anki-lwt-test--rpc-calls)
  (pcase api
    ("notes_info"       (or emacs-anki-lwt-test--note-info-response
                              ;; Default: a single empty row.  Empty
                              ;; Status field, no tags, so any status
                              ;; write takes the full effect (field
                              ;; write + new tag add, no stale-tag
                              ;; remove).
                              (list (list (cons 'noteId 0)
                                          (cons 'fields
                                                (emacs-anki-lwt-test--note-fields ""))
                                          (cons 'tags '())))))
    ("note_update"      t)
    ("note_tags_add"    t)
    ("note_tags_remove" t)
    (_                 (error "emacs-anki-lwt-test: unexpected RPC %s" api))))

(defmacro emacs-anki-lwt-test--with-status-update-capture (&rest body)
  "Reset the status-update capture state, then run BODY with
`emacs-anki--rpc' stubbed to the new canned-response stub.
Unlike the push-capture macro, this one does NOT stub
`emacs-anki-lwt-status-update' — the real impl runs.

The test's outer `let' binding of
`emacs-anki-lwt-test--note-info-response' is preserved: the
macro only resets the RPC-capture list, not the canned
response, so each test can supply its own `notes_info'
response via a `let' around the call to this macro."
  (declare (indent 0))
  `(progn
     (setq emacs-anki-lwt-test--rpc-calls '())
     (cl-letf (((symbol-function 'emacs-anki--rpc)
                #'emacs-anki-lwt-test--capture-rpc-status-update))
       ,@body)))

(ert-deftest test-status-update-sets-field-and-tag ()
  "Given an existing LWT-Term note with an empty Status field
and no current tags, `emacs-anki-lwt-status-update' with
status 2 issues a `notes_info' read, a `note_update' write
that sets the Status field to `\"2\"', and a `note_tags_add'
for `LWT::status::2'.  No `note_tags_remove' fires because
no stale `LWT::status::*' tag is present."
  (let ((emacs-anki-lwt-test--note-info-response
         (list (list (cons 'noteId 1234)
                     (cons 'fields (emacs-anki-lwt-test--note-fields ""))
                     (cons 'tags '())))))
    (emacs-anki-lwt-test--with-status-update-capture
      (emacs-anki-lwt-status-update 1234 2))
    (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
           (info-call (assoc "notes_info" ordered))
           (update-call (assoc "note_update" ordered))
           (add-call (assoc "note_tags_add" ordered))
           (remove-call (assoc "note_tags_remove" ordered)))
      ;; notes_info ran first (read-before-write), then the writes.
      (should info-call)
      (should (string= "notes_info" (car (nth 0 ordered))))
      (should update-call)
      (should add-call)
      (should-not remove-call)
      ;; note_update shape: ((noteId . 1234) (fields . ((Status . "2"))))
      (let ((update-args (cadr update-call)))
        (should (equal (alist-get 'noteId update-args) 1234))
        (should (equal (alist-get 'fields update-args)
                       (list (cons 'Status "2")))))
      ;; note_tags_add shape: ((noteIds . (1234)) (tags . ("LWT::status::2")))
      (let ((add-args (cadr add-call)))
        (should (equal (alist-get 'noteIds add-args) '(1234)))
        (should (equal (alist-get 'tags add-args) '("LWT::status::2")))))))

(ert-deftest test-status-update-removes-stale-tags ()
  "When the note already carries stale `LWT::status::1' and
`LWT::status::2' tags and the Status field is already \"3\",
`emacs-anki-lwt-status-update' with status 3 issues one
`note_tags_remove' per stale tag and one `note_tags_add'
for `LWT::status::3'.  No `note_update' fires because the
field is already correct — the convergence is tag-only."
  (let ((emacs-anki-lwt-test--note-info-response
         (list (list (cons 'noteId 1234)
                     (cons 'fields (emacs-anki-lwt-test--note-fields "3"))
                     (cons 'tags (list "LWT::status::1"
                                       "LWT::status::2"))))))
    (emacs-anki-lwt-test--with-status-update-capture
      (emacs-anki-lwt-status-update 1234 3))
    (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
           (info-call (assoc "notes_info" ordered))
           (update-call (assoc "note_update" ordered))
           (add-call (assoc "note_tags_add" ordered))
           (remove-calls (seq-filter (lambda (c)
                                      (string= (car c)
                                               "note_tags_remove"))
                                    ordered)))
      (should info-call)
      (should (string= "notes_info" (car (nth 0 ordered))))
      (should-not update-call)
      (should add-call)
      ;; One remove per stale tag.  Each remove call carries a
      ;; single-tag list (the impl removes one tag at a time
      ;; so the bridge's note_tags_remove audit trail stays
      ;; clear), so we extract the car of each tags list.
      (should (= 2 (length remove-calls)))
      (let ((removed-tags (mapcar (lambda (c)
                                     (car (alist-get 'tags (cadr c))))
                                   remove-calls)))
        (should (member "LWT::status::1" removed-tags))
        (should (member "LWT::status::2" removed-tags)))
      ;; Each remove targets the right note id.
      (dolist (c remove-calls)
        (should (equal (alist-get 'noteIds (cadr c)) '(1234))))
      ;; note_tags_add carries the new tag.
      (let ((add-args (cadr add-call)))
        (should (equal (alist-get 'noteIds add-args) '(1234)))
        (should (equal (alist-get 'tags add-args) '("LWT::status::3")))))))

(ert-deftest test-status-update-converges-divergent-state ()
  "When the field already says \"4\" but the tags carry no
`LWT::status::*' member (a divergent state left by another
tool, a legacy import, or a partial write), the call with
status 4 issues only a `note_tags_add' for `LWT::status::4'.
No `note_update' fires because the field is already correct.
The convergence guarantee is: after this call, field and
tag agree — no half-state is observable to the user."
  (let ((emacs-anki-lwt-test--note-info-response
         (list (list (cons 'noteId 1234)
                     (cons 'fields (emacs-anki-lwt-test--note-fields "4"))
                     (cons 'tags '())))))
    (emacs-anki-lwt-test--with-status-update-capture
      (emacs-anki-lwt-status-update 1234 4))
    (let* ((ordered (reverse emacs-anki-lwt-test--rpc-calls))
           (info-call (assoc "notes_info" ordered))
           (update-call (assoc "note_update" ordered))
           (add-call (assoc "note_tags_add" ordered))
           (remove-call (assoc "note_tags_remove" ordered)))
      (should info-call)
      (should (string= "notes_info" (car (nth 0 ordered))))
      (should-not update-call)
      (should add-call)
      (should-not remove-call)
      (let ((add-args (cadr add-call)))
        (should (equal (alist-get 'noteIds add-args) '(1234)))
        (should (equal (alist-get 'tags add-args) '("LWT::status::4")))))))

(ert-deftest test-status-update-rejects-out-of-range ()
  "Calling `emacs-anki-lwt-status-update' with status 0 or
6 (outside the 1..5 range mandated by the Allium
`status-in-range' rule) signals `wrong-type-argument' BEFORE
any RPC fires.  The error message names the offending value
so the user can see what went wrong.  No bridge call is
issued — the validation is in the Lisp layer, not at the
collection level."
  (let ((emacs-anki-lwt-test--rpc-calls '()))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (push (list api args) emacs-anki-lwt-test--rpc-calls)
                 (error "out-of-range-test: unexpected RPC %s" api))))
      (should-error (emacs-anki-lwt-status-update 1234 0)
                    :type 'wrong-type-argument)
      (should-error (emacs-anki-lwt-status-update 1234 6)
                    :type 'wrong-type-argument)
      ;; No RPC fired for either call.
      (should (null emacs-anki-lwt-test--rpc-calls)))))

;; ---------------------------------------------------------------------------
;; Task 8 — reader: region and minibuffer entry points
;;
;; Two new public commands share the lookup buffer renderer
;; with `emacs-anki-lwt-lookup-at-point':
;;
;;   * `emacs-anki-lwt-lookup-region' — looks up the active
;;     region's text.  Signals `user-error' when no region.
;;   * `emacs-anki-lwt-lookup-minibuffer' — reads a surface
;;     from the minibuffer and opens the same buffer.
;;
;; When the lookup is opened from a region, the renderer
;; inserts a `Context hint: <region>' line near the top so
;; the user sees what was selected.  The minibuffer test
;; stubs `read-string' to supply the surface deterministically.

(ert-deftest test-lookup-region-uses-region-as-surface ()
  "With a preloaded hash containing a `machine' entry,
calling `emacs-anki-lwt-lookup-region' from a buffer where
the region is set to `machine' (chars 18-25 in `the cat
sat on a machine') opens `*LWT-Lookup*' and renders the
`machine' / `기계' entry.  This proves the region text is
the surface source — `at-point' would otherwise resolve
to the word at point, not the region."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (let ((transient-mark-mode t))
     (with-temp-buffer
       (insert "the cat sat on a machine")
       (goto-char 18)                          ; on `m' of `machine'
       (set-mark 25)                          ; just after `e' of `machine'
       (setq mark-active t)
       (should (use-region-p))
       (emacs-anki-lwt-lookup-region)
       (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
         (should (bufferp buf))
         (with-current-buffer buf
           (let ((contents (buffer-string)))
             (should (string-match-p "machine" contents))
             (should (string-match-p "기계" contents)))))))))

(ert-deftest test-lookup-region-prefills-context-hint ()
  "When `*LWT-Lookup*' is opened from a region, the buffer
shows a `Context hint: <region>' line so the user sees
which text the lookup is anchored to.  The hint is sourced
from the region (not from the word at point, not from the
entry's own `context' field) and appears in addition to
the standard `LWT Lookup: SURFACE' header."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (let ((transient-mark-mode t))
     (with-temp-buffer
       (insert "the cat sat on a machine")
       (goto-char 18)
       (set-mark 25)
       (setq mark-active t)
       (emacs-anki-lwt-lookup-region)
       (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
         (should (bufferp buf))
         (with-current-buffer buf
           (should (string-match-p "Context hint: machine"
                                   (buffer-string)))))))))

(ert-deftest test-lookup-minibuffer-reads-surface ()
  "`emacs-anki-lwt-lookup-minibuffer' reads a surface from
the minibuffer (stubbed here to return `Schadenfreude'),
opens `*LWT-Lookup*', and renders the entry.  This is the
only way to look up a word that is neither at point nor
selected as a region — e.g., a word the user is about to
type into Anki for the first time."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (cl-letf (((symbol-function 'read-string)
              (lambda (&rest _args) "Schadenfreude")))
     (emacs-anki-lwt-lookup-minibuffer)
     (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name)))
       (should (bufferp buf))
       (with-current-buffer buf
         (let ((contents (buffer-string)))
           (should (string-match-p "Schadenfreude" contents))
           (should (string-match-p "악의적 쾌락" contents))))))))

(ert-deftest test-lwt-mode-binds-lookup-at-point ()
  "`emacs-anki-lwt-mode 1' binds `C-c . l' to
`emacs-anki-lwt-lookup-at-point' in the buffer;
`emacs-anki-lwt-mode 0' removes the binding.  This is
the only user-facing key the LWT minor mode adds in
v1 (the lookup-region / lookup-minibuffer entry points
are reached via M-x)."
  (with-temp-buffer
    (emacs-anki-lwt-mode 1)
    (should (eq (key-binding (kbd "C-c . l"))
                'emacs-anki-lwt-lookup-at-point))
    (emacs-anki-lwt-mode 0)
    (should-not (key-binding (kbd "C-c . l")))))

(ert-deftest test-lwt-mode-is-buffer-local ()
  "`emacs-anki-lwt-mode' enabled in one buffer does NOT
enable it in another buffer.  The mode uses
`define-minor-mode' (`:global nil' is the default), so
`emacs-anki-lwt-mode' as a variable holds the per-buffer
state."
  (let ((buf-a (generate-new-buffer " *lwt-test-a*"))
        (buf-b (generate-new-buffer " *lwt-test-b*")))
    (unwind-protect
        (progn
          (with-current-buffer buf-a
            (emacs-anki-lwt-mode 1)
            (should emacs-anki-lwt-mode))
          (with-current-buffer buf-b
            (should-not emacs-anki-lwt-mode))
          (with-current-buffer buf-a
            (should emacs-anki-lwt-mode)))
      (when (buffer-live-p buf-a)
        (with-current-buffer buf-a
          (when emacs-anki-lwt-mode
            (emacs-anki-lwt-mode 0)))
        (kill-buffer buf-a))
      (when (buffer-live-p buf-b)
        (kill-buffer buf-b)))))

(ert-deftest test-session-id-includes-source-file-and-timestamp ()
  "In a buffer with `buffer-file-name' set to
`/tmp/lwt-session-test-foo.org', the session id from
`emacs-anki-lwt-session-id' contains the file basename
(`lwt-session-test-foo.org') and a timestamp string
(at least 4 digits, to catch a YYYYMMDD-style stamp
or a full RFC3339 stamp)."
  (with-temp-buffer
    (setq buffer-file-name "/tmp/lwt-session-test-foo.org")
    (let ((id (emacs-anki-lwt-session-id)))
      (should (stringp id))
      (should (string-match-p "lwt-session-test-foo\\.org" id))
      (should (string-match-p "[0-9]\\{4,\\}" id)))))

(ert-deftest test-session-id-stable-across-lookups ()
  "Two consecutive calls to `emacs-anki-lwt-session-id'
in the same buffer return ids with the same source
identifier.  Timestamps may be equal at second
resolution (the session id's timestamp uses
`format-time-string' with no sub-second field, so two
calls within the same second return equal stamps; a
second-boundary cross is acceptable too — only the
source identifier is required to be stable)."
  (with-temp-buffer
    (setq buffer-file-name "/tmp/lwt-session-test-bar.org")
    (let ((id1 (emacs-anki-lwt-session-id))
          (id2 (emacs-anki-lwt-session-id)))
      (should (string-match-p "lwt-session-test-bar\\.org" id1))
      (should (string-match-p "lwt-session-test-bar\\.org" id2))
      ;; The source identifier is the substring up to the
      ;; first '@' (or whatever separator the impl uses).
      ;; Pull it out of each id and compare.
      (let* ((sep "@")
             (src1 (substring id1 0 (or (string-match sep id1) (length id1))))
             (src2 (substring id2 0 (or (string-match sep id2) (length id2)))))
        (should (string= src1 src2))))))

(ert-deftest emacs-anki-lwt-test-highlight-buffer-overlays-by-status ()
  "LWT highlight applies status-coded overlays and clears them cleanly."
  (with-temp-buffer
    (insert "Studying 復習 and spaced repetition in Emacs.\n")
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (pcase api
                   ("browser_search" '((rows . (((noteId . 1)) ((noteId . 2))))))
                   ("notes_info"
                    '(((noteId . 1)
                       (fields . ((Word . ((value . "復習")))
                                  (Reading . ((value . "ふくしゅう")))
                                  (Translation . ((value . "review")))
                                  (Status . ((value . "1"))))))
                      ((noteId . 2)
                       (fields . ((Word . ((value . "spaced repetition")))
                                  (Reading . ((value . "")))
                                  (Translation . ((value . "SRS")))
                                  (Status . ((value . "5"))))))))
                   (_ nil)))))
      (should (= (emacs-anki-lwt-highlight-buffer) 2))
      (let ((ovs (cl-remove-if-not
                  (lambda (o) (overlay-get o 'emacs-anki-lwt-highlight))
                  (overlays-in (point-min) (point-max)))))
        (should (= (length ovs) 2))
        (should (cl-some (lambda (o) (eq (overlay-get o 'face) 'emacs-anki-lwt-status-1-face)) ovs))
        (should (cl-some (lambda (o) (eq (overlay-get o 'face) 'emacs-anki-lwt-status-5-face)) ovs)))
      (emacs-anki-lwt-clear-highlights)
      (should (= (length (cl-remove-if-not
                          (lambda (o) (overlay-get o 'emacs-anki-lwt-highlight))
                          (overlays-in (point-min) (point-max))))
                 0)))))

(provide 'emacs-anki-lwt-test)
;;; emacs-anki-lwt-test.el ends here
