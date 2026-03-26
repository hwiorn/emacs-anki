;; test/emacs-anki-ir-test.el
;;; emacs-anki-ir-test.el --- Tests for IR -*- lexical-binding: t; -*-

(require 'ert)

(ert-deftest emacs-anki-ir-test-due-cards-rpc ()
  "Test ir_due_cards RPC call returns expected structure."
  (let ((emacs-anki-ir-deck "IR"))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional timeout)
                 (should (equal api "ir_due_cards"))
                 (should (equal (alist-get 'deck args) "IR"))
                 (list (list (cons 'cardId 101)
                             (cons 'noteId 201)
                             (cons 'modelName "IR Meta")
                             (cons 'fields '((IRType . "article")
                                             (Title . "Test Article")
                                             (OrgID . "test-uuid")))
                             (cons 'due 19843)
                             (cons 'queue 2)
                             (cons 'type 2)
                             (cons 'tags '("ir")))))))
      (let ((cards (emacs-anki-ir--fetch-due-cards)))
        (should (= (length cards) 1))
        (should (equal (alist-get 'cardId (car cards)) 101))
        (should (equal (alist-get 'modelName (car cards)) "IR Meta"))))))

(provide 'emacs-anki-ir-test)
;;; emacs-anki-ir-test.el ends here
