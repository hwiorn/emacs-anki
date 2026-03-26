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

(require 'emacs-anki-ir)

(ert-deftest emacs-anki-ir-test-ensure-meta-model ()
  "Test IR Meta note type provisioning spec matches existing pattern."
  (let ((spec (emacs-anki-ir--meta-model-spec)))
    (should (equal (alist-get 'name spec) "IR Meta"))
    (should (equal (alist-get 'type spec) "basic"))
    (should (= (length (alist-get 'fields spec)) 9))
    (should (member "IRType" (alist-get 'fields spec)))
    (should (member "OrgID" (alist-get 'fields spec)))
    (should (member "Title" (alist-get 'fields spec)))
    (should (member "RefTitle" (alist-get 'fields spec)))
    ;; Verify templates follow existing ovcloze pattern
    (let ((templates (alist-get 'templates spec)))
      (should (= (length templates) 1))
      (should (alist-get 'qfmt (car templates)))
      (should (alist-get 'afmt (car templates))))))

(ert-deftest emacs-anki-ir-test-ensure-meta-model-rpc ()
  "Test ensure-meta-model calls bridge with correct spec wrapper."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api args &optional _timeout)
               (should (equal api "note_type_ensure"))
               (let ((spec (alist-get 'spec args)))
                 (should spec)
                 (should (equal (alist-get 'name spec) "IR Meta")))
               t)))
    (should (emacs-anki-ir--ensure-meta-model))))

(provide 'emacs-anki-ir-test)
;;; emacs-anki-ir-test.el ends here
