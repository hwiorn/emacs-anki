;;; emacs-anki-ovcloze-test.el --- Tests for ovcloze reveal and storage -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

(require 'ert)
(require 'cl-lib)
(setq load-prefer-newer t)
(let ((root (file-name-directory
             (directory-file-name
              (file-name-directory (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-ovcloze)

(declare-function org-back-to-heading "org" (&optional invisible-ok))

(defconst emacs-anki-ovcloze-test--source
  "{{c1::alpha}}\n{{c2::beta}}\n{{c3::gamma}}\n{{c4::delta}}"
  "Four deletions, densely numbered, one per line.")

(defun emacs-anki-ovcloze-test--states (plan)
  "Return the state of every entry of PLAN, in order."
  (mapcar (lambda (entry) (alist-get 'state entry)) plan))

(defun emacs-anki-ovcloze-test--occurrences (text needle)
  "Return how many times NEEDLE occurs in TEXT."
  (let ((start 0)
        (count 0))
    (while (string-match (regexp-quote needle) text start)
      (setq count (1+ count)
            start (match-end 0)))
    count))

(defun emacs-anki-ovcloze-test--field-occurrences (fields needle)
  "Return how many times NEEDLE occurs across the values of FIELDS."
  (cl-loop for (_name . value) in fields
           sum (emacs-anki-ovcloze-test--occurrences (or value "") needle)))

(defun emacs-anki-ovcloze-test--note-fields (count)
  "Return the ovcloze fields authored from a subtree of COUNT list items."
  (let ((emacs-anki-org-ovcloze-source 'list)
        (emacs-anki-org-ovcloze-line-end 'line)
        (emacs-anki-org-ovcloze-context-size 1)
        (emacs-anki-org-ovcloze-template-style 'emacs-anki))
    (with-temp-buffer
      (insert "* Sample\n:PROPERTIES:\n:ANKI_STYLE: ovcloze\n:END:\n")
      (dotimes (idx count)
        (insert (format "- segment%02d stays whole\n" (1+ idx))))
      (org-mode)
      (goto-char (point-min))
      (org-back-to-heading t)
      (plist-get (emacs-anki--org-subtree-fields-ovcloze) :fields))))

;;; EnhancedCloze reveals-incrementally

(ert-deftest emacs-anki-ovcloze-reveal-plan-keeps-answered-deletions-revealed ()
  (let ((plan (emacs-anki-ovcloze-reveal-plan
               emacs-anki-ovcloze-test--source 3 '(1) 0)))
    (should (equal (emacs-anki-ovcloze-test--states plan)
                   '(revealed hidden active hidden)))))

(ert-deftest emacs-anki-ovcloze-reveal-plan-shows-revealed-content-and-hides-the-rest ()
  (let ((plan (emacs-anki-ovcloze-reveal-plan
               emacs-anki-ovcloze-test--source 3 '(1) 0)))
    (should (equal (mapcar (lambda (entry)
                             (emacs-anki-ovcloze-reveal-shown entry nil))
                           plan)
                   '("alpha" "[...]" "[...]" "[...]")))
    (should (equal (mapcar (lambda (entry)
                             (emacs-anki-ovcloze-reveal-shown entry t))
                           plan)
                   '("alpha" "[...]" "gamma" "[...]")))))

(ert-deftest emacs-anki-ovcloze-recorded-reveals-accumulate-across-answers ()
  (unwind-protect
      (progn
        (emacs-anki-ovcloze-forget-reveals 77)
        (emacs-anki-ovcloze-record-reveal 77 1)
        (emacs-anki-ovcloze-record-reveal 77 3)
        (emacs-anki-ovcloze-record-reveal 77 1)
        (should (equal (emacs-anki-ovcloze-revealed-ordinals 77) '(1 3)))
        (should (equal (emacs-anki-ovcloze-test--states
                        (emacs-anki-ovcloze-reveal-plan
                         emacs-anki-ovcloze-test--source
                         2
                         (emacs-anki-ovcloze-revealed-ordinals 77)
                         0))
                       '(revealed active revealed hidden))))
    (emacs-anki-ovcloze-forget-reveals 77)))

(ert-deftest emacs-anki-ovcloze-forget-reveals-clears-one-note-and-then-all ()
  (unwind-protect
      (progn
        (emacs-anki-ovcloze-record-reveal 81 2)
        (emacs-anki-ovcloze-record-reveal 82 4)
        (emacs-anki-ovcloze-forget-reveals 81)
        (should (equal (emacs-anki-ovcloze-revealed-ordinals 81) '()))
        (should (equal (emacs-anki-ovcloze-revealed-ordinals 82) '(4)))
        (emacs-anki-ovcloze-forget-reveals)
        (should (equal (emacs-anki-ovcloze-revealed-ordinals 82) '())))
    (emacs-anki-ovcloze-forget-reveals)))

(ert-deftest emacs-anki-ovcloze-record-reveal-refuses-a-note-it-cannot-name ()
  (should-error (emacs-anki-ovcloze-record-reveal nil 1) :type 'user-error)
  (should-error (emacs-anki-ovcloze-record-reveal 90 0) :type 'user-error))

(ert-deftest emacs-anki-ovcloze-reveal-plan-still-honours-the-context-window ()
  (should (equal (emacs-anki-ovcloze-test--states
                  (emacs-anki-ovcloze-reveal-plan
                   emacs-anki-ovcloze-test--source 3 nil 1))
                 '(hidden revealed active hidden))))

(ert-deftest emacs-anki-ovcloze-reveal-plan-clamps-a-number-outside-the-note ()
  (should (equal (emacs-anki-ovcloze-test--states
                  (emacs-anki-ovcloze-reveal-plan
                   emacs-anki-ovcloze-test--source 9 nil 0))
                 '(hidden hidden hidden active)))
  (should (equal (emacs-anki-ovcloze-reveal-plan "" 1 nil 0) '())))

(ert-deftest emacs-anki-ovcloze-cloze-number-from-ord-undoes-the-off-by-one ()
  (should (= (emacs-anki-ovcloze-cloze-number-from-ord 0) 1))
  (should (= (emacs-anki-ovcloze-cloze-number-from-ord 3) 4))
  (should-error (emacs-anki-ovcloze-cloze-number-from-ord -1) :type 'user-error))

;;; EnhancedCloze does-not-duplicate-text

(ert-deftest emacs-anki-ovcloze-note-stores-its-text-once-whatever-the-deletion-count ()
  (dolist (count '(2 20))
    (let ((fields (emacs-anki-ovcloze-test--note-fields count)))
      (dotimes (idx count)
        (let ((needle (format "segment%02d" (1+ idx))))
          (should (= (emacs-anki-ovcloze-test--field-occurrences fields needle) 1)))))))

(ert-deftest emacs-anki-ovcloze-note-payload-does-not-grow-with-the-deletion-count ()
  (let* ((small (emacs-anki-ovcloze-test--note-fields 2))
         (large (emacs-anki-ovcloze-test--note-fields 20))
         (size (lambda (fields)
                 (cl-loop for (_name . value) in fields
                          sum (length (or value ""))))))
    (should (< (funcall size large) (* 11 (funcall size small))))))

(ert-deftest emacs-anki-ovcloze-note-type-spec-declares-no-per-deletion-fields ()
  (let* ((spec (emacs-anki-ovcloze-note-type-spec "Cloze (ovcloze)"))
         (fields (alist-get 'fields spec)))
    (should (member "Original" fields))
    (should (member "Settings" fields))
    (should-not (cl-find-if (lambda (name) (string-match-p "\\`Q[0-9]+\\'" name))
                            fields))))

(provide 'emacs-anki-ovcloze-test)

;;; emacs-anki-ovcloze-test.el ends here
