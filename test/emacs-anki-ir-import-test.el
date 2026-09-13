;;; emacs-anki-ir-import-test.el --- Tests for IR import (v2) -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; v2 import tests.  Per-article file creation, standard org-id only.
;; No ANKI_IR_* properties are written to org; SRS state lives in Anki.

;;; Code:

(require 'ert)
(require 'emacs-anki-ir)

(ert-deftest emacs-anki-ir-import-test-region-creates-file ()
  "Region import creates a per-article org file in ir-directory."
  (let* ((dir (make-temp-file "ir-dir" t))
         (emacs-anki-ir-directory dir))
    (unwind-protect
        (cl-letf (((symbol-function 'emacs-anki--rpc)
                   (lambda (&rest _) '((noteId . 999) (cardIds . (888)))))
                  ((symbol-function 'read-string)
                   (lambda (prompt &optional initial &rest _)
                     (if (string-match-p "title" (downcase prompt))
                         "Test Article"
                       (or initial ""))))
                  ((symbol-function 'read-number)
                   (lambda (_prompt &optional default &rest _) (or default 50)))
                  ;; Suppress find-file so we don't switch buffers
                  ((symbol-function 'find-file)
                   (lambda (_f) nil)))
          (with-temp-buffer
            (insert "Interesting text to import as article")
            (let ((transient-mark-mode t))
              (set-mark (point-min))
              (goto-char (point-max))
              (activate-mark)
              (emacs-anki-ir-import-region)))
          ;; A .org file should have been created in the temp dir
          (let ((org-files (directory-files dir nil "\\.org$")))
            (should (>= (length org-files) 1))
            ;; The file should contain the article heading
            (with-current-buffer
                (find-file-noselect (expand-file-name (car org-files) dir))
              (goto-char (point-min))
              ;; Navigate to first heading (skip #+TITLE: keyword line)
              (should (re-search-forward "^\\* " nil t))
              (beginning-of-line)
              (org-back-to-heading t)
              (should (string-match "Test Article" (org-get-heading t t t t)))
              ;; v2: standard org-id only, no ANKI_IR_* properties
              (should (org-entry-get nil "ID"))
              (should-not (org-entry-get nil "ANKI_IR_TYPE"))
              (should-not (org-entry-get nil "ANKI_IR_STATUS")))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-ir-import-test-noter-creates-meta-card ()
  "org-noter import creates IR Meta card via RPC; no ANKI_IR_* properties written."
  (with-temp-buffer
    (org-mode)
    (insert "* My PDF Notes\n:PROPERTIES:\n:NOTER_DOCUMENT: ~/papers/test.pdf\n:END:\n")
    (goto-char (point-min))
    (let (rpc-calls)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (push api rpc-calls)
                   '((noteId . 999) (cardIds . (888)))))
                ((symbol-function 'read-number)
                 (lambda (_prompt &optional default &rest _) (or default 30))))
        (emacs-anki-ir-import-noter)
        ;; org-id must be set
        (should (org-entry-get nil "ID"))
        ;; v2: no ANKI_IR_* properties
        (should-not (org-entry-get nil "ANKI_IR_TYPE"))
        (should-not (org-entry-get nil "ANKI_IR_STATUS"))
        ;; RPC should have been called (note_create + cards_set_due_date)
        (should (member "note_create" rpc-calls))))))

(provide 'emacs-anki-ir-import-test)
;;; emacs-anki-ir-import-test.el ends here
