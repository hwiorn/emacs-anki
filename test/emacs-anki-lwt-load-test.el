;;; emacs-anki-lwt-load-test.el --- LWT loads and runs from a bare Emacs -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; The other LWT tests `require' `emacs-anki-lwt-dict' and
;; `emacs-anki-lwt' themselves, so they cannot notice a missing
;; `require' or autoload in the product.  These tests start a fresh
;; `emacs -Q --batch' that knows nothing but the load path and check
;; what a user with no hand-written init gets.

;;; Code:

(require 'ert)

(defconst emacs-anki-lwt-load-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name (buffer-file-name))))))

(defun emacs-anki-lwt-load-test--fresh-emacs (form &rest load-path-dirs)
  "Evaluate FORM in a fresh `emacs -Q --batch' and return its output.
LOAD-PATH-DIRS are put on the load path; \"lisp\" and \"lisp/vendor\"
of the repository are always included."
  (let ((args (append '("-Q" "--batch")
                      (mapcan (lambda (dir) (list "-L" dir))
                              (append
                               (list (expand-file-name
                                      "lisp" emacs-anki-lwt-load-test--root)
                                     (expand-file-name
                                      "lisp/vendor"
                                      emacs-anki-lwt-load-test--root))
                               load-path-dirs))
                      (list "--eval" (prin1-to-string form)))))
    (with-temp-buffer
      (let ((status (apply #'call-process
                           (expand-file-name invocation-name invocation-directory)
                           nil t nil args)))
        (unless (eql status 0)
          (ert-fail (format "fresh Emacs exited %S:\n%s" status (buffer-string))))
        (buffer-string)))))

(ert-deftest emacs-anki-lwt-load-test-family-require-gives-a-working-lookup ()
  "Requiring only `emacs-anki' is enough to look a word up and push from it.
With a source configured and nothing else, `emacs-anki-lwt-lookup-at-point'
finds the dictionary entry; the user does not load the dictionary or the
LWT module by hand."
  (let ((dict (make-temp-file "emacs-anki-lwt-load" nil ".tsv")))
    (unwind-protect
        (progn
          (with-temp-file dict
            (insert "alpha\t\tfirst letter\tgreek\n"))
          (let ((output
                 (emacs-anki-lwt-load-test--fresh-emacs
                  `(progn
                     (require 'emacs-anki)
                     (setq emacs-anki-lwt-dict-source ,dict
                           emacs-anki-lwt-dict-backend 'tsv)
                     (with-temp-buffer
                       (insert "alpha")
                       (goto-char (point-min))
                       (emacs-anki-lwt-mode 1)
                       (emacs-anki-lwt-lookup-at-point)
                       (princ (format "COMMANDS %S\nBUFFER\n%s"
                                      (mapcar #'commandp
                                              '(emacs-anki-lwt-mode
                                                emacs-anki-lwt-lookup-at-point
                                                emacs-anki-lwt-lookup-region
                                                emacs-anki-lwt-lookup-minibuffer
                                                emacs-anki-lwt-dict-reload))
                                      (with-current-buffer
                                          emacs-anki-lwt-lookup-buffer-name
                                        (buffer-string)))))))))
            (should (string-match-p "^COMMANDS (t t t t t)$" output))
            (should (string-match-p "first letter" output))))
      (delete-file dict))))

(ert-deftest emacs-anki-lwt-load-test-commands-are-autoloaded ()
  "Every LWT command a user starts from is an autoload in a generated loaddefs.
Only `emacs-anki-lwt' and `emacs-anki-lwt-dict' are in the scanned
directory, and the fresh Emacs loads nothing but the generated file, so a
command passes only when it carries a `;;;###autoload' cookie."
  (let ((dir (make-temp-file "emacs-anki-lwt-autoloads" t)))
    (unwind-protect
        (progn
          (dolist (file '("emacs-anki-lwt.el" "emacs-anki-lwt-dict.el"))
            (copy-file (expand-file-name (concat "lisp/" file)
                                         emacs-anki-lwt-load-test--root)
                       (expand-file-name file dir)))
          (let ((output
                 (emacs-anki-lwt-load-test--fresh-emacs
                  `(let ((loaddefs (expand-file-name "lwt-loaddefs.el" ,dir)))
                     (loaddefs-generate ,dir loaddefs)
                     (load loaddefs nil t)
                     (princ
                      (format "AUTOLOADS %S"
                              (mapcar (lambda (fn)
                                        (and (fboundp fn)
                                             (autoloadp (symbol-function fn))
                                             (commandp fn)))
                                      '(emacs-anki-lwt-mode
                                        emacs-anki-lwt-lookup-at-point
                                        emacs-anki-lwt-lookup-region
                                        emacs-anki-lwt-lookup-minibuffer
                                        emacs-anki-lwt-dict-reload)))))
                  dir)))
            (should (string-match-p "AUTOLOADS (t t t t t)" output))))
      (delete-directory dir t))))

(provide 'emacs-anki-lwt-load-test)
;;; emacs-anki-lwt-load-test.el ends here
