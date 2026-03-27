;;; emacs-anki-ir-import-test.el --- Tests for IR import -*- lexical-binding: t; -*-
(require 'ert)
(require 'emacs-anki-ir)
(require 'emacs-anki-ir-state)

(ert-deftest emacs-anki-ir-import-test-region ()
  "Test region import creates article in inbox."
  (let* ((inbox (make-temp-file "ir-inbox" nil ".org"))
         (emacs-anki-ir-inbox-file inbox)
         (emacs-anki-ir-import-target 'inbox))
    (unwind-protect
        (cl-letf (((symbol-function 'emacs-anki--rpc)
                   (lambda (&rest _) '((noteId . 999) (cardIds . (888)))))
                  ((symbol-function 'read-string)
                   (lambda (prompt &rest _)
                     (if (string-match "title" (downcase prompt))
                         "Test Article"
                       "")))
                  ((symbol-function 'read-number)
                   (lambda (&rest _) 50)))
          (with-temp-buffer
            (insert "Interesting text to import as article")
            (let ((transient-mark-mode t))
              (set-mark (point-min))
              (goto-char (point-max))
              (activate-mark)
              (emacs-anki-ir-import-region)))
          ;; Verify article was created in inbox
          (with-current-buffer (find-file-noselect inbox)
            (goto-char (point-min))
            (should (search-forward "Test Article" nil t))
            (org-back-to-heading t)
            (should (equal (org-entry-get nil "ANKI_IR_TYPE") "article"))
            (should (equal (org-entry-get nil "ANKI_IR_STATUS") "active"))
            (should (equal (org-entry-get nil "ANKI_IR_PRIORITY") "50"))))
      (delete-file inbox))))

(ert-deftest emacs-anki-ir-import-test-noter ()
  "Test org-noter import adds IR properties to existing heading."
  (with-temp-buffer
    (org-mode)
    (insert "* My PDF Notes\n:PROPERTIES:\n:NOTER_DOCUMENT: ~/papers/test.pdf\n:END:\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) '((noteId . 999) (cardIds . (888)))))
              ((symbol-function 'read-number)
               (lambda (&rest _) 30)))
      (emacs-anki-ir-import-noter)
      (should (equal (org-entry-get nil "ANKI_IR_TYPE") "article"))
      (should (equal (org-entry-get nil "ANKI_IR_STATUS") "active"))
      (should (equal (org-entry-get nil "ANKI_IR_PRIORITY") "30"))
      (should (org-entry-get nil "ID")))))

(provide 'emacs-anki-ir-import-test)
;;; emacs-anki-ir-import-test.el ends here
