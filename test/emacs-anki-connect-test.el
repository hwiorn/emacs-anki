;;; emacs-anki-connect-test.el --- The AnkiConnect-shaped endpoint -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium (ConnectShim)
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Task 7)
;;
;; Every test here opens a real socket and speaks HTTP over it.  The contract
;; is about what a program on this machine receives when it connects, and a
;; handler called directly from Lisp cannot testify to that: it would pass
;; with no listener at all, which is the one outcome that matters most.
;;
;; Each test stops the listener from an `unwind-protect', and the client
;; process is deleted the same way.  A failing assertion must not leave a
;; port held for the rest of the session.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'seq)
(defconst emacs-anki-connect-test--project-root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name)))))
  "The repository root this test file lives under, however it was loaded.

Captured once at load time: `load-file-name' and `buffer-file-name' both
reflect whatever is loading or visiting this file right now, which is not
true from inside a test body run later.")
(let ((root emacs-anki-connect-test--project-root))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-connect)

;; Declared, not required, at the top level: `emacs-anki.el' is loaded (with
;; `require') only inside the end-to-end test below, and only when the
;; bundled Anki install it needs is actually present.  Without these, the
;; byte-compiler would not know `emacs-anki-python-command' and the rest are
;; another file's special variables, and would flag every `let' binding of
;; them here as an unused lexical variable instead.
(defvar emacs-anki-python-command)
(defvar emacs-anki-bridge-script)
(defvar emacs-anki-collection-path)
(declare-function emacs-anki-start "emacs-anki" ())
(declare-function emacs-anki-stop "emacs-anki" ())

;;; Talking to it

(defconst emacs-anki-connect-test--deadline 5.0
  "Seconds a test waits for a reply before giving up on the listener.")

(defun emacs-anki-connect-test--declared-length (head)
  "Return the Content-Length HEAD declares, or nil when it declares none.

Parsed here rather than borrowed from the shim: a test that reads a reply
with the same code that wrote it cannot notice the two disagreeing."
  (let ((folded (downcase head)))
    (when (string-match "^content-length:[ \t]*\\([0-9]+\\)" folded)
      (string-to-number (match-string 1 folded)))))

(defun emacs-anki-connect-test--post (port document &optional deadline)
  "POST DOCUMENT to the shim on PORT and return the reply object.

DOCUMENT is JSON text.  It is sent as UTF-8 bytes with the byte count in
Content-Length, as a real client sends it, so a shim that counted characters
would be caught by any request carrying a character outside ASCII.

DEADLINE, when given, is an absolute `float-time' to give up by, for a
caller whose backend can legitimately take longer than
`emacs-anki-connect-test--deadline' -- a real bridge subprocess starting
Python and importing `anki', rather than a fake `emacs-anki--rpc' answering
at once.  It defaults to `emacs-anki-connect-test--deadline' seconds from
now, as before."
  (let* ((reply "")
         (body (encode-coding-string document 'utf-8 t))
         (proc (make-network-process
                :name "emacs-anki-connect-test-client"
                :host "127.0.0.1" :service port :family 'ipv4
                :coding 'binary :noquery t
                :filter (lambda (_proc chunk) (setq reply (concat reply chunk)))))
         (deadline (or deadline (+ (float-time) emacs-anki-connect-test--deadline)))
         (split nil) (declared nil))
    (unwind-protect
        (progn
          (process-send-string
           proc (concat "POST / HTTP/1.1\r\n"
                        "Host: 127.0.0.1\r\n"
                        "Content-Type: application/json\r\n"
                        (format "Content-Length: %d\r\n" (length body))
                        "\r\n" body))
          (while (and (< (float-time) deadline)
                      (progn
                        (setq split (string-match "\r\n\r\n" reply))
                        (when split
                          (setq declared (emacs-anki-connect-test--declared-length
                                          (substring reply 0 split))))
                        (or (null split) (null declared)
                            (< (- (length reply) (+ split 4)) declared))))
            (accept-process-output proc 0.05))
          (unless (and split declared)
            (error "No complete reply from the shim within %s seconds"
                   emacs-anki-connect-test--deadline))
          (json-parse-string
           (decode-coding-string
            (substring reply (+ split 4) (+ split 4 declared)) 'utf-8)
           :object-type 'alist :array-type 'array
           :null-object :null :false-object nil))
      (delete-process proc))))

(defmacro emacs-anki-connect-test--with-shim (&rest body)
  "Run BODY with the shim listening, its port bound to `port'.

The host is deliberately left at whatever the option says, so a test can
assert what an unconfigured listener does with it."
  (declare (indent 0) (debug t))
  `(let ((emacs-anki-connect-port t))
     (unwind-protect
         (progn
           (emacs-anki-connect-start)
           (let ((port (cdr (emacs-anki-connect-address))))
             ,@body))
       (emacs-anki-connect-stop))))

;;; answers-known-actions

(ert-deftest emacs-anki-connect-test-answers-known-action ()
  "A known action is served from the active backend in AnkiConnect's shape."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args &rest _)
                 (push (cons api args) asked)
                 (if (equal api "deck_tree_flat")
                     '(((fullname . "Default"))
                       ((fullname . "JP::Core")))
                   (error "Unexpected API %s" api)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"deckNames\",\"version\":6}")))
          (should (equal (alist-get 'result reply) ["Default" "JP::Core"]))
          (should (eq (alist-get 'error reply) :null))
          (should (equal (mapcar #'car asked) '("deck_tree_flat"))))))))

(ert-deftest emacs-anki-connect-test-bare-reply-for-version-two ()
  "A request whose `version' is 2 gets the bare result, not the envelope.

Yomitan sends `version:2' and treats any `error' member in the reply --
even one holding `null' -- as a failure (see `ext/anki-connect.js's
`_invoke'), so a reply that still wraps the result the way `version:6'
does would look like a refusal to it."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (api &rest _)
               (if (equal api "deck_tree_flat")
                   '(((fullname . "Default")))
                 (error "Unexpected API %s" api)))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"deckNames\",\"version\":2}")))
        (should (equal reply ["Default"]))))))

(ert-deftest emacs-anki-connect-test-bare-reply-when-version-omitted ()
  "A request with no `version' member is treated as version four: bare."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) nil))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (error "version must not reach a backend"))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"version\"}")))
        (should (equal reply 6))))))

