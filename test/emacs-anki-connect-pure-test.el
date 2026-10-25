;;; emacs-anki-connect-pure-test.el --- AnkiConnect shim on the pure Emacs backend -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium (ConnectShim)
;;
;; Every other connect test stubs `emacs-anki-backend-supports-p' and
;; `emacs-anki--rpc', so none of them could notice the shim asking the backend
;; for an API the backend does not serve -- which is how `addNote' failed and
;; `addNotes' answered `[null]' on the pure Emacs backend for a whole release:
;; both ask `notes_can_add' first, the action table listed only `note_create',
;; and the stubs answered for the rest.
;;
;; Nothing here is stubbed.  A request document goes through
;; `emacs-anki-connect--answer-body' -- the same function the listener calls
;; for each request -- into the real `emacs-anki-elisp-dispatch', against a
;; real schema-11 collection.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'seq)
(defconst emacs-anki-connect-pure-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-connect-pure-test--root)))
(require 'emacs-anki)
(require 'emacs-anki-connect)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)

(defconst emacs-anki-connect-pure-test--models
  (concat "{\"7\":{\"id\":7,\"name\":\"Basic\",\"did\":null,\"type\":0,"
          "\"latexsvg\":false,\"css\":\"\","
          "\"flds\":[{\"name\":\"Front\",\"ord\":0,\"sticky\":false},"
          "{\"name\":\"Back\",\"ord\":1,\"sticky\":false}],"
          "\"tmpls\":[{\"name\":\"Card 1\",\"ord\":0,\"qfmt\":\"{{Front}}\","
          "\"afmt\":\"{{FrontSide}}<hr id=answer>{{Back}}\"}]}}")
  "The fixture's Basic note type with the template a real one always has.")

(defmacro emacs-anki-connect-pure-test--with (&rest body)
  "Run BODY against a fresh schema-11 collection on the pure Emacs backend.
The Basic note type has a template, so a card can be shown, and the media
folder and record beside the collection go with it."
  (declare (indent 0))
  `(let* ((path (emacs-anki-elisp-fixture-make 11))
          (emacs-anki-backend 'emacs-anki)
          (emacs-anki-collection-path path)
          (emacs-anki-elisp--db nil)
          (emacs-anki-connect-api-key nil))
     (unwind-protect
         (progn
           (sqlite-execute (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                           "update col set models = ?"
                           (list emacs-anki-connect-pure-test--models))
           ,@body)
       (emacs-anki-elisp-close)
       (when (file-exists-p path) (delete-file path))
       (let ((media (concat (file-name-sans-extension path) ".media")))
         (when (file-directory-p media) (delete-directory media t)))
       (let ((record (concat (file-name-sans-extension path) ".media.db2")))
         (when (file-exists-p record) (delete-file record))))))

(defun emacs-anki-connect-pure-test--ask (action &optional params)
  "Return the reply to one AnkiConnect request for ACTION with PARAMS.
PARAMS is an alist, written as the JSON object a client would send."
  (emacs-anki-connect--answer-body
   (encode-coding-string
    (json-serialize `((action . ,action) (version . 6)
                      ,@(when params `((params . ,params)))))
    'utf-8)))

(defun emacs-anki-connect-pure-test--note (front &optional options)
  "Return the `note' object for a Basic note in Default with FRONT."
  `((deckName . "Default") (modelName . "Basic")
    (fields . ((Front . ,front) (Back . "back")))
    ,@(when options `((options . ,options)))))

(defun emacs-anki-connect-pure-test--result (reply)
  "Return REPLY's result, failing the test when the reply carries an error."
  (should (eq (alist-get 'error reply) :null))
  (alist-get 'result reply))

(ert-deftest emacs-anki-connect-pure-test-add-note-creates-the-note ()
  "`addNote' answers a note id and the note is really in the collection.
The field name's case is matched ignoring case, as AnkiConnect does."
  (emacs-anki-connect-pure-test--with
    (let* ((note `((deckName . "Default") (modelName . "Basic")
                   (fields . ((front . "hello") (Back . "world")))
                   (tags . ["t1"])))
           (id (emacs-anki-connect-pure-test--result
                (emacs-anki-connect-pure-test--ask
                 "addNote" `((note . ,note))))))
      (should (integerp id))
      (let ((info (aref (emacs-anki-connect-pure-test--result
                         (emacs-anki-connect-pure-test--ask
                          "notesInfo" `((notes . [,id]))))
                        0)))
        (should (equal (alist-get 'modelName info) "Basic"))
        (should (equal (alist-get 'value (alist-get 'Front (alist-get 'fields info)))
                       "hello"))
        (should (equal (alist-get 'tags info) ["t1"])))
      (should (equal (emacs-anki-connect-pure-test--result
                      (emacs-anki-connect-pure-test--ask
                       "findNotes" '((query . "hello"))))
                     (vector id))))))

(ert-deftest emacs-anki-connect-pure-test-add-note-refuses-a-duplicate ()
  "A duplicate is refused with AnkiConnect's wording unless the note allows it."
  (emacs-anki-connect-pure-test--with
    (emacs-anki-connect-pure-test--result
     (emacs-anki-connect-pure-test--ask
      "addNote" `((note . ,(emacs-anki-connect-pure-test--note "twice")))))
    (let ((reply (emacs-anki-connect-pure-test--ask
                  "addNote" `((note . ,(emacs-anki-connect-pure-test--note "twice"))))))
      (should (equal (alist-get 'error reply)
                     "cannot create note because it is a duplicate"))
      (should (eq (alist-get 'result reply) :null)))
    (should (integerp
             (emacs-anki-connect-pure-test--result
              (emacs-anki-connect-pure-test--ask
               "addNote"
               `((note . ,(emacs-anki-connect-pure-test--note
                           "twice" '((allowDuplicate . t)))))))))))

(ert-deftest emacs-anki-connect-pure-test-add-notes-answers-an-id-or-null-per-note ()
  "`addNotes' creates what it can, in order, and nulls only the refused ones.
The third note repeats the first, which is a duplicate by the time it is
checked because the first was written before it."
  (emacs-anki-connect-pure-test--with
    (let ((ids (emacs-anki-connect-pure-test--result
                (emacs-anki-connect-pure-test--ask
                 "addNotes"
                 `((notes . [,(emacs-anki-connect-pure-test--note "one")
                             ,(emacs-anki-connect-pure-test--note "two")
                             ,(emacs-anki-connect-pure-test--note "one")]))))))
      (should (= (length ids) 3))
      (should (integerp (aref ids 0)))
      (should (integerp (aref ids 1)))
      (should (eq (aref ids 2) :null))
      (should (= 2 (length (emacs-anki-connect-pure-test--result
                            (emacs-anki-connect-pure-test--ask
                             "findNotes" '((query . "")))))))
      ;; Not every reply is `[null]': the collection holds what was written.
      (should-not (equal ids [:null :null :null])))))

(ert-deftest emacs-anki-connect-pure-test-can-add-notes ()
  "`canAddNotes' and its error-detail form see the notes already added."
  (emacs-anki-connect-pure-test--with
    (emacs-anki-connect-pure-test--result
     (emacs-anki-connect-pure-test--ask
      "addNote" `((note . ,(emacs-anki-connect-pure-test--note "held")))))
    (let ((notes `[,(emacs-anki-connect-pure-test--note "held")
                   ,(emacs-anki-connect-pure-test--note "fresh")]))
      (should (equal (emacs-anki-connect-pure-test--result
                      (emacs-anki-connect-pure-test--ask
                       "canAddNotes" `((notes . ,notes))))
                     [:false t]))
      (should (equal (emacs-anki-connect-pure-test--result
                      (emacs-anki-connect-pure-test--ask
                       "canAddNotesWithErrorDetail" `((notes . ,notes))))
                     [((canAdd . :false)
                       (error . "cannot create note because it is a duplicate"))
                      ((canAdd . t) (error . :null))])))))

(ert-deftest emacs-anki-connect-pure-test-model-names-and-fields ()
  "`modelNames' and `modelFieldNames' answer from the collection's note types."
  (emacs-anki-connect-pure-test--with
    (should (equal (emacs-anki-connect-pure-test--result
                    (emacs-anki-connect-pure-test--ask "modelNames"))
                   ["Basic"]))
    (should (equal (emacs-anki-connect-pure-test--result
                    (emacs-anki-connect-pure-test--ask
                     "modelFieldNames" '((modelName . "Basic"))))
                   ["Front" "Back"]))
    (should (string-search
             "Nope"
             (alist-get 'error (emacs-anki-connect-pure-test--ask
                                "modelFieldNames" '((modelName . "Nope"))))))))

(ert-deftest emacs-anki-connect-pure-test-update-note-fields ()
  "`updateNoteFields' writes through `notes_info' and `note_update'."
  (emacs-anki-connect-pure-test--with
    (let ((id (emacs-anki-connect-pure-test--result
               (emacs-anki-connect-pure-test--ask
                "addNote" `((note . ,(emacs-anki-connect-pure-test--note "edit me")))))))
      (emacs-anki-connect-pure-test--result
       (emacs-anki-connect-pure-test--ask
        "updateNoteFields"
        `((note . ((id . ,id) (fields . ((Back . "rewritten") (Nope . "dropped"))))))))
      (should (equal (alist-get
                      'value
                      (alist-get 'Back
                                 (alist-get 'fields
                                            (aref (emacs-anki-connect-pure-test--result
                                                   (emacs-anki-connect-pure-test--ask
                                                    "notesInfo" `((notes . [,id]))))
                                                  0))))
                     "rewritten")))))

(defmacro emacs-anki-connect-pure-test--without (api &rest body)
  "Run BODY with the pure backend no longer serving API, and nothing stubbed."
  (declare (indent 1))
  `(let ((emacs-anki-elisp--implemented
          (cl-remove ,api emacs-anki-elisp--implemented :key #'car :test #'equal)))
     ,@body))

(ert-deftest emacs-anki-connect-pure-test-add-actions-refuse-when-any-api-is-missing ()
  "An action is refused, naming the missing API, when ANY API it calls is not
served -- not only the one it ends on.  `addNote' and `addNotes' end on
`note_create' and ask `notes_can_add' and `note_type_fields' first, so
listing only `note_create' let them through to fail halfway, and `addNotes'
turned that failure into `[null]'.  Nothing is written by a refused request."
  (dolist (missing '("notes_can_add" "note_type_fields" "note_create"))
    (emacs-anki-connect-pure-test--with
      (emacs-anki-connect-pure-test--without missing
        (dolist (request `(("addNote" . ((note . ,(emacs-anki-connect-pure-test--note "x"))))
                           ("addNotes" . ((notes . [,(emacs-anki-connect-pure-test--note "x")])))))
          (let ((reply (emacs-anki-connect-pure-test--ask (car request) (cdr request))))
            (should (eq (alist-get 'result reply) :null))
            (should (string-search "unsupported action" (alist-get 'error reply)))
            (should (string-search missing (alist-get 'error reply)))))
        (should (zerop (length (emacs-anki-connect-pure-test--result
                                (emacs-anki-connect-pure-test--ask
                                 "findNotes" '((query . "")))))))))))

(ert-deftest emacs-anki-connect-pure-test-pure-backend-serves-every-action-api ()
  "Every API any served action lists is served by the pure Emacs backend.
An action whose API is missing is refused up front, by name; this is the
inventory of what that refusal would still be hiding."
  (let ((emacs-anki-backend 'emacs-anki) (gaps nil))
    (dolist (entry emacs-anki-connect--actions)
      (dolist (api (nth 1 entry))
        (unless (emacs-anki-backend-supports-p api)
          (push (cons (car entry) api) gaps))))
    (should (equal gaps nil))))

(defvar emacs-anki-connect-pure-test--called nil
  "The backend APIs the action under test called, newest first.")

(defun emacs-anki-connect-pure-test--record (rpc api &rest args)
  "Advice for `emacs-anki--rpc': remember API, then answer as RPC does.
Passes through to the real backend; nothing is stubbed."
  (push api emacs-anki-connect-pure-test--called)
  (apply rpc api args))

(ert-deftest emacs-anki-connect-pure-test-table-lists-every-api-an-action-calls ()
  "What `emacs-anki-connect--actions' lists for an action is what it calls.
Each action is run for real against the collection while every
`emacs-anki--rpc' call is recorded; a call the table does not list is an API
the up-front check never looked at, which is the defect this file exists for."
  (emacs-anki-connect-pure-test--with
    (let* ((note-id (emacs-anki-connect-pure-test--result
                     (emacs-anki-connect-pure-test--ask
                      "addNote" `((note . ,(emacs-anki-connect-pure-test--note "traced"))))))
           (card-id (aref (emacs-anki-connect-pure-test--result
                           (emacs-anki-connect-pure-test--ask
                            "findCards" '((query . "traced"))))
                          0))
           (requests
            `(("version")
              ("deckNames")
              ("findNotes" (query . "traced"))
              ("findCards" (query . "traced"))
              ("addNote" (note . ,(emacs-anki-connect-pure-test--note "added")))
              ("addNotes" (notes . [,(emacs-anki-connect-pure-test--note "batched")]))
              ("updateNoteFields" (note . ((id . ,note-id) (fields . ((Back . "b"))))))
              ("modelNames")
              ("modelFieldNames" (modelName . "Basic"))
              ("notesInfo" (notes . [,note-id]))
              ("canAddNotes" (notes . [,(emacs-anki-connect-pure-test--note "q")]))
              ("canAddNotesWithErrorDetail"
               (notes . [,(emacs-anki-connect-pure-test--note "q")]))
              ("storeMediaFile" (filename . "a.txt") (data . "aGk="))
              ("cardsInfo" (cards . [,card-id])))))
      (advice-add 'emacs-anki--rpc :around #'emacs-anki-connect-pure-test--record)
      (unwind-protect
          (dolist (request requests)
            (let ((emacs-anki-connect-pure-test--called nil)
                  (entry (assoc (car request) emacs-anki-connect--actions)))
              (let ((reply (emacs-anki-connect-pure-test--ask
                            (car request) (cdr request))))
                (should (eq (alist-get 'error reply) :null)))
              (let ((unlisted (seq-difference
                               (delete-dups (copy-sequence
                                             emacs-anki-connect-pure-test--called))
                               (nth 1 entry))))
                (should (equal (list (car request) unlisted)
                               (list (car request) nil))))))
        (advice-remove 'emacs-anki--rpc #'emacs-anki-connect-pure-test--record)))))

(ert-deftest emacs-anki-connect-pure-test-store-media-file-writes-the-bytes ()
  "`storeMediaFile' decodes base64 into the media folder and answers the name
Anki would have used -- lowercased, so `Photo.PNG' answers `photo.png'."
  (emacs-anki-connect-pure-test--with
    (let* ((bytes (apply #'unibyte-string (number-sequence 0 255)))
           (name (emacs-anki-connect-pure-test--result
                  (emacs-anki-connect-pure-test--ask
                   "storeMediaFile"
                   `((filename . "Photo.PNG")
                     (data . ,(base64-encode-string bytes t)))))))
      (should (equal name "photo.png"))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally
         (expand-file-name
          name (concat (file-name-sans-extension emacs-anki-collection-path) ".media")))
        (should (equal (buffer-string) bytes))))))

(ert-deftest emacs-anki-connect-pure-test-cards-info-describes-a-card ()
  "`cardsInfo' answers each card's deck, note type and sides, and `{}' for a
card that is not there (nil, which serializes as `{}'), keeping the positions of
the ids asked for."
  (emacs-anki-connect-pure-test--with
    (let* ((note-id (emacs-anki-connect-pure-test--result
                     (emacs-anki-connect-pure-test--ask
                      "addNote" `((note . ,(emacs-anki-connect-pure-test--note "shown"))))))
           (card-id (aref (emacs-anki-connect-pure-test--result
                           (emacs-anki-connect-pure-test--ask
                            "findCards" '((query . "shown"))))
                          0))
           (info (emacs-anki-connect-pure-test--result
                  (emacs-anki-connect-pure-test--ask
                   "cardsInfo" `((cards . [,card-id 424242]))))))
      (should (= (length info) 2))
      (should (equal (alist-get 'cardId (aref info 0)) card-id))
      (should (equal (alist-get 'note (aref info 0)) note-id))
      (should (equal (alist-get 'deckName (aref info 0)) "Default"))
      (should (equal (alist-get 'modelName (aref info 0)) "Basic"))
      (should (string-search "shown" (alist-get 'question (aref info 0))))
      (should (string-search "back" (alist-get 'answer (aref info 0))))
      (should (null (aref info 1))))))

(ert-deftest emacs-anki-connect-pure-test-add-notes-does-not-swallow-an-unsupported-backend ()
  "A backend that stops serving an API mid-request is not a refused note.
Per-note failures are null, as in AnkiConnect; \"this backend cannot do that\"
is not a failure of the note, and answering null for it hides that every note
in the batch will fail the same way."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &rest _) (signal 'emacs-anki-unsupported (list api "gone")))))
    (should-error (emacs-anki-connect--add-notes
                   `((notes . [,(emacs-anki-connect-pure-test--note "x")])))
                  :type 'emacs-anki-unsupported)))

(provide 'emacs-anki-connect-pure-test)
;;; emacs-anki-connect-pure-test.el ends here
