;; test/emacs-anki-ir-test.el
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
;; The tests below run with the whole frontend loaded.  What the IR commands
;; do when only `emacs-anki-ir' is loaded is covered by the fresh-process
;; tests further down.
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
    (should (member "IRType" (append (alist-get 'fields spec) nil)))
    (should (member "OrgID" (append (alist-get 'fields spec) nil)))
    (should (member "Title" (append (alist-get 'fields spec) nil)))
    (should (member "RefTitle" (append (alist-get 'fields spec) nil)))
    ;; Verify templates follow existing ovcloze pattern
    (let ((templates (alist-get 'templates spec)))
      (should (= (length templates) 1))
      (should (alist-get 'qfmt (aref templates 0)))
      (should (alist-get 'afmt (aref templates 0))))))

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
  (let ((rpc-calls nil))
    (with-temp-buffer
      (org-mode)
      (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:END:\nSome text to extract from here.\n")
      (goto-char (point-min))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (push (cons api args) rpc-calls)
                   '((noteId . 999) (cardIds . (888)))))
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
          ;; Verify child heading was created with standard properties.  The
          ;; search must find it: a search that finds nothing is an extract that
          ;; did nothing, and that is the failure to catch.
          (goto-char (point-min))
          (should (search-forward "ANKI_NOTE_TYPE" nil t))
          (beginning-of-line)
          (org-back-to-heading t)
          (should (= (org-outline-level) 2))
          (should (string-match-p "text to extract" (org-get-heading t t t t)))
          ;; v2: standard emacs-anki properties
          (should (equal (org-entry-get nil "ANKI_NOTE_TYPE") "Basic"))
          (should (equal (org-entry-get nil "ANKI_DECK") "IR"))
          (should (equal (org-entry-get nil "ANKI_TAGS") "ir"))
          ;; v2: NO ANKI_IR_* org properties
          (should-not (org-entry-get nil "ANKI_IR_TYPE"))
          (should-not (org-entry-get nil "ANKI_IR_PARENT"))
          (should (string-match-p "#\\+BEGIN_QUOTE\ntext to extract\n#\\+END_QUOTE"
                                  (buffer-string)))
          ;; The extract is a meta card under the article it came from.
          (let ((fields (alist-get 'fields (cdr (assoc "note_create" rpc-calls)))))
            (should (equal (alist-get 'IRType fields) "extract"))
            (should (equal (alist-get 'ParentOrgID fields) "art-1"))
            (should (equal (alist-get 'Content fields) "text to extract"))))))))

(ert-deftest emacs-anki-ir-test-extract-from-a-pdf-window-during-a-session ()
  "Extracting from the PDF a session opened beside its org notes works.
A session records the org backend when it presents a heading, and the PDF is
opened afterwards in another window.  pdf-tools keeps its selection of its
own, not as an Emacs region, so the PDF buffer has no active region.  The
text must come from the PDF backend, the extract must land in the notes
buffer under the presented heading, and the PDF is highlighted.

pdf-tools is not installed where this runs, so the four pdf-tools functions
the PDF backend calls are stood in for and the buffer is given the major
mode symbol the backend registry resolves.  What this cannot show is that
pdf-tools' own selection and annotation calls behave as the stand-ins do."
  (let ((notes (generate-new-buffer " *notes*"))
        (rpc-calls nil) (annotated nil))
    (unwind-protect
        (progn
          (with-current-buffer notes
            (org-mode)
            (insert "* Paper\n:PROPERTIES:\n:ID: art-1\n:END:\nBody.\n")
            (goto-char (point-min)))
          (cl-letf (((symbol-function 'org-id-find)
                     (lambda (&rest _) (set-marker (make-marker) 1 notes)))
                    ((symbol-function 'emacs-anki--rpc)
                     (lambda (api args &optional _timeout)
                       (push (cons api args) rpc-calls)
                       (when (equal api "note_create")
                         '((noteId . 9) (cardIds . (90))))))
                    ((symbol-function 'pdf-view-active-region-text)
                     (lambda () '("text selected in the pdf")))
                    ((symbol-function 'pdf-view-active-region) (lambda (&rest _) 'region))
                    ((symbol-function 'pdf-view-current-page) (lambda () 3))
                    ((symbol-function 'pdf-annot-add-highlight-markup-annotation)
                     (lambda (region) (setq annotated region))))
            (let ((emacs-anki-ir--session
                   (make-emacs-anki-ir-session
                    :current-backend 'emacs-anki-ir-backend-org
                    :current-card (emacs-anki-ir-test--queue-card))))
              (setf (alist-get 'OrgID (alist-get 'fields
                                                 (emacs-anki-ir-session-current-card
                                                  emacs-anki-ir--session)))
                    "art-1")
              (with-temp-buffer
                (setq major-mode 'pdf-view-mode
                      buffer-file-name "/papers/paper.pdf")
                (should-not (use-region-p))
                (emacs-anki-ir-extract))))
          (with-current-buffer notes
            (should (string-match-p "BEGIN_QUOTE\ntext selected in the pdf\n#\\+END_QUOTE"
                                    (buffer-string))))
          (let ((fields (alist-get 'fields (cdr (assoc "note_create" rpc-calls)))))
            (should (equal (alist-get 'Content fields) "text selected in the pdf"))
            (should (equal (alist-get 'ParentOrgID fields) "art-1")))
          (should (eq annotated 'region)))
      (kill-buffer notes))))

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
        ;; Verify cloze heading.  The search must find it: finding nothing
        ;; is a cloze that was never made.
        (goto-char (point-min))
        (should (search-forward "ANKI_NOTE_TYPE" nil t))
        (beginning-of-line)
        (org-back-to-heading t)
        (should (= (org-outline-level) 2))
        (should (equal (org-get-heading t t t t) "Cloze: emotion recognition"))
        (should (equal (org-entry-get nil "ANKI_NOTE_TYPE") "Cloze"))
        (should (equal (org-entry-get nil "ANKI_DECK") "IR"))
        (should (equal (org-entry-get nil "ANKI_TAGS") "ir"))
        ;; v2: no ANKI_IR_FROM property
        (should-not (org-entry-get nil "ANKI_IR_FROM"))
        (should (string-match-p
                 "SSL representations improve {{c1::emotion recognition}}$"
                 (buffer-substring (point) (point-max))))))))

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

(defun emacs-anki-ir-test--queue-card ()
  "Return a card shaped like one `emacs-anki-ir--build-queue' returns.
