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

;; Forward-declared so the byte compiler does not warn while the function
;; is still a RED-phase stub in `emacs-anki-ir.el'.  LWT Task 4 will
;; define `emacs-anki-ir-register-term' in the GREEN step.
(declare-function emacs-anki-ir-register-term "emacs-anki-ir" '(note-id))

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

(ert-deftest emacs-anki-ir-test-ensure-meta-model-is-cached-only-after-success ()
  "A failed provisioning is not remembered as done.
`emacs-anki-ir--rpc' swallows errors, so the flag was set after a failure and
the note type was never asked for again."
  (let ((emacs-anki-ir--meta-model-ensured nil)
        (calls 0) (fail t))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _)
                 (cl-incf calls)
                 (when fail (error "bridge down"))
                 t)))
      (should-error (emacs-anki-ir--ensure-meta-model))
      (should-not emacs-anki-ir--meta-model-ensured)
      (setq fail nil)
      (should (emacs-anki-ir--ensure-meta-model))
      (should emacs-anki-ir--meta-model-ensured)
      (should (= calls 2))
      (emacs-anki-ir--ensure-meta-model)
      (should (= calls 2)))))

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
          ;; The tag that tells an extract from a QA heading, which is also
          ;; Basic and tagged `ir'.
          (should (equal (org-entry-get nil "ANKI_TAGS") "ir ir-extract"))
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

;; The commands below act on the PDF a session opens beside its org notes.
;; pdf-tools is not installed where this runs, so its selection and
;; annotation functions are stood in for and the buffer is given the major
;; mode symbol the backend registry resolves, as in the extract test above.
;; What this cannot show is that pdf-tools' own calls behave as the stand-ins.
(defmacro emacs-anki-ir-test--in-pdf-window (&rest body)
  "Run BODY in a PDF buffer during a session whose notes are an org buffer.
Binds `notes' (the org buffer), `rpc-calls', `annotated' (the region a
highlight was made over) and `struck' (the same for an ignore)."
  `(let ((notes (generate-new-buffer " *notes*"))
         (rpc-calls nil) (annotated nil) (struck nil))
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
                     ((symbol-function 'emacs-anki-ir--ensure-meta-model) (lambda () t))
                     ((symbol-function 'pdf-view-active-region-text)
                      (lambda () '("text selected in the pdf")))
                     ((symbol-function 'pdf-view-active-region) (lambda (&rest _) 'region))
                     ((symbol-function 'pdf-view-current-page) (lambda () 3))
                     ((symbol-function 'pdf-annot-add-highlight-markup-annotation)
                      (lambda (region) (setq annotated region)))
                     ((symbol-function 'pdf-annot-add-strikeout-markup-annotation)
                      (lambda (region) (setq struck region))))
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
                 ,@body))))
       (kill-buffer notes))))

(ert-deftest emacs-anki-ir-test-extract-scheduled-from-a-pdf-window ()
  "A scheduled extract reads the PDF's selection and lands in the notes buffer."
  (emacs-anki-ir-test--in-pdf-window
   (cl-letf (((symbol-function 'emacs-anki-ir--read-priority) (lambda () 40))
             ((symbol-function 'read-number) (lambda (&rest _) 2)))
     (emacs-anki-ir-extract-scheduled))
   (with-current-buffer notes
     (should (string-match-p "BEGIN_QUOTE\ntext selected in the pdf\n#\\+END_QUOTE"
                             (buffer-string))))
   (let ((fields (alist-get 'fields (cdr (assoc "note_create" rpc-calls)))))
     (should (equal (alist-get 'Content fields) "text selected in the pdf"))
     (should (equal (alist-get 'ParentOrgID fields) "art-1"))
     (should (equal (alist-get 'IRPriority fields) "40"))
     (should (equal (alist-get 'IRInterval fields) "2")))
   (should (eq annotated 'region))))

(ert-deftest emacs-anki-ir-test-cloze-from-a-pdf-window ()
  "A cloze reads the PDF's selection and lands in the notes buffer."
  (emacs-anki-ir-test--in-pdf-window
   (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "selected")))
     (emacs-anki-ir-cloze))
   (with-current-buffer notes
     (should (string-match-p "text {{c1::selected}} in the pdf" (buffer-string)))
     (should (string-match-p "^\\*\\* Cloze: selected" (buffer-string))))))

(ert-deftest emacs-anki-ir-test-qa-from-a-pdf-window ()
  "A Q/A card takes its answer from the PDF's selection and lands in the notes."
  (emacs-anki-ir-test--in-pdf-window
   (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "What was selected?")))
     (emacs-anki-ir-qa))
   (with-current-buffer notes
     (should (string-match-p "\\*\\* Front\nWhat was selected\\?\n\\*\\* Back\ntext selected in the pdf\n"
                             (buffer-string))))))

(ert-deftest emacs-anki-ir-test-highlight-and-ignore-in-a-pdf-window ()
  "Highlight and ignore annotate the PDF's own selection, with no org overlays."
  (emacs-anki-ir-test--in-pdf-window
   (emacs-anki-ir-highlight)
   (should (eq annotated 'region))
   (emacs-anki-ir-ignore)
   (should (eq struck 'region))))

(ert-deftest emacs-anki-ir-test-no-region-is-refused-in-every-backend-but-pdf ()
  "Without a region, highlight and ignore refuse in EWW, EPUB and Org alike.

Only the PDF backend reads a selection of its own, so only there is a missing
Emacs region no refusal: the others took the empty bounds to `make-overlay'
and the user saw a wrong-type-argument."
  (dolist (mode '(eww-mode nov-mode org-mode))
    (dolist (command '(emacs-anki-ir-highlight emacs-anki-ir-ignore))
      (with-temp-buffer
        (insert "Some text with no region")
        (if (eq mode 'org-mode) (org-mode) (setq major-mode mode))
        (let ((emacs-anki-ir--session
               (make-emacs-anki-ir-session
                :current-backend 'emacs-anki-ir-backend-org
                :current-card (emacs-anki-ir-test--queue-card))))
          (should-not (use-region-p))
          (let ((err (should-error (funcall command) :type 'user-error)))
            (should (equal (cadr err) "No region selected"))))))))

(ert-deftest emacs-anki-ir-test-read-point-in-a-pdf-window ()
  "Setting the read-point in a PDF window records the page, not an org property."
  (emacs-anki-ir-test--in-pdf-window
   (emacs-anki-ir-read-point t)
   (let ((update (cdr (assoc "note_update" rpc-calls))))
     (should (equal (alist-get 'IRReadPoint (alist-get 'fields update)) "3|0.0")))))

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

(defconst emacs-anki-ir-test--with-region
  '(lambda (command)
     (with-temp-buffer
       (org-mode)
       (insert "* Art\n:PROPERTIES:\n:ID: art1\n:END:\nsome body text\n")
       (goto-char (point-min))
       (search-forward "some body")
       (let ((transient-mark-mode t))
         (set-mark (match-beginning 0))
         (activate-mark)
         (funcall command))))
  "Function form that calls its argument with part of an org heading selected.
A form, not a function: it is evaluated in the fresh Emacs.")

(defconst emacs-anki-ir-test--autoload-probes
  `((read "ir_due_cards" (emacs-anki-ir-read))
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
                  (emacs-anki-ir-import-url (concat "file://" file))))
    ;; Not autoloaded, but reached by anyone who loaded the module.
    (check-integrity "ir_all_cards" (emacs-anki-ir-check-integrity))
    (repair "note_create"
            (progn
              (with-temp-file (expand-file-name "a.org" emacs-anki-ir-directory)
                (insert "* T\n:PROPERTIES:\n:ID: x1\n:ANKI_NOTE_TYPE: Basic\n"
                        ":ANKI_TAGS: ir ir-extract\n:END:\n"))
              (emacs-anki-ir-repair)))
    (split "note_create"
           (with-temp-buffer
             (org-mode)
             (insert "* Art\n:PROPERTIES:\n:ID: art1\n:END:\n"
                     "** One\nbody one\n** Two\nbody two\n")
             (goto-char (point-min))
             (emacs-anki-ir-split)))
    (read-articles "ir_due_cards" (emacs-anki-ir-read-articles))
    (read-extracts "ir_due_cards" (emacs-anki-ir-read-extracts))
    (extract "note_create"
             (funcall ,emacs-anki-ir-test--with-region #'emacs-anki-ir-extract))
    (extract-scheduled
     "note_create"
     (funcall ,emacs-anki-ir-test--with-region #'emacs-anki-ir-extract-scheduled))
    (dashboard "ir_all_cards"
               (progn (require 'emacs-anki-ir-dashboard) (emacs-anki-ir-dashboard)))
    (dashboard--refresh-data
     "ir_all_cards"
     (progn (require 'emacs-anki-ir-dashboard)
            (with-temp-buffer (emacs-anki-ir-dashboard--refresh-data))))
    (dashboard--start-session
     "ir_due_cards"
     (progn (require 'emacs-anki-ir-dashboard)
            (emacs-anki-ir-dashboard--start-session))))
  "Each IR command that reaches the backend as (NAME API FORM).
NAME is the command without its `emacs-anki-ir-' prefix.  FORM runs in a fresh
Emacs that has required only `emacs-anki-ir'; API is the backend request the
command is expected to have made by the time it returns.")

(defconst emacs-anki-ir-test--backend-free-commands
  '(;; Grading and navigation act on `emacs-anki-ir--session', which only
    ;; `emacs-anki-ir-read' starts, and that loads the frontend.
    good again later-today done dismiss postpone priority-up priority-down
    next previous quit
    ;; Reading-buffer commands: they edit the org buffer or its overlays.  The
    ;; one request they can make, an IR Meta card's read point, needs a session.
    highlight ignore cloze qa read-point read-point-clear open-source
    locate-children info goto-parent menu help
    ;; Keys of the dashboard buffer, which `emacs-anki-ir-dashboard' opens
    ;; after loading the frontend; with no item at point they do nothing.
    dashboard--view-contents dashboard--view-outstanding
    dashboard--view-pending dashboard--view-dismissed dashboard--toggle-stats
    dashboard--next dashboard--prev dashboard--toggle-fold
    dashboard--toggle-fold-all dashboard--goto-org dashboard--action
    dashboard--priority-up dashboard--priority-down dashboard--mark-done
    dashboard--dismiss dashboard--reactivate dashboard--help)
  "The IR commands that never reach the backend in a process with no session.
Each leaves the frontend unloaded: loading it is the job of
`emacs-anki-ir--require-frontend', and a command that cannot reach the backend
has no use for it.")

(defun emacs-anki-ir-test--source-commands ()
  "Return the interactive IR commands the source defines, as probe names.
A name is the command without its `emacs-anki-ir-' prefix.  Only `defun' forms
are read: the modes define no request of their own."
  (let ((lisp-dir (file-name-directory (locate-library "emacs-anki-ir")))
        names)
    (dolist (file '("emacs-anki-ir.el" "emacs-anki-ir-dashboard.el"))
      (with-temp-buffer
        (insert-file-contents (expand-file-name file lisp-dir))
        (goto-char (point-min))
        (condition-case nil
            (while t
              (let ((form (read (current-buffer))))
                (when (and (memq (car-safe form) '(defun cl-defun))
                           (string-prefix-p "emacs-anki-ir-" (symbol-name (cadr form)))
                           (assq 'interactive
                                 (seq-filter #'consp (nthcdr 3 form))))
                  (push (intern (string-remove-prefix "emacs-anki-ir-"
                                                      (symbol-name (cadr form))))
                        names))))
          (end-of-file nil))))
    names))

(ert-deftest emacs-anki-ir-test-fetch-due-cards-needs-only-the-ir-module ()
  "`emacs-anki-ir--fetch-due-cards' is defined by the IR module itself."
  (let ((result (emacs-anki-ir-test--fresh-emacs
                 '(progn (require 'emacs-anki-ir)
                         (princ (fboundp 'emacs-anki-ir--fetch-due-cards))))))
    (should (equal result '(0 . "t")))))

(defconst emacs-anki-ir-test--harness-stubs
  '((emacs-anki-ir--read-priority (lambda () 50))
    (read-string (lambda (_prompt &optional initial &rest _) (or initial "Title")))
    (read-number (lambda (_prompt &optional default &rest _) default))
    (y-or-n-p (lambda (&rest _) t))
    (read-char-choice (lambda (&rest _) ?i))
    (find-file #'ignore)
    (message #'ignore))
  "The prompts and display a command meets in a fresh batch Emacs, and its answers.")

(defun emacs-anki-ir-test--stub-bindings ()
  "Return the `cl-letf' bindings that install the harness stubs."
  (mapcar (lambda (stub) `((symbol-function ',(car stub)) ,(cadr stub)))
          emacs-anki-ir-test--harness-stubs))

(ert-deftest emacs-anki-ir-test-commands-work-with-only-the-ir-module-loaded ()
  "Each IR command meets a process that required nothing but `emacs-anki-ir'.
The bridge entry points belong to `emacs-anki', which loading the IR module
alone does not load.  A command that reaches the backend must load it and then
make its request; one that cannot reach the backend must not signal
`void-function' and must leave the frontend unloaded.  The two lists together
are every interactive command the source defines, so a new one must be placed
in one of them."
  (let ((declared (append (mapcar #'car emacs-anki-ir-test--autoload-probes)
                          emacs-anki-ir-test--backend-free-commands)))
    (should (equal (sort (mapcar #'symbol-name declared) #'string<)
                   (sort (mapcar #'symbol-name (emacs-anki-ir-test--source-commands))
                         #'string<))))
  (dolist (probe emacs-anki-ir-test--autoload-probes)
    (pcase-let ((`(,name ,api ,form) probe))
      (let ((result
             (emacs-anki-ir-test--fresh-emacs
              `(progn
                 (require 'emacs-anki-ir)
                 (setq emacs-anki-backend 'anki-native)
                 ,emacs-anki-ir-test--stub-bridge
                 (let ((emacs-anki-ir-directory (make-temp-file "ir-dir" t)))
                   (cl-letf ,(emacs-anki-ir-test--stub-bindings)
                     ,form))
                 (princ ir-test-calls)))))
        (ert-info ((format "%s: %s" name (cdr result)))
          (should (equal 0 (car result)))
          (should (string-match-p (regexp-quote api) (cdr result)))))))
  (let ((result
         (emacs-anki-ir-test--fresh-emacs
          `(progn
             (require 'emacs-anki-ir)
             (require 'emacs-anki-ir-dashboard)
             (let (void)
               (cl-letf ,(emacs-anki-ir-test--stub-bindings)
                 (dolist (name ',emacs-anki-ir-test--backend-free-commands)
                   (with-temp-buffer
                     (org-mode)
                     (condition-case err
                         (call-interactively
                          (intern (concat "emacs-anki-ir-" (symbol-name name))))
                       (void-function (push (cons name (cdr err)) void))
                       (error nil)))))
               (prin1 (list void (featurep 'emacs-anki))))))))
    (ert-info ((cdr result))
      (should (equal 0 (car result)))
      (should (equal "(nil nil)" (cdr result))))))

(defmacro emacs-anki-ir-test--without-api (api &rest body)
  "Run BODY with the pure Elisp backend chosen and not serving API."
  (declare (indent 1))
  `(progn
     (require 'emacs-anki-elisp)
     (let ((emacs-anki-backend 'emacs-anki)
           (emacs-anki-elisp--implemented
            (cl-remove-if (lambda (entry) (equal (car entry) ,api))
                          emacs-anki-elisp--implemented)))
       ,@body)))

(ert-deftest emacs-anki-ir-test-maintenance-commands-name-the-api-a-backend-lacks ()
  "Integrity check, repair and split refuse a backend that cannot serve them.
The refusal names the backend and the API before any work is done, as the
autoloaded commands do, instead of failing part way through."
  (dolist (probe '(("ir_all_cards" emacs-anki-ir-check-integrity)
                   ("note_create" emacs-anki-ir-repair)
                   ("note_create" emacs-anki-ir-split)))
    (emacs-anki-ir-test--without-api (car probe)
      (with-temp-buffer
        (org-mode)
        (let ((err (should-error (funcall (cadr probe)) :type 'user-error)))
          (should (string-match-p "[`‘]emacs-anki['’] backend" (cadr err)))
          (should (string-match-p (car probe) (cadr err))))))))

(ert-deftest emacs-anki-ir-test-extract-names-the-api-a-backend-lacks ()
  "Extracting refuses a backend that cannot create notes, before it asks anything.
The refusal comes ahead of the region check and the prompts, so a reader is
not walked through them only to be told the extract cannot be made."
  (dolist (command '(emacs-anki-ir-extract emacs-anki-ir-extract-scheduled))
    (emacs-anki-ir-test--without-api "note_create"
      (with-temp-buffer
        (org-mode)
        (let ((err (should-error (funcall command) :type 'user-error)))
          (should (string-match-p "[`‘]emacs-anki['’] backend" (cadr err)))
          (should (string-match-p "note_create" (cadr err))))))))

(ert-deftest emacs-anki-ir-test-reactivate-asks-for-notes-info ()
  "Reactivating reads the card's status through `notes_info', so it asks for it."
  (emacs-anki-ir-test--without-api "notes_info"
    (with-temp-buffer
      (org-mode)
      (let ((err (should-error (emacs-anki-ir-reactivate) :type 'user-error)))
        (should (string-match-p "notes_info" (cadr err)))))))

(ert-deftest emacs-anki-ir-test-a-backend-failure-names-the-backend ()
  "A failed call is reported against the backend in use, not as a bridge fault.
On the pure Elisp backend there is no bridge to blame."
  (dolist (backend '(emacs-anki anki-native))
    (let ((emacs-anki-backend backend)
          (told nil))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (&rest _) (error "No such deck")))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (setq told (apply #'format format-string args)))))
        (should-not (emacs-anki-ir--rpc "note_update" nil))
        (should (string-match-p (format "`%s' backend" backend) told))
        (should (string-match-p "note_update" told))
        (should (string-match-p "No such deck" told))
        (should-not (string-match-p "Bridge" told))))))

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

(ert-deftest emacs-anki-ir-test-register-term-delegates ()
  "`emacs-anki-ir-register-term' is the real implementation
provided by `emacs-anki-ir-register.el', not the v1 stub.

The v1 stub returned nil and left no trace; the real impl
returns the note-id and inserts it into the register queue.
This test asserts both: the symbol is bound through the IR
family require chain, and the body has the new behavior.
Allium: register-term-success, register-term-newest-at-head."
  (emacs-anki-ir-register--reset)
  (unwind-protect
      (progn
        (should (fboundp 'emacs-anki-ir-register-term))
        (should (eq 99999 (emacs-anki-ir-register-term 99999)))
        (should (= 1 (emacs-anki-ir-register--length))))
    (emacs-anki-ir-register--reset)))

;;; Integrity check and repair

(defconst emacs-anki-ir-test--ir-file
  "#+TITLE: Article
* Article
:PROPERTIES:
:ID: art-1
:END:
** Tagged extract
:PROPERTIES:
:ID: ex-1
:ANKI_DECK: IR
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir ir-extract
:END:
#+BEGIN_QUOTE
quoted
#+END_QUOTE
** Legacy extract
:PROPERTIES:
:ID: ex-legacy
:ANKI_DECK: IR
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir
:END:
#+BEGIN_QUOTE
older quote
#+END_QUOTE
** QA: why
:PROPERTIES:
:ID: qa-1
:ANKI_DECK: IR
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir
:END:
** Front
why
** Back
because
** Cloze: key
:PROPERTIES:
:ID: cl-1
:ANKI_DECK: IR
:ANKI_NOTE_TYPE: Cloze
:ANKI_TAGS: ir
:END:
a {{c1::key}}
"
  "An IR article file holding every kind of heading the IR commands write.
The QA, cloze and legacy-extract headings have no meta card by design, except
the legacy extract, which is an extract written before extracts were tagged.")

(defmacro emacs-anki-ir-test--with-ir-dir (&rest body)
  "Run BODY with `emacs-anki-ir-directory' holding `--ir-file'."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "ir-dir" t))
          (emacs-anki-ir-directory dir)
          (emacs-anki-ir--meta-model-ensured t))
     (unwind-protect
         (progn
           (with-temp-file (expand-file-name "article.org" dir)
             (insert emacs-anki-ir-test--ir-file))
           ,@body)
       (dolist (buf (buffer-list))
         (when (and (buffer-file-name buf)
                    (string-prefix-p dir (buffer-file-name buf)))
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf)))
       (delete-directory dir t))))

(defun emacs-anki-ir-test--meta-row (org-id)
  "Return an `ir_all_cards' row for the IR Meta card of ORG-ID."
  `((cardId . 1) (noteId . 2) (modelName . "IR Meta")
    (fields . ((IRType . "extract") (OrgID . ,org-id) (IRStatus . "active")))
    (due . 3) (queue . 2) (type . 2) (tags . ("ir"))))

(ert-deftest emacs-anki-ir-test-repair-recreates-only-extracts ()
  "Repair recreates meta cards for extracts and nothing else.
A QA heading is Basic and tagged `ir' exactly as a legacy extract is, and
used to be turned into an extract.  The legacy extract, tagged only `ir' and
whose body is a quote block, is still repaired."
  (emacs-anki-ir-test--with-ir-dir
    (let (created)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (cond
                    ((equal api "browser_search") '((total . 0) (rows . nil)))
                    ((equal api "note_create")
                     (push (alist-get 'OrgID (alist-get 'fields args)) created)
                     '((noteId . 5) (cardIds . (77))))
                    (t t)))))
        (emacs-anki-ir-repair)
        (should (equal (sort (copy-sequence created) #'string<)
                       '("ex-1" "ex-legacy")))))))

(ert-deftest emacs-anki-ir-test-repair-schedules-created-card ()
  "A recreated meta card is given a due date, like every import path does.
Without one the card sits new and never comes up in a session."
  (emacs-anki-ir-test--with-ir-dir
    (let (due-calls)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (cond
                    ((equal api "browser_search") '((total . 0) (rows . nil)))
                    ((equal api "note_create") '((noteId . 5) (cardIds . (77))))
                    ((equal api "cards_set_due_date")
                     (push args due-calls) t)
                    (t t)))))
        (emacs-anki-ir-repair)
        (should (= (length due-calls) 2))
        (dolist (args due-calls)
          (should (equal (alist-get 'cardIds args) '(77)))
          (should (= (string-to-number (alist-get 'days args))
                     (ceiling emacs-anki-ir-extract-initial-interval))))))))

(ert-deftest emacs-anki-ir-test-repair-skips-extract-with-card ()
  "An extract that already has a meta card is left alone."
  (emacs-anki-ir-test--with-ir-dir
    (let (created)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (cond
                    ((equal api "browser_search")
                     (if (string-match-p "OrgID:ex-1" (alist-get 'query args))
                         `((total . 1) (rows . (,(emacs-anki-ir-test--search-row 1 2))))
                       '((total . 0) (rows . nil))))
                    ((equal api "note_create")
                     (push (alist-get 'OrgID (alist-get 'fields args)) created)
                     '((noteId . 5) (cardIds . (77))))
                    (t t)))))
        (emacs-anki-ir-repair)
        (should (equal created '("ex-legacy")))))))

(ert-deftest emacs-anki-ir-test-repair-backend-failure-creates-nothing ()
  "A backend failure aborts repair; it must not read as `no card' and
recreate a duplicate meta card for every extract."
  (emacs-anki-ir-test--with-ir-dir
    (let (created)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api _args &optional _timeout)
                   (if (equal api "browser_search")
                       (error "Bridge is down")
                     (when (equal api "note_create") (push t created))
                     t))))
        (should-error (emacs-anki-ir-repair))
        (should-not created)))))

(ert-deftest emacs-anki-ir-test-extract-heading-recognition ()
  "Extract recognition: tag, legacy shape, and what is not an extract."
  (cl-flet ((extract-p (props &optional body)
              (with-temp-buffer
                (org-mode)
                (insert "* H\n:PROPERTIES:\n")
                (dolist (p props) (insert (format ":%s: %s\n" (car p) (cdr p))))
                (insert ":END:\n" (or body ""))
                (goto-char (point-min))
                (emacs-anki-ir--extract-heading-p))))
    (should (extract-p '(("ANKI_NOTE_TYPE" . "Basic") ("ANKI_TAGS" . "ir ir-extract"))))
    (should (extract-p '(("ANKI_NOTE_TYPE" . "Basic") ("ANKI_TAGS" . "ir"))
                       "#+BEGIN_QUOTE\ntext\n#+END_QUOTE\n"))
    (should-not (extract-p '(("ANKI_NOTE_TYPE" . "Basic") ("ANKI_TAGS" . "ir"))
                           "** Front\nq\n** Back\na\n"))
    (should-not (extract-p '(("ANKI_NOTE_TYPE" . "Basic") ("ANKI_TAGS" . "ir"))))
    (should-not (extract-p '(("ANKI_NOTE_TYPE" . "Cloze") ("ANKI_TAGS" . "ir"))))
    (should-not (extract-p '(("ANKI_NOTE_TYPE" . "Cloze") ("ANKI_TAGS" . "ir ir-extract"))))
    (should-not (extract-p '(("ANKI_NOTE_TYPE" . "Basic") ("ANKI_TAGS" . "other"))))
    (should-not (extract-p nil))))

(ert-deftest emacs-anki-ir-test-extract-scheduled-tags-extract ()
  "A scheduled extract carries the same extract tag as a plain one."
  (with-temp-buffer
    (org-mode)
    (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:END:\nSome text to extract here.\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) '((noteId . 999) (cardIds . (888)))))
              ((symbol-function 'emacs-anki-ir--read-priority) (lambda () 40))
              ((symbol-function 'read-number) (lambda (&rest _) 2))
              ((symbol-function 'emacs-anki-ir--ensure-meta-model) (lambda () t)))
      (let ((emacs-anki-ir--session nil)
            (transient-mark-mode t))
        (search-forward "text to extract")
        (set-mark (match-beginning 0))
        (goto-char (match-end 0))
        (activate-mark)
        (emacs-anki-ir-extract-scheduled)
        (goto-char (point-min))
        (search-forward "ANKI_NOTE_TYPE")
        (org-back-to-heading t)
        (should (equal (org-entry-get nil "ANKI_TAGS") "ir ir-extract"))))))

(defun emacs-anki-ir-test--integrity-report (card-org-ids)
  "Run the integrity check with meta cards for CARD-ORG-IDS.
Return (MESSAGE . REPORT): the final message, and the text of the
*IR Integrity* buffer, or nil when no report buffer was written."
  (let (said)
    (when (get-buffer "*IR Integrity*") (kill-buffer "*IR Integrity*"))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (should (equal api "ir_all_cards"))
                 (mapcar #'emacs-anki-ir-test--meta-row card-org-ids)))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
      (emacs-anki-ir-check-integrity))
    (prog1 (cons said (when-let* ((buf (get-buffer "*IR Integrity*")))
                        (with-current-buffer buf (buffer-string))))
      (when (get-buffer "*IR Integrity*") (kill-buffer "*IR Integrity*")))))

(ert-deftest emacs-anki-ir-test-integrity-all-present ()
  "With a meta card for the article and for each extract the check is clean."
  (emacs-anki-ir-test--with-ir-dir
    (let ((result (emacs-anki-ir-test--integrity-report
                   '("art-1" "ex-1" "ex-legacy"))))
      (should (string-match-p "all OK (3 items verified)" (car result)))
      (should-not (cdr result)))))

(ert-deftest emacs-anki-ir-test-integrity-flags-only-missing-cards ()
  "Only the article and the extract without a card are flagged.
QA and cloze headings have no meta card by design, and the extract that does
have one must not be reported (the check used to flag every heading)."
  (emacs-anki-ir-test--with-ir-dir
    (let* ((result (emacs-anki-ir-test--integrity-report '("ex-1")))
           (report (cdr result)))
      (should (string-match-p "2 issue" (car result)))
      (should (string-match-p "art-1" report))
      (should (string-match-p "ex-legacy" report))
      (should-not (string-match-p "ex-1" report))
      (should-not (string-match-p "qa-1" report))
      (should-not (string-match-p "cl-1" report)))))

(ert-deftest emacs-anki-ir-test-integrity-in-place-article-keyword ()
  "In a file imported in place the article is the heading named by the
IR_ARTICLE_ID keyword, wherever it sits."
  (let* ((dir (make-temp-file "ir-dir" t))
         (emacs-anki-ir-directory dir))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "inplace.org" dir)
            (insert "#+IR_ARTICLE_ID: second\n* Notes\n:PROPERTIES:\n:ID: first\n:END:\n"
                    "* Paper\n:PROPERTIES:\n:ID: second\n:END:\n"))
          (let ((report (cdr (emacs-anki-ir-test--integrity-report nil))))
            (should (string-match-p "second" report))
            (should-not (string-match-p "first" report))))
      (dolist (buf (buffer-list))
        (when (and (buffer-file-name buf)
                   (string-prefix-p dir (buffer-file-name buf)))
          (with-current-buffer buf (set-buffer-modified-p nil))
          (kill-buffer buf)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-ir-test-integrity-backend-failure-is-an-error ()
  "A backend failure is signalled, not reported as every card missing."
  (emacs-anki-ir-test--with-ir-dir
    (let (said)
      (when (get-buffer "*IR Integrity*") (kill-buffer "*IR Integrity*"))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (&rest _) (error "Bridge is down")))
                ((symbol-function 'message)
                 (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
        (let ((err (should-error (emacs-anki-ir-check-integrity))))
          (should (string-match-p "Bridge is down" (error-message-string err)))))
      (should-not said)
      (should-not (get-buffer "*IR Integrity*")))))

(provide 'emacs-anki-ir-test)
;;; emacs-anki-ir-test.el ends here
