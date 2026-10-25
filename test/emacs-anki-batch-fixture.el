;;; emacs-anki-batch-fixture.el --- Run a form in a fresh batch Emacs -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; ERT binds `debug-on-error', so an error raised where nothing handles it
;; -- in a process sentinel, say -- behaves under test as it never does for
;; the user: a batch Emacs prints a backtrace, the arguments of every frame
;; included, and exits 255.  A test that needs the real behaviour runs its
;; scenario in a child Emacs and looks at the exit status and the streams.
;;
;; The fixture lives here rather than in one test file because a test file
;; that requires another test file cannot be loaded alongside it: ERT
;; refuses a test defined twice.

;;; Code:

(defconst emacs-anki-batch-fixture--lisp
  (expand-file-name "../lisp" (file-name-directory (or load-file-name buffer-file-name)))
  "The project's lisp directory.")

(defun emacs-anki-batch-fixture-run (form &optional limit)
  "Run FORM in a fresh `emacs -Q --batch'; return (EXIT STDOUT STDERR).
The child has the project's lisp directories on its load path.  This Emacs
keeps running timers and sockets while it waits, so a server living here can
answer the child.  The child is killed after LIMIT seconds, 20 by default, and
EXIT is then `timeout'."
  (let* ((stdout (generate-new-buffer " *batch-stdout*"))
         (stderr (generate-new-buffer " *batch-stderr*"))
         (process (make-process
                   :name "batch-child" :buffer stdout :stderr stderr :noquery t
                   :command (list (expand-file-name invocation-name invocation-directory)
                                  "-Q" "--batch"
                                  "-L" emacs-anki-batch-fixture--lisp
                                  "-L" (expand-file-name "vendor"
                                                         emacs-anki-batch-fixture--lisp)
                                  "--eval" (prin1-to-string form))))
         (until (+ (float-time) (or limit 20)))
         (exit nil))
    (while (and (process-live-p process) (< (float-time) until))
      (accept-process-output nil 0.05))
    (setq exit (if (process-live-p process)
                   (progn (kill-process process) 'timeout)
                 (process-exit-status process)))
    (let ((drained (+ (float-time) 0.3)))
      (while (< (float-time) drained)
        (accept-process-output nil 0.05)))
    (prog1 (list exit
                 (with-current-buffer stdout (buffer-string))
                 (with-current-buffer stderr (buffer-string)))
      (mapc #'kill-buffer (list stdout stderr)))))

(provide 'emacs-anki-batch-fixture)
;;; emacs-anki-batch-fixture.el ends here
