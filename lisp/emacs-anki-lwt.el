;;; emacs-anki-lwt.el --- Learn-with-Texts reader and push path -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;; Spec:     docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;; Plan:     docs/plans/2026-10-11-lwt-learning-with-texts-plan.md
;;
;; v1 ships the reader only: `emacs-anki-lwt-lookup-at-point' (and
;; the region/minibuffer entry points that share its renderer)
;; open `*LWT-Lookup*' with the dict entries for the surface and
;; let the user navigate between them.  Push bindings (`P',
;; `1'..`5') are bound to `ignore' in v1 and replaced with a real
;; Anki-side push in Task 6; status sync follows in Task 7.
;;
;; The reader depends on `emacs-anki-lwt-dict' for lookups.  The
;; split keeps the test surface narrow: dict tests parse fixture
;; files, reader tests inject a preloaded hash via
;; `emacs-anki-lwt-dict--install-fixture' (a test-only helper in
;; the dict module, gated by `emacs-anki-lwt-dict--test-mode').

;;; Code:

(require 'cl-lib)
(require 'thingatpt)

(defgroup emacs-anki-lwt nil
  "Learn-with-Texts (LWT) reader and push path."
  :group 'emacs-anki)

(defcustom emacs-anki-lwt-lookup-buffer-name "*LWT-Lookup*"
  "Name of the LWT lookup buffer.  Tests reuse this constant
to locate the buffer; the LWT module owns the contents."
  :type 'string
  :group 'emacs-anki-lwt)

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

(defvar emacs-anki-lwt-lookup-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "q") 'kill-this-buffer)
    (define-key map (kbd "n") 'emacs-anki-lwt-lookup-next-entry)
    (define-key map (kbd "p") 'emacs-anki-lwt-lookup-prev-entry)
    (define-key map (kbd "TAB") 'emacs-anki-lwt-lookup-next-entry)
    (define-key map (kbd "<backtab>") 'emacs-anki-lwt-lookup-prev-entry)
    (define-key map (kbd "l") 'emacs-anki-lwt-lookup-switch-back)
    ;; Push bindings: Task 5 binds them to `ignore' so the keymap
    ;; is in place but no RPC fires.  Task 6 replaces `ignore' with
    ;; `emacs-anki-lwt-push-term' (for P) and
    ;; `emacs-anki-lwt-mark-status' (for 1..5).
    (define-key map (kbd "P") 'ignore)
    (define-key map (kbd "1") 'ignore)
    (define-key map (kbd "2") 'ignore)
    (define-key map (kbd "3") 'ignore)
    (define-key map (kbd "4") 'ignore)
    (define-key map (kbd "5") 'ignore)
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
  P         (Task 5) inert; (Task 6) push entry to Anki
  1..5      (Task 5) inert; (Task 6) push entry with status 1..5"
  (setq buffer-read-only t)
  (setq show-trailing-whitespace nil)
  (setq truncate-lines t))

;;; Public entry point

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

(defun emacs-anki-lwt--show-lookup (surface)
  "Open or reuse `*LWT-Lookup*' and render SURFACE's entries there."
  (let* ((entries (emacs-anki-lwt-dict-lookup surface))
         (buf (get-buffer-create emacs-anki-lwt-lookup-buffer-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (emacs-anki-lwt-lookup-mode)
        (setq emacs-anki-lwt-lookup--entries (or entries nil)
              emacs-anki-lwt-lookup--surface surface)
        (emacs-anki-lwt-lookup--render)))
    (pop-to-buffer buf)
    (select-window (get-buffer-window buf))))

(defun emacs-anki-lwt-lookup--render ()
  "Render the current surface/entries into the lookup buffer.
If no entries were found for the surface, prints a single
`no entry for SURFACE' line and leaves no entry headers
(so the navigation commands are no-ops)."
  (let ((inhibit-read-only t)
        (surface emacs-anki-lwt-lookup--surface)
        (entries emacs-anki-lwt-lookup--entries))
    (erase-buffer)
    (if (or (null entries) (zerop (length entries)))
        (progn
          (insert (format "LWT Lookup: %s\n" surface))
          (insert (make-string 50 ?─) "\n")
          (insert (propertize (format "no entry for %s\n" surface)
                              'face 'font-lock-warning-face)))
      (insert (format "LWT Lookup: %s (%d sense%s)\n"
                      surface
                      (length entries)
                      (if (= (length entries) 1) "" "s")))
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

(provide 'emacs-anki-lwt)
;;; emacs-anki-lwt.el ends here