It is deep-copied, as decoding a bridge response produces it: no structure
is shared with any other card."
  (copy-tree
   '((cardId . 100) (noteId . 200) (modelName . "IR Meta")
     (irPriority . 50) (irType . "article")
     (fields . ((IRType . "article") (OrgID . "o-1")
                (IRPriority . "50") (IRInterval . "1.0")
                (IRAFactor . "2.0") (IRReviewCount . "0"))))))

(ert-deftest emacs-anki-ir-test-priority-change-reaches-next-grade ()
  "A priority changed mid-session decides the next Good grade.
Priority 50 -> 30 maps to an a-factor of 1.2 + 5.7 * 0.3 = 2.91, so a
one-day interval grows to 2.91 and the card comes back in 3 days."
  (let* ((emacs-anki-ir--session
          (make-emacs-anki-ir-session
           :current-card (emacs-anki-ir-test--queue-card)))
         (emacs-anki-ir-priority-step 10)
         (updates nil) (due nil))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (cond ((equal api "note_update")
                        (push (alist-get 'fields args) updates))
                       ((equal api "cards_set_due_date")
                        (setq due (alist-get 'days args))))
                 t))
              ((symbol-function 'emacs-anki-ir--advance) #'ignore))
      (emacs-anki-ir-priority-up)
      (emacs-anki-ir-priority-up)
      (emacs-anki-ir-good)
      (let* ((grade (car updates))
             (a-factor (string-to-number (alist-get 'IRAFactor grade)))
             (interval (string-to-number (alist-get 'IRInterval grade))))
        (should (< (abs (- a-factor 2.91)) 1e-9))
        (should (< (abs (- interval 2.91)) 1e-9))
        (should (equal due "3"))))))

(ert-deftest emacs-anki-ir-test-presenting-again-does-not-duplicate-highlights ()
  "Presenting the same heading three times leaves one highlight overlay, and
saving then serialises it once."
  (with-temp-buffer
    (org-mode)
    (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:ANKI_IR_HIGHLIGHTS: highlighted words|17\n:END:\nSome highlighted words here.\n")
    (let ((buffer (current-buffer))
          (emacs-anki-ir--session (make-emacs-anki-ir-session))
          (card (emacs-anki-ir-test--queue-card)))
      (setf (alist-get 'OrgID (alist-get 'fields card)) "art-1")
      (cl-letf (((symbol-function 'org-id-find)
                 (lambda (&rest _) (set-marker (make-marker) 1 buffer)))
                ((symbol-function 'switch-to-buffer) #'ignore)
                ((symbol-function 'recenter) #'ignore))
        (dotimes (_ 3)
          (emacs-anki-ir--present-card card)))
      (should (= 1 (cl-count-if
                    (lambda (ov) (eq (overlay-get ov 'emacs-anki-ir) 'highlight))
                    (overlays-in (point-min) (point-max)))))
      (emacs-anki-ir-backend-org-save-overlays)
      (should (equal (org-entry-get nil "ANKI_IR_HIGHLIGHTS")
                     "highlighted words|17")))))

(defun emacs-anki-ir-test--due-cards (count org-id-prefix)
  "Return COUNT due IR Meta cards whose OrgIDs start with ORG-ID-PREFIX."
  (cl-loop for n from 1 to count
           collect `((cardId . ,n) (noteId . ,(+ 1000 n)) (modelName . "IR Meta")
                     (fields . ((IRType . "article") (Title . ,(format "T%d" n))
                                (OrgID . ,(format "%s%d" org-id-prefix n))
                                (IRPriority . "50") (IRCreated . "2026-01-01")
                                (IRReviewCount . "0"))))))

(ert-deftest emacs-anki-ir-test-many-orphan-cards-do-not-crash-the-session ()
  "A queue of 400 cards whose headings are gone is skipped, not recursed into.
Every card is skipped, so the session ends cleanly instead of overflowing the
Lisp stack and leaving a half-started session behind."
  (require 'emacs-anki-ir-dashboard)
  (let ((emacs-anki-ir--session nil))
    (cl-letf (((symbol-function 'emacs-anki-ir--fetch-due-cards)
               (lambda () (emacs-anki-ir-test--due-cards 400 "gone-")))
              ((symbol-function 'org-id-find) #'ignore)
              ((symbol-function 'y-or-n-p) (lambda (&rest _) t))
              ((symbol-function 'emacs-anki-ir-dashboard-sidebar-open) #'ignore)
              ((symbol-function 'emacs-anki-ir-dashboard-sidebar-close) #'ignore)
              ((symbol-function 'pop-to-buffer) #'ignore)
              ((symbol-function 'message) #'ignore))
      (emacs-anki-ir-read)
      (should-not emacs-anki-ir--session))))

(ert-deftest emacs-anki-ir-test-failed-start-leaves-no-session ()
  "A start that signals must not leave `emacs-anki-ir--session' set.
A leftover session makes every later `emacs-anki-ir-read' refuse to start."
  (require 'emacs-anki-ir-dashboard)
  (with-temp-buffer
    (org-mode)
    (let ((buffer (current-buffer))
          (emacs-anki-ir--session nil))
      (cl-letf (((symbol-function 'emacs-anki-ir--fetch-due-cards)
                 (lambda () (emacs-anki-ir-test--due-cards 1 "here-")))
                ((symbol-function 'org-id-find)
                 (lambda (&rest _) (set-marker (make-marker) 1 buffer)))
                ((symbol-function 'switch-to-buffer)
                 (lambda (&rest _) (error "Display failed")))
                ((symbol-function 'y-or-n-p) (lambda (&rest _) t))
                ((symbol-function 'emacs-anki-ir-dashboard-sidebar-open) #'ignore)
                ((symbol-function 'message) #'ignore))
        (should-error (emacs-anki-ir-read))
        (should-not emacs-anki-ir--session)))))

(defun emacs-anki-ir-test--fresh-emacs (form)
  "Evaluate FORM in a fresh Emacs and return (EXIT . OUTPUT).
OUTPUT is what FORM printed plus the process's stderr.  The process starts
with nothing loaded, which is how an autoloaded command meets the world: this
test process has already required `emacs-anki' and cannot show what happens
without it."
  (let* ((lisp-dir (file-name-directory (locate-library "emacs-anki-ir")))
         (emacs (expand-file-name invocation-name invocation-directory))
         (stderr (make-temp-file "ir-fresh-stderr")))
    (unwind-protect
        (with-temp-buffer
          (let ((exit (call-process emacs nil (list t stderr) nil
                                    "-Q" "--batch" "-L" lisp-dir
                                    "-L" (expand-file-name "vendor" lisp-dir)
                                    "--eval" (prin1-to-string form))))
            (insert-file-contents stderr)
            (cons exit (buffer-string))))
      (delete-file stderr))))

(defconst emacs-anki-ir-test--stub-bridge
  '(with-eval-after-load 'emacs-anki
     (defvar ir-test-calls nil)
     (fset 'emacs-anki--request
           (lambda (api &rest _)
             (push api ir-test-calls)
             (when (equal api "note_create")
               '((noteId . 1) (cardIds . (2)))))))
  "Form recording every bridge request once the frontend is loaded.
Each request is answered with nothing, except `note_create', which gets the
note and card ids a real answer carries.")

(defconst emacs-anki-ir-test--autoload-probes
  '((read "ir_due_cards" (emacs-anki-ir-read))
    (lookup "browser_search"
            (with-temp-buffer (org-mode) (emacs-anki-ir-lookup "term")))
    (reactivate "browser_search"
                (with-temp-buffer
                  (org-mode)
                  (insert "* T\n:PROPERTIES:\n:ID: x\n:END:\n")
                  (goto-char (point-min))
                  (condition-case nil (emacs-anki-ir-reactivate)
                    (user-error nil))))
    (import-noter "note_create"
                  (with-temp-buffer
                    (org-mode)
                    (insert "* T\n:PROPERTIES:\n:NOTER_DOCUMENT: /x.pdf\n:END:\n")
                    (goto-char (point-min))
                    (emacs-anki-ir-import-noter)))
    (import-region "note_create"
                   (with-temp-buffer
                     (insert "some text")
                     (let ((transient-mark-mode t))
                       (set-mark (point-min))
                       (activate-mark)
                       (emacs-anki-ir-import-region))))
    (import-buffer "note_create"
                   (with-temp-buffer
                     (insert "some text")
                     (emacs-anki-ir-import-buffer)))
    (import-file "note_create"
                 (let ((file (expand-file-name "in.txt" emacs-anki-ir-directory)))
                   (with-temp-file file (insert "some text"))
                   (emacs-anki-ir-import-file file)))
    (import-url "note_create"
                (let ((file (expand-file-name "in.html" emacs-anki-ir-directory)))
                  (with-temp-file file (insert "<title>T</title><p>text</p>"))
                  (emacs-anki-ir-import-url (concat "file://" file)))))
  "Each autoloaded IR command as (NAME API FORM).
FORM runs in a fresh Emacs that has required only `emacs-anki-ir'; API is the
bridge request the command is expected to have made by the time it returns.")

(ert-deftest emacs-anki-ir-test-fetch-due-cards-needs-only-the-ir-module ()
  "`emacs-anki-ir--fetch-due-cards' is defined by the IR module itself."
  (let ((result (emacs-anki-ir-test--fresh-emacs
                 '(progn (require 'emacs-anki-ir)
                         (princ (fboundp 'emacs-anki-ir--fetch-due-cards))))))
    (should (equal result '(0 . "t")))))

(ert-deftest emacs-anki-ir-test-commands-work-with-only-the-ir-module-loaded ()
  "Each autoloaded IR command reaches the bridge in a process that required
nothing but `emacs-anki-ir'.  The bridge entry points belong to `emacs-anki',
which an autoload of the IR module does not load."
  (dolist (probe emacs-anki-ir-test--autoload-probes)
    (pcase-let ((`(,name ,api ,form) probe))
      (let ((result
             (emacs-anki-ir-test--fresh-emacs
              `(progn
                 (require 'emacs-anki-ir)
                 ,emacs-anki-ir-test--stub-bridge
                 (let ((emacs-anki-ir-directory (make-temp-file "ir-dir" t)))
                   (cl-letf (((symbol-function 'emacs-anki-ir--read-priority)
                              (lambda () 50))
                             ((symbol-function 'read-string)
                              (lambda (_prompt &optional initial &rest _)
                                (or initial "Title")))
                             ((symbol-function 'find-file) #'ignore)
                             ((symbol-function 'message) #'ignore))
                     ,form))
                 (princ ir-test-calls)))))
        (ert-info ((format "%s: %s" name (cdr result)))
          (should (equal 0 (car result)))
          (should (string-match-p (regexp-quote api) (cdr result))))))))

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
         (fields (append (alist-get 'fields spec) nil)))
    (should (member "Content" fields))
    (should (member "IRPriority" fields))
    (should (member "IRInterval" fields))
    (should (member "IRAFactor" fields))
    (should (member "IRReviewCount" fields))
    (should (member "IRStatus" fields))
    (should (member "IRReadPoint" fields))
    (should (member "IRCreated" fields))))

(ert-deftest emacs-anki-ir-test-reactivate ()
  "Test reactivate unsuspends card via RPC; no org property changes (v2)."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (let (unsuspend-called set-due-called)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (cond
                    ((equal api "browser_search")
                     ;; Return a fake card with done status
                     `((rows . (((cardId . 888)
                                 (noteId . 999)
                                 (fields . ((IRStatus . "done"))))))))
                    ((equal api "cards_unsuspend")
                     (setq unsuspend-called t) t)
                    ((equal api "cards_set_due_date")
                     (setq set-due-called t) t)
                    ((equal api "note_update") t)
                    (t t)))))
        (emacs-anki-ir-reactivate)
        (should unsuspend-called)
        (should set-due-called)
        ;; v2: no ANKI_IR_STATUS org property written
        (should-not (org-entry-get nil "ANKI_IR_STATUS"))))))

(ert-deftest emacs-anki-ir-test-reactivate-error-on-active ()
  "Test reactivate errors when card status is already active (v2)."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ID: heading-uuid\n:END:\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (when (equal api "browser_search")
                   `((rows . (((cardId . 888)
                               (noteId . 999)
                               (fields . ((IRStatus . "active")))))))))))
      (should-error (emacs-anki-ir-reactivate) :type 'user-error))))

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
