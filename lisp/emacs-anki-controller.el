;;; emacs-anki-controller.el --- Gamepad controller adapter for emacs-anki -*- lexical-binding: t; -*-

;; Author: emacs-anki contributors
;; Package-Requires: ((emacs "29.1"))
;; Keywords: tools, learning
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;; CONTROLLER-INTEGRATION-1 adapter.  Spawns a stdlib-only Python helper
;; (scripts/emacs-anki-controller-helper.py) via `make-process', parses
;; one event per line from the helper's stdout, and dispatches to
;; existing `emacs-anki.el' actions through a per-context binding table
;; (reviewer / deck-browser / global) modeled on Contanki's
;; per-context binding with global fallback.
;;
;; Spec:     docs/specs/2026-10-12-controller-integration-design.md
;; Allium:   docs/requirements/2026-10-12-controller-integration.allium
;; Reference: Contanki (AnkiWeb 1898790263, AGPL-3.0).

;;; Code:

(defgroup emacs-anki-controller nil
  "Gamepad controller support for emacs-anki."
  :group 'emacs-anki)

(defcustom emacs-anki-controller-helper-program nil
  "Path of the gamepad helper script.
When nil, `emacs-anki-controller-mode' refuses to enable."
  :type '(choice (const :tag "Disabled" nil)
                 (file :tag "Helper script"))
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-bindings
  '(("reviewer" (("A"   . emacs-anki-study-show-answer)
                 ("LB"  . emacs-anki-study-answer-again)
                 ("X"   . emacs-anki-study-answer-hard)
                 ("Y"   . emacs-anki-study-answer-good)
                 ("B"   . emacs-anki-study-answer-easy)
                 ("UP"  . emacs-anki-study-undo)))
    ("deck-browser" (("A"   . emacs-anki-decks-start-study)
                      ("UP"  . previous-line)
                      ("DOWN" . next-line)))
    ("global" (("START"  . emacs-anki-controller-toggle-mode)
               ("SELECT" . emacs-anki-controller-show-bindings-help))))
  "Per-context controller bindings.
Each entry is (CONTEXT . ALIST) where CONTEXT is one of
\"reviewer\", \"deck-browser\", \"global\".  Lookup is per-context
first, then global fallback (Contanki-compatible).  Unbound events
drop silently."
  :type '(repeat (cons string (repeat (cons string symbol))))
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-axis-deadzone 0.15
  "Axis dead-zone.  Axis values below this magnitude are reported
as 0.0; only changes above this magnitude are emitted."
  :type 'number
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-debug nil
  "When non-nil, echo every parsed event to *Messages*."
  :type 'boolean
  :group 'emacs-anki-controller)

(defvar emacs-anki-controller--process nil
  "The current helper process object, or nil.")

(defvar emacs-anki-controller--context 'reviewer
  "The emacs-anki context to use for binding lookup.
Updated by `emacs-anki-controller--set-context!' from
`emacs-anki.el' when entering a reviewer / deck-browser buffer.")

;; ---------------------------------------------------------------------
;; Task 2: line parser
;; ---------------------------------------------------------------------

(defun emacs-anki-controller--parse-line (line)
  "Parse a single helper stdout line.
Return one of:
  (button NAME STATE)   for BUTTON_DOWN/BUTTON_UP, NAME and STATE are interned
  (axis NAME VALUE)     for AXIS, NAME is interned, VALUE is a float
  (status KIND)         for STATUS (unavailable|unsupported), KIND is interned
  :error                for malformed input."
  (let* ((parts (split-string (string-trim line) " " t)))
    (pcase (length parts)
      (0 :error)
      (2 (let ((kind (nth 0 parts))
               (arg  (intern (nth 1 parts))))
           (cond
            ((string= kind "BUTTON_DOWN") (list 'button arg 'down))
            ((string= kind "BUTTON_UP")   (list 'button arg 'up))
            ((string= kind "STATUS")      (list 'status arg))
            (t :error))))
      (3 (if (string= (nth 0 parts) "AXIS")
             (let* ((raw (nth 2 parts)))
               (if (and (not (string= raw ""))
                        (string-match-p "^[+-]?[0-9]+\\(\\.[0-9]+\\)?$" raw))
                   (list 'axis (intern (nth 1 parts)) (string-to-number raw))
                 :error))
           :error))
      (_ :error))))

;; ---------------------------------------------------------------------
;; Task 3: binding resolver
;; ---------------------------------------------------------------------

(defun emacs-anki-controller--resolve (_kind name context)
  "Look up the symbol bound to NAME in CONTEXT.
Falls back to the global context.  Returns nil when unbound.
NAME may be a string or a symbol; strings match user-facing
binding table keys directly, symbols are converted to their
print name.  KIND is reserved for a future context where
button/axis bindings are stored separately; today the
per-context table is shared."
  (let* ((name-key (if (stringp name) name (symbol-name name)))
         (context-key (symbol-name context))
         (table (assoc context-key emacs-anki-controller-bindings))
         (entry (and table (assoc name-key (cadr table)))))
    (if entry
        (cdr entry)
      (let* ((global (assoc "global" emacs-anki-controller-bindings))
             (g (and global (assoc name-key (cadr global)))))
        (if g (cdr g) nil)))))

(defun emacs-anki-controller--check-bindings ()
  "Verify every binding in `emacs-anki-controller-bindings' references
an fboundp symbol.  Signal user-error listing the first missing symbol."
  (let ((missing nil))
    (dolist (ctx emacs-anki-controller-bindings)
      (dolist (pair (cadr ctx))
        (let ((sym (cdr pair)))
          (unless (or (null sym) (fboundp sym))
            (push (format "%s -> %s" (car ctx) sym) missing)))))
    (when missing
      (user-error
       "emacs-anki-controller: bindings reference undefined symbols: %s"
       (mapconcat #'identity (nreverse missing) ", ")))))

;; ---------------------------------------------------------------------
;; Task 4: dispatcher, process filter, sentinel, mode
;; ---------------------------------------------------------------------

(defun emacs-anki-controller--current-context ()
  "Return the current emacs-anki context symbol."
  (or (and (boundp 'emacs-anki-controller--context)
           emacs-anki-controller--context)
      'reviewer))

(defun emacs-anki-controller--on-line (line context)
  "Parse LINE and dispatch the resolved symbol in CONTEXT.
Malformed lines and unbound events are silent (no error, no
message).  STATUS lines show a one-shot `message' so the user
sees why the helper went inert."
  (let ((parsed (emacs-anki-controller--parse-line line)))
    (when (and emacs-anki-controller-debug
               (not (eq parsed :error)))
      (message "emacs-anki-controller: %S" parsed))
    (pcase parsed
      (`(button ,name down)
       (let ((sym (emacs-anki-controller--resolve 'button name context)))
         (when sym (funcall sym))))
      (`(axis ,name ,_)
       (let ((sym (emacs-anki-controller--resolve 'axis name context)))
         (when sym (funcall sym))))
      (`(status ,kind)
       (emacs-anki-controller--on-status kind))
      (_ nil))))

(defun emacs-anki-controller--on-status (kind)
  "Handle a STATUS line from the helper.  The helper exits 0 right
after this line, so the sentinel will fire next; this function only
emits the user-visible message."
  (pcase kind
    ("unavailable" (message "emacs-anki-controller: no gamepad detected"))
    ("unsupported" (message "emacs-anki-controller: controller not supported on this platform"))
    (_ (message "emacs-anki-controller: %s" kind))))

(defun emacs-anki-controller--filter (proc string)
  "Process filter: dispatch each complete line in STRING.
Output arrives in arbitrary chunks, so the text after the last LF is
kept on PROC and prepended to the next chunk; only complete lines are
dispatched."
  (let* ((data (concat (process-get proc 'emacs-anki-controller-pending)
                       string))
         (start 0)
         (end nil))
    (while (setq end (string-search "\n" data start))
      (emacs-anki-controller--on-line
       (substring data start end)
       (emacs-anki-controller--current-context))
      (setq start (1+ end)))
    (process-put proc 'emacs-anki-controller-pending (substring data start))))

(defun emacs-anki-controller--sentinel (proc event)
  "Process sentinel: once PROC has ended, release its buffer and state.
A helper that exits 0 (it does after a STATUS line) leaves the mode on.
Any other end -- non-zero exit, signal -- is reported and turns the
mode off, so the mode never claims a helper that is gone."
  (unless (process-live-p proc)
    (when (buffer-live-p (process-buffer proc))
      (kill-buffer (process-buffer proc)))
    (when (eq proc emacs-anki-controller--process)
      (setq emacs-anki-controller--process nil)
      (if (and (eq (process-status proc) 'exit)
               (zerop (process-exit-status proc)))
          (message "emacs-anki-controller: helper exited")
        (message "emacs-anki-controller: helper failed: %s"
                 (string-trim event))
        (emacs-anki-controller-mode -1)))))

(defun emacs-anki-controller--start ()
  "Spawn the helper and store the process."
  (unless emacs-anki-controller-helper-program
    (user-error
     "emacs-anki-controller: `emacs-anki-controller-helper-program' is nil"))
  (emacs-anki-controller--check-bindings)
  (let* ((buf (generate-new-buffer " *emacs-anki-controller*"))
         (proc (make-process
                :name "emacs-anki-controller-helper"
                :buffer buf
                :command (list emacs-anki-controller-helper-program)
                :filter #'emacs-anki-controller--filter
                :sentinel #'emacs-anki-controller--sentinel
                :coding 'utf-8-emacs-unix
                :connection-type 'pipe
                :noquery t)))
    (setq emacs-anki-controller--process proc)
    proc))

(defun emacs-anki-controller--stop ()
  "Stop the helper and clean up."
  (when emacs-anki-controller--process
    (let ((buffer (process-buffer emacs-anki-controller--process)))
      (when (process-live-p emacs-anki-controller--process)
        (delete-process emacs-anki-controller--process))
      (when (buffer-live-p buffer)
        (kill-buffer buffer))))
  (setq emacs-anki-controller--process nil))

(define-minor-mode emacs-anki-controller-mode
  "Global minor mode: route gamepad events to emacs-anki actions."
  :global t
  :lighter " pad"
  :group 'emacs-anki-controller
  (if emacs-anki-controller-mode
      (emacs-anki-controller--start)
    (emacs-anki-controller--stop)))

(defun emacs-anki-controller-show-bindings-help ()
  "Show the current binding table in a help buffer."
  (interactive)
  (with-help-window "*emacs-anki-controller bindings*"
    (princ "emacs-anki-controller bindings:\n")
    (dolist (ctx emacs-anki-controller-bindings)
      (princ (format "\n%s:\n" (car ctx)))
      (dolist (pair (cadr ctx))
        (princ (format "  %-7s -> %s\n" (car pair) (cdr pair)))))))

(defun emacs-anki-controller-toggle-mode ()
  "Toggle `emacs-anki-controller-mode'."
  (interactive)
  (emacs-anki-controller-mode 'toggle))

(add-hook 'kill-emacs-hook
          (lambda ()
            (when (process-live-p emacs-anki-controller--process)
              (signal-process emacs-anki-controller--process 'SIGTERM)
              (let ((deadline (+ (float-time) 1.0)))
                (while (and (process-live-p emacs-anki-controller--process)
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (when (process-live-p emacs-anki-controller--process)
                (signal-process emacs-anki-controller--process 'SIGKILL)))))

(provide 'emacs-anki-controller)
;;; emacs-anki-controller.el ends here
