;;; emacs-anki-ir-backend-test.el --- Tests for IR backends -*- lexical-binding: t; -*-

(require 'ert)
(require 'emacs-anki-ir-backend)

(ert-deftest emacs-anki-ir-backend-test-resolve ()
  "Test backend resolution by major-mode."
  (should (eq (emacs-anki-ir-backend--resolve 'org-mode)
              'emacs-anki-ir-backend-org))
  (should (eq (emacs-anki-ir-backend--resolve 'pdf-view-mode)
              'emacs-anki-ir-backend-pdf))
  (should-not (emacs-anki-ir-backend--resolve 'fundamental-mode)))

(ert-deftest emacs-anki-ir-backend-test-register ()
  "Test custom backend registration."
  (let ((emacs-anki-ir-backend-alist
         (copy-alist emacs-anki-ir-backend-alist)))
    (emacs-anki-ir-backend-register 'custom-mode 'my-backend)
    (should (eq (emacs-anki-ir-backend--resolve 'custom-mode) 'my-backend))))

(provide 'emacs-anki-ir-backend-test)
;;; emacs-anki-ir-backend-test.el ends here
