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

(require 'seq)

(defgroup emacs-anki-controller nil
  "Gamepad controller support for emacs-anki."
  :group 'emacs-anki)

(defcustom emacs-anki-controller-helper-program nil
  "Path of the gamepad helper script.
When nil, `emacs-anki-controller-mode' refuses to enable."
  :type '(choice (const :tag "Disabled" nil)
                 (file :tag "Helper script"))
  :group 'emacs-anki-controller)

(defcustom emacs-anki-controller-profile nil
  "Pad layout the helper decodes, passed as its `--profile' flag.
`default' is the common Xbox layout with the triggers as buttons 6 and 7
and Select/Start as buttons 8 and 9.  `xpad' is the layout of the Linux
xpad driver, where the triggers are axes and Back/Start are buttons 6 and 7.
When nil no flag is passed, and the helper reads the environment variable
EMACS_ANKI_CONTROLLER_PROFILE, else uses `default'."
  :type '(choice (const :tag "Helper's own choice" nil)
                 (const :tag "Default layout" default)
                 (const :tag "Linux xpad driver" xpad))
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
    ("browser" (("A"   . emacs-anki-browser-open-card)
                ("UP"  . previous-line)
                ("DOWN" . next-line)))
    ("global" (("START"  . emacs-anki-controller-toggle-mode)
               ("SELECT" . emacs-anki-controller-show-bindings-help))))
  "Per-context controller bindings.
Each entry is (CONTEXT . ALIST) where CONTEXT is one of
\"reviewer\" (study buffer), \"deck-browser\" (deck list and deck
detail), \"browser\" (card browser), \"global\".  Lookup is per-context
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
Set by `emacs-anki-controller--track-context' when a study, deck list,
deck detail or card browser buffer enters its major mode, and while the mode
is on whenever the selected window shows another buffer, `global' for one
outside emacs-anki.")

(defconst emacs-anki-controller--mode-contexts
  '((emacs-anki-study-mode . reviewer)
    (emacs-anki-decks-mode . deck-browser)
    (emacs-anki-deck-mode . deck-browser)
    (emacs-anki-browser-mode . browser))
  "Major modes of emacs-anki buffers and the binding context each selects.")

(defun emacs-anki-controller--buffer-context ()
  "Return the binding context of the current buffer's major mode, or nil."
  (cdr (seq-find (lambda (entry) (derived-mode-p (car entry)))
                 emacs-anki-controller--mode-contexts)))

(defun emacs-anki-controller--track-context ()
  "Select the binding context for the major mode just entered.
Runs from the mode hooks of `emacs-anki-controller--mode-contexts'."
  (when-let* ((context (emacs-anki-controller--buffer-context)))
    (setq emacs-anki-controller--context context)))

(defun emacs-anki-controller--track-selected-buffer (&rest _)
  "Select the binding context of the buffer the selected window shows.
Runs from `window-state-change-functions' while `emacs-anki-controller-mode'
is on, so a switch between emacs-anki buffers with `C-x b' or `C-x o'
changes the context, which entering a major mode alone would not.  A buffer
of no emacs-anki mode selects `global', so the controller does not go on
driving the study commands from an unrelated buffer."
  (setq emacs-anki-controller--context
        (or (with-current-buffer (window-buffer (selected-window))
              (emacs-anki-controller--buffer-context))
            'global)))

(dolist (entry emacs-anki-controller--mode-contexts)
  (add-hook (intern (format "%s-hook" (car entry)))
            #'emacs-anki-controller--track-context))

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

(defun emacs-anki-controller--run (command)
  "Call COMMAND in the buffer the user is looking at.
The filter runs in the helper's process buffer, but deck and browser
commands act on the current buffer and point.  An error from COMMAND is
reported rather than raised: an error escaping a process filter stalls
Emacs and drops the rest of the chunk."
  (with-current-buffer (window-buffer (selected-window))
    (condition-case err
        (funcall command)
      (error (message "emacs-anki-controller: %s failed: %s"
                      command (error-message-string err))))))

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
         (when sym (emacs-anki-controller--run sym))))
      (`(axis ,name ,_)
       (let ((sym (emacs-anki-controller--resolve 'axis name context)))
         (when sym (emacs-anki-controller--run sym))))
      (`(status ,kind)
       (emacs-anki-controller--on-status kind))
      (_ nil))))

(defun emacs-anki-controller--on-status (kind)
  "Handle a STATUS line from the helper.  The helper exits 0 right
after this line, so the sentinel will fire next; this function only
emits the user-visible message."
  (pcase kind
    ('unavailable (message "emacs-anki-controller: no gamepad detected"))
    ('unsupported (message "emacs-anki-controller: controller not supported on this platform"))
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
                :command (append (list emacs-anki-controller-helper-program)
                                 (when emacs-anki-controller-profile
                                   (list "--profile"
                                         (symbol-name emacs-anki-controller-profile))))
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
      (progn
        (emacs-anki-controller--start)
        (emacs-anki-controller--track-selected-buffer)
        (add-hook 'window-state-change-functions
                  #'emacs-anki-controller--track-selected-buffer))
    (remove-hook 'window-state-change-functions
                 #'emacs-anki-controller--track-selected-buffer)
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
