;;; emacs-anki-controller-test.el --- Tests for the gamepad controller adapter -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-12-controller-integration.allium
;; Plan:     docs/plans/2026-10-12-controller-integration-plan.md
;;
;; These tests lock the shape the Elisp parser/resolver must produce
;; from the line-delimited event stream written by
;; scripts/emacs-anki-controller-helper.py.  Tasks 2/3/4 of the plan
;; add the corresponding functions to lisp/emacs-anki-controller.el
;; in lockstep: each RED here is followed by the GREEN implementation
;; in the same commit.

;;; Code:

(require 'ert)
(require 'cl-lib)

(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (defconst emacs-anki-controller-test--root root)
  (add-to-list 'load-path (expand-file-name "lisp" root))
  (add-to-list 'load-path (expand-file-name "lisp/vendor" root)))

(require 'emacs-anki)
(require 'emacs-anki-controller)

;; ---------------------------------------------------------------------
;; Task 2: line parser
;; ---------------------------------------------------------------------

(ert-deftest test-line-parser-button-down ()
  "BUTTON_DOWN <name>\\n parses to (button <name> down)."
  (should (equal (emacs-anki-controller--parse-line "BUTTON_DOWN A\n")
                 '(button A down))))

(ert-deftest test-line-parser-button-up ()
  "BUTTON_UP <name>\\n parses to (button <name> up)."
  (should (equal (emacs-anki-controller--parse-line "BUTTON_UP B\n")
                 '(button B up))))

(ert-deftest test-line-parser-axis-positive ()
  "AXIS <name> <value>\\n parses to (axis <name> <float>)."
  (should (equal (emacs-anki-controller--parse-line "AXIS LX 0.420\n")
                 '(axis LX 0.42))))

(ert-deftest test-line-parser-axis-negative ()
  "AXIS <name> -<value>\\n parses to a negative float."
  (should (equal (emacs-anki-controller--parse-line "AXIS RY -1.000\n")
                 '(axis RY -1.0))))

(ert-deftest test-line-parser-status-unavailable ()
  "STATUS unavailable\\n parses to (status unavailable)."
  (should (equal (emacs-anki-controller--parse-line "STATUS unavailable\n")
                 '(status unavailable))))

(ert-deftest test-line-parser-status-unsupported ()
  "STATUS unsupported\\n parses to (status unsupported)."
  (should (equal (emacs-anki-controller--parse-line "STATUS unsupported\n")
                 '(status unsupported))))

(ert-deftest test-line-parser-malformed-garbage ()
  "Garbage lines parse to :error, no crash."
  (should (eq (emacs-anki-controller--parse-line "hello world\n")
              :error)))

(ert-deftest test-line-parser-malformed-axis-value ()
  "AXIS with a non-numeric value parses to :error."
  (should (eq (emacs-anki-controller--parse-line "AXIS LX notanumber\n")
              :error)))

(ert-deftest test-line-parser-empty ()
  "Empty / whitespace-only lines parse to :error."
  (should (eq (emacs-anki-controller--parse-line "\n")
              :error))
  (should (eq (emacs-anki-controller--parse-line "   \n")
              :error)))

(ert-deftest test-line-parser-trailing-whitespace-tolerated ()
  "Trailing whitespace on a STATUS line is trimmed and parses."
  (should (equal (emacs-anki-controller--parse-line "STATUS unavailable  \n")
                 '(status unavailable))))

;; ---------------------------------------------------------------------
;; Task 3: binding resolver
;; ---------------------------------------------------------------------

(ert-deftest test-binding-resolve-reviewer-hit ()
  "A button in the reviewer context resolves to the reviewer binding."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-review-show-answer))))))
    (should (eq (emacs-anki-controller--resolve 'button "A" 'reviewer)
                'emacs-anki-review-show-answer))))

(ert-deftest test-binding-resolve-falls-back-to-global ()
  "START in deck-browser falls back to the global binding when no
deck-browser entry exists."
  (let ((emacs-anki-controller-bindings
         '(("deck-browser" (("A" . emacs-anki-browser-select)))
           ("global" (("START" . emacs-anki-controller-toggle-mode))))))
    (should (eq (emacs-anki-controller--resolve 'button "START" 'deck-browser)
                'emacs-anki-controller-toggle-mode))))

(ert-deftest test-binding-resolve-unbound-drops ()
  "An event with no per-context and no global entry resolves to nil."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-review-show-answer)))
           ("global" nil))))
    (should (eq (emacs-anki-controller--resolve 'button "X" 'reviewer)
                nil))))

(ert-deftest test-binding-resolve-rejects-unknown-symbol ()
  "A binding alist referencing a symbol that is not fboundp signals
user-error at mode-enable time, not at event time."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-no-such-function))))))
    (should-error (emacs-anki-controller--check-bindings)
                 :type 'user-error)))

(ert-deftest test-binding-resolve-axis-routed ()
  "An axis event resolves to a symbol the same way a button does."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("LX" . emacs-anki-review-show-answer))))))
    (should (eq (emacs-anki-controller--resolve 'axis "LX" 'reviewer)
                'emacs-anki-review-show-answer))))

;; ---------------------------------------------------------------------
;; Task 4: defcustoms + minor mode
;; ---------------------------------------------------------------------

(ert-deftest test-mode-off-without-helper-program ()
  "`emacs-anki-controller-helper-program' nil => enabling the mode
signals user-error and does not spawn a process."
  (let ((emacs-anki-controller-helper-program nil))
    (cl-letf (((symbol-function 'make-process) (lambda (&rest _) (error "should-not-spawn"))))
      (should-error (emacs-anki-controller-mode 1) :type 'user-error))))

(ert-deftest test-mode-dispatch-invokes-resolved-symbol ()
  "A synthetic BUTTON_DOWN line pushed through the on-line
dispatcher invokes the resolved symbol with no args."
  (let* ((called nil)
         (emacs-anki-controller-helper-program "/dev/null")
         (emacs-anki-controller-bindings
          '(("reviewer" (("A" . emacs-anki-controller-test--spy))))))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (setq called t) nil)))
      (emacs-anki-controller--on-line "BUTTON_DOWN A\n" 'reviewer)
      (should called))))

(ert-deftest test-mode-button-press-and-release-dispatch-once ()
  "One physical press emits BUTTON_DOWN then BUTTON_UP; only the press
dispatches, so the bound command runs exactly once."
  (let* ((calls 0)
         (emacs-anki-controller-bindings
          '(("reviewer" (("A" . emacs-anki-controller-test--spy))))))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (setq calls (1+ calls)))))
      (emacs-anki-controller--on-line "BUTTON_DOWN A\n" 'reviewer)
      (emacs-anki-controller--on-line "BUTTON_UP A\n" 'reviewer)
      (should (= calls 1)))))

(ert-deftest test-mode-button-release-alone-does-not-dispatch ()
  "A BUTTON_UP line never dispatches."
  (let* ((emacs-anki-controller-bindings
          '(("reviewer" (("A" . emacs-anki-controller-test--spy))))))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (error "should-not-fire"))))
      (emacs-anki-controller--on-line "BUTTON_UP A\n" 'reviewer))))

(ert-deftest test-mode-unbound-event-is-silent ()
  "An event with no per-context and no global entry does not signal
and does not call any function."
  (let* ((emacs-anki-controller-bindings
          '(("reviewer" (("A" . emacs-anki-controller-test--spy)))
            ("global" nil)))
         (emacs-anki-controller-debug nil))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (error "should-not-fire"))))
      (emacs-anki-controller--on-line "BUTTON_DOWN X\n" 'reviewer))))

(ert-deftest test-mode-malformed-line-is-silent ()
  "A malformed line does not signal and does not dispatch."
  (let* ((emacs-anki-controller-bindings
          '(("global" (("A" . emacs-anki-controller-test--spy)))))
         (emacs-anki-controller-debug nil))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (error "should-not-fire"))))
      (emacs-anki-controller--on-line "garbage\n" 'reviewer))))

(ert-deftest test-mode-fboundp-guard-blocks-mode-enable ()
  "A binding alist that references a missing symbol prevents
emacs-anki-controller-mode from turning on even with a non-nil
helper-program."
  (let* ((emacs-anki-controller-helper-program "/dev/null")
         (emacs-anki-controller-bindings
          '(("global" (("A" . emacs-anki-controller-test--no-such-fn)))))
         (started nil))
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest _)
                 (setq started t)
                 (signal 'error "should-not-reach-process"))))
      (should-error (emacs-anki-controller-mode 1) :type 'user-error)
      (should-not started))))

;; ---------------------------------------------------------------------
;; Shipped defaults
;; ---------------------------------------------------------------------

(ert-deftest test-default-bindings-reference-defined-commands ()
  "The bindings shipped as the defcustom default all name commands that
exist once emacs-anki is loaded, so enabling the mode with defaults works.
Every other test stubs the table; this one reads the shipped value."
  (let ((emacs-anki-controller-bindings
         (eval (car (get 'emacs-anki-controller-bindings 'standard-value))
               t)))
    (should-not (emacs-anki-controller--check-bindings))
    (dolist (ctx emacs-anki-controller-bindings)
      (dolist (pair (cadr ctx))
        (should (commandp (cdr pair)))))))

;; ---------------------------------------------------------------------
;; Process filter line buffering
;; ---------------------------------------------------------------------

(defmacro emacs-anki-controller-test--with-filter-proc (calls &rest body)
  "Run BODY with PROC bound to a pipe process and the filter feeding CALLS.
CALLS is a symbol; it collects the name of each button that dispatches."
  (declare (indent 1))
  `(let* ((,calls nil)
          (emacs-anki-controller-bindings
           '(("reviewer" (("A" . emacs-anki-controller-test--spy-a)
                          ("B" . emacs-anki-controller-test--spy-b)))))
          (emacs-anki-controller--context 'reviewer)
          (proc (make-pipe-process :name "emacs-anki-controller-test"
                                   :noquery t)))
     (unwind-protect
         (cl-letf (((symbol-function 'emacs-anki-controller-test--spy-a)
                    (lambda () (push 'a ,calls)))
                   ((symbol-function 'emacs-anki-controller-test--spy-b)
                    (lambda () (push 'b ,calls))))
           ,@body)
       (delete-process proc))))

(ert-deftest test-filter-chunk-without-newline-does-not-dispatch-early ()
  "A chunk with no trailing LF is held back; the LF that completes it
dispatches the line exactly once."
  (emacs-anki-controller-test--with-filter-proc calls
    (emacs-anki-controller--filter proc "BUTTON_DOWN A")
    (should (null calls))
    (emacs-anki-controller--filter proc "\n")
    (should (equal calls '(a)))))

(ert-deftest test-filter-line-split-across-chunks-is-reassembled ()
  "A line split mid-token across two chunks is dispatched once, whole."
  (emacs-anki-controller-test--with-filter-proc calls
    (emacs-anki-controller--filter proc "BUTTON_DO")
    (emacs-anki-controller--filter proc "WN A\n")
    (should (equal calls '(a)))))

(ert-deftest test-filter-complete-line-then-partial-keeps-the-partial ()
  "Complete lines dispatch immediately; the trailing partial line joins
the next chunk."
  (emacs-anki-controller-test--with-filter-proc calls
    (emacs-anki-controller--filter proc "BUTTON_DOWN A\nBUTTON_DOWN")
    (should (equal calls '(a)))
    (emacs-anki-controller--filter proc " B\nBUTTON_UP B\n")
    (should (equal calls '(b a)))))

;; ---------------------------------------------------------------------
;; Sentinel and lifecycle
;; ---------------------------------------------------------------------

(defun emacs-anki-controller-test--run-helper (script)
  "Enable the mode with a helper running shell SCRIPT, wait for it to end.
Return (BUFFER . MESSAGES): the helper's process buffer and the messages the
adapter emitted.  The mode state is left as the sentinel set it."
  (let* ((program (make-temp-file "emacs-anki-controller-helper" nil ".sh"
                                  (concat "#!/bin/sh\n" script "\n")))
         (emacs-anki-controller-helper-program program)
         (emacs-anki-controller-bindings '(("global" nil)))
         (messages nil)
         (buffer nil))
    (set-file-modes program #o700)
    (unwind-protect
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args)
                     (push (apply #'format-message fmt args) messages))))
          (emacs-anki-controller-mode 1)
          (setq buffer (process-buffer emacs-anki-controller--process))
          (with-timeout (5 (error "helper sentinel did not run"))
            (while emacs-anki-controller--process
              (accept-process-output nil 0.05)))
          (cons buffer (nreverse messages)))
      (delete-file program))))

(ert-deftest test-sentinel-abnormal-exit-disables-mode-and-cleans-up ()
  "A helper that exits non-zero turns the mode off, clears the process
variable, kills the process buffer and reports the failure."
  (unwind-protect
      (let ((result (emacs-anki-controller-test--run-helper "exit 3")))
        (should-not emacs-anki-controller-mode)
        (should-not emacs-anki-controller--process)
        (should-not (buffer-live-p (car result)))
        (should (cl-some (lambda (m) (string-match-p "helper failed" m))
                         (cdr result))))
    (emacs-anki-controller-mode -1)))

(ert-deftest test-sentinel-killed-helper-disables-mode-and-cleans-up ()
  "A helper killed by a signal is treated like an abnormal exit."
  (unwind-protect
      (let ((result (emacs-anki-controller-test--run-helper "kill -KILL $$")))
        (should-not emacs-anki-controller-mode)
        (should-not emacs-anki-controller--process)
        (should-not (buffer-live-p (car result)))
        (should (cl-some (lambda (m) (string-match-p "helper failed" m))
                         (cdr result))))
    (emacs-anki-controller-mode -1)))

(ert-deftest test-sentinel-clean-exit-keeps-mode-and-cleans-up ()
  "A helper that exits 0 (after its STATUS line) leaves the mode on, clears
the process variable and kills the process buffer."
  (unwind-protect
      (let ((result (emacs-anki-controller-test--run-helper
                     "echo 'STATUS unavailable'")))
        (should emacs-anki-controller-mode)
        (should-not emacs-anki-controller--process)
        (should-not (buffer-live-p (car result)))
        (should (cl-some (lambda (m) (string-match-p "helper exited" m))
                         (cdr result)))
        (should-not (cl-some (lambda (m) (string-match-p "helper failed" m))
                             (cdr result))))
    (emacs-anki-controller-mode -1)))

(ert-deftest test-mode-disable-kills-process-buffer ()
  "Turning the mode off deletes the helper and its process buffer."
  (let* ((program (make-temp-file "emacs-anki-controller-helper" nil ".sh"
                                  "#!/bin/sh\nexec sleep 30\n"))
         (emacs-anki-controller-helper-program program)
         (emacs-anki-controller-bindings '(("global" nil))))
    (set-file-modes program #o700)
    (unwind-protect
        (progn
          (emacs-anki-controller-mode 1)
          (let ((proc emacs-anki-controller--process)
                (buffer (process-buffer emacs-anki-controller--process)))
            (emacs-anki-controller-mode -1)
            (should-not (process-live-p proc))
            (should-not (buffer-live-p buffer))))
      (emacs-anki-controller-mode -1)
      (delete-file program))))

(defun emacs-anki-controller-test--spawned-command (profile)
  "Return the command line `emacs-anki-controller--start' spawns with PROFILE."
  (let ((emacs-anki-controller-helper-program "/path/to/helper")
        (emacs-anki-controller-bindings '(("global" nil)))
        (emacs-anki-controller-profile profile)
        (emacs-anki-controller--process nil)
        (command nil))
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest args) (setq command (plist-get args :command)) nil)))
      (unwind-protect (emacs-anki-controller--start)
        (when emacs-anki-controller--process (delete-process emacs-anki-controller--process))))
    command))

(ert-deftest test-helper-is-spawned-without-a-profile-flag-by-default ()
  "With no profile set the command line is the helper alone, as it was."
  (should (null emacs-anki-controller-profile))
  (should (equal (emacs-anki-controller-test--spawned-command nil)
                 '("/path/to/helper"))))

(ert-deftest test-helper-is-spawned-with-the-chosen-profile ()
  "A chosen pad profile reaches the helper as its `--profile' flag."
  (should (equal (emacs-anki-controller-test--spawned-command 'xpad)
                 '("/path/to/helper" "--profile" "xpad")))
  (should (equal (emacs-anki-controller-test--spawned-command 'default)
                 '("/path/to/helper" "--profile" "default"))))

;; ---------------------------------------------------------------------
;; STATUS messages
;; ---------------------------------------------------------------------

(defun emacs-anki-controller-test--status-message (line)
  "Return the message produced by dispatching helper LINE, or nil."
  (let ((messages nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args)
                 (push (apply #'format-message fmt args) messages))))
      (emacs-anki-controller--on-line line 'reviewer))
    (car messages)))

(ert-deftest test-status-unavailable-reports-no-gamepad ()
  "STATUS unavailable tells the user no gamepad was detected."
  (should (equal (emacs-anki-controller-test--status-message
                  "STATUS unavailable\n")
                 "emacs-anki-controller: no gamepad detected")))

(ert-deftest test-status-unsupported-reports-platform ()
  "STATUS unsupported tells the user the platform is not supported."
  (should (equal (emacs-anki-controller-test--status-message
                  "STATUS unsupported\n")
                 "emacs-anki-controller: controller not supported on this platform")))

(ert-deftest test-status-unknown-kind-is-echoed ()
  "An unrecognised STATUS kind is still surfaced."
  (should (equal (emacs-anki-controller-test--status-message
                  "STATUS wobbly\n")
                 "emacs-anki-controller: wobbly")))

;; ---------------------------------------------------------------------
;; Context tracking and dispatch environment
;; ---------------------------------------------------------------------

(defun emacs-anki-controller-test--context-after (mode)
  "Return the controller context after entering MODE in a scratch buffer."
  (let ((emacs-anki-controller--context 'unset))
    (with-temp-buffer
      (funcall mode))
    emacs-anki-controller--context))

(ert-deftest test-context-follows-emacs-anki-modes ()
  "Entering a study / deck-list / deck-detail / card-browser buffer selects
the matching binding context."
  (should (eq (emacs-anki-controller-test--context-after 'emacs-anki-study-mode)
              'reviewer))
  (should (eq (emacs-anki-controller-test--context-after 'emacs-anki-decks-mode)
              'deck-browser))
  (should (eq (emacs-anki-controller-test--context-after 'emacs-anki-deck-mode)
              'deck-browser))
  (should (eq (emacs-anki-controller-test--context-after 'emacs-anki-browser-mode)
              'browser)))

(ert-deftest test-context-ignores-unrelated-modes ()
  "Modes outside emacs-anki leave the context alone."
  (should (eq (emacs-anki-controller-test--context-after 'text-mode) 'unset)))

(defmacro emacs-anki-controller-test--with-running-mode (&rest body)
  "Run BODY with the mode on and a helper that only sleeps, then turn it off."
  (declare (indent 0))
  `(let* ((program (make-temp-file "emacs-anki-controller-helper" nil ".sh"
                                   "#!/bin/sh\nexec sleep 30\n"))
          (emacs-anki-controller-helper-program program)
          (emacs-anki-controller-bindings '(("global" nil))))
     (set-file-modes program #o700)
     (unwind-protect
         (progn (emacs-anki-controller-mode 1) ,@body)
       (emacs-anki-controller-mode -1)
       (delete-file program))))

(ert-deftest test-context-follows-the-selected-window-while-the-mode-is-on ()
  "Switching the window to another emacs-anki buffer, with `C-x b' say,
selects that buffer's context; entering the mode alone left it stale."
  (let ((emacs-anki-controller--context 'unset)
        (study (generate-new-buffer " *study*"))
        (decks (generate-new-buffer " *decks*")))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer study (emacs-anki-study-mode))
          (with-current-buffer decks (emacs-anki-decks-mode))
          (emacs-anki-controller-test--with-running-mode
            (switch-to-buffer study)
            (run-hook-with-args 'window-state-change-functions (selected-frame))
            (should (eq emacs-anki-controller--context 'reviewer))
            (switch-to-buffer decks)
            (run-hook-with-args 'window-state-change-functions (selected-frame))
            (should (eq emacs-anki-controller--context 'deck-browser))))
      (kill-buffer study)
      (kill-buffer decks))))

(ert-deftest test-leaving-emacs-anki-buffers-drops-to-the-global-context ()
  "A window that goes on to show a buffer outside emacs-anki selects `global'.

The reviewer context used to stay, so D-pad UP in any other buffer ran
`emacs-anki-study-undo'."
  (let ((emacs-anki-controller--context 'unset)
        (study (generate-new-buffer " *study*"))
        (other (generate-new-buffer " *other*")))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer study (emacs-anki-study-mode))
          (with-current-buffer other (text-mode))
          (emacs-anki-controller-test--with-running-mode
            (switch-to-buffer study)
            (run-hook-with-args 'window-state-change-functions (selected-frame))
            (should (eq emacs-anki-controller--context 'reviewer))
            (switch-to-buffer other)
            (run-hook-with-args 'window-state-change-functions (selected-frame))
            (should (eq emacs-anki-controller--context 'global))))
      (kill-buffer study)
      (kill-buffer other))))

(ert-deftest test-enabling-the-mode-in-an-unrelated-buffer-selects-global ()
  "Turning the mode on while another buffer is selected does not assume a reviewer."
  (let ((emacs-anki-controller--context 'reviewer)
        (other (generate-new-buffer " *other*")))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer other)
          (emacs-anki-controller-test--with-running-mode
            (should (eq emacs-anki-controller--context 'global))))
      (kill-buffer other))))

(ert-deftest test-shipped-reviewer-binding-does-not-follow-the-user-away ()
  "With the shipped bindings, UP in an unrelated buffer does not undo a review."
  (let ((emacs-anki-controller-bindings
         (emacs-anki-controller-test--shipped-bindings))
        (emacs-anki-controller--context 'unset)
        (undone nil)
        (other (generate-new-buffer " *other*")))
    (unwind-protect
        (save-window-excursion
          (cl-letf (((symbol-function 'emacs-anki-study-undo)
                     (lambda () (setq undone t))))
            (with-temp-buffer (emacs-anki-study-mode))
            (switch-to-buffer other)
            (emacs-anki-controller--track-selected-buffer)
            (emacs-anki-controller--on-line
             "BUTTON_DOWN UP\n" (emacs-anki-controller--current-context))
            (should-not undone)))
      (kill-buffer other))))

(ert-deftest test-context-tracking-hook-follows-the-mode ()
  "The mode installs its window hook once and removes it on every way off."
  (let ((hook #'emacs-anki-controller--track-selected-buffer))
    (should-not (memq hook window-state-change-functions))
    (emacs-anki-controller-test--with-running-mode
      (emacs-anki-controller-mode 1)
      (should (= 1 (cl-count hook window-state-change-functions))))
    (should-not (memq hook window-state-change-functions))
    (unwind-protect
        (progn (emacs-anki-controller-test--run-helper "exit 3")
               (should-not (memq hook window-state-change-functions)))
      (emacs-anki-controller-mode -1))))

(defun emacs-anki-controller-test--shipped-bindings ()
  "Return the shipped default value of `emacs-anki-controller-bindings'."
  (eval (car (get 'emacs-anki-controller-bindings 'standard-value)) t))

(ert-deftest test-shipped-deck-browser-binding-is-reachable ()
  "With the shipped bindings, A pressed after entering the deck list runs
the deck-list study command."
  (let ((emacs-anki-controller-bindings
         (emacs-anki-controller-test--shipped-bindings))
        (emacs-anki-controller--context 'unset)
        (called nil))
    (cl-letf (((symbol-function 'emacs-anki-decks-start-study)
               (lambda () (setq called t))))
      (with-temp-buffer (emacs-anki-decks-mode))
      (emacs-anki-controller--on-line
       "BUTTON_DOWN A\n" (emacs-anki-controller--current-context))
      (should called))))

(ert-deftest test-shipped-browser-binding-is-reachable ()
  "With the shipped bindings, A pressed after entering the card browser
opens the card at point."
  (let ((emacs-anki-controller-bindings
         (emacs-anki-controller-test--shipped-bindings))
        (emacs-anki-controller--context 'unset)
        (called nil))
    (cl-letf (((symbol-function 'emacs-anki-browser-open-card)
               (lambda () (setq called t))))
      (with-temp-buffer (emacs-anki-browser-mode))
      (emacs-anki-controller--on-line
       "BUTTON_DOWN A\n" (emacs-anki-controller--current-context))
      (should called))))

(ert-deftest test-dispatch-runs-in-the-selected-windows-buffer ()
  "The bound command runs in the buffer the user is looking at, not in the
helper's process buffer the filter happens to be called from."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-controller-test--spy)))))
        (target (generate-new-buffer " *emacs-anki-controller-target*"))
        (seen nil))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer target)
          (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
                     (lambda () (setq seen (current-buffer)))))
            (with-temp-buffer
              (emacs-anki-controller--on-line "BUTTON_DOWN A\n" 'reviewer)))
          (should (eq seen target)))
      (kill-buffer target))))

(ert-deftest test-dispatch-command-error-is-reported-not-raised ()
  "A bound command that signals does not escape the process filter; the
failure is reported."
  (let ((emacs-anki-controller-bindings
         '(("reviewer" (("A" . emacs-anki-controller-test--spy)))))
        (messages nil))
    (cl-letf (((symbol-function 'emacs-anki-controller-test--spy)
               (lambda () (user-error "No deck selected")))
              ((symbol-function 'message)
               (lambda (fmt &rest args)
                 (push (apply #'format-message fmt args) messages))))
      (emacs-anki-controller--on-line "BUTTON_DOWN A\n" 'reviewer))
    (should (cl-some (lambda (m) (string-match-p "No deck selected" m))
                     messages))))
