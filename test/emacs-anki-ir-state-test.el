;;; emacs-anki-ir-state-test.el --- Tests for IR state manager -*- lexical-binding: t; -*-

(require 'ert)
(require 'org)
(require 'org-id)
(require 'emacs-anki-ir-state)

(ert-deftest emacs-anki-ir-state-test-set-get-property ()
  "Test IR property set and get."
  (with-temp-buffer
    (org-mode)
    (insert "* Test Heading\n")
    (goto-char (point-min))
    (emacs-anki-ir-state--set-prop "ANKI_IR_TYPE" "article")
    (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "article"))))

(ert-deftest emacs-anki-ir-state-test-init-article ()
  "Test article heading initialization with IR properties."
  (with-temp-buffer
    (org-mode)
    (insert "* Test Article\n")
    (goto-char (point-min))
    (let ((id (emacs-anki-ir-state--init-article
               "Test Article" 50 nil
               '(:ref-title "Source" :ref-author "Author" :ref-source "url"))))
      (should id)
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "article"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "active"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY") "50"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE") "Source"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REF_AUTHOR") "Author"))
      (should (org-entry-get nil "ID")))))

(ert-deftest emacs-anki-ir-state-test-create-extract ()
  "Test child extract creation under parent heading."
  (with-temp-buffer
    (org-mode)
    (insert "* Parent Article\n:PROPERTIES:\n:ID: parent-uuid\n:ANKI_IR_TYPE: article\n:ANKI_IR_PRIORITY: 50\n:ANKI_IR_REF_TITLE: Source Title\n:ANKI_IR_REF_AUTHOR: Author\n:END:\nBody text.\n")
    (goto-char (point-min))
    (let ((child-id (emacs-anki-ir-state--create-extract
                     "Extracted text here" nil)))
      (should child-id)
      ;; Find the child by searching for its type property
      (goto-char (point-min))
      (search-forward "ANKI_IR_TYPE" nil t)  ;; parent's
      (search-forward "ANKI_IR_TYPE" nil t)  ;; child's
      (beginning-of-line)
      (org-back-to-heading t)
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "extract"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_PARENT") "parent-uuid"))
      ;; Reference propagation
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE") "Source Title"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REF_AUTHOR") "Author")))))

(ert-deftest emacs-anki-ir-state-test-status-transitions ()
  "Test status transition: active -> done -> active."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ANKI_IR_STATUS: active\n:END:\n")
    (goto-char (point-min))
    (emacs-anki-ir-state--set-status "done")
    (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "done"))
    (emacs-anki-ir-state--set-status "active")
    (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "active"))
    ;; Invalid status should error
    (should-error (emacs-anki-ir-state--set-status "invalid"))))

(ert-deftest emacs-anki-ir-state-test-find-children ()
  "Test finding child extracts by parent ID."
  (with-temp-buffer
    (org-mode)
    (insert "* Parent\n:PROPERTIES:\n:ID: parent-1\n:END:\n")
    (insert "** Child 1\n:PROPERTIES:\n:ID: child-1\n:ANKI_IR_PARENT: parent-1\n:END:\n")
    (insert "** Child 2\n:PROPERTIES:\n:ID: child-2\n:ANKI_IR_PARENT: parent-1\n:END:\n")
    (insert "* Other\n:PROPERTIES:\n:ID: other-1\n:END:\n")
    (let ((children (emacs-anki-ir-state--find-children-in-buffer "parent-1")))
      (should (= (length children) 2)))))

(ert-deftest emacs-anki-ir-state-test-scheduling ()
  "Test interval scheduling calculation."
  (should (= (emacs-anki-ir-state--calc-next-interval 1.0 2.0) 2.0))
  (should (= (emacs-anki-ir-state--calc-next-interval 4.0 2.0) 8.0))
  (should (= (emacs-anki-ir-state--calc-next-interval 4.0 1.5) 6.0)))

(ert-deftest emacs-anki-ir-state-test-record-good ()
  "Test Good grading updates interval and review count."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ANKI_IR_INTERVAL: 2.0\n:ANKI_IR_A_FACTOR: 2.0\n:ANKI_IR_REVIEW_COUNT: 1\n:END:\n")
    (goto-char (point-min))
    (let ((new-interval (emacs-anki-ir-state--record-good)))
      (should (= new-interval 4.0))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_INTERVAL") "4.0"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REVIEW_COUNT") "2")))))

(ert-deftest emacs-anki-ir-state-test-record-again ()
  "Test Again grading does not grow interval."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ANKI_IR_INTERVAL: 4.0\n:ANKI_IR_A_FACTOR: 2.0\n:ANKI_IR_REVIEW_COUNT: 2\n:END:\n")
    (goto-char (point-min))
    (let ((new-interval (emacs-anki-ir-state--record-again)))
      (should (= new-interval 1))
      ;; Interval should NOT change
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_INTERVAL") "4.0"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REVIEW_COUNT") "3")))))

(provide 'emacs-anki-ir-state-test)
;;; emacs-anki-ir-state-test.el ends here
