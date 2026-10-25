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

(defun emacs-anki-ir-import-test--recording-rpc (log)
  "Return an `emacs-anki--rpc' stand-in that records each call in LOG.
LOG is a cons cell whose car accumulates (API . ARGS), newest first."
  (lambda (api args &optional _timeout)
    (setcar log (cons (cons api args) (car log)))
    (if (equal api "note_create")
        '((noteId . 999) (cardIds . (888)))
      t)))

(ert-deftest emacs-anki-ir-import-test-pdf-creates-heading-and-meta-card ()
  "PDF import writes a heading carrying the id and NOTER_DOCUMENT, and the
meta card created for it carries that same non-empty OrgID."
  (let* ((dir (make-temp-file "ir-dir" t))
         (pdf (expand-file-name "paper.pdf" dir))
         (emacs-anki-ir-directory (expand-file-name "ir" dir))
         (org-id-track-globally nil)
         (emacs-anki-ir--meta-model-ensured t)
         (log (list nil)))
    (unwind-protect
        (progn
          (with-temp-file pdf (insert "%PDF-1.4 fake"))
          (cl-letf (((symbol-function 'emacs-anki--rpc)
                     (emacs-anki-ir-import-test--recording-rpc log))
                    ((symbol-function 'read-string)
                     (lambda (&rest _) "Paper Title"))
                    ((symbol-function 'read-number)
                     (lambda (_prompt &optional default &rest _) (or default 50)))
                    ((symbol-function 'find-file) (lambda (_f) nil)))
            (emacs-anki-ir-import-file pdf))
          (let* ((calls (car log))
                 (create (cdr (assoc "note_create" calls)))
                 (fields (alist-get 'fields create))
                 (org-id (alist-get 'OrgID fields))
                 (org-file (car (directory-files emacs-anki-ir-directory t "\\.org\\'"))))
            (should org-file)
            (with-current-buffer (find-file-noselect org-file)
              (goto-char (point-min))
              (should (re-search-forward "^\\* Paper Title$" nil t))
              (should (equal (org-entry-get nil "NOTER_DOCUMENT") pdf))
              (should (stringp org-id))
              (should-not (string-empty-p org-id))
              (should (equal (org-entry-get nil "ID") org-id)))
            (should (equal (alist-get 'SourcePath fields) pdf))
            (should (equal (alist-get 'IRType fields) "article"))
            (should (assoc "cards_set_due_date" calls))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-ir-import-test-meta-card-refused-without-org-id ()
  "A meta card with no org-id would never reach a queue, so none is created."
  (let ((log (list nil))
        (emacs-anki-ir--meta-model-ensured t))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (emacs-anki-ir-import-test--recording-rpc log)))
      (should-error (emacs-anki-ir--create-meta-card nil "article" "T")
                    :type 'user-error)
      (should-error (emacs-anki-ir--create-meta-card "" "article" "T")
                    :type 'user-error)
      (should-not (assoc "note_create" (car log))))))

(ert-deftest emacs-anki-ir-import-test-meta-card-fields-have-no-duplicate-keys ()
  "A field the caller supplies replaces the default instead of repeating it.
The request is JSON, where a repeated key is undefined: which of the two
values wins is up to whatever reads it."
  (let ((log (list nil))
        (emacs-anki-ir--meta-model-ensured t))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (emacs-anki-ir-import-test--recording-rpc log)))
      (emacs-anki-ir--create-meta-card
       "o-1" "extract" "T"
       '((IRPriority . "30") (IRInterval . "2.0") (Content . "body")))
      (let* ((fields (alist-get 'fields (cdr (assoc "note_create" (car log)))))
             (keys (mapcar #'car fields)))
        (should (equal keys (delete-dups (copy-sequence keys))))
        (should (equal (alist-get 'IRPriority fields) "30"))
        (should (equal (alist-get 'IRInterval fields) "2.0"))
        (should (equal (alist-get 'Content fields) "body"))
        (should (equal (alist-get 'IRStatus fields) "active"))))))

(provide 'emacs-anki-ir-import-test)
;;; emacs-anki-ir-import-test.el ends here
