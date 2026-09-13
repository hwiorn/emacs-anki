;;; emacs-anki-ir-backend-test.el --- Tests for IR backends -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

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

(require 'emacs-anki-ir-backend-org)

(ert-deftest emacs-anki-ir-backend-org-test-get-region-text ()
  "Test getting selected text from org buffer."
  (with-temp-buffer
    (org-mode)
    (insert "Hello world this is a test")
    (transient-mark-mode 1)
    (set-mark 7)
    (goto-char 12)
    (activate-mark)
    (should (equal (emacs-anki-ir-backend-get-region-text
                    'emacs-anki-ir-backend-org)
                   "world"))))

(ert-deftest emacs-anki-ir-backend-org-test-position ()
  "Test position returns anchor|offset format."
  (with-temp-buffer
    (org-mode)
    (insert "* Heading\nFirst line of content here.\nSecond line.\n")
    (goto-char 11)  ;; start of "First"
    (let ((pos (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-org)))
      (should (stringp pos))
      (should (string-match "|" pos))
      (should (string-match "First line" pos)))))

(ert-deftest emacs-anki-ir-backend-org-test-highlight ()
  "Test highlight creates overlay with correct property."
  (with-temp-buffer
    (org-mode)
    (insert "Some text to highlight here")
    (emacs-anki-ir-backend-highlight-region 'emacs-anki-ir-backend-org 6 10)
    (let ((ovs (overlays-in 6 10)))
      (should ovs)
      (should (eq (overlay-get (car ovs) 'emacs-anki-ir) 'highlight)))))

(ert-deftest emacs-anki-ir-backend-org-test-ignore ()
  "Test ignore creates overlay with correct property."
  (with-temp-buffer
    (org-mode)
    (insert "Some text to ignore here")
    (emacs-anki-ir-backend-ignore-region 'emacs-anki-ir-backend-org 6 10)
    (let ((ovs (overlays-in 6 10)))
      (should ovs)
      (should (eq (overlay-get (car ovs) 'emacs-anki-ir) 'ignore)))))

(ert-deftest emacs-anki-ir-backend-org-test-set-read-point ()
  "Test read-point set writes to org property."
  (with-temp-buffer
    (org-mode)
    (insert "* Heading\nSome content here.\n")
    (goto-char 12)  ;; inside the heading entry, on "Some content"
    (let ((pos (emacs-anki-ir-backend-set-read-point
                'emacs-anki-ir-backend-org nil)))
      (should (stringp pos))
      ;; Go to point-min to read property (org-entry-put shifts buffer positions)
      (goto-char (point-min))
      (should (equal (org-entry-get nil "ANKI_IR_READ_POINT") pos)))))

;; Backend loading tests (verify files load without errors)
(ert-deftest emacs-anki-ir-backend-test-pdf-loads ()
  "Test PDF backend file loads without errors."
  (should (require 'emacs-anki-ir-backend-pdf nil t)))

(ert-deftest emacs-anki-ir-backend-test-epub-loads ()
  "Test EPUB backend file loads without errors."
  (should (require 'emacs-anki-ir-backend-epub nil t)))

(ert-deftest emacs-anki-ir-backend-test-eww-loads ()
  "Test EWW backend file loads without errors."
  (should (require 'emacs-anki-ir-backend-eww nil t)))

(provide 'emacs-anki-ir-backend-test)
;;; emacs-anki-ir-backend-test.el ends here
