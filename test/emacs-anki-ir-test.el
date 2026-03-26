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

(ert-deftest emacs-anki-ir-test-queue-sort ()
  "Test queue sorting by priority."
  (let ((cards
         (list (list (cons 'cardId 1) (cons 'irPriority 50) (cons 'irType "article") (cons 'irCreated "2026-01-01"))
               (list (cons 'cardId 2) (cons 'irPriority 10) (cons 'irType "extract") (cons 'irCreated "2026-01-01"))
               (list (cons 'cardId 3) (cons 'irPriority 30) (cons 'irType "article") (cons 'irCreated "2026-01-01")))))
    (let ((sorted (emacs-anki-ir--sort-queue cards)))
      (should (= (alist-get 'cardId (nth 0 sorted)) 2))  ;; P:10
      (should (= (alist-get 'cardId (nth 1 sorted)) 3))  ;; P:30
      (should (= (alist-get 'cardId (nth 2 sorted)) 1)))));; P:50

(ert-deftest emacs-anki-ir-test-classify-card ()
  "Test card type classification: meta vs content."
  (should (eq (emacs-anki-ir--classify-card
               (list (cons 'modelName "IR Meta")))
              'meta))
  (should (eq (emacs-anki-ir--classify-card
               (list (cons 'modelName "Cloze")))
              'content))
  (should (eq (emacs-anki-ir--classify-card
               (list (cons 'modelName "Basic")))
              'content)))

(ert-deftest emacs-anki-ir-test-session-struct ()
  "Test session struct creation."
  (let ((session (make-emacs-anki-ir-session
                  :queue '(a b c)
                  :current-index 0
                  :started-at (current-time)
                  :stats '(:articles-read 0 :extracts-made 0 :clozes-made 0)
                  :later-queue nil)))
    (should (= (length (emacs-anki-ir-session-queue session)) 3))
    (should (= (emacs-anki-ir-session-current-index session) 0))
    (should (null (emacs-anki-ir-session-later-queue session)))))

(ert-deftest emacs-anki-ir-test-header-line ()
  "Test header line format."
  (let ((emacs-anki-ir--session
         (make-emacs-anki-ir-session
          :queue (list (list (cons 'irType "article") (cons 'irPriority 30) (cons 'irReviewCount 2)))
          :current-index 0
          :current-card (list (cons 'irType "article") (cons 'irPriority 30) (cons 'irReviewCount 2)))))
    (let ((header (emacs-anki-ir--header-line)))
      (should (stringp header))
      (should (string-match "Article" header))
      (should (string-match "1/1" header))
      (should (string-match "P:30" header)))))

(provide 'emacs-anki-ir-test)
;;; emacs-anki-ir-test.el ends here
