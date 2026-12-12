;;; emacs-anki-lwt.el --- Learn-with-Texts reader and push path -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;; Spec:     docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;; Plan:     docs/plans/2026-10-11-lwt-learning-with-texts-plan.md
;;
;; v1 ships the reader and the push path.  The reader
;; (`emacs-anki-lwt-lookup-at-point',
;; `emacs-anki-lwt-lookup-region', and
;; `emacs-anki-lwt-lookup-minibuffer' — all sharing the same
;; renderer) opens `*LWT-Lookup*' with the dict entries for
;; the surface and lets the user navigate between them.
;; Region-sourced lookups insert a `Context hint: REGION'
;; line near the top so the user sees which text was
;; selected.  Push bindings (`P', `1'..`5') call
;; `emacs-anki-lwt--do-push' which issues `note_type_ensure'
;; (first-use only) and `note_create' directly via
;; `emacs-anki--rpc', then `emacs-anki-lwt-status-update'
;; (Task 7: field+tag convergence) and
;; `emacs-anki-ir-register-term' (the IR round-trip seam,
;; stubbed for v1).
;;
;; The reader depends on `emacs-anki-lwt-dict' for lookups.  The
;; split keeps the test surface narrow: dict tests parse fixture
;; files, reader tests inject a preloaded hash via
;; `emacs-anki-lwt-dict--install-fixture' (a test-only helper in
;; the dict module, gated by `emacs-anki-lwt-dict--test-mode').

;;; Code:

(require 'cl-lib)
(require 'thingatpt)
(require 'emacs-anki-ir)
(require 'emacs-anki-lwt-dict)

(defgroup emacs-anki-lwt nil
  "Learn-with-Texts (LWT) reader and push path."
  :group 'emacs-anki)

(defcustom emacs-anki-lwt-lookup-buffer-name "*LWT-Lookup*"
  "Name of the LWT lookup buffer.  Tests reuse this constant
to locate the buffer; the LWT module owns the contents."
  :type 'string
  :group 'emacs-anki-lwt)

(defcustom emacs-anki-lwt-deck "LWT"
  "Target Anki deck for newly pushed `LWT-Term' notes."
  :type 'string
  :group 'emacs-anki-lwt)

(defface emacs-anki-lwt-status-1-face
  '((((background dark)) (:background "#4c1d24" :foreground "#fecdd3" :underline t))
    (t (:background "#ffe4e6" :foreground "#9f1239" :underline t)))
  "Face for LWT status 1 (unknown / new) terms in reading buffers."
  :group 'emacs-anki-lwt)

(defface emacs-anki-lwt-status-2-face
  '((((background dark)) (:background "#431407" :foreground "#fed7aa"))
    (t (:background "#ffedd5" :foreground "#9a3412")))
  "Face for LWT status 2 (hard / learning) terms in reading buffers."
  :group 'emacs-anki-lwt)

(defface emacs-anki-lwt-status-3-face
  '((((background dark)) (:background "#422006" :foreground "#fef08a"))
    (t (:background "#fef9c3" :foreground "#854d0e")))
  "Face for LWT status 3 (learning) terms in reading buffers."
  :group 'emacs-anki-lwt)

(defface emacs-anki-lwt-status-4-face
  '((((background dark)) (:background "#083344" :foreground "#a5f3fc"))
    (t (:background "#cffafe" :foreground "#155e75")))
  "Face for LWT status 4 (familiar) terms in reading buffers."
  :group 'emacs-anki-lwt)

(defface emacs-anki-lwt-status-5-face
  '((((background dark)) (:background "#052e16" :foreground "#bbf7d0"))
    (t (:background "#dcfce7" :foreground "#166534")))
  "Face for LWT status 5 (known) terms in reading buffers."
  :group 'emacs-anki-lwt)

(defvar-local emacs-anki-lwt-lookup--pushed-notes nil
  "Alist mapping entry index -> Anki noteId already pushed in this lookup buffer.")

;; Buffer-local state.  Stored on the lookup buffer's `default-directory'
;; side via buffer-local variables; `setq' inside `with-current-buffer'
;; makes them buffer-local automatically.  Read by the navigation
;; commands and by the Task 6 push path.

(defvar emacs-anki-lwt-lookup--entries nil
  "List of entry alists currently displayed in the lookup buffer.
Set by `emacs-anki-lwt-lookup--render' (which reads it back).
nil means the surface had no entry in the dictionary.")

(defvar emacs-anki-lwt-lookup--surface nil
  "The surface form (string) whose entries are currently shown.")

(defvar emacs-anki-lwt-lookup--context-hint nil
  "When non-nil, the raw (untrimmed) text of the region
that opened the current lookup.  Set by
`emacs-anki-lwt--show-lookup' when called with the
optional FROM-REGION argument (the region-sourced entry
points — `emacs-anki-lwt-lookup-region' — pass the raw
region text).  Read by `emacs-anki-lwt-lookup--render' to
insert a `Context hint: REGION' line between the header
and the entries.  nil when the lookup was not opened from
a region (e.g. from `emacs-anki-lwt-lookup-minibuffer'
or `emacs-anki-lwt-lookup-at-point' with no active
region).")

(defvar emacs-anki-lwt-lookup--source-buffer nil
  "The source buffer (a buffer object) that opened the current
lookup.  Set by `emacs-anki-lwt--show-lookup' to the value of
`current-buffer' at the moment of the call (i.e. the buffer
the user was reading when they invoked an LWT entry point).
Read by `emacs-anki-lwt--do-push' to compute the LWT session
id against the source context: the lookup buffer itself is
`*LWT-Lookup*' (no file of its own), so calling
`emacs-anki-lwt-session-id' there would always return a
`*LWT-Lookup*@TIMESTAMP' id and lose the original file the
user was reading.  nil only when the lookup was opened from
no buffer at all (an edge case the entry points do not
exercise — `emacs-anki-lwt--do-push' falls back to the
lookup buffer's own context in that case).")

(defvar emacs-anki-lwt--notetype-registered nil
  "Non-nil when `note_type_ensure' has been issued for `LWT-Term'.
The push path uses this to gate the first-use RPC: the first
push in a session issues `note_type_ensure', and subsequent
pushes skip it.  Reset by `emacs-anki-lwt-test--reset-rpc-capture'
in tests; production code does not need to reset it because the
LWT-Term definition is durable in the Anki collection.")

(defvar emacs-anki-lwt-lookup-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "n") 'emacs-anki-lwt-lookup-next-entry)
    (define-key map (kbd "p") 'emacs-anki-lwt-lookup-prev-entry)
    (define-key map (kbd "TAB") 'emacs-anki-lwt-lookup-next-entry)
    (define-key map (kbd "<backtab>") 'emacs-anki-lwt-lookup-prev-entry)
    (define-key map (kbd "l") 'emacs-anki-lwt-lookup-switch-back)
    ;; Push bindings: P pushes with status 1; 1..5 push with the
    ;; chosen status.  All six commands share
    ;; `emacs-anki-lwt--do-push' under the hood and are inert
    ;; when the buffer is in the `no entry for SURFACE' state.
    (define-key map (kbd "P") 'emacs-anki-lwt-push-term)
    (define-key map (kbd "1") 'emacs-anki-lwt-mark-status-1)
    (define-key map (kbd "2") 'emacs-anki-lwt-mark-status-2)
    (define-key map (kbd "3") 'emacs-anki-lwt-mark-status-3)
    (define-key map (kbd "4") 'emacs-anki-lwt-mark-status-4)
    (define-key map (kbd "5") 'emacs-anki-lwt-mark-status-5)
    map)
  "Keymap for `emacs-anki-lwt-lookup-mode'.")

(define-derived-mode emacs-anki-lwt-lookup-mode special-mode "LWT-Lookup"
  "Major mode for the `*LWT-Lookup*' reader buffer.
Read-only by inheritance from `special-mode'.
Bindings:
  q         kill this buffer
  n / TAB   move to next entry (wraps at last)
  p / S-TAB move to previous entry (wraps at first)
  l         bury this buffer and return to the source
  P         push entry to Anki with status 1
  1..5      push entry to Anki with status 1..5"
  (setq buffer-read-only t)
  (setq show-trailing-whitespace nil)
  (setq truncate-lines t))

;;; Public entry point

;;;###autoload
(defun emacs-anki-lwt-lookup-at-point ()
  "Look up the surface at point (or active region) in the dict.
When a region is active, the region text wins over the word at
point (per the LWT design: the user explicitly selected the
text, so a deliberate selection beats an implicit boundary).
Opens `*LWT-Lookup*' and focuses its window.
Signals `user-error' when no surface is available."
  (interactive)
  (let ((surface (emacs-anki-lwt--surface-at-point)))
    (unless surface
      (user-error "LWT lookup: no word at point and no active region"))
    (emacs-anki-lwt--show-lookup surface)))

;;;###autoload
(defun emacs-anki-lwt-lookup-region ()
  "Look up the active region's text in the dict.
Opens `*LWT-Lookup*' and renders the surface; a
`Context hint: REGION' line near the top records which
text the lookup is anchored to.  The surface is the
trimmed region text; the hint preserves the original
(so any leading/trailing whitespace in the user's
selection is visible).
Signals `user-error' when no region is active, or when
the region is empty or whitespace-only."
  (interactive)
  (unless (or (use-region-p)
              (and (mark t) (/= (mark t) (point))))
    (user-error "LWT lookup-region: no active region"))
  (let* ((raw (buffer-substring-no-properties
               (min (point) (mark t)) (max (point) (mark t))))
         (surface (string-trim raw)))
    (when (string-empty-p surface)
      (user-error "LWT lookup-region: region is empty or whitespace"))
    (emacs-anki-lwt--show-lookup surface raw)))

;;;###autoload
(defun emacs-anki-lwt-lookup-minibuffer ()
  "Read a surface from the minibuffer and look it up in the dict.
Opens `*LWT-Lookup*' and renders the entries.  This is
the only way to look up a word that is neither at point
nor selected as a region — e.g. a word the user is about
to push for the first time.
Signals `user-error' when the input is empty or
whitespace-only."
  (interactive)
  (let* ((raw (read-string "LWT lookup surface: "))
         (surface (string-trim raw)))
    (when (string-empty-p surface)
      (user-error "LWT lookup-minibuffer: surface is empty or whitespace"))
    (emacs-anki-lwt--show-lookup surface nil)))

;;; Surface selection

(defun emacs-anki-lwt--surface-at-point ()
  "Return the surface to look up: region text if active, else word at point.
Trims whitespace.  Returns nil when neither is available.

A region counts as active when the mark is set and the user
has highlighted the buffer (either via `mark-active' or via
`region-active-p').  The check prefers `mark-active' so the
LWT reader honors an explicit `setq mark-active t' even in
batch/ERT contexts where `transient-mark-mode' is nil and
`region-active-p' returns nil; the Emacs interactive spec
also forces `transient-mark-mode' on in the LWT command so
interactive use follows `region-active-p'."
  (let* ((mark-active (and (mark t) (/= (mark t) (point))))
         (raw (cond (mark-active
                     (buffer-substring-no-properties
                      (min (point) (mark t)) (max (point) (mark t))))
                    ((word-at-point t)
                     (word-at-point t))
                    (t nil))))
    (when raw
      (let ((trimmed (string-trim raw)))
        (and (not (string-empty-p trimmed)) trimmed)))))

;;; Buffer renderer

(defun emacs-anki-lwt--show-lookup (surface &optional from-region)
  "Open or reuse `*LWT-Lookup*' and render SURFACE's entries.
When FROM-REGION is non-nil, store it as the buffer-local
`emacs-anki-lwt-lookup--context-hint' so the renderer
inserts a `Context hint: FROM-REGION' line between the
header and the entries.  Region-sourced entry points pass
the raw region text; minibuffer and at-point entry points
pass nil.  Capture the source buffer (the value of
`current-buffer' at call time) into the buffer-local
`emacs-anki-lwt-lookup--source-buffer' so the push path can
compute the LWT session id against the source context, not
the lookup buffer's own context."
  (let* ((source (current-buffer))
         (entries (emacs-anki-lwt-dict-lookup surface))
         (buf (get-buffer-create emacs-anki-lwt-lookup-buffer-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (emacs-anki-lwt-lookup-mode)
        (setq emacs-anki-lwt-lookup--entries (or entries nil)
              emacs-anki-lwt-lookup--surface surface
              emacs-anki-lwt-lookup--context-hint from-region
              emacs-anki-lwt-lookup--source-buffer source)
        (emacs-anki-lwt-lookup--render)))
    (pop-to-buffer buf)
    (select-window (get-buffer-window buf))))

(defun emacs-anki-lwt-lookup--render ()
  "Render the current surface/entries into the lookup buffer.
If no entries were found for the surface, prints a single
`no entry for SURFACE' line and leaves no entry headers
(so the navigation commands are no-ops).  When
`emacs-anki-lwt-lookup--context-hint' is non-nil, inserts
a `Context hint: REGION' line between the header and the
entries (or between the header and the no-entry line in
the empty-entries case) so the user can see which text
the lookup was anchored to."
  (let ((inhibit-read-only t)
        (surface emacs-anki-lwt-lookup--surface)
        (entries emacs-anki-lwt-lookup--entries)
        (context-hint emacs-anki-lwt-lookup--context-hint))
    (erase-buffer)
    (if (or (null entries) (zerop (length entries)))
        (progn
          (insert (format "LWT Lookup: %s\n" surface))
          (when context-hint
            (insert (format "  Context hint: %s\n" context-hint)))
          (insert (make-string 50 ?─) "\n")
          (insert (propertize (format "no entry for %s\n" surface)
                              'face 'font-lock-warning-face)))
      (insert (format "LWT Lookup: %s (%d sense%s)\n"
                      surface
                      (length entries)
                      (if (= (length entries) 1) "" "s")))
      (when context-hint
        (insert (format "  Context hint: %s\n" context-hint)))
      (insert (make-string 50 ?─) "\n\n")
      (let ((idx 0)
            (total (length entries)))
        (dolist (entry entries)
          (emacs-anki-lwt-lookup--render-entry entry idx total)
          (setq idx (1+ idx))))
      (emacs-anki-lwt-lookup--goto-entry 0))))

(defun emacs-anki-lwt-lookup--render-entry (entry idx total)
  "Render one ENTRY at zero-based index IDX of TOTAL entries.
Place a `lwt-entry' text property on the entry header so
`emacs-anki-lwt-lookup--goto-entry' can navigate to it."
  (insert (propertize (format "  %s" (or (alist-get :word entry) ""))
                      'lwt-entry idx
                      'face 'bold))
  (insert (format "                                              [%d/%d]\n"
                  (1+ idx) total))
  (insert (format "    reading:     %s\n"
                  (or (alist-get :reading entry) "")))
  (insert (format "    translation: %s\n"
                  (or (alist-get :translation entry) "")))
  (insert (format "    context:     %s"
                  (or (alist-get :context entry) "")))
  (unless (= idx (1- total))
    (insert "\n")))

;;; Navigation

(defun emacs-anki-lwt-lookup--current-entry-index ()
  "Return the zero-based entry index at point, or nil if not on an entry."
  (get-text-property (line-beginning-position) 'lwt-entry))

(defun emacs-anki-lwt-lookup--goto-entry (idx)
  "Move point to the start of the line for entry IDX.
Walks forward through `lwt-entry' property changes until it
finds one whose value is IDX, then jumps to its line start.
If no such entry exists (e.g. IDX is out of range), point
stays put."
  (goto-char (point-min))
  (let ((pos (point-min))
        (found nil))
    (while (and (not found) (not (= pos (point-max))))
      (let ((next (next-single-property-change pos 'lwt-entry nil (point-max))))
        (cond
         ((null next)
          (setq pos (point-max)))
         ((eq (get-text-property next 'lwt-entry) idx)
          (goto-char next)
          (beginning-of-line)
          (setq found t))
         (t
          (setq pos (1+ next))))))
    found))

(defun emacs-anki-lwt-lookup-next-entry ()
  "Move to the next entry, wrapping at the last.
No-op when the buffer has no entries."
  (interactive)
  (let ((total (length emacs-anki-lwt-lookup--entries)))
    (when (> total 0)
      (let ((current (or (emacs-anki-lwt-lookup--current-entry-index) 0)))
        (emacs-anki-lwt-lookup--goto-entry (mod (1+ current) total))))))

(defun emacs-anki-lwt-lookup-prev-entry ()
  "Move to the previous entry, wrapping at the first.
No-op when the buffer has no entries."
  (interactive)
  (let ((total (length emacs-anki-lwt-lookup--entries)))
    (when (> total 0)
      (let ((current (or (emacs-anki-lwt-lookup--current-entry-index) 0)))
        (emacs-anki-lwt-lookup--goto-entry (mod (1- current) total))))))

(defun emacs-anki-lwt-lookup-switch-back ()
  "Bury the lookup buffer and return focus to the source buffer.
Implemented as `quit-window' so the window is removed when the
lookup buffer was popped to a new window, and the buffer is
buried when it shared the source's window."
  (interactive)
  (quit-window))

;;; Push to Anki (Tasks 6 + 7)

(defun emacs-anki-lwt-status-update (note-id status)
  "Converge the Anki-side Status field and the LWT::status::N
tag of the LWT-Term note NOTE-ID to STATUS (1-5).

The Status field is set to the string form of STATUS, and
every `LWT::status::M' (M != N) tag the note currently
carries is removed while the new `LWT::status::N' tag is
added.  Field and tag agree after this single Lisp call —
no half-state is observable to the user between the
field write and the tag writes.  This is the
user-visible atomicity the Allium contract's
`status-update' rule requires; it is not a database
transaction.

The field write is conditional: when the existing Status
field already equals the new value, no `note_update'
fires (this keeps the note's csum/mtime low for
repeated status touches that do not change the value).

The tag write is also conditional: only stale
`LWT::status::*' tags are removed, and the new tag is
added only when not already present.

STATUS must be an integer in 1..5 (the Allium
`status-in-range' rule).  Out-of-range values signal
`wrong-type-argument' with a message naming the value,
BEFORE any RPC fires — the validation is in the Lisp
layer, not at the collection level."
  (unless (and (integerp status) (>= status 1) (<= status 5))
    (signal 'wrong-type-argument
            (list '(integer 1 5) status)))
  (let* ((new-tag (format "LWT::status::%d" status))
         (new-field (number-to-string status))
         (info (emacs-anki--rpc "notes_info"
                                (list (cons 'notes (list note-id)))))
         (row (and (consp info) (car info)))
         ;; `notes_info' answers each field as `((value . V) (order . N))'.
         (current-field (alist-get 'value
                                   (alist-get 'Status (alist-get 'fields row))))
         (current-tags (alist-get 'tags row))
         (stale-tags (cl-remove-if-not
                      (lambda (tag) (and (stringp tag)
                                         (string-prefix-p "LWT::status::" tag)
                                         (not (string= tag new-tag))))
                      current-tags)))
    (when (not (equal current-field new-field))
      (emacs-anki--rpc "note_update"
                       (list (cons 'noteId note-id)
                             (cons 'fields
                                   (list (cons 'Status new-field))))))
    (dolist (tag stale-tags)
      (emacs-anki--rpc "note_tags_remove"
                       (list (cons 'noteIds (list note-id))
                             (cons 'tags (list tag)))))
    (unless (member new-tag current-tags)
      (emacs-anki--rpc "note_tags_add"
                       (list (cons 'noteIds (list note-id))
                             (cons 'tags (list new-tag)))))
    nil))

(defun emacs-anki-lwt--do-push (status)
  "Push the entry at point to Anki with the chosen STATUS.
Issues `note_type_ensure' (first-use only) and `note_create',
then calls `emacs-anki-lwt-status-update' with the chosen
status and `emacs-anki-ir-register-term' with the new note id.
Renders a `card #N created' line in the lookup buffer.
Inert when the buffer is in the `no entry for SURFACE' state
(`emacs-anki-lwt-lookup--entries' is nil) or when the entry
at point cannot be located."
  (let* ((entries emacs-anki-lwt-lookup--entries)
         (idx (or (emacs-anki-lwt-lookup--current-entry-index) 0))
         (entry (and entries (nth idx entries)))
         (existing-id (alist-get idx emacs-anki-lwt-lookup--pushed-notes)))
    (when entry
      (if existing-id
          (progn
            (emacs-anki-lwt-status-update existing-id status)
            (let ((inhibit-read-only t))
              (goto-char (point-max))
              (insert (format "\ncard #%d updated to status %d\n" existing-id status))))
        (unless emacs-anki-lwt--notetype-registered
          (emacs-anki--rpc
           "note_type_ensure"
           (list (cons 'noteTypeSpec
                       (list (cons 'name "LWT-Term")
                             (cons 'fields
                                   ["Word" "Reading" "Translation"
                                    "Context" "Status" "Session"])
                             (cons 'templates
                                   [((name . "Recognition")
                                     (qfmt . "{{Word}}")
                                     (afmt . "{{Translation}}"))
                                    ((name . "Recall")
                                     (qfmt . "{{Translation}}")
                                     (afmt . "{{Word}}"))])))))
          (setq emacs-anki-lwt--notetype-registered t))
        (let* ((fields
                (list (cons 'Word        (or (alist-get :word entry) ""))
                      (cons 'Reading     (or (alist-get :reading entry) ""))
                      (cons 'Translation (or (alist-get :translation entry) ""))
                      (cons 'Context     (or (alist-get :context entry)
                                             emacs-anki-lwt-lookup--context-hint
                                             ""))
                      (cons 'Status      status)
                      (cons 'Session
                            (let ((source emacs-anki-lwt-lookup--source-buffer))
                              (if (and source (buffer-live-p source))
                                  (with-current-buffer source
                                    (emacs-anki-lwt-session-id))
                                (emacs-anki-lwt-session-id))))))
               (created (emacs-anki--rpc
                         "note_create"
                         (list (cons 'deck emacs-anki-lwt-deck)
                               (cons 'noteType "LWT-Term")
                               (cons 'fields fields))))
               (note-id (alist-get 'noteId created)))
          (when note-id
            (setf (alist-get idx emacs-anki-lwt-lookup--pushed-notes) note-id)
            (emacs-anki-lwt-status-update note-id status)
            (emacs-anki-ir-register-term note-id)
            (let ((inhibit-read-only t))
              (goto-char (point-max))
              (insert (format "\ncard #%d created\n" note-id)))))))))

(defun emacs-anki-lwt-push-term ()
  "Push the entry at point in `*LWT-Lookup*' to Anki with status 1.
Bound to P in the lookup buffer.  Inert in the `no entry for
SURFACE' state."
  (interactive)
  (emacs-anki-lwt--do-push 1))

(defun emacs-anki-lwt-mark-status-1 ()
  "Push the entry at point with status 1.  Inert in no-entry state."
  (interactive)
  (emacs-anki-lwt--do-push 1))

(defun emacs-anki-lwt-mark-status-2 ()
  "Push the entry at point with status 2.  Inert in no-entry state."
  (interactive)
  (emacs-anki-lwt--do-push 2))

(defun emacs-anki-lwt-mark-status-3 ()
  "Push the entry at point with status 3.  Inert in no-entry state."
  (interactive)
  (emacs-anki-lwt--do-push 3))

(defun emacs-anki-lwt-mark-status-4 ()
  "Push the entry at point with status 4.  Inert in no-entry state."
  (interactive)
  (emacs-anki-lwt--do-push 4))

(defun emacs-anki-lwt-mark-status-5 ()
  "Push the entry at point with status 5.  Inert in no-entry state."
  (interactive)
  (emacs-anki-lwt--do-push 5))

;;; Minor mode and session id (Task 9)
;;
;; `emacs-anki-lwt-mode' is a per-buffer minor mode that
;; binds `C-c . l' to `emacs-anki-lwt-lookup-at-point'.
;; The region and minibuffer entry points are reached via
;; M-x so the prefix stays short and discoverable; the
;; design spec's "any buffer" claim is satisfied by the
;; minor mode (the user enables it in source buffers
;; they want to read with LWT).  `emacs-anki-lwt-session-id'
;; returns `<file-basename>@<timestamp>' — the same
;; timestamp is returned for two calls within the same
;; second (no sub-second field) so a session has a
;; stable id during rapid lookups; the timestamp changes
;; at the second boundary so two lookups a minute apart
;; can still be told apart.  For buffers with no
;; `buffer-file-name' (e.g. `*scratch*'), the source
;; portion is the buffer name.

(defvar emacs-anki-lwt-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c . l") 'emacs-anki-lwt-lookup-at-point)
    map)
  "Keymap for `emacs-anki-lwt-mode'.
Only `C-c . l' is bound — to
`emacs-anki-lwt-lookup-at-point', which honors an active
region when one is set.  The region and minibuffer entry
points are reached via M-x.")

;;;###autoload
(define-minor-mode emacs-anki-lwt-mode
  "Minor mode for the Learn-with-Texts reader and push path.
When enabled in a buffer,
\\<emacs-anki-lwt-mode-map>\\[emacs-anki-lwt-lookup-at-point]
looks up the word at point (or the active region) in the
LWT dictionary and opens `*LWT-Lookup*'.  The mode is
buffer-local: enabling it in one buffer does not enable
it in another.  Pair it with
`emacs-anki-lwt-lookup-region' / -minibuffer (reached
via M-x) for the wider surface-form entry points."
  :init-value nil
  :keymap emacs-anki-lwt-mode-map
  ())

(defun emacs-anki-lwt-session-id ()
  "Return a string identifying the current LWT session.
Format: `<source>@<timestamp>' where:
  - SOURCE is the basename of `buffer-file-name' (or the
    buffer name when `buffer-file-name' is nil — e.g.
    `*scratch*'), and
  - TIMESTAMP is `format-time-string \"%Y%m%d%H%M%S\"'
    at call time (no sub-second field, so two calls in
    the same second return equal ids).

Used to populate the `Session' field of every LWT-Term
note pushed from this buffer: `emacs-anki-lwt--do-push'
reads the id at push time, in the source buffer the lookup
was opened from, and writes it to the note."
  (let* ((source (or (and (buffer-file-name)
                           (file-name-nondirectory (buffer-file-name)))
                      (buffer-name)))
         (stamp (format-time-string "%Y%m%d%H%M%S")))
    (concat source "@" stamp)))

;;; In-Buffer Vocabulary Familiarity Highlighting

(defun emacs-anki-lwt--status-face (status)
  "Return the highlight face for LWT familiarity STATUS (1..5)."
  (pcase status
    (1 'emacs-anki-lwt-status-1-face)
    (2 'emacs-anki-lwt-status-2-face)
    (3 'emacs-anki-lwt-status-3-face)
    (4 'emacs-anki-lwt-status-4-face)
    (_ 'emacs-anki-lwt-status-5-face)))

(defun emacs-anki-lwt--fetch-term-statuses ()
  "Fetch all `LWT-Term' notes from Anki as a hash table of `WORD -> PLIST'."
  (let* ((resp (emacs-anki--rpc "browser_search"
                                '((query . "\"note:LWT-Term\"") (limit . 2000))
                                20))
         (rows (append (or (alist-get 'rows resp nil nil #'equal)
                           (alist-get 'cards resp nil nil #'equal))
                       nil))
         (nids (delete-dups (delq nil (mapcar (lambda (r) (alist-get 'noteId r nil nil #'equal)) rows))))
         (notes (when nids (append (emacs-anki--rpc "notes_info" `((notes . ,nids)) 20) nil)))
         (table (make-hash-table :test #'equal)))
    (dolist (note notes)
      (when (listp note)
        (let* ((fields (alist-get 'fields note))
               (word (string-trim (or (alist-get 'value (alist-get 'Word fields)) "")))
               (reading (string-trim (or (alist-get 'value (alist-get 'Reading fields)) "")))
               (trans (string-trim (or (alist-get 'value (alist-get 'Translation fields)) "")))
               (st-str (string-trim (or (alist-get 'value (alist-get 'Status fields)) "1")))
               (status (max 1 (min 5 (or (and (string-match-p "\\`[1-5]\\'" st-str)
                                              (string-to-number st-str))
                                         1)))))
          (unless (string-empty-p word)
            (puthash word (list :status status :reading reading :translation trans
                                :note-id (alist-get 'noteId note))
                     table)))))
    table))

;;;###autoload
(defun emacs-anki-lwt-clear-highlights ()
  "Remove all LWT familiarity highlight overlays from the current buffer."
  (interactive)
  (remove-overlays (point-min) (point-max) 'emacs-anki-lwt-highlight t))

;;;###autoload
(defun emacs-anki-lwt-highlight-buffer ()
  "Highlight all known `LWT-Term' vocabulary in the current buffer by status."
  (interactive)
  (emacs-anki-lwt-clear-highlights)
  (let ((table (emacs-anki-lwt--fetch-term-statuses))
        (words nil)
        (count 0))
    (maphash (lambda (w _info) (push w words)) table)
    (when words
      ;; Longest-first prevents shorter substrings from shadowing longer terms.
      (setq words (sort words (lambda (a b) (> (length a) (length b)))))
      (let ((re (regexp-opt words))
            (case-fold-search t))
        (save-excursion
          (goto-char (point-min))
          (while (re-search-forward re nil t)
            (let* ((match (match-string-no-properties 0))
                   (info (or (gethash match table)
                             (gethash (downcase match) table))))
              (when info
                (let* ((status (plist-get info :status))
                       (ov (make-overlay (match-beginning 0) (match-end 0))))
                  (overlay-put ov 'emacs-anki-lwt-highlight t)
                  (overlay-put ov 'face (emacs-anki-lwt--status-face status))
                  (overlay-put ov 'help-echo
                               (format "[LWT %d] %s%s — %s"
                                       status match
                                       (let ((r (plist-get info :reading)))
                                         (if (string-empty-p r) "" (format " (%s)" r)))
                                       (plist-get info :translation)))
                  (setq count (1+ count)))))))))
    (message "LWT highlighted %d term occurrence(s)" count)
    count))

(provide 'emacs-anki-lwt)
;;; emacs-anki-lwt.el ends here
