;;; emacs-anki-lwt-test.el --- Tests for the LWT reader -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;; Spec:     docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;; Plan:     docs/plans/2026-10-11-lwt-learning-with-texts-plan.md
;;
;; Tests for `lisp/emacs-anki-lwt.el'.  Task 5 ships the reader
;; and navigation; push bindings are inert (`ignore').  The
;; hash is injected via the test-only fixture installer in
;; `emacs-anki-lwt-dict' (gated by
;; `emacs-anki-lwt-dict--test-mode'), so no real dictionary file
;; is parsed in this suite.

;;; Code:

(require 'ert)
(require 'cl-lib)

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
`no entry for SURFACE' and the push keymap is inert: P, 1, 2,
3, 4, 5 are all bound to `ignore' and pressing them is a
no-op (no RPC fires, no error signalled)."
  (emacs-anki-lwt-test--with-clean-lookup
   (emacs-anki-lwt-test--install-cat-fixture)
   (with-temp-buffer
     (insert "see xyzzy here")
     (goto-char 5)                            ; on `xyzzy'
     (let ((transient-mark-mode nil))
       (emacs-anki-lwt-lookup-at-point))
     (let ((buf (get-buffer emacs-anki-lwt-lookup-buffer-name))
           (map emacs-anki-lwt-lookup-mode-map))
       (should (bufferp buf))
       (with-current-buffer buf
         (should (string-match-p "no entry for xyzzy"
                                 (buffer-string)))
         ;; Push keymap is inert: every push key resolves to ignore.
         (dolist (k '("P" "1" "2" "3" "4" "5"))
           (should (eq (lookup-key map (kbd k)) 'ignore)))
         ;; Pressing P does not error (ignore is interactive and
         ;; returns nil).  This is what the user sees in the
         ;; no-entry state: nothing happens, no signal raised.
         (command-execute (lookup-key map (kbd "P"))))))))

(provide 'emacs-anki-lwt-test)
;;; emacs-anki-lwt-test.el ends here