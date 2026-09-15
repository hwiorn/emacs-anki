;;; emacs-anki-ir-lookup-test.el --- Tests for lookup while reading -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Two behaviours are under test, one per contract rule in
;; docs/requirements/2026-09-13-addon-absorption.allium:
;;
;; - finds-existing-notes: looking a term up while reading shows the notes the
;;   collection already holds for it, without leaving the reading buffer.
;; - reports-absence: a term no note holds is reported as absent.  The absence
;;   is the answer, so it must be said out loud rather than returned as an
;;   empty result the reader never sees.
;;
;; A third concern runs through both: the lookup must not swallow a refused
;; call.  A swallowed refusal looks exactly like an absent term, and those are
;; opposite answers.

;;; Code:

(require 'ert)
;; `emacs-anki' owns `emacs-anki--rpc' and pulls in the IR modules.
(require 'emacs-anki)
(require 'emacs-anki-ir)
;; The lookup loads a backend on demand; the tests below reach every backend
;; directly, so they load all four themselves.
(require 'emacs-anki-ir-backend-org)
(require 'emacs-anki-ir-backend-pdf)
(require 'emacs-anki-ir-backend-epub)
(require 'emacs-anki-ir-backend-eww)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)

;;; Helpers

(defmacro emacs-anki-ir-lookup-test--reading (mode text &rest body)
  "Run BODY in a buffer in MODE holding TEXT, shown in the selected window.

The window matters: `finds-existing-notes\=' is about the reader keeping their
place, and a buffer that is merely current cannot tell a window that was
stolen from one that was not."
  (declare (indent 2))
  `(let ((buffer (generate-new-buffer "*ir-lookup-test*"))
         (previous (window-buffer (selected-window))))
     (unwind-protect
         (progn
           (with-current-buffer buffer
             (funcall ,mode)
             (insert ,text))
           (set-window-buffer (selected-window) buffer)
           (select-window (selected-window))
           ,@body)
       (set-window-buffer (selected-window) previous)
       (when (get-buffer emacs-anki-ir--lookup-buffer)
         (kill-buffer emacs-anki-ir--lookup-buffer))
       (kill-buffer buffer))))

(defmacro emacs-anki-ir-lookup-test--answering (rows &rest body)
  "Run BODY with the collection answering every search with ROWS."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'emacs-anki--rpc)
              (lambda (api args &optional _timeout)
                (should (equal api "browser_search"))
                (should (alist-get 'query args))
                `((total . ,(length ,rows)) (rows . ,,rows)))))
     ,@body))

(defmacro emacs-anki-ir-lookup-test--capturing (var &rest body)
  "Run BODY with VAR holding every `message\=' it produced, in order."
  (declare (indent 1))
  `(let ((,var nil))
     (cl-letf (((symbol-function 'message)
                (lambda (format-string &rest args)
                  (setq ,var (append ,var (list (apply #'format format-string args))))
                  nil)))
       ,@body)))

(defun emacs-anki-ir-lookup-test--add-note (path did front)
  "Insert a note fronted FRONT and its card into PATH\='s deck DID.

A local copy rather than a shared one: the collection helper in
`emacs-anki-elisp-test\=' cannot be required from here without defining that
file\='s ERT tests a second time, which ERT refuses."
  (let* ((db (sqlite-open path))
         (id (1+ (max 9000 (or (caar (sqlite-select db "select max(id) from notes"))
                               0)))))
    (sqlite-execute
     db "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) \
values (?,?,7,0,-1,'',?,?,0,0,'')"
     (list id (format "g%d" id) (concat front "\x1f" "back") front))
    (sqlite-execute
     db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,0,0,-1,0,0,0,0,2500,0,0,0,0,0,0,'')"
     (list id id did))
    (sqlite-close db)))

(defmacro emacs-anki-ir-lookup-test--collection (path &rest body)
  "Run BODY with the pure Emacs backend serving the collection at PATH."
  (declare (indent 1))
  `(let ((emacs-anki-backend 'emacs-anki)
         (emacs-anki-elisp--db nil)
         (emacs-anki-collection-path ,path))
     (unwind-protect (progn ,@body)
       (emacs-anki-elisp-close))))


;;; finds-existing-notes

(ert-deftest emacs-anki-ir-lookup-test-finds-existing-notes ()
  "A term the collection holds comes back as the notes that hold it."
  (emacs-anki-ir-lookup-test--reading
      #'org-mode "The mitochondria makes the cell go."
    (goto-char 6)
    (emacs-anki-ir-lookup-test--answering
        '(((cardId . 1) (noteId . 11) (deck . "Bio")
           (front . "What is a mitochondria?"))
          ((cardId . 2) (noteId . 12) (deck . "Bio::Cell")
           (front . "mitochondria count per cell")))
      (should (= (length (emacs-anki-ir-lookup)) 2)))
    (let ((shown (get-buffer emacs-anki-ir--lookup-buffer)))
      (should shown)
      (with-current-buffer shown
        (should (string-search "What is a mitochondria?" (buffer-string)))
        (should (string-search "mitochondria count per cell" (buffer-string)))
        (should (string-search "Bio::Cell" (buffer-string)))))))

(ert-deftest emacs-anki-ir-lookup-test-finds-notes-without-leaving-the-buffer ()
  "The reader keeps buffer, window and point across a lookup."
  (emacs-anki-ir-lookup-test--reading
      #'org-mode "The mitochondria makes the cell go."
    (goto-char 6)
    (let ((before (point)))
      (emacs-anki-ir-lookup-test--answering
          '(((cardId . 1) (noteId . 11) (deck . "Bio")
             (front . "What is a mitochondria?")))
        (emacs-anki-ir-lookup))
      (should (eq (current-buffer) buffer))
      (should (eq (window-buffer (selected-window)) buffer))
      (should (= (point) before)))
    ;; The answer is displayed somewhere, just not where the reader was.
    (should (get-buffer-window emacs-anki-ir--lookup-buffer))))

(ert-deftest emacs-anki-ir-lookup-test-finds-notes-on-the-pure-emacs-backend ()
  "A real collection served from Lisp answers the query the lookup builds."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-ir-lookup-test--add-note path 2 "mitochondria and the cell")
          (emacs-anki-ir-lookup-test--add-note path 2 "ribosome")
          (emacs-anki-ir-lookup-test--collection path
            (emacs-anki-ir-lookup-test--reading
                #'org-mode "The mitochondria makes the cell go."
              (goto-char 6)
              (let ((rows (emacs-anki-ir-lookup)))
                (should (= (length rows) 1))
                (should (equal (alist-get 'front (car rows))
                               "mitochondria and the cell"))))))
      (delete-file path))))

;;; reports-absence

(ert-deftest emacs-anki-ir-lookup-test-counts-notes-not-cards ()
  "The report counts notes, because `browser_search' answers cards.

A note with a forward and a reverse card is one note holding the term; the
report said two."
  (let ((case-fold-search nil)
        (emacs-anki-ir-lookup-limit 20))
    (should (string-search
             "1 note holds"
             (emacs-anki-ir--lookup-report
              "mitochondria"
              '(((cardId . 1) (noteId . 10)) ((cardId . 2) (noteId . 10))))))
    (should (string-search
             "2 notes hold"
             (emacs-anki-ir--lookup-report
              "mitochondria"
              '(((cardId . 1) (noteId . 10)) ((cardId . 2) (noteId . 11))))))))

(ert-deftest emacs-anki-ir-lookup-test-says-when-the-list-was-cut-short ()
  "A page as long as the limit may not be all of it, and the report says so.

With three hundred matches and a limit of twenty it used to say twenty."
  (let ((case-fold-search nil)
        (emacs-anki-ir-lookup-limit 2))
    (should (string-search
             "at least"
             (emacs-anki-ir--lookup-report
              "cell" '(((cardId . 1) (noteId . 10)) ((cardId . 2) (noteId . 11))))))
    (should-not (string-search
                 "at least"
                 (emacs-anki-ir--lookup-report
                  "cell" '(((cardId . 1) (noteId . 10))))))))

(ert-deftest emacs-anki-ir-lookup-test-reports-absence ()
  "A term no note holds is said to be absent, and the saying is the answer."
  (emacs-anki-ir-lookup-test--reading
      #'org-mode "The chloroplast is elsewhere."
    (goto-char 6)
    (emacs-anki-ir-lookup-test--capturing said
      (emacs-anki-ir-lookup-test--answering nil
        (should-not (emacs-anki-ir-lookup)))
      (should (= (length said) 1))
      (should (string-search "chloroplast" (car said)))
      (should (string-search "Not in the collection" (car said)))
      ;; Nothing is popped up for an empty answer: the sentence is the answer.
      (should-not (get-buffer emacs-anki-ir--lookup-buffer)))))

(ert-deftest emacs-anki-ir-lookup-test-reports-absence-on-the-pure-emacs-backend ()
  "A real collection that holds no such note reports the absence."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-ir-lookup-test--add-note path 2 "ribosome")
          (emacs-anki-ir-lookup-test--collection path
            (emacs-anki-ir-lookup-test--reading
                #'org-mode "The chloroplast is elsewhere."
              (goto-char 6)
              (emacs-anki-ir-lookup-test--capturing said
                (should-not (emacs-anki-ir-lookup))
                (should (string-search "Not in the collection"
                                        (car said)))))))
      (delete-file path))))

(ert-deftest emacs-anki-ir-lookup-test-absence-is-not-a-refusal ()
  "A refused call is raised, not reported as a term the collection lacks.

The IR wrapper `emacs-anki-ir--rpc\=' returns nil on error, which here would
be indistinguishable from an absent term.  The lookup must not use it."
  (emacs-anki-ir-lookup-test--reading
      #'org-mode "The mitochondria makes the cell go."
    (goto-char 6)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _)
                 (signal 'emacs-anki-unsupported
                         (list "browser_search" "no collection")))))
      (should-error (emacs-anki-ir-lookup) :type 'emacs-anki-unsupported))
    (should-not (get-buffer emacs-anki-ir--lookup-buffer))))

;;; The term, and the four backends that supply it

(ert-deftest emacs-anki-ir-lookup-test-every-backend-reads-the-term-at-point ()
  "Each of the four IR backends answers with the word at point."
  (dolist (backend '(emacs-anki-ir-backend-org
                     emacs-anki-ir-backend-pdf
                     emacs-anki-ir-backend-epub
                     emacs-anki-ir-backend-eww))
    (with-temp-buffer
      (insert "The mitochondria makes the cell go.")
      (goto-char 6)
      (should (equal (emacs-anki-ir-backend-term-at-point backend)
                     "mitochondria")))))

(ert-deftest emacs-anki-ir-lookup-test-every-backend-shares-one-reader ()
  "No backend carries its own copy of the term reader.

Four copies would be four places for this to drift apart, so what every
backend resolves to has to be one and the same method."
  (let ((backends '(emacs-anki-ir-backend-org
                    emacs-anki-ir-backend-pdf
                    emacs-anki-ir-backend-epub
                    emacs-anki-ir-backend-eww)))
    ;; Each backend does specialize how a selection is read -- that part
    ;; genuinely differs between a PDF page and an Org buffer.
    (dolist (backend backends)
      (should (cl-find-method 'emacs-anki-ir-backend-get-region-text
                              nil (list `(eql ,backend)))))
    ;; None of them specializes how the term is read, so there is one copy.
    (dolist (backend backends)
      (should-not (cl-find-method 'emacs-anki-ir-backend-term-at-point
                                  nil (list `(eql ,backend)))))))

(ert-deftest emacs-anki-ir-lookup-test-region-beats-the-word-at-point ()
  "A selected phrase is the term, so a reader can look up more than one word."
  (emacs-anki-ir-lookup-test--reading
      #'org-mode "The inner mitochondrial membrane folds."
    (set-mark 5)
    (goto-char 33)
    (activate-mark)
    (should (equal (emacs-anki-ir-backend-term-at-point
                    'emacs-anki-ir-backend-org)
                   "inner mitochondrial membrane"))))

(ert-deftest emacs-anki-ir-lookup-test-term-is-quoted-as-one-term ()
  "A multi-word term stays one term instead of becoming several.

Unquoted, `inner mitochondrial membrane\=' would be three separate search
terms joined with AND, which matches notes holding all three words anywhere
rather than the phrase the reader selected."
  (should (equal (emacs-anki-ir--lookup-query "inner mitochondrial membrane")
                 "\"inner mitochondrial membrane\""))
  ;; A quote inside the term would close the quoting early and leave the
  ;; query asking a question nobody typed.
  (should (equal (emacs-anki-ir--lookup-query "say \"no\"") "\"say no\"")))

(ert-deftest emacs-anki-ir-lookup-test-refuses-a-buffer-with-no-backend ()
  "A buffer no IR backend serves is refused by name, not guessed at."
  (emacs-anki-ir-lookup-test--reading
      #'fundamental-mode "mitochondria"
    (goto-char (point-min))
    (should-error (emacs-anki-ir-lookup) :type 'user-error)))

(ert-deftest emacs-anki-ir-lookup-test-refuses-when-there-is-no-term ()
  "Point on nothing is refused rather than searched for the empty string."
  (emacs-anki-ir-lookup-test--reading
      #'org-mode "   "
    (goto-char 2)
    (should-error (emacs-anki-ir-lookup) :type 'user-error)))

(provide 'emacs-anki-ir-lookup-test)
;;; emacs-anki-ir-lookup-test.el ends here
