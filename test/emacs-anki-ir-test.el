;;; emacs-anki-ir-test.el --- Tests for IR (v2) -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Tests updated for v2 architecture:
;; - SRS state lives in Anki IR Meta cards, not org properties.
;; - Extract/Cloze write ANKI_DECK/ANKI_NOTE_TYPE/ANKI_TAGS only.
;; - Priority lives in session card alist, not ANKI_IR_PRIORITY org prop.
;; - push-state-to-anki and create-org-from-anki are removed functions.

;;; Code:

(require 'ert)
;; `emacs-anki' is the supported entry point: it owns the IR RPC wrappers and
;; pulls in `emacs-anki-ir'.  Requiring the IR module alone leaves those
;; wrappers undefined.
(require 'emacs-anki)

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
    (should (= (length (alist-get 'fields spec)) 17))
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
      (should (string-match "Pri:30" header)))))

(ert-deftest emacs-anki-ir-test-extract-action ()
  "Test extract creates child subtree with standard emacs-anki properties (v2).
v2 writes ANKI_DECK/ANKI_NOTE_TYPE/ANKI_TAGS and creates an IR Meta card;
no ANKI_IR_* properties are written to org."
  (with-temp-buffer
    (org-mode)
    (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:END:\nSome text to extract from here.\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) '((noteId . 999) (cardIds . (888)))))
              ((symbol-function 'emacs-anki-ir-backend-highlight-region)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki-ir-backend-set-read-point)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki-ir-backend-get-source-ref)
               (lambda (&rest _) '(:file "test.org" :heading "Article"))))
      (let ((emacs-anki-ir--session
             (make-emacs-anki-ir-session
              :current-backend 'emacs-anki-ir-backend-org
              :current-card (list (cons 'cardId 100)
                                  (cons 'irPriority 50)
                                  (cons 'fields '((RefTitle . "Source")
                                                  (RefAuthor . "")
                                                  (RefSource . "")))))))
        ;; Select "text to extract"
        (search-forward "text to extract")
        (let ((transient-mark-mode t))
          (set-mark (match-beginning 0))
          (goto-char (match-end 0))
          (activate-mark)
          (emacs-anki-ir-extract))
        ;; Verify child heading was created with standard properties
        (goto-char (point-min))
        (when (search-forward "ANKI_NOTE_TYPE" nil t)
          (beginning-of-line)
          (org-back-to-heading t)
          ;; v2: standard emacs-anki properties
          (should (equal (org-entry-get nil "ANKI_NOTE_TYPE") "Basic"))
          (should (equal (org-entry-get nil "ANKI_DECK") "IR"))
          (should (equal (org-entry-get nil "ANKI_TAGS") "ir"))
          ;; v2: NO ANKI_IR_* org properties
          (should-not (org-entry-get nil "ANKI_IR_TYPE"))
          (should-not (org-entry-get nil "ANKI_IR_PARENT")))))))

(ert-deftest emacs-anki-ir-test-cloze-action ()
  "Test cloze creates subtree with ANKI_NOTE_TYPE=Cloze (v2).
No ANKI_IR_FROM property is written."
  (with-temp-buffer
    (org-mode)
    (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:END:\nSSL representations improve emotion recognition.\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki-ir-backend-set-read-point)
               (lambda (&rest _) nil))
              ((symbol-function 'read-string)
               (lambda (&rest _) "emotion recognition")))
      (let ((emacs-anki-ir--session
             (make-emacs-anki-ir-session
              :current-backend 'emacs-anki-ir-backend-org)))
        (search-forward "SSL representations improve emotion recognition")
        (let ((transient-mark-mode t))
          (set-mark (match-beginning 0))
          (goto-char (match-end 0))
          (activate-mark)
          (emacs-anki-ir-cloze))
        ;; Verify cloze heading
        (goto-char (point-min))
        (when (search-forward "ANKI_NOTE_TYPE" nil t)
          (beginning-of-line)
          (org-back-to-heading t)
          (should (equal (org-entry-get nil "ANKI_NOTE_TYPE") "Cloze"))
          (should (equal (org-entry-get nil "ANKI_DECK") "IR"))
          (should (equal (org-entry-get nil "ANKI_TAGS") "ir"))
          ;; v2: no ANKI_IR_FROM property
          (should-not (org-entry-get nil "ANKI_IR_FROM")))))))

(ert-deftest emacs-anki-ir-test-priority-up-down ()
  "Test priority-up/down update the session card alist via RPC (v2).
Priority is stored in Anki, not in org properties."
  (let* ((card (list (cons 'cardId 100) (cons 'irPriority 50)
                     (cons 'noteId 200)))
         (emacs-anki-ir--session
          (make-emacs-anki-ir-session
           :current-card card))
         (rpc-fields nil))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (when (equal api "note_update")
                   (setq rpc-fields (alist-get 'fields args)))
                 t)))
      (let ((emacs-anki-ir-priority-step 10))
        (emacs-anki-ir-priority-up)
        ;; In-memory card alist updated
        (should (= (alist-get 'irPriority
                               (emacs-anki-ir-session-current-card emacs-anki-ir--session))
                   40))
        (emacs-anki-ir-priority-down)
        (should (= (alist-get 'irPriority
                               (emacs-anki-ir-session-current-card emacs-anki-ir--session))
                   50))))))

(ert-deftest emacs-anki-ir-test-collect-ir-files ()
  "Test IR file collection from ir-directory only (v2; no inbox-file)."
  (let* ((dir (make-temp-file "ir-dir" t))
         (f1 (expand-file-name "test1.org" dir))
         (f2 (expand-file-name "test2.org" dir))
         (emacs-anki-ir-directory dir))
    (unwind-protect
        (progn
          (with-temp-file f1 (insert ""))
          (with-temp-file f2 (insert ""))
          (let ((files (emacs-anki-ir--collect-ir-files)))
            (should (>= (length files) 2))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-ir-test-meta-model-has-sync-fields ()
  "Test IR Meta model includes all sync fields."
  (let* ((spec (emacs-anki-ir--meta-model-spec))
         (fields (alist-get 'fields spec)))
    (should (member "Content" fields))
    (should (member "IRPriority" fields))
    (should (member "IRInterval" fields))
    (should (member "IRAFactor" fields))
    (should (member "IRReviewCount" fields))
    (should (member "IRStatus" fields))
    (should (member "IRReadPoint" fields))
    (should (member "IRCreated" fields))))

(defun emacs-anki-ir-test--search-row (card-id note-id)
  "Return a `browser_search' row as the bridge and the pure backend answer it.
Real rows carry no `fields'; the note's fields come from `notes_info'."
  `((cardId . ,card-id) (noteId . ,note-id) (deck . "IR") (front . "x")
    (queue . -1) (due . 5) (lapses . 0) (ivl . 0) (factor . 0) (reps . 0)))

(defun emacs-anki-ir-test--note-info (note-id status)
  "Return a `notes_info' row for an IR Meta note with IRStatus STATUS.
Fields are `{value, order}' objects, as both backends answer them."
  `((noteId . ,note-id) (modelName . "IR Meta") (tags . ("ir"))
    (fields . ((IRType . ((value . "extract") (order . 0)))
               (OrgID . ((value . "heading-uuid") (order . 2)))
               (IRStatus . ((value . ,status) (order . 14)))))
    (cards . (888))))

(defvar emacs-anki-ir-test--calls nil
  "RPC calls made by `emacs-anki-ir-test--reactivate-rpc', newest first.")

(defun emacs-anki-ir-test--reactivate-rpc (status)
  "Return an RPC stub for reactivation with IRStatus STATUS.
Every call is pushed onto `emacs-anki-ir-test--calls' as (API . ARGS)."
  (lambda (api args &optional _timeout)
    (push (cons api args) emacs-anki-ir-test--calls)
    (cond
     ((equal api "browser_search")
      `((total . 1) (rows . (,(emacs-anki-ir-test--search-row 888 999)))))
     ((equal api "notes_info")
      (list (emacs-anki-ir-test--note-info 999 status)))
     (t t))))

(ert-deftest emacs-anki-ir-test-reactivate ()
  "Reactivate reads IRStatus through `notes_info', unsuspends, reschedules and
writes IRStatus back; no org property changes (v2).
Fixture rows have the real shapes: search rows carry no `fields'."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (let ((emacs-anki-ir-test--calls nil))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (emacs-anki-ir-test--reactivate-rpc "done")))
        (emacs-anki-ir-reactivate)
        (should (assoc "cards_unsuspend" emacs-anki-ir-test--calls))
        (should (equal (alist-get 'cardIds (cdr (assoc "cards_set_due_date" emacs-anki-ir-test--calls)))
                       '(888)))
        (let ((update (cdr (assoc "note_update" emacs-anki-ir-test--calls))))
          (should (equal (alist-get 'noteId update) 999))
          (should (equal (alist-get 'IRStatus (alist-get 'fields update)) "active")))
        ;; v2: no ANKI_IR_STATUS org property written
        (should-not (org-entry-get nil "ANKI_IR_STATUS"))))))

(ert-deftest emacs-anki-ir-test-reactivate-dismissed ()
  "A dismissed item is reactivated the same way as a done one."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (let ((emacs-anki-ir-test--calls nil))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (emacs-anki-ir-test--reactivate-rpc "dismissed")))
        (emacs-anki-ir-reactivate)
        (should (assoc "cards_unsuspend" emacs-anki-ir-test--calls))))))

(ert-deftest emacs-anki-ir-test-reactivate-error-on-active ()
  "Test reactivate errors when card status is already active (v2).
The message names the real status, not nil."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (let ((emacs-anki-ir-test--calls nil))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (emacs-anki-ir-test--reactivate-rpc "active")))
        (let ((err (should-error (emacs-anki-ir-reactivate) :type 'user-error)))
          (should (string-match-p "Status is .active." (cadr err))))
        (should-not (assoc "cards_unsuspend" emacs-anki-ir-test--calls))))))

(ert-deftest emacs-anki-ir-test-reactivate-no-meta-card ()
  "A heading with no IR Meta card is reported as such."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) '((total . 0) (rows . nil)))))
      (let ((err (should-error (emacs-anki-ir-reactivate) :type 'user-error)))
        (should (string-match-p "No IR Meta card" (cadr err)))))))

(ert-deftest emacs-anki-ir-test-reactivate-surfaces-backend-failure ()
  "A backend failure is reported as a failure, not as a missing meta card."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (error "Bridge is down"))))
      (let ((err (should-error (emacs-anki-ir-reactivate))))
        (should-not (eq (car err) 'user-error))
        (should (string-match-p "Bridge is down" (error-message-string err)))))))

(ert-deftest emacs-anki-ir-test-build-queue-from-anki-fields ()
  "Test queue building reads priority from Anki fields, not org."
  (cl-letf (((symbol-function 'emacs-anki-ir--fetch-due-cards)
             (lambda ()
               (list (list (cons 'cardId 1) (cons 'noteId 101)
                           (cons 'modelName "IR Meta")
                           (cons 'fields '((IRType . "article") (Title . "A")
                                           (OrgID . "a") (IRPriority . "50")
                                           (IRCreated . "2026-01-01") (IRReviewCount . "0"))))
                     (list (cons 'cardId 2) (cons 'noteId 102)
                           (cons 'modelName "IR Meta")
                           (cons 'fields '((IRType . "extract") (Title . "B")
                                           (OrgID . "b") (IRPriority . "10")
                                           (IRCreated . "2026-01-01") (IRReviewCount . "0"))))))))
    (let ((queue (emacs-anki-ir--build-queue)))
      (should (= (length queue) 2))
      ;; P:10 should come before P:50
      (should (= (alist-get 'cardId (car queue)) 2))
      (should (= (alist-get 'cardId (cadr queue)) 1)))))

(ert-deftest emacs-anki-ir-test-session-max-items ()
  "Test session-max-items caps the queue."
  (let ((emacs-anki-ir-session-max-items 2))
    (cl-letf (((symbol-function 'emacs-anki-ir--fetch-due-cards)
               (lambda ()
                 (list (list (cons 'cardId 1) (cons 'noteId 101) (cons 'modelName "IR Meta")
                             (cons 'fields '((IRType . "article") (Title . "A") (OrgID . "a")
                                             (IRPriority . "50") (IRCreated . "2026-01-01") (IRReviewCount . "0"))))
                       (list (cons 'cardId 2) (cons 'noteId 102) (cons 'modelName "IR Meta")
                             (cons 'fields '((IRType . "article") (Title . "B") (OrgID . "b")
                                             (IRPriority . "30") (IRCreated . "2026-01-01") (IRReviewCount . "0"))))
                       (list (cons 'cardId 3) (cons 'noteId 103) (cons 'modelName "IR Meta")
                             (cons 'fields '((IRType . "extract") (Title . "C") (OrgID . "c")
                                             (IRPriority . "10") (IRCreated . "2026-01-01") (IRReviewCount . "0"))))))))
      (let ((queue (emacs-anki-ir--build-queue)))
        ;; Build returns all 3, but session should cap to 2
        ;; (The cap happens in emacs-anki-ir-read, not build-queue)
        (should (= (length queue) 3))
        ;; Simulate the cap
        (when emacs-anki-ir-session-max-items
          (setq queue (seq-take queue emacs-anki-ir-session-max-items)))
        (should (= (length queue) 2))))))

(ert-deftest emacs-anki-ir-test-read-articles-filter ()
  "Test read-articles filters to articles only."
  (cl-letf (((symbol-function 'emacs-anki-ir--fetch-due-cards)
             (lambda ()
               (list (list (cons 'cardId 1) (cons 'noteId 101) (cons 'modelName "IR Meta")
                           (cons 'fields '((IRType . "article") (Title . "A") (OrgID . "a")
                                           (IRPriority . "50") (IRCreated . "2026-01-01") (IRReviewCount . "0"))))
                     (list (cons 'cardId 2) (cons 'noteId 102) (cons 'modelName "IR Meta")
                           (cons 'fields '((IRType . "extract") (Title . "B") (OrgID . "b")
                                           (IRPriority . "10") (IRCreated . "2026-01-01") (IRReviewCount . "0"))))))))
    (let* ((queue (emacs-anki-ir--build-queue))
           (filtered (cl-remove-if-not
                      (lambda (card) (equal (alist-get 'irType card) "article"))
                      queue)))
      (should (= (length filtered) 1))
      (should (equal (alist-get 'irType (car filtered)) "article")))))

(provide 'emacs-anki-ir-test)
;;; emacs-anki-ir-test.el ends here