(ert-deftest emacs-anki-connect-test-error-still-enveloped-for-version-two ()
  "A refusal keeps the `{result, error}' shape even when `version' is 2.

`format_exception_reply' never consults the version in real AnkiConnect --
only a success reply's shape depends on it -- so this must still be an
object with a `result' of `null' and an `error' string, not a bare string."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"guiBrowse\",\"version\":2}")))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (string-search "guiBrowse" (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-non-integer-version-refused-before-running-the-action ()
  "A `version' that is not an integer is refused before any action runs.

MINOR-1: `emacs-anki-connect--envelope-p's `(> version 4)' comparison
signals `wrong-type-argument' for a non-number `version', but that check
only ran after `emacs-anki-connect--serve' had already run the action --
a write already took effect by the time the malformed request was
reported as invalid.  AnkiConnect's own request schema types `version'
as an integer and validates the whole request before its handler (which
performs the write) ever runs."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _)
                 (push api asked)
                 (pcase api
                   ("notes_can_add" (list '((canAdd . t) (error . nil))))
                   ("note_create" '((noteId . 1) (deckId . 1)))
                   (_ nil)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (concat "{\"action\":\"addNote\",\"version\":\"6\","
                                   "\"params\":{\"note\":"
                                   "{\"deckName\":\"Default\",\"modelName\":\"Basic\","
                                   "\"fields\":{\"Front\":\"x\",\"Back\":\"y\"}}}}"))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (string-search "version" (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-explicit-null-version-refused-before-running-the-action ()
  "A `version' present as JSON `null' is refused too, not treated as absent.

Follow-up to MINOR-1, found re-running the reviewer's own `probe.py'
after the fix above: `(alist-get \\='version request 4)' only falls back
to its default 4 when the key is entirely missing from the alist -- a
key present with value `nil' (what JSON `null' decodes to here) is
still `nil' once read, not 4, so `emacs-anki-connect--envelope-p's `(>
nil 4)' still signalled `wrong-type-argument' after the action had
already run for exactly this one value.  AnkiConnect's own request
schema also refuses `null' here: `{\"type\": \"integer\"}' does not
accept it either, the same as any other non-integer."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _)
                 (push api asked)
                 (pcase api
                   ("notes_can_add" (list '((canAdd . t) (error . nil))))
                   ("note_create" '((noteId . 1) (deckId . 1)))
                   (_ nil)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (concat "{\"action\":\"addNote\",\"version\":null,"
                                   "\"params\":{\"note\":"
                                   "{\"deckName\":\"Default\",\"modelName\":\"Basic\","
                                   "\"fields\":{\"Front\":\"x\",\"Back\":\"y\"}}}}"))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (string-search "version" (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-find-notes-folds-cards-onto-notes ()
  "`findNotes' carries the query to the backend and answers note ids once."
  (let (queries)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args &rest _)
                 (push (list api (alist-get 'query args)) queries)
                 '((total . 3)
                   (rows . (((cardId . 11) (noteId . 1483959289817))
                            ((cardId . 12) (noteId . 1483959289817))
                            ((cardId . 13) (noteId . 1483959291695))))))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (concat "{\"action\":\"findNotes\",\"version\":6,"
                                   "\"params\":{\"query\":\"猫\"}}"))))
          (should (equal (alist-get 'result reply)
                         [1483959289817 1483959291695]))
          (should (eq (alist-get 'error reply) :null))
          (should (equal queries '(("browser_search" "猫")))))))))

(ert-deftest emacs-anki-connect-test-add-note-reaches-the-backend ()
  "`addNote' hands the backend the note and answers its identifier."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_can_add") (list '((canAdd . t) (error . nil))))
                  ((equal api "note_create")
                   (setq args a)
                   '((noteId . 1496198395707) (deckId . 1)))
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNote")
                              (version . 6)
                              (params
                               . ((note . ((deckName . "Default")
                                           (modelName . "Basic")
                                           (fields . ((Front . "front content")
                                                      (Back . "back content")))
                                           (tags . ["yomichan"]))))))))))
          (should (equal (alist-get 'result reply) 1496198395707))
          (should (eq (alist-get 'error reply) :null))
          (should (equal (alist-get 'deck args) "Default"))
          (should (equal (alist-get 'noteType args) "Basic"))
          ;; String keys, because that is the shape every other caller of
          ;; `note_create' in this tree already sends.
          (should (equal (alist-get 'fields args)
                         '(("Front" . "front content")
                           ("Back" . "back content"))))
          (should (equal (alist-get 'tags args) ["yomichan"])))))))

(ert-deftest emacs-anki-connect-test-add-note-normalizes-field-name-case-before-creating ()
  "A field name `notes_can_add' matches case-insensitively also survives
`note_create', whose own field-name check is exact-case.

MINOR-4: `notes_can_add's own field loop (ported from AnkiConnect's
`createNote') matches a note's field names onto the note type
case-insensitively and silently drops one with no match, so a note
naming `front' for a note type whose real field is `Front' passes the
precheck -- but `note_create's own `available_fields' check is
exact-case, and would then refuse the very note the precheck just
allowed."
  (let (create-args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_can_add") (list '((canAdd . t) (error . nil))))
                  ((equal api "note_type_fields") ["Front" "Back"])
                  ((equal api "note_create")
                   (setq create-args a)
                   '((noteId . 42) (deckId . 1)))
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNote") (version . 6)
                              (params
                               . ((note . ((deckName . "Default")
                                           (modelName . "Basic")
                                           (fields . ((front . "x")
                                                      (Back . "y"))))))))))))
          (should (equal (alist-get 'result reply) 42))
          (should (equal (alist-get 'fields create-args)
                         '(("Front" . "x") ("Back" . "y")))))))))

(ert-deftest emacs-anki-connect-test-add-note-refuses-what-notes-can-add-refuses ()
  "`addNote' checks `notes_can_add' first and never reaches `note_create'
when it refuses, answering AnkiConnect's own error for the reason -- the
same way upstream's own `createNote' raises before `collection.addNote'
ever runs."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _)
                 (push api asked)
                 (if (equal api "notes_can_add")
                     ;; `emacs-anki--rpc's replies decode JSON `false' as
                     ;; plain nil (see `emacs-anki-connect--json-bool'),
                     ;; not `:false', which is only the wire encoding.
                     (list '((canAdd . nil)
                             (error . "deck was not found: Ghost")))
                   (error "note_create must not be reached: %s" api)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNote")
                              (version . 6)
                              (params
                               . ((note . ((deckName . "Ghost")
                                           (modelName . "Basic")
                                           (fields . ((Front . "x"))))))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (equal (alist-get 'error reply) "deck was not found: Ghost"))
          (should (equal asked '("notes_can_add"))))))))

;;; yomitan-actions

(ert-deftest emacs-anki-connect-test-model-names-answers-note-type-names ()
  "`modelNames' answers every note type name from `note_types_list'."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) '("Basic" "Cloze"))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"modelNames\",\"version\":6}")))
          (should (equal (alist-get 'result reply) ["Basic" "Cloze"]))
          (should (eq (alist-get 'error reply) :null))
          (should (equal asked '("note_types_list"))))))))

(ert-deftest emacs-anki-connect-test-model-field-names-answers-ordered-fields ()
  "`modelFieldNames' answers the field names of the named note type, in order."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _) (setq args a) '("Front" "Back"))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "modelFieldNames") (version . 6)
                              (params . ((modelName . "Basic"))))))))
          (should (equal (alist-get 'result reply) ["Front" "Back"]))
          (should (equal (alist-get 'modelName args) "Basic")))))))

(ert-deftest emacs-anki-connect-test-notes-info-answers-fields-tags-cards ()
  "`notesInfo' passes the note ids through and answers the backend's rows."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (setq args a)
                 (list `((noteId . 501) (modelName . "Basic")
                         (tags . ("animal"))
                         (fields . ((Front . ((value . "cat") (order . 0)))))
                         (cards . (9001)))))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "notesInfo") (version . 6)
                              (params . ((notes . [501]))))))))
          (should (equal (alist-get 'notes args) [501]))
          (let ((row (aref (alist-get 'result reply) 0)))
            (should (equal (alist-get 'noteId row) 501))
            (should (equal (alist-get 'modelName row) "Basic"))
            (should (equal (alist-get 'tags row) ["animal"]))
            (should (equal (alist-get 'cards row) [9001]))))))))

(ert-deftest emacs-anki-connect-test-notes-info-answers-empty-object-for-missing-note ()
  "A note id the backend cannot find answers `{}' at its own position.

`notes_info' now answers `{}' for a missing id rather than omitting the
slot (see `scripts/emacs_anki_bridge.py's `notes_info'), so this must keep
that placement -- a real row after it must not shift into its place."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (_api &rest _)
               (list nil
                     '((noteId . 501) (modelName . "Basic")
                       (tags . ("animal")) (fields . ())
                       (cards . (9001)))))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "notesInfo") (version . 6)
                            (params . ((notes . [999 501]))))))))
        (should (equal (aref (alist-get 'result reply) 0) '()))
        (should (equal (alist-get 'noteId (aref (alist-get 'result reply) 1)) 501))))))

(ert-deftest emacs-anki-connect-test-cards-info-answers-anki-connect-shape ()
  "`cardsInfo' answers per-card details built from `browser_card'.

The keys Yomitan's own normalizer reads (`ext/anki-connect.js's
`_normalizeCardInfoArray') are `cardId' and `note' -- both required to be
numbers, or the whole card is dropped as unrecognised -- plus the optional
`flags' and `queue'."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (push (alist-get 'cardId a) asked)
                 '((cardId . 101) (noteId . 202) (deck . "Default")
                   (front . "<div>front</div>") (back . "<div>back</div>")
                   (noteType . "Basic") (queue . 2) (flag . 1)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "cardsInfo") (version . 6)
                              (params . ((cards . [101]))))))))
          (should (equal (nreverse asked) '(101)))
          (let ((row (aref (alist-get 'result reply) 0)))
            (should (equal (alist-get 'cardId row) 101))
            (should (equal (alist-get 'note row) 202))
            (should (equal (alist-get 'deckName row) "Default"))
            (should (equal (alist-get 'modelName row) "Basic"))
            (should (equal (alist-get 'question row) "<div>front</div>"))
            (should (equal (alist-get 'answer row) "<div>back</div>"))
            (should (equal (alist-get 'queue row) 2))
            (should (equal (alist-get 'flags row) 1))))))))

(ert-deftest emacs-anki-connect-test-cards-info-answers-empty-object-for-missing-card ()
  "A card id `browser_card' cannot find answers `{}', not a dropped slot.

Matches AnkiConnect's own `cardsInfo', which appends `{}' only on a
`NotFoundError' so the reply's ids still line up positionally with the
request's.  The stubbed message is the bundled `anki' package's own
`NotFoundError' text for a missing card id (confirmed directly against
it), which is the only thing MINOR-2's fix recognises as \"not found\" --
see `emacs-anki-connect-test-cards-info-propagates-a-genuine-backend-
error' for what happens to anything else."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _)
               (user-error
                (concat "Your database appears to be in an inconsistent "
                        "state. Please use the Check Database action. "
                        "No such card: '999'")))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "cardsInfo") (version . 6)
                            (params . ((cards . [999]))))))))
        (should (equal (aref (alist-get 'result reply) 0) '()))))))

(ert-deftest emacs-anki-connect-test-cards-info-propagates-a-genuine-backend-error ()
  "An error that is not `browser_card's not-found refuses the whole request.

MINOR-2: the previous implementation caught every error per card and
turned each into `{}', which is what AnkiConnect's own `cardsInfo' does
only for a `NotFoundError' -- catching everything hid a genuine backend
problem (a crash, an unsupported query) behind what looks like a
successful, empty answer."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (error "the backend process is not running"))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "cardsInfo") (version . 6)
                            (params . ((cards . [999]))))))))
        (should (eq (alist-get 'result reply) :null))
        (should (string-search "not running" (alist-get 'error reply)))))))

(ert-deftest emacs-anki-connect-test-cards-info-rejects-a-non-array-cards-param ()
  "A `cards' param that is not an array is refused, not iterated char by char.

MINOR-2: `(append \"12\" nil)' in Emacs Lisp turns the two-character
string \"12\" into the character-code list `(49 50)', silently asking
`browser_card' about card ids 49 and 50 instead of refusing the
malformed request."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _) (push a asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"cardsInfo\",\"version\":6,\"params\":{\"cards\":\"12\"}}")))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-cards-info-rejects-a-json-object-for-cards ()
  "A `cards' param that is a JSON object is refused, not treated as a list.

MINOR-4, round 4 review: the previous check, `(and (listp cards) (not
(stringp cards)))', also accepted a JSON object -- an alist, once
decoded, which is `listp' and not `stringp' just like a real array is --
the identical bug class `multi's `actions' and `addNotes's `notes' were
already fixed for (MINOR-6, round 3 review).  `{\"a\":1}' used to survive
this check and reach `(append cards nil)', which returns the alist's own
cons cells unchanged, so `browser_card' was then asked about a cons cell
instead of a card id.  Now only `nil' or a real JSON array (`vectorp')
passes, matching `multi'/`addNotes's own checks exactly."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _) (push a asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"cardsInfo\",\"version\":6,\"params\":{\"cards\":{\"a\":1}}}")))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-cards-info-rejects-a-non-integer-element ()
  "An element of `cards' that is not an integer is refused before any RPC.

MINOR-4, round 4 review (reviewer's own edge.py probe): a nested array
(`[[1,2]]'), an object (`[{\"x\":1}]'), or `null' (`[null]') as an
element used to reach `browser_card' as a malformed `cardId' and fail
only with whatever error the bridge happened to raise for it -- this
module's own wording is used instead, mirroring `multi's per-element
`consp' check on its own `actions'."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _) (push a asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"cardsInfo\",\"version\":6,\"params\":{\"cards\":[101,null]}}")))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-multi-runs-each-action-and-shapes-its-reply ()
  "`multi' answers one reply per action, each shaped by its own `version'.

AnkiConnect's own `multi' maps its per-request handler over the list, so a
sub-action missing a `version' defaults to four -- the bare result -- the
same as a top-level request would; it is not the outer request's version
that decides."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (api &rest _)
               (if (equal api "deck_tree_flat")
                   '(((fullname . "Default")))
                 (error "Unexpected API %s" api)))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "multi") (version . 2)
                            (params
                             . ((actions
                                 . [((action . "deckNames"))
                                    ((action . "version") (version . 6))]))))))))
        ;; The outer request's own version (2) makes this reply bare too.
        (should (equal (aref reply 0) ["Default"]))
        (should (equal (alist-get 'result (aref reply 1)) 6))
        (should (eq (alist-get 'error (aref reply 1)) :null))))))

(ert-deftest emacs-anki-connect-test-multi-rejects-a-non-array-actions ()
  "A `multi' whose `actions' is not an array is refused, running nothing.

MINOR-3: `(append (alist-get 'actions params) nil)' on a string value
would iterate its character codes as if each were an action object,
the same class of bug `cardsInfo's `cards' param had."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (error "no RPC should run"))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"multi\",\"version\":6,\"params\":{\"actions\":\"oops\"}}")))
        (should (eq (alist-get 'result reply) :null))
        (should (stringp (alist-get 'error reply)))))))

(ert-deftest emacs-anki-connect-test-multi-rejects-past-its-action-limit ()
  "A `multi' naming more actions than the configured limit runs nothing.

MINOR-3: unbounded, a single request could name an arbitrary number of
actions -- Emacs is single-threaded, so running them all blocks
whatever else it is doing for as long as that takes."
  (let ((emacs-anki-connect-multi-max-actions 2))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (error "no RPC should run"))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "multi") (version . 6)
                              (params
                               . ((actions
                                   . [((action . "version"))
                                      ((action . "version"))
                                      ((action . "version"))]))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply))))))))

(ert-deftest emacs-anki-connect-test-multi-admits-exactly-its-action-limit ()
  "A `multi' naming exactly the limit's worth of actions still runs."
  (let ((emacs-anki-connect-multi-max-actions 2))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (error "no RPC should run"))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "multi") (version . 6)
                              (params
                               . ((actions
                                   . [((action . "version"))
                                      ((action . "version"))]))))))))
          (should (equal (alist-get 'result reply) [6 6]))
          (should (eq (alist-get 'error reply) :null)))))))

(ert-deftest emacs-anki-connect-test-cards-info-rejects-past-its-id-limit ()
  "`cardsInfo' naming more card ids than the configured limit runs nothing.

MAJOR-1, round 4 review: unbounded, a single `cardsInfo' call is one
`browser_card' RPC -- rendering both sides' HTML and resolving audio
tags -- per id named, with nothing else to bound how many that is; the
reviewer's own queue.py measured a single request naming 30,000 ids (via
`multi', see `emacs-anki-connect-test-multi-rejects-past-its-total-
element-budget' below) taking 65.9 seconds, blocking every other request
Emacs is single-threaded enough to be running for that long. Yomitan's
own real usage (the reviewer's sim.js) never names more than a handful
of ids in one call -- one note's own cards."
  (let ((emacs-anki-connect-cards-info-max-ids 3) (calls 0))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (setq calls (1+ calls)) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "cardsInfo") (version . 6)
                              (params . ((cards . [1 2 3 4]))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          ;; `emacs-anki--rpc' answering nil (rather than erroring) for any
          ;; call proves the refusal, since a genuine per-card error would
          ;; also leave `result' `:null' here -- the same false-positive
          ;; this test would otherwise have if it could not tell "refused
          ;; before running" from "ran and every call happened to fail".
          (should (= calls 0)))))))

(ert-deftest emacs-anki-connect-test-cards-info-admits-exactly-its-id-limit ()
  "`cardsInfo' naming exactly the limit's worth of ids still runs."
  (let ((emacs-anki-connect-cards-info-max-ids 2)
        asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (push (alist-get 'cardId a) asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "cardsInfo") (version . 6)
                              (params . ((cards . [1 2]))))))))
          (should (eq (alist-get 'error reply) :null))
          (should (equal (nreverse asked) '(1 2))))))))

(ert-deftest emacs-anki-connect-test-multi-rejects-past-its-total-element-budget ()
  "A `multi' whose actions together name more elements than the configured
total budget runs nothing, even though each action alone -- and the
number of actions itself -- is within its own separate limit.

MAJOR-1, round 4 review: `emacs-anki-connect-multi-max-actions' bounds
only how many actions one `multi' names, and (after this fix)
`emacs-anki-connect-cards-info-max-ids' bounds only one `cardsInfo'
call's own `cards' array -- neither alone stops `multi' naming many
actions each with an array just under its own per-call cap (reviewer's
own queue.py: `multi[1000 x cardsInfo(30 ids)]', 30,000 `browser_card'
calls total, 65.9 seconds serving that one request while a second,
concurrent request waited 74.8 seconds behind it). This is refused
before any of `actions' runs, the same as the action-count cap."
  (let ((emacs-anki-connect-multi-max-elements 5)
        (emacs-anki-connect-cards-info-max-ids 10))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (error "no RPC should run"))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "multi") (version . 6)
                              (params
                               . ((actions
                                   . [((action . "cardsInfo")
                                       (params . ((cards . [1 2 3]))))
                                      ((action . "cardsInfo")
                                       (params . ((cards . [4 5 6]))))]))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply))))))))

(ert-deftest emacs-anki-connect-test-multi-admits-exactly-its-total-element-budget ()
  "A `multi' whose actions together name exactly the budget's worth of
elements still runs every one of them."
  (let ((emacs-anki-connect-multi-max-elements 6)
        (emacs-anki-connect-cards-info-max-ids 10)
        asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (push (alist-get 'cardId a) asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "multi") (version . 6)
                              (params
                               . ((actions
                                   . [((action . "cardsInfo")
                                       (params . ((cards . [1 2 3]))))
                                      ((action . "cardsInfo")
                                       (params . ((cards . [4 5 6]))))]))))))))
          (should (eq (alist-get 'error reply) :null))
          (should (equal (sort (copy-sequence asked) #'<) '(1 2 3 4 5 6))))))))

(ert-deftest emacs-anki-connect-test-find-cards-does-not-fold-onto-notes ()
  "`findCards' answers card ids, not the notes they belong to."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (_api &optional _a &rest _)
               '((total . 3)
                 (rows . (((cardId . 11) (noteId . 900))
                          ((cardId . 12) (noteId . 900))
                          ((cardId . 13) (noteId . 901))))))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "findCards") (version . 6)
                            (params . ((query . "deck:current"))))))))
        (should (equal (alist-get 'result reply) [11 12 13]))))))

(defconst emacs-anki-connect-test--two-notes-params
  '((notes
     . [((deckName . "Default") (modelName . "Basic")
         (fields . ((Front . "a"))))
        ((deckName . "Default") (modelName . "Basic")
         (fields . ((Front . "b"))))]))
  "A `notes' params object with two notes, reused across the batch tests.")

(ert-deftest emacs-anki-connect-test-can-add-notes-answers-booleans ()
  "`canAddNotes' strips the shared reply down to one boolean per note."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             ;; `emacs-anki--rpc' decodes JSON `false' as plain nil (see
             ;; `emacs-anki--request''s `:false-object nil'), not the
             ;; symbol `:false' -- this fake must answer the same shape a
             ;; real reply would, since `:false' is truthy and would hide
             ;; a bug in the `nil'-to-`:false' conversion this test exists
             ;; to catch.
             (lambda (_api &optional _a &rest _)
               (list '((canAdd . t) (error . :null))
                     '((canAdd . nil)
                       (error . "cannot create note because it is a duplicate"))))))
    (emacs-anki-connect-test--with-shim
      (let* ((document (json-serialize
                        `((action . "canAddNotes") (version . 6)
                          (params . ,emacs-anki-connect-test--two-notes-params))))
             (reply (emacs-anki-connect-test--post port document)))
        ;; The test client itself decodes JSON `false' back to plain nil
        ;; (`emacs-anki-connect-test--post''s own `:false-object nil'), so
        ;; a correctly-serialized `false' on the wire reads back as nil
        ;; here -- what this test guards is that it is `false' on the wire
        ;; at all, not `[]', which `json-serialize' would write for a bare
        ;; nil instead. See `emacs-anki-connect--json-bool'.
        (should (equal (alist-get 'result reply) [t nil]))))))

(ert-deftest emacs-anki-connect-test-can-add-notes-with-empty-list-answers-empty-list ()
  "`canAddNotes' with no notes answers `[]', not an error.

AnkiConnect's own `canAddNotes' has no special case for an empty list --
`for note in notes: ...' just answers `[]'."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) nil)))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "canAddNotes") (version . 6)
                            (params . ((notes . []))))))))
        (should (equal (alist-get 'result reply) []))))))

(ert-deftest emacs-anki-connect-test-add-notes-with-empty-list-answers-empty-list ()
  "`addNotes' with no notes answers `[]' without any backend call.

Sequential per-note checking (see `emacs-anki-connect--add-notes') maps
over the empty notes list, so no RPC of any kind runs -- stronger than
the old batched implementation, which still asked `notes_can_add' once
with an empty list."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNotes") (version . 6)
                              (params . ((notes . []))))))))
          (should (equal (alist-get 'result reply) []))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-add-notes-rejects-a-non-array-notes-param ()
  "`addNotes' with a string `notes' is refused outright, not iterated as
character codes.

MINOR-6, round 3 review: unlike `cardsInfo's `cards' and `multi's
`actions', `addNotes's `notes' had no type check at all before
`(append (alist-get \\='notes params) nil)' -- the identical
string-iterates-as-character-codes bug class those two were already
guarded against."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p) (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc) (lambda (&rest _) (should nil))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"addNotes\",\"version\":6,\"params\":{\"notes\":\"ab\"}}")))
        (should (equal (alist-get 'error reply) "addNotes needs an array of notes"))))))

(ert-deftest emacs-anki-connect-test-can-add-notes-with-error-detail-passes-error-through ()
  "`canAddNotesWithErrorDetail' keeps the error string, unlike `canAddNotes'."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (_api &optional _a &rest _)
               (list '((canAdd . nil)
                       (error . "cannot create note because it is empty"))))))
    (emacs-anki-connect-test--with-shim
      (let* ((document (json-serialize
                        `((action . "canAddNotesWithErrorDetail") (version . 6)
                          (params . ,emacs-anki-connect-test--two-notes-params))))
             (reply (emacs-anki-connect-test--post port document))
             (row (aref (alist-get 'result reply) 0)))
        ;; Same decode-side nuance as `-can-add-notes-answers-booleans':
        ;; `false' on the wire reads back as nil through this test client.
        (should-not (alist-get 'canAdd row))
        (should (equal (alist-get 'error row)
                       "cannot create note because it is empty"))))))

(ert-deftest emacs-anki-connect-test-store-media-file-decodes-base64 ()
  "`storeMediaFile' sends base64 data to `media_write_file' and answers its name."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (setq args a) '((filename . "shot.png")))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "storeMediaFile") (version . 6)
                              (params . ((filename . "shot.png")
                                         (data . "aGVsbG8="))))))))
          (should (equal (alist-get 'result reply) "shot.png"))
          (should (equal (alist-get 'name args) "shot.png"))
          (should (equal (alist-get 'data args) "aGVsbG8="))
          (should (equal (alist-get 'encoding args) "base64")))))))

(ert-deftest emacs-anki-connect-test-default-request-limit-fits-a-screenshot ()
  "The default request-size limit is raised well past a base64 screenshot.

A screenshot Yomitan attaches through `storeMediaFile' arrives as base64,
which is a third again as large as the PNG bytes it encodes; the old 1 MiB
default refused an ordinary one with 413 before this endpoint ever saw the
action name.  32 MiB is generous headroom above what a screenshot or a
short audio clip needs, while still being a bound rather than none."
  (should (>= (default-value 'emacs-anki-connect-max-request-bytes)
              (* 32 1024 1024))))

(ert-deftest emacs-anki-connect-test-store-media-file-accepts-a-multi-megabyte-screenshot ()
  "A base64 payload past the old 1 MiB cap is no longer refused with 413."
  (let* ((raw (make-string (* 2 1024 1024) ?a))
         (encoded (base64-encode-string raw t))
         args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (setq args a) '((filename . "shot.png")))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            `((action . "storeMediaFile") (version . 6)
                              (params . ((filename . "shot.png")
                                         (data . ,encoded))))))))
          (should (equal (alist-get 'result reply) "shot.png"))
          (should (equal (alist-get 'data args) encoded)))))))

(ert-deftest emacs-anki-connect-test-store-media-file-refuses-path-traversal-unasked ()
  "A `../'-escaping filename is refused before the backend is ever asked."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "storeMediaFile") (version . 6)
                              (params . ((filename . "../evil.svg")
                                         (data . "eA=="))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-store-media-file-refuses-dot-unasked ()
  "A filename of exactly `.' is refused before the backend is ever asked.

MINOR-5: `.' carries no path separator, so the separator check alone lets
it through, and the backend's default `deleteExisting' would then act on
the media directory itself rather than a file inside it."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "storeMediaFile") (version . 6)
                              (params . ((filename . ".")
                                         (data . "eA=="))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-store-media-file-refuses-dot-dot-unasked ()
  "A filename of exactly `..' is refused before the backend is ever asked.

Same as the `.' case: no path separator, and it would name the media
directory's parent."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "storeMediaFile") (version . 6)
                              (params . ((filename . "..")
                                         (data . "eA=="))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (null asked)))))))

(defun emacs-anki-connect-test--note-front (rpc-args)
  "Return the `Front' field's value from RPC-ARGS' `notes' or `fields'.

Reads either a `notes_can_add'-shaped payload (one note under `notes',
a vector) or a `note_create'-shaped payload (`fields' directly on
RPC-ARGS itself), whichever RPC-ARGS is -- both stringify field keys the
same way."
  (let* ((notes (alist-get 'notes rpc-args))
         (note (if (and notes (> (length notes) 0)) (aref notes 0) rpc-args)))
    (cdr (assoc "Front" (alist-get 'fields note)))))

(ert-deftest emacs-anki-connect-test-add-notes-answers-id-or-null-per-note ()
  "`addNotes' answers one note id, or null for a failed one, per request order."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional a &rest _)
               (cond
                ((equal api "notes_can_add")
                 (list (if (equal (emacs-anki-connect-test--note-front a) "b")
                           '((canAdd . nil)
                             (error . "cannot create note because it is a duplicate"))
                         '((canAdd . t) (error . nil)))))
                ((equal api "note_create") '((noteId . 42)))
                (t (error "Unexpected API %s" api))))))
    (emacs-anki-connect-test--with-shim
      (let* ((document (json-serialize
                        `((action . "addNotes") (version . 6)
                          (params . ,emacs-anki-connect-test--two-notes-params))))
             (reply (emacs-anki-connect-test--post port document)))
        (should (equal (alist-get 'result reply) [42 :null]))))))

(ert-deftest emacs-anki-connect-test-add-notes-skips-what-notes-can-add-refuses ()
  "A note `notes_can_add' refuses never reaches `note_create';
it answers null for that slot without a backend write, matching
AnkiConnect's own `addNotes' catching every note's own `addNote' failure
and answering null for it."
  (let (created)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_can_add")
                   (list (if (equal (emacs-anki-connect-test--note-front a) "b")
                             '((canAdd . nil) (error . "deck was not found: Ghost"))
                           '((canAdd . t) (error . nil)))))
                  ((equal api "note_create")
                   (push (emacs-anki-connect-test--note-front a) created)
                   '((noteId . 42)))
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let* ((document (json-serialize
                          `((action . "addNotes") (version . 6)
                            (params . ,emacs-anki-connect-test--two-notes-params))))
               (reply (emacs-anki-connect-test--post port document)))
          (should (equal (alist-get 'result reply) [42 :null]))
          ;; Only the surviving note was ever sent to be created.
          (should (equal created '("a"))))))))

(ert-deftest emacs-anki-connect-test-add-notes-answers-null-for-a-non-object-element ()
  "A non-object element in `addNotes's `notes' array is null, not an error
for the whole request.

MINOR-4: a note that is not an object (a string, say) makes
`alist-get' signal `wrong-type-argument' while building its
`notes_can_add'/`note_create' payload, which the previous implementation
let escape all the way out of `emacs-anki-connect--add-notes' and turn
the entire batch into a refusal -- including every other, well-formed
note in it."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (api &rest _)
               (cond
                ((equal api "notes_can_add") (list '((canAdd . t) (error . nil))))
                ((equal api "note_create") '((noteId . 42)))
                (t (error "Unexpected API %s" api))))))
    (emacs-anki-connect-test--with-shim
      (let* ((document (concat "{\"action\":\"addNotes\",\"version\":6,"
                               "\"params\":{\"notes\":["
                               "{\"deckName\":\"Default\",\"modelName\":\"Basic\","
                               "\"fields\":{\"Front\":\"a\"}},"
                               "\"not an object\"]}}"))
             (reply (emacs-anki-connect-test--post port document)))
        (should (equal (alist-get 'result reply) [42 :null]))))))

(ert-deftest emacs-anki-connect-test-add-notes-checks-sequentially-against-earlier-notes-in-the-batch ()
  "A duplicate within the same `addNotes' batch is refused, not written twice.

MAJOR-2: the previous implementation checked every note in the batch
against `notes_can_add' before creating any of them, so two duplicates
of each other in the same batch both passed the check (neither was in
the collection yet) and both were written.  This fakes a backend that
tracks what `note_create' has actually created so far, the way a real
collection would, and checks that the second of two identical notes in
one batch is refused once the first has been created -- not merely
because both were pre-checked against an unwritten collection."
  (let (created)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_can_add")
                   (let ((front (emacs-anki-connect-test--note-front a)))
                     (list (if (member front created)
                               '((canAdd . nil)
                                 (error . "cannot create note because it is a duplicate"))
                             '((canAdd . t) (error . nil))))))
                  ((equal api "note_create")
                   (push (emacs-anki-connect-test--note-front a) created)
                   `((noteId . ,(length created))))
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let* ((params '((notes
                          . [((deckName . "Default") (modelName . "Basic")
                              (fields . ((Front . "a"))))
                             ((deckName . "Default") (modelName . "Basic")
                              (fields . ((Front . "a"))))])))
               (document (json-serialize `((action . "addNotes") (version . 6)
                                            (params . ,params))))
               (reply (emacs-anki-connect-test--post port document)))
          (should (equal (alist-get 'result reply) [1 :null])))))))

(defconst emacs-anki-connect-test--update-note-fields-info
  '((noteId . 501) (modelName . "Basic")
    (tags . nil)
    (fields . ((Front . ((value . "old front") (order . 0)))
               (Back . ((value . "old back") (order . 1)))))
    (cards . (9001)))
  "A `notesInfo' row for note 501, whose only fields are Front and Back.

Reused by the `updateNoteFields' tests below, which need to mock
`notes_info' since `emacs-anki-connect--update-note-fields' now asks it
for the note's real field names before sending anything to `note_update'.")

(ert-deftest emacs-anki-connect-test-update-note-fields-maps-id-and-drops-tags ()
  "`updateNoteFields' maps `id' to `noteId' and never sends `tags'."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_info")
                   (list emacs-anki-connect-test--update-note-fields-info))
                  ((equal api "note_update") (setq args a) t)
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let* ((note `((id . 501)
                       (fields . ((Front . "new front")))
                       (tags . ["should-not-be-sent"])))
               (document (json-serialize
                         `((action . "updateNoteFields") (version . 6)
                           (params . ((note . ,note))))))
               (reply (emacs-anki-connect-test--post port document)))
          (should (eq (alist-get 'result reply) :null))
          (should (equal (alist-get 'noteId args) 501))
          (should (equal (alist-get 'fields args) '(("Front" . "new front"))))
          (should-not (alist-get 'tags args)))))))

(ert-deftest emacs-anki-connect-test-update-note-fields-skips-unknown-field-names ()
  "A field name the note type does not have is dropped, not sent onward.

AnkiConnect's own `updateNoteFields' checks `if name in ankiNote:' and
skips a field absent from the note before writing anything, rather than
letting the whole call fail the way `note_update's own `note[key] = ...'
would for an unknown key -- see `_note_update' in
`scripts/emacs_anki_bridge.py', unchanged here on purpose."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_info")
                   (list emacs-anki-connect-test--update-note-fields-info))
                  ((equal api "note_update") (setq args a) t)
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let* ((note `((id . 501)
                       (fields . ((Front . "new front")
                                  (Ghost . "should be dropped")))))
               (document (json-serialize
                         `((action . "updateNoteFields") (version . 6)
                           (params . ((note . ,note))))))
               (reply (emacs-anki-connect-test--post port document)))
          (should (eq (alist-get 'result reply) :null))
          (should (equal (alist-get 'fields args) '(("Front" . "new front")))))))))

(ert-deftest emacs-anki-connect-test-update-note-fields-turns-null-into-empty-string ()
  "A `null' field value is sent as `\"\"', never the four-letter text
\"None\" `str()'-ing Python's `None' would answer -- see `_note_update'
in `scripts/emacs_anki_bridge.py', unchanged here on purpose."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional a &rest _)
                 (cond
                  ((equal api "notes_info")
                   (list emacs-anki-connect-test--update-note-fields-info))
                  ((equal api "note_update") (setq args a) t)
                  (t (error "Unexpected API %s" api))))))
      (emacs-anki-connect-test--with-shim
        (let* ((note `((id . 501) (fields . ((Front . nil)))))
               (document (json-serialize
                         `((action . "updateNoteFields") (version . 6)
                           (params . ((note . ,note))))
                         :null-object nil))
               (reply (emacs-anki-connect-test--post port document)))
          (should (eq (alist-get 'result reply) :null))
          (should (equal (alist-get 'fields args) '(("Front" . "")))))))))

(ert-deftest emacs-anki-connect-test-yomitan-actions-refused-without-backend-support ()
  "Every new action is refused, and never asked, when its RPC is unsupported."
  (dolist (case '(("modelNames" . "note_types_list")
                  ("modelFieldNames" . "note_type_fields")
                  ("notesInfo" . "notes_info")
                  ("canAddNotes" . "notes_can_add")
                  ("canAddNotesWithErrorDetail" . "notes_can_add")
                  ("storeMediaFile" . "media_write_file")
                  ("addNotes" . "note_create")
                  ("updateNoteFields" . "note_update")
                  ("findCards" . "browser_search")
                  ("cardsInfo" . "browser_card")))
    (let ((action (car case)) (api (cdr case)) asked)
      (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
                 (lambda (candidate &rest _) (not (equal candidate api))))
                ((symbol-function 'emacs-anki--rpc)
                 (lambda (candidate &rest _) (push candidate asked) nil)))
        (emacs-anki-connect-test--with-shim
          (let ((reply (emacs-anki-connect-test--post
                        port (json-serialize
                              `((action . ,action) (version . 6)
                                (params
                                 . ((note . ((deckName . "Default")
                                             (modelName . "Basic")
                                             (fields . ((Front . "x")))))
                                    (notes . [((deckName . "Default")
                                               (modelName . "Basic")
                                               (fields . ((Front . "x"))))])
                                    (modelName . "Basic")
                                    (query . "deck:current"))))))))
            (should (eq (alist-get 'result reply) :null))
            (should (string-search action (alist-get 'error reply)))
            (should (string-search api (alist-get 'error reply)))
            (should (null asked))))))))

(ert-deftest emacs-anki-connect-test-version-needs-no-backend ()
  "`version' is answered without asking any backend, because it is about us."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) nil))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (error "version must not reach a backend"))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"version\",\"version\":6}")))
        (should (equal (alist-get 'result reply) 6))
        (should (eq (alist-get 'error reply) :null))))))

;;; Round 3 mutation-testing survivors (MINOR-5)

(ert-deftest emacs-anki-connect-test-reset-idle-timer-closes-synchronously-past-the-cap ()
  "Once the absolute cap has already elapsed, `emacs-anki-connect--reset-
idle-timer' closes PROC synchronously, inside the call itself, rather than
merely scheduling a same-moment timer to do so later.

Round 3 review, mutation testing: replacing the `(if (<= remaining 0)
(emacs-anki-connect--close proc) ...)' branch with `(if nil ...)' survived
every existing test, because nothing had pinned that this closes PROC
*before this function returns* rather than via whatever the `else' branch
would schedule instead (a `run-at-time' for a non-positive delay is not
observably the same thing within a single call)."
  (emacs-anki-connect-test--with-shim
    (let ((client (make-network-process
                   :name "emacs-anki-connect-test-sync-cap-client"
                   :host "127.0.0.1" :service port :family 'ipv4
                   :coding 'binary :noquery t)))
      (unwind-protect
          (progn
            (process-send-string client "POST / HTTP/1.1\r\n")
            (let ((deadline (+ (float-time) 3.0)))
              (while (and (null emacs-anki-connect--connections)
                          (< (float-time) deadline))
                (accept-process-output nil 0.05)))
            (let ((srv (car emacs-anki-connect--connections)))
              (should srv)
              (process-put srv 'emacs-anki-connect-started (- (float-time) 100000))
              (emacs-anki-connect--reset-idle-timer srv)
              (should-not (process-live-p srv))))
        (when (process-live-p client) (delete-process client))))))

(ert-deftest emacs-anki-connect-test-idle-timer-delay-is-clamped-by-the-remaining-cap ()
  "The idle timer's own delay is bounded by how much of the absolute cap is
left, not by the (far longer) idle window alone.

Round 3 review, mutation testing: removing the `(min emacs-anki-connect-
idle-seconds remaining)' clamp -- scheduling `emacs-anki-connect-idle-
seconds' unconditionally instead -- survived every existing test, because
none of them left a connection quiet (no further bytes ever arriving)
with the cap's remaining time smaller than the idle window: a connection
that keeps sending recomputes `remaining' fresh on every byte regardless
of this clamp, so only a connection that goes quiet right after registers
the difference."
  (let ((emacs-anki-connect-idle-seconds 3.0)
        (emacs-anki-connect-max-header-seconds 0.4))
    (emacs-anki-connect-test--with-shim
      (let ((client (make-network-process
                     :name "emacs-anki-connect-test-clamp-client"
                     :host "127.0.0.1" :service port :family 'ipv4
                     :coding 'binary :noquery t))
            (started (float-time)))
        (unwind-protect
            (progn
              ;; One byte, then silence: the only timer left governing this
              ;; connection's eventual close is the one scheduled right
              ;; here, at accept -- nothing further ever resets it.
              (process-send-string client "P")
              ;; Wait for the connection to actually register first: an
              ;; immediately-empty `emacs-anki-connect--connections' below
              ;; would otherwise pass vacuously, having never observed a
              ;; live connection at all, rather than having watched one
              ;; close.
              (let ((deadline (+ (float-time) 2.0)))
                (while (and (null emacs-anki-connect--connections)
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (should emacs-anki-connect--connections)
              (let ((deadline (+ (float-time) 1.5)))
                (while (and emacs-anki-connect--connections
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (should-not emacs-anki-connect--connections)
              ;; Well under the 3.0s idle window, close to the 0.4s cap.
              (should (< (- (float-time) started) 1.2)))
          (when (process-live-p client) (delete-process client)))))))

(ert-deftest emacs-anki-connect-test-find-header-end-resumes-from-the-cached-position ()
  "`emacs-anki-connect--find-header-end' resumes searching from where an
earlier call left off, rather than rescanning the whole buffer every time.

Round 3 review, mutation testing: replacing the resume position
(`(- (or (process-get proc \\='emacs-anki-connect-search-from) (point-min))
3)') with a plain `(point-min)' answers the identical eventual result for
every existing test -- both find the same terminator, just after doing
different amounts of work -- so nothing there catches it. Pinned directly
here instead of by timing: a terminator placed *before* the cached resume
point is not found, because a genuinely resumed scan starts past it; a
mutant that always rescanned from the buffer's start would find it
anyway."
  (let ((buffer (generate-new-buffer " *emacs-anki-connect-test-header-buf*"))
        (proc (start-process "emacs-anki-connect-test-dummy" nil "true")))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (set-buffer-multibyte nil)
            (insert "\r\n\r\n" (make-string 40 ?x)))
          ;; As if an earlier call had already scanned all the way to the
          ;; end of the buffer and found nothing there yet (the terminator
          ;; had not arrived when that call ran).
          (process-put proc 'emacs-anki-connect-search-from
                       (with-current-buffer buffer (point-max)))
          (should-not (emacs-anki-connect--find-header-end proc buffer)))
      (when (process-live-p proc) (delete-process proc))
      (kill-buffer buffer))))

(ert-deftest emacs-anki-connect-test-normalize-note-fields-drops-unmatched-field-names ()
  "A field name with no case-insensitive match on the note type's real field
names is dropped entirely, not kept under its own original spelling.

Round 3 review, mutation testing: replacing `(when match (cons match (cdr
field)))' with `(cons (or match (car field)) (cdr field))' -- keeping an
unmatched field instead of dropping it -- survived every existing test,
because none of them asserted on the *absence* of an unmatched name from
the result, only on a matched one's presence. Mirrors AnkiConnect's own
`createNote' field loop, which does the identical silent drop."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &rest _)
               (should (equal api "note_type_fields"))
               ["Front" "Back"])))
    (let ((result (emacs-anki-connect--normalize-note-fields
                   "Basic" '(("Front" . "f") ("Nonexistent" . "n")))))
      (should (equal result '(("Front" . "f"))))
      (should-not (assoc "Nonexistent" result)))))

;;; answers-once-under-reentrant-input

(defconst emacs-anki-connect-test--add-note-document
  (concat "{\"action\":\"addNote\",\"version\":6,\"params\":{\"note\":"
          "{\"deckName\":\"Default\",\"modelName\":\"Basic\",\"fields\":"
          "{\"Front\":\"front\",\"Back\":\"back\"}}}}")
  "A minimal `addNote' request, reused by the reentrancy and slow-backend tests.")

(ert-deftest emacs-anki-connect-test-creates-one-note-when-input-arrives-mid-rpc ()
  "One note is created even when more bytes land on the socket mid-RPC.

`emacs-anki--rpc' pumps Emacs's process I/O while it waits on the backend --
a real round trip calls `accept-process-output' -- and if a stray byte or a
pipelined next request has already reached this connection by then, the
filter used to run again on the still-buffered first request before its
answer was sent, creating the note a second time for one call from the
caller.  The fake RPC below must actually give up control the way the real
one does, or this reentrancy never has a chance to happen."
  (let ((calls 0))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args &rest _)
                 (cond
                  ((equal api "notes_can_add") (list '((canAdd . t) (error . nil))))
                  ((equal api "note_type_fields") ["Front" "Back"])
                  (t
                   (when (equal api "note_create")
                     (setq calls (1+ calls))
                     (accept-process-output nil 0.2))
                   '((noteId . 1) (deckId . 1)))))))
      (emacs-anki-connect-test--with-shim
        (let* ((body (encode-coding-string
                     emacs-anki-connect-test--add-note-document 'utf-8 t))
               (reply "")
               (proc (make-network-process
                      :name "emacs-anki-connect-test-reentrant-client"
                      :host "127.0.0.1" :service port :family 'ipv4
                      :coding 'binary :noquery t
                      :filter (lambda (_proc chunk) (setq reply (concat reply chunk)))))
               (deadline (+ (float-time) emacs-anki-connect-test--deadline)))
          (unwind-protect
              (progn
                (process-send-string
                 proc (concat "POST / HTTP/1.1\r\n"
                              "Host: 127.0.0.1\r\n"
                              "Content-Type: application/json\r\n"
                              (format "Content-Length: %d\r\n" (length body))
                              "\r\n" body))
                ;; Timed to land while the fake RPC above is still inside its
                ;; own `accept-process-output', not before or after.
                ;; A whole second request, not a stray line ending: clearing
                ;; the buffer alone stops a line ending from completing the
                ;; first request again, but only the answering mark stops a
                ;; complete request from being answered in the middle.
                (run-at-time 0.05 nil
                             (lambda () (ignore-errors
                                         (process-send-string
                                          proc
                                          (concat "POST / HTTP/1.1\r\n"
                                                  "Host: 127.0.0.1\r\n"
                                                  (format "Content-Length: %d\r\n"
                                                          (length body))
                                                  "\r\n" body)))))
                (while (and (< (float-time) deadline)
                            (not (string-match "\r\n\r\n" reply)))
                  (accept-process-output proc 0.05))
                (should (= calls 1)))
            (delete-process proc)))))))

(ert-deftest emacs-anki-connect-test-two-connections-racing-addnote-create-only-one-note ()
  "Two real sockets racing an identical `addNote' create at most one note.

MAJOR-A, round 3 review: `emacs-anki--rpc' waits on the bridge by pumping
Emacs's process I/O (`accept-process-output'), and that pump runs every
process's filter, including a second connection's -- so a second,
identical `addNote' completing its own HTTP request while the first is
still inside its own `notes_can_add' wait used to be answered right then,
racing the first: both duplicate checks ran before either's `note_create'
had landed, both saw no duplicate yet, and both created a note. Fixed by
serializing every connection's action behind a single busy flag in
`emacs-anki-connect--enqueue-or-serve': a completed request that arrives
while another is still being answered is queued instead of dispatched, so
the second connection's `notes_can_add' now runs only after the first
connection's `note_create' has already happened, and answers a real
refusal.

The fake `notes_can_add' below decides `canAdd' from the collection state
at the moment it is *called* (mirroring a real backend evaluating the
check synchronously against whatever has been written so far) and only
then pumps I/O to simulate the wait for the bridge's reply -- which is
exactly the window the race used to open."
  (let ((created nil) (creates 0) (checks 0))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args &rest _)
                 (cond
                  ((equal api "notes_can_add")
                   (setq checks (1+ checks))
                   (let ((can (not created))
                         (deadline (+ (float-time) 0.2)))
                     (while (< (float-time) deadline)
                       (accept-process-output nil 0.02))
                     (list (if can '((canAdd . t) (error . nil))
                             '((canAdd . nil) (error . "cannot create note: duplicate"))))))
                  ((equal api "note_type_fields") ["Front" "Back"])
                  (t
                   (when (equal api "note_create")
                     (setq creates (1+ creates) created t))
                   '((noteId . 1) (deckId . 1)))))))
      (emacs-anki-connect-test--with-shim
        (let* ((body (encode-coding-string
                     emacs-anki-connect-test--add-note-document 'utf-8 t))
               (head (concat "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                            (format "Content-Length: %d\r\n" (length body))
                            "\r\n"))
               (reply-a "") (reply-b "")
               (proc-a (make-network-process
                        :name "emacs-anki-connect-test-race-client-a"
                        :host "127.0.0.1" :service port :family 'ipv4
                        :coding 'binary :noquery t
                        :filter (lambda (_p chunk) (setq reply-a (concat reply-a chunk)))))
               (proc-b (make-network-process
                        :name "emacs-anki-connect-test-race-client-b"
                        :host "127.0.0.1" :service port :family 'ipv4
                        :coding 'binary :noquery t
                        :filter (lambda (_p chunk) (setq reply-b (concat reply-b chunk)))))
               (deadline (+ (float-time) 5.0)))
          (unwind-protect
              (progn
                (process-send-string proc-a (concat head body))
                (process-send-string proc-b (concat head body))
                (while (and (< (float-time) deadline)
                            (or (not (string-match "\r\n\r\n" reply-a))
                                (not (string-match "\r\n\r\n" reply-b))))
                  (accept-process-output nil 0.05))
                (should (string-match "\r\n\r\n" reply-a))
                (should (string-match "\r\n\r\n" reply-b))
                (should (= checks 2))
                (should (= creates 1)))
            (when (process-live-p proc-a) (delete-process proc-a))
            (when (process-live-p proc-b) (delete-process proc-b))))))))

(ert-deftest emacs-anki-connect-test-multi-rejects-a-nested-multi-action ()
  "A `multi' whose own `actions' contains another `multi' is refused outright.

MAJOR-B, round 3 review: `emacs-anki-connect-multi-max-actions' bounds
only one `multi' request's own `actions' length, and each nested `multi'
inside it checks its own `actions' against the same cap independently --
so `multi' naming 1000 actions, each itself a `multi' naming 1000 actions,
ran a million actions total while neither check ever saw more than 1000.
Refused outright instead of threading a shared total-action budget through
recursive `emacs-anki-connect--answer' calls: Yomitan's own `_invokeMulti'
never nests one `multi' inside another, so no real caller is affected."
  (let ((rpc-calls 0))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (setq rpc-calls (1+ rpc-calls)) [])))
      (emacs-anki-connect-test--with-shim
        (let* ((doc (json-serialize
                    `((action . "multi") (version . 6)
                      (params
                       . ((actions
                           . [((action . "multi")
                               (params . ((actions . [((action . "deckNames"))]))))]))))))
               (reply (emacs-anki-connect-test--post port doc)))
          (should (stringp (alist-get 'error reply)))
          (should (string-search "nest" (downcase (alist-get 'error reply))))
          (should (= rpc-calls 0)))))))

(ert-deftest emacs-anki-connect-test-multi-rejects-an-object-for-actions ()
  "A JSON object for `actions' is refused in this function's own words.

MINOR-6, round 3 review: `actions' being an alist (what a JSON object
decodes to) is also `listp' and not `stringp', so the old check --
`(and (listp actions) (not (stringp actions)))' -- accepted it as if it
were an array.  Mapping `emacs-anki-connect--answer' over an alist's cons
cells then raised Lisp's own `wrong-type-argument' text rather than this
function's `user-error' wording.  A real JSON array always decodes to a
vector (`emacs-anki-connect--answer-body's `:array-type \\='array'), so
only a vector, or the key being absent, is accepted now."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p) (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc) (lambda (&rest _) (should nil))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"multi\",\"version\":6,\"params\":{\"actions\":{\"action\":\"version\"}}}")))
        (should (equal (alist-get 'error reply) "multi needs an array of actions"))))))

(ert-deftest emacs-anki-connect-test-multi-rejects-a-non-object-action-element ()
  "An `actions' element that is not itself an object is refused by name.

MINOR-6, round 3 review: a number, string, or other non-object element
used to reach `emacs-anki-connect--answer' directly, which called
`alist-get' on it and raised Lisp's own `wrong-type-argument' wording
rather than a message naming what was actually wrong with the request."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p) (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc) (lambda (&rest _) (should nil))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"multi\",\"version\":6,\"params\":{\"actions\":[1,\"x\"]}}")))
        (should (equal (alist-get 'error reply) "multi needs an array of action objects"))))))

(ert-deftest emacs-anki-connect-test-an-interrupted-answer-closes-its-connection ()
  "A non-local exit while answering -- `C-g' during the backend call -- closes
the connection rather than leaving it open, answering and timerless.

The client stays connected, as a browser waiting for its reply does.  Such a
connection was never closed: the idle timer had been cancelled when the
request completed, so it held a slot under the connection cap until the
listener stopped."
  (let ((emacs-anki-connect-idle-seconds 0.2))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (throw 'emacs-anki-connect-test-escape nil))))
      (emacs-anki-connect-test--with-shim
        (let* ((body "{\"action\":\"deckNames\",\"version\":6}")
               (client (make-network-process
                        :name "emacs-anki-connect-test-waiting-client"
                        :host "127.0.0.1" :service port :family 'ipv4
                        :coding 'binary :noquery t)))
          (unwind-protect
              (progn
                (process-send-string
                 client (concat "POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                                (format "Content-Length: %d\r\n" (length body))
                                "\r\n" body))
                (catch 'emacs-anki-connect-test-escape
                  (let ((deadline (+ (float-time) 2.0)))
                    (while (< (float-time) deadline)
                      (accept-process-output nil 0.05))))
                ;; Longer than the idle window: an open connection here is one
                ;; nothing will ever close.
                (let ((deadline (+ (float-time) 1.0)))
                  (while (and emacs-anki-connect--connections (< (float-time) deadline))
                    (accept-process-output nil 0.05)))
                (should-not emacs-anki-connect--connections))
            (when (process-live-p client) (delete-process client))))))))

(ert-deftest emacs-anki-connect-test-answers-a-backend-slower-than-the-idle-window ()
  "A backend slower than the idle window still gets its answer delivered.

The idle timer starts when the connection is accepted, before any request
has arrived; once a whole request is in and being answered, waiting on a
slow backend must not let that timer close the connection out from under
the reply."
  (let ((emacs-anki-connect-idle-seconds 0.2))
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args &rest _)
                 (cond
                  ((equal api "notes_can_add") (list '((canAdd . t) (error . nil))))
                  ((equal api "note_type_fields") ["Front" "Back"])
                  (t
                   (when (equal api "note_create")
                     ;; Longer than the idle window on purpose.
                     (accept-process-output nil 0.4))
                   '((noteId . 7) (deckId . 1)))))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port emacs-anki-connect-test--add-note-document)))
          (should (equal (alist-get 'result reply) 7))
          (should (eq (alist-get 'error reply) :null)))))))

;;; a-reply-that-cannot-be-encoded

(ert-deftest emacs-anki-connect-test-a-reply-json-serialize-cannot-encode-still-answers ()
  "A result `json-serialize' cannot encode still gets a valid JSON reply.

`emacs-anki-connect--respond' used to call `json-serialize' outside any
`condition-case': a value it cannot represent -- an IEEE infinity, used
here because it is a value ordinary Lisp arithmetic can produce without
any handler needing to construct one on purpose, standing in for
whatever a handler or a backend reply this file did not anticipate
might embed -- would signal past `--respond' entirely, dropping the
connection with nothing sent rather than answering with a reply the
caller could read.  The caller must see a network failure over one it
can tell was this endpoint's own fault.

`notesInfo' is the vehicle: its handler passes a row's member values
through as given (`(alist-get \\='noteId row)'), so the poison value
reaches the final payload without a type check inside the handler
itself catching it first, the way every other action's own list/vector
building would."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _)
               (list `((noteId . ,(/ 1.0 0.0)) (modelName . "Basic")
                       (tags . nil) (fields . nil) (cards . nil))))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port (json-serialize
                          '((action . "notesInfo") (version . 6)
                            (params . ((notes . [501]))))))))
        (should (eq (alist-get 'result reply) :null))
        (should (stringp (alist-get 'error reply)))))))

;;; refuses-unknown-actions

(ert-deftest emacs-anki-connect-test-refuses-unknown-action-by-name ()
  "An action the shim does not implement is refused, and named in the refusal."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (concat "{\"action\":\"guiBrowse\",\"version\":6,"
                                   "\"params\":{\"query\":\"deck:current\"}}"))))
          ;; Not an empty result reading as success.
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (string-search "guiBrowse" (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-refuses-what-the-backend-cannot-serve ()
  "An implemented action is refused by name when the backend cannot serve it."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (api &rest _) (not (equal api "note_create"))))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNote")
                              (version . 6)
                              (params
                               . ((note . ((deckName . "Default")
                                           (modelName . "Basic")
                                           (fields . ((Front . "front"))))))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (string-search "addNote" (alist-get 'error reply)))
          ;; The API it needed is named too, so the user can tell which
          ;; backend to switch to rather than guess.
          (should (string-search "note_create" (alist-get 'error reply)))
          (should (null asked)))))))

;;; binds-locally-by-default

(ert-deftest emacs-anki-connect-test-binds-loopback-by-default ()
  "Started with no address configured, the listener is on loopback only."
  (should (equal (default-value 'emacs-anki-connect-host) "127.0.0.1"))
  (let ((emacs-anki-connect-port t))
    (unwind-protect
        (progn
          (emacs-anki-connect-start)
          ;; Read back from the socket rather than from the option: the
          ;; option says what was asked for, and this says where the kernel
          ;; actually put it.  A listener on 0.0.0.0 fails here.
          (should (equal (car (emacs-anki-connect-address)) "127.0.0.1")))
      (emacs-anki-connect-stop))))

;;; A stale absolute cap closed mid-filter must not leak a buffer

(defun emacs-anki-connect-test--request-buffer-count ()
  "Return how many of the endpoint's own request accumulator buffers exist."
  (length (seq-filter
           (lambda (b) (string-prefix-p " *emacs-anki-connect-request*" (buffer-name b)))
           (buffer-list))))

(ert-deftest emacs-anki-connect-test-stale-cap-close-inside-the-filter-does-not-leak-a-buffer ()
  "A chunk that closes its own connection, from inside the filter, for having
already passed the absolute request-time cap must not have
`emacs-anki-connect--maybe-answer' go on to recreate a buffer for it
afterward (MINOR-1, round 3 review).

`emacs-anki-connect--filter' calls `emacs-anki-connect--reset-idle-timer'
on every chunk before calling `emacs-anki-connect--maybe-answer'; when the
absolute cap has already elapsed by the time a chunk arrives,
`emacs-anki-connect--reset-idle-timer' closes the connection -- forgetting
its buffer -- synchronously, inside that same call.  Without a
`process-live-p' check afterward, `--filter' still went on to call
`--maybe-answer', which asked `emacs-anki-connect--buffer' for a buffer,
found none (the just-forgotten one), and created a fresh one for a process
that is already dead -- nothing ever kills it again."
  (emacs-anki-connect-test--with-shim
    (let ((before (emacs-anki-connect-test--request-buffer-count))
          (client (make-network-process
                   :name "emacs-anki-connect-test-stale-cap-client"
                   :host "127.0.0.1" :service port :family 'ipv4
                   :coding 'binary :noquery t)))
      (unwind-protect
          (progn
            ;; Declares a body but sends only part of the headers plus one
            ;; extra byte, so the headers finish parsing (registering this
            ;; as an accepted connection) while the request itself stays
            ;; incomplete -- leak.el's own reproduction shape.
            (process-send-string
             client "POST / HTTP/1.1\r\nContent-Length: 50\r\n\r\n{")
            (let ((deadline (+ (float-time) 3.0)))
              (while (and (null emacs-anki-connect--connections)
                          (< (float-time) deadline))
                (accept-process-output nil 0.05)))
            (let ((srv (car emacs-anki-connect--connections)))
              (should srv)
              ;; As if the absolute cap had already elapsed long before this
              ;; next chunk arrived, but the previously scheduled timer had
              ;; not yet fired.
              (process-put srv 'emacs-anki-connect-started (- (float-time) 100000))
              (process-send-string client "x")
              (let ((deadline (+ (float-time) 3.0)))
                (while (and emacs-anki-connect--connections (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (should-not (process-live-p srv)))
            (should (= (emacs-anki-connect-test--request-buffer-count) before)))
        (when (process-live-p client) (delete-process client))))))

;;; Cleaning up after itself

(ert-deftest emacs-anki-connect-test-stop-releases-the-port ()
  "Stopping closes the listener, so nothing is left holding the port."
  (let ((emacs-anki-connect-port t) port)
    (unwind-protect
        (progn
          (emacs-anki-connect-start)
          (setq port (cdr (emacs-anki-connect-address))))
      (emacs-anki-connect-stop))
    (should-not (emacs-anki-connect-running-p))
    (should-not (emacs-anki-connect-address))
    (let ((proc (ignore-errors
                  (make-network-process
                   :name "emacs-anki-connect-test-vacancy"
                   :host "127.0.0.1" :service port :family 'ipv4
                   :coding 'binary :noquery t))))
      (when proc (delete-process proc))
      (should-not proc))))

;;; Round 4 review: the header-completing chunk's own idle-timer cap

(ert-deftest emacs-anki-connect-test-header-completing-chunk-uses-the-body-cap-not-a-stale-header-cap ()
  "A chunk that completes the headers schedules its idle timer against the
body-phase cap, not a stale header-phase remaining time.

MINOR-2, round 4 review: `emacs-anki-connect--filter' called
`emacs-anki-connect--reset-idle-timer' before parsing the headers, so
the very chunk that completes them found `emacs-anki-connect-header-end'
still unset at the moment `emacs-anki-connect--max-seconds-for' chose
which cap applies to it -- picking the far shorter header-phase cap's
*remaining* time for a connection whose headers had, in fact, just
finished, and scheduling a close against that (reviewer's own edge.py:
an 8s header cap, headers landing at 8s, body arriving 3s later, closed
with no reply ever sent).  Fixed by parsing the headers -- and setting
`emacs-anki-connect-header-end' -- before the timer is (re)scheduled, so
this chunk's own timer already sees them complete."
  (let ((emacs-anki-connect-idle-seconds 5.0)
        (emacs-anki-connect-max-header-seconds 0.5)
        (emacs-anki-connect-max-request-seconds 5.0))
    (emacs-anki-connect-test--with-shim
      (let ((client (make-network-process
                     :name "emacs-anki-connect-test-header-cap-reorder-client"
                     :host "127.0.0.1" :service port :family 'ipv4
                     :coding 'binary :noquery t)))
        (unwind-protect
            (progn
              (process-send-string client "POST / HTTP/1.1\r\n")
              (let ((deadline (+ (float-time) 3.0)))
                (while (and (null emacs-anki-connect--connections)
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05)))
              (let ((srv (car emacs-anki-connect--connections)))
                (should srv)
                ;; Pretend this connection was accepted 0.3s ago: past most
                ;; of the 0.5s header cap (0.2s of it left), comfortably
                ;; inside the 5.0s body cap (4.7s left).
                (process-put srv 'emacs-anki-connect-started (- (float-time) 0.3))
                ;; This chunk completes the headers -- the exact chunk
                ;; MINOR-2 is about -- declaring a body that has not
                ;; arrived yet.
                (process-send-string
                 client "Host: 127.0.0.1\r\nContent-Length: 100\r\n\r\n")
                (let ((wait-until (+ (float-time) 0.4)))
                  (while (< (float-time) wait-until)
                    (accept-process-output nil 0.02)))
                ;; 0.4s later is past the header cap's 0.2s-remaining
                ;; entirely, but nowhere near the body cap's 4.7s-remaining:
                ;; still alive only if this chunk's own timer used the body
                ;; cap, not the header cap's stale remaining time.
                (should (process-live-p srv))))
          (when (process-live-p client) (delete-process client)))))))

;;; The queue itself: append not overwrite, FIFO, the cap, dead skips, reset

(ert-deftest emacs-anki-connect-test-enqueue-or-serve-appends-rather-than-overwrites ()
  "A request that arrives while `--serving' is nil never drops what is
already queued.

MINOR-3, round 4 review: `emacs-anki-connect--enqueue-or-serve's `else'
branch (taken when nothing is currently being served) used to do `(setq
emacs-anki-connect--queue (list (list proc body origin)))', overwriting
whatever was already in the queue rather than appending to it. Normally
the queue is empty whenever `--serving' is nil -- `--drain-queue's
`while' only exits once it is -- but a non-local exit out of that loop
\(an interrupt, a throw unwinding through `--serve-one') can leave entries
still queued with `--serving' already reset to nil by its own
`unwind-protect', and the next request to arrive used to silently drop
every one of them: held open forever, with nothing left that would ever
serve them."
  (let (served)
    (cl-letf (((symbol-function 'emacs-anki-connect--serve-one)
               (lambda (proc body origin) (push (list proc body origin) served))))
      (let ((emacs-anki-connect--queue (list (list 'stale-proc "stale body" nil)))
            (emacs-anki-connect--serving nil))
        (emacs-anki-connect--enqueue-or-serve 'new-proc "new body" nil)
        (should (equal (nreverse served)
                       '((stale-proc "stale body" nil)
                         (new-proc "new body" nil))))))))

(ert-deftest emacs-anki-connect-test-drain-queue-serves-in-fifo-arrival-order ()
  "Queued requests are served in the order their requests finished
arriving, not last-in-first-out.

MINOR-3, round 4 review (mutation testing survivor): swapping
`--queue's append-at-tail/pop-from-head (FIFO) for a push-at-head (LIFO)
order survives every existing test that exercises the queue through
real, timed sockets -- none of them assert on serve order precisely
enough to distinguish the two once more than two requests are ever
queued together."
  (let (served)
    (cl-letf (((symbol-function 'emacs-anki-connect--serve-one)
               (lambda (proc &rest _) (push proc served))))
      (let ((emacs-anki-connect--queue (list (list 'proc-1 "b1" nil)
                                             (list 'proc-2 "b2" nil)
                                             (list 'proc-3 "b3" nil)))
            (emacs-anki-connect--serving nil))
        (emacs-anki-connect--drain-queue)
        (should (equal (nreverse served) '(proc-1 proc-2 proc-3)))))))

(ert-deftest emacs-anki-connect-test-enqueue-or-serve-refuses-past-the-queue-cap ()
  "A request past `emacs-anki-connect-max-queued-requests' is refused with
503 at once, rather than queued.

MINOR-3, round 4 review (mutation testing survivor): no existing test
fails when this cap check is removed entirely -- every existing
queue-depth test drives the queue through real sockets and a slow fake
RPC, which exercises the busy flag and FIFO order but never actually
fills the queue past its configured limit far enough to reach the
refusal branch."
  (let ((emacs-anki-connect-max-queued-requests 2)
        refused)
    (cl-letf (((symbol-function 'emacs-anki-connect--serve-one) (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki-connect--refuse-request)
               (lambda (proc status reason) (push (list proc status reason) refused))))
      (let ((emacs-anki-connect--queue nil)
            (emacs-anki-connect--serving t))
        (emacs-anki-connect--enqueue-or-serve 'proc-1 "b1" nil)
        (emacs-anki-connect--enqueue-or-serve 'proc-2 "b2" nil)
        (emacs-anki-connect--enqueue-or-serve 'proc-3 "b3" nil)
        (should (= (length emacs-anki-connect--queue) 2))
        (should (equal refused
                       (list (list 'proc-3 "503 Service Unavailable"
                                   "too many requests already queued"))))))))

(ert-deftest emacs-anki-connect-test-serve-one-skips-a-dead-queued-process ()
  "`--serve-one' does nothing for a PROC that already died before its turn.

MINOR-3, round 4 review (mutation testing survivor): removing the
`process-live-p' guard in `emacs-anki-connect--serve-one' has no
existing test catching it -- answering an already-dead process would
just signal from `process-send-string', caught by `--send's own
`condition-case', so nothing short of asserting `--respond' was never
called distinguishes 'skipped a dead process' from 'tried and the send
merely failed'."
  (let (responded)
    (cl-letf (((symbol-function 'emacs-anki-connect--respond)
               (lambda (&rest args) (push args responded))))
      (let ((proc (make-network-process
                   :name "emacs-anki-connect-test-dead-queued"
                   :host "127.0.0.1" :service t :family 'ipv4
                   :coding 'binary :noquery t :server t)))
        (delete-process proc)
        (should-not (process-live-p proc))
        (emacs-anki-connect--serve-one proc "body" nil)
        (should-not responded)))))

(ert-deftest emacs-anki-connect-test-stop-resets-the-queue-and-serving-flag ()
  "`emacs-anki-connect-stop' clears the queue and the busy flag too, not
just the connection list.

MINOR-3, round 4 review (mutation testing survivor): a stale `--queue'
or a `--serving' flag stuck on `t' -- from an earlier bug, or simply an
earlier session -- would otherwise be inherited by the next
`emacs-anki-connect-start', silently queuing every future request behind
entries whose connections are already gone and will never be served."
  (let ((emacs-anki-connect-port t))
    (unwind-protect
        (progn
          (emacs-anki-connect-start)
          (setq emacs-anki-connect--queue (list (list 'stale-proc "stale" nil)))
          (setq emacs-anki-connect--serving t)
          (emacs-anki-connect-stop)
          (should (null emacs-anki-connect--queue))
          (should (null emacs-anki-connect--serving)))
      (when (emacs-anki-connect-running-p) (emacs-anki-connect-stop)))))

(ert-deftest emacs-anki-connect-test-sentinel-drops-a-dead-connections-queued-entry ()
  "A connection that hangs up while still queued is dropped from the queue
too, not just from `--connections', as soon as it is noticed dead.

MINOR-1, round 4 review: a queued request's PROC dying before its turn
was already skipped by `emacs-anki-connect--serve-one' -- see
`emacs-anki-connect-test-serve-one-skips-a-dead-queued-process' -- but
its entry, body and all, stayed in `emacs-anki-connect--queue' until
every request queued ahead of it had been drained that far, holding up
to `emacs-anki-connect-max-request-bytes' of memory for a connection
already gone (reviewer's own queue.py: RSS climbing from 804 to
2143 MiB, and the queue filling to its cap, from nothing but abandoned
connections).  `emacs-anki-connect--sentinel' now removes the dead
PROC's own entry from the queue the moment it notices the connection is
no longer live, freeing that body right away instead of waiting for its
turn."
  (let* ((live (make-network-process
                :name "emacs-anki-connect-test-sentinel-live"
                :host "127.0.0.1" :service t :family 'ipv4
                :coding 'binary :noquery t :server t))
         (dead (make-network-process
                :name "emacs-anki-connect-test-sentinel-dead"
                :host "127.0.0.1" :service t :family 'ipv4
                :coding 'binary :noquery t :server t)))
    (unwind-protect
        (progn
          (delete-process dead)
          (should-not (process-live-p dead))
          (should (process-live-p live))
          (let ((emacs-anki-connect--queue
                 (list (list live "live body" nil)
                       (list dead "dead body" nil)))
                (emacs-anki-connect--connections (list live dead)))
            (emacs-anki-connect--sentinel dead "connection broken by remote peer\n")
            (should (equal emacs-anki-connect--queue
                           (list (list live "live body" nil))))
            (should (equal emacs-anki-connect--connections (list live)))))
      (when (process-live-p live) (delete-process live)))))

;;; end-to-end-against-a-real-bridge

(defun emacs-anki-connect-test--git-common-dir (root)
  "Return `git -C ROOT rev-parse --git-common-dir', absolute, or nil.

For a worktree, this is the *main* checkout's `.git' directory -- the
one git itself already knows how to find, rather than a path hardcoded
to one machine's home directory -- because the main checkout is where
`refs/anki-linux' actually lives; a worktree does not carry its own
copy (untracked, and wasteful to duplicate per worktree)."
  (let ((default-directory root))
    (when (executable-find "git")
      (with-temp-buffer
        (when (zerop (ignore-errors
                       (call-process "git" nil t nil "rev-parse"
                                     "--path-format=absolute"
                                     "--git-common-dir")))
          (string-trim (buffer-string)))))))

(defun emacs-anki-connect-test--anki-root-candidates ()
  "Return the directories to look for `refs/anki-linux' under.

`emacs-anki-connect-test--project-root' (wherever this file was loaded
from) is checked first, which is all that is needed when running from
the main checkout.  A git worktree's own root is checked next through
its `.git' file, and the main checkout's root -- found via git's own
`--git-common-dir', not a hardcoded path -- last."
  (delete-dups
   (delq nil
         (list emacs-anki-connect-test--project-root
               (let ((common (emacs-anki-connect-test--git-common-dir
                              emacs-anki-connect-test--project-root)))
                 (when common
                   (file-name-as-directory (expand-file-name ".." common))))))))

(defconst emacs-anki-connect-test--anki-root
  (seq-find (lambda (root)
              (file-executable-p
               (expand-file-name "refs/anki-linux/python/bin/python3" root)))
            (emacs-anki-connect-test--anki-root-candidates))
  "The repository root under which `refs/anki-linux' actually exists, or nil.

Computed once at load time; see `emacs-anki-connect-test--anki-root-
candidates'.  Every end-to-end test below skips when this is nil.")

(defmacro emacs-anki-connect-test--with-real-bridge (bindings &rest body)
  "Run BODY with a real bridge subprocess serving a fresh collection.

BINDINGS additionally binds `port' (the shim's) and `deadline' (30s from
now, generous for a bridge subprocess starting Python and importing
`anki') for BODY to use, on top of what a real
`emacs-anki-connect-start' + `emacs-anki-start' pair need.  Skips with
`ert-skip' when `emacs-anki-connect-test--anki-root' found no bundled
Anki install -- a worktree does not have its own copy; run from the
main checkout to exercise these."
  (declare (indent 1) (debug t))
  `(let* ((anki-root (and emacs-anki-connect-test--anki-root
                          (expand-file-name "refs/anki-linux"
                                            emacs-anki-connect-test--anki-root))))
     (unless (and anki-root (require 'emacs-anki nil t))
       (ert-skip "bundled Anki install under refs/anki-linux not found"))
     (let* ((python (expand-file-name "python/bin/python3" anki-root))
            (packages (expand-file-name "app_packages" anki-root))
            (bridge-script (expand-file-name "scripts/emacs_anki_bridge.py"
                                             emacs-anki-connect-test--project-root))
            (tmpdir (make-temp-file "emacs-anki-connect-e2e-" t))
            (collection-path (expand-file-name "collection.anki2" tmpdir))
            (process-environment
             (cons (concat "PYTHONPATH=" packages) process-environment))
            (emacs-anki-python-command python)
            (emacs-anki-bridge-script bridge-script)
            (emacs-anki-collection-path collection-path)
            (emacs-anki-backend 'anki-native)
            (emacs-anki-connect-port t)
            (deadline (+ (float-time) 30.0))
            ,@bindings)
       (unwind-protect
           (progn
             (emacs-anki-connect-start)
             (let ((port (cdr (emacs-anki-connect-address))))
               ,@body))
         (emacs-anki-connect-stop)
         (when (fboundp 'emacs-anki-stop) (emacs-anki-stop))
         (delete-directory tmpdir t)))))

(ert-deftest emacs-anki-connect-test-end-to-end-add-note-through-a-real-bridge ()
  "The HTTP shim, a real Python bridge process, and a real collection.

Every other test in this file fakes `emacs-anki--rpc' entirely, which can
prove this shim maps an AnkiConnect request onto the right RPC call and
shape, but not that the whole chain -- HTTP request in, `emacs-anki--rpc',
the actual bridge subprocess, a real Anki collection, and back -- produces
a note that is really there afterward (review finding M5). `addNote' is
answered, and the id it answers is then read back through `notesInfo' on
the same running endpoint, so this is not merely trusting whatever
`addNote' claims."
  (emacs-anki-connect-test--with-real-bridge ()
    (let* ((note-id
            (let ((reply
                   (emacs-anki-connect-test--post
                    port
                    (json-serialize
                     '((action . "addNote") (version . 6)
                       (params
                        . ((note . ((deckName . "Default")
                                    (modelName . "Basic")
                                    (fields
                                     . ((Front . "e2e front")
                                        (Back . "e2e back")))))))))
                    deadline)))
              (should (integerp (alist-get 'result reply)))
              (should (eq (alist-get 'error reply) :null))
              (alist-get 'result reply))))
      (let* ((info-reply
              (emacs-anki-connect-test--post
               port
               (json-serialize
                `((action . "notesInfo") (version . 6)
                  (params . ((notes . [,note-id])))))
               deadline))
             (row (aref (alist-get 'result info-reply) 0)))
        (should (equal (alist-get 'noteId row) note-id))
        (should (equal (alist-get 'modelName row) "Basic"))))))

(ert-deftest emacs-anki-connect-test-end-to-end-version-two-answers-bare-through-a-real-bridge ()
  "A `version:2' request -- what Yomitan actually sends -- gets a bare
reply through the whole real chain, not the `{result,error}' envelope.

MINOR-6: covered against a faked `emacs-anki--rpc' already
(`emacs-anki-connect-test-bare-reply-for-version-two'); this is the same
claim through a real bridge subprocess and a real collection, since
`deckNames' is one of the first two calls Yomitan's own client makes
(`isConnected', immediately followed by `getVersion' / `getDeckNames',
both `version:2', per `ext/js/comm/anki-connect.js')."
  (emacs-anki-connect-test--with-real-bridge ()
    (let ((reply (emacs-anki-connect-test--post
                  port "{\"action\":\"deckNames\",\"version\":2}" deadline)))
      ;; A bare reply is a JSON array directly, not an object with its
      ;; own `result'/`error' members -- `alist-get' on it answers nil
      ;; either way, so the shape itself, not a member read off it, is
      ;; what this asserts.
      (should (vectorp reply))
      (should (member "Default" (append reply nil))))))

(ert-deftest emacs-anki-connect-test-end-to-end-multi-through-a-real-bridge ()
  "`multi' through the whole real chain: one reply per action, in order.

Mirrors Yomitan's own `findNoteIds', which sends several `findNotes'
queries through one `multi' call (`ext/js/comm/anki-connect.js's
`_invokeMulti')."
  (emacs-anki-connect-test--with-real-bridge ()
    (let ((reply (emacs-anki-connect-test--post
                  port
                  (json-serialize
                   '((action . "multi") (version . 6)
                     (params
                      . ((actions
                          . [((action . "deckNames") (version . 6))
                             ((action . "findNotes") (version . 6)
                              (params . ((query . "deck:Nonexistent"))))])))))
                  deadline)))
      (let ((results (alist-get 'result reply)))
        (should (member "Default" (append (alist-get 'result (aref results 0)) nil)))
        (should (equal (alist-get 'result (aref results 1)) []))))))

(ert-deftest emacs-anki-connect-test-end-to-end-deck-scoped-duplicate-through-a-real-bridge ()
  "A deck-scoped duplicate check, through the whole real chain, refuses a
second `addNote' with the same first field in the same deck.

This is the exact path MAJOR-3 (round two review) and C2 (round one)
both crashed on: `duplicateScope:\"deck\"' reaches
`anki.utils.field_checksum' -> `strip_html_media', which reads
`anki.lang.current_i18n' -- never initialized outside the Anki desktop
app, and previously initialized to the *process locale* rather than a
fixed language, either of which broke this exact call. A fake
`emacs-anki--rpc' cannot exercise the real `anki.utils.field_checksum'
this depends on; only the real bridge subprocess can."
  (emacs-anki-connect-test--with-real-bridge ()
    (let* ((note (lambda (front)
                   `((deckName . "Default") (modelName . "Basic")
                     (fields . ((Front . ,front) (Back . "b")))
                     (options . ((duplicateScope . "deck"))))))
           (first-reply
            (emacs-anki-connect-test--post
             port
             (json-serialize
              `((action . "addNote") (version . 6)
                (params . ((note . ,(funcall note "deck-scoped-dup-e2e"))))))
             deadline))
           (second-reply
            (emacs-anki-connect-test--post
             port
             (json-serialize
              `((action . "addNote") (version . 6)
                (params . ((note . ,(funcall note "deck-scoped-dup-e2e"))))))
             deadline)))
      (should (integerp (alist-get 'result first-reply)))
      (should (eq (alist-get 'error first-reply) :null))
      (should (eq (alist-get 'result second-reply) :null))
      (should (string-search "duplicate" (alist-get 'error second-reply))))))

(provide 'emacs-anki-connect-test)
;;; emacs-anki-connect-test.el ends here
