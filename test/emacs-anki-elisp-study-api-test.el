;;; emacs-anki-elisp-study-api-test.el --- Studying through the dispatch -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;;
;; The scheduler, the renderer and the queue are each tested next to their own
;; code.  What is tested here is that they are reachable: the frontend asks
;; `study_next' and `study_answer', and until those are served the whole thing
;; is a library nobody can call.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-study-api-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-study-api-test--root)))
;; The frontend defines `emacs-anki-collection-path'.  Without it loaded the
;; `let' below makes a lexical binding the backend cannot see, and every test
;; here fails saying the path was never set.
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)

(defmacro emacs-anki-elisp-study-api-test--with (&rest body)
  "Run BODY against a collection holding one Basic card in deck `JP::Core'."
  (declare (indent 0))
  `(let ((path (emacs-anki-elisp-fixture-make 11)))
     (unwind-protect
         (let ((emacs-anki-elisp--db nil)
               (emacs-anki-collection-path path))
           (unwind-protect
               (let ((db (emacs-anki-elisp--db)))
                 (sqlite-execute (emacs-anki-elisp-db-handle db)
                                 "update col set crt = ?"
                                 (list (- (truncate (float-time)) (* 30 86400))))
                 (sqlite-execute
                  (emacs-anki-elisp-db-handle db)
                  "update col set models = ?"
                  (list "{\"7\":{\"id\":7,\"name\":\"Basic\",\"type\":0,\
\"css\":\".card {}\",\
\"flds\":[{\"name\":\"Front\",\"ord\":0},{\"name\":\"Back\",\"ord\":1}],\
\"tmpls\":[{\"name\":\"Card 1\",\"ord\":0,\"qfmt\":\"{{Front}}\",\
\"afmt\":\"{{FrontSide}}<hr id=answer>{{Back}}\"}]}}"))
                 (sqlite-execute
                  (emacs-anki-elisp-db-handle db)
                  "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,\
flags,data) values (200,'g200',7,0,5,' marked ',?,'front',0,0,'')"
                  ;; Built rather than written inline: Emacs reads a hex
                  ;; escape greedily, so "front\x1fback" is `front', U+1FBAC
                  ;; and `k' -- not two fields.
                  (list (concat "front" (string 31) "back")))
                 (sqlite-execute
                  (emacs-anki-elisp-db-handle db)
                  "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) \
values (100,200,2,0,0,5,0,0,1,0,2500,0,0,0,0,0,0,'{}')")
                 ,@body)
             (emacs-anki-elisp-close)))
       (when (file-exists-p path) (delete-file path)))))

(ert-deftest emacs-anki-elisp-study-api-test-the-study-apis-are-served ()
  "`study_next' and `study_answer' are answered, not refused."
  (should (emacs-anki-elisp-serves-p "study_next"))
  (should (emacs-anki-elisp-serves-p "study_answer")))

(ert-deftest emacs-anki-elisp-study-api-test-a-carriage-return-is-read-as-stored ()
  "A field's lone carriage return reaches the card editor and the browser as is.

`sqlite-select' turns it into a newline when it reads the column as text.  The
card editor sends the fields it was given back through note_update, and a
newline there is kept, where Anki removes the carriage return."
  (emacs-anki-elisp-study-api-test--with
    (let ((db (emacs-anki-elisp--db))
          (front (concat "fr" (string 13) "ont")))
      (sqlite-execute (emacs-anki-elisp-db-handle db)
                      "update notes set flds = ?, tags = ? where id = 200"
                      (list (concat front (string 31) "back") (concat " a" (string 13) " ")))
      (let ((note (emacs-anki-elisp--study-note db 200)))
        (should (equal (plist-get note :fields) (list front "back")))
        (should (equal (plist-get note :tags) (list (concat "a" (string 13))))))
      (should (equal (alist-get 'front (car (alist-get 'rows (emacs-anki-elisp-dispatch
                                                               "browser_search" '((query . ""))))))
                     front)))))

(ert-deftest emacs-anki-elisp-study-api-test-the-next-card-is-rendered ()
  "`study_next' answers with the card rendered and identified."
  (emacs-anki-elisp-study-api-test--with
    (let ((card (emacs-anki-elisp-dispatch "study_next" '((deckName . "JP::Core")))))
      (should (= (alist-get 'cardId card) 100))
      (should (= (alist-get 'noteId card) 200))
      (should (= (alist-get 'deckId card) 2))
      (should (equal (alist-get 'front card) "<style>.card {}</style>front"))
      (should (equal (alist-get 'back card)
                     "<style>.card {}</style>front<hr id=answer>back"))
      (should (equal (alist-get 'noteType card) "Basic"))
      (should (equal (alist-get 'fields card) '(("Front" . "front") ("Back" . "back")))))))

(ert-deftest emacs-anki-elisp-study-api-test-the-card-carries-what-is-left ()
  "The reply says how much of the day remains, as the frontend displays it."
  (emacs-anki-elisp-study-api-test--with
    (let ((remaining (alist-get 'remaining
                                (emacs-anki-elisp-dispatch
                                 "study_next" '((deckName . "JP::Core"))))))
      (should (= (alist-get 'newCount remaining) 1))
      (should (= (alist-get 'lrnCount remaining) 0))
      (should (= (alist-get 'revCount remaining) 0)))))

(ert-deftest emacs-anki-elisp-study-api-test-the-buttons-carry-their-intervals ()
  "Four buttons, each with the interval answering it would give.

The label is what the user reads before choosing, so it is the scheduler's
own answer for that button rather than a fixed table."
  (emacs-anki-elisp-study-api-test--with
    (let* ((card (emacs-anki-elisp-dispatch "study_next" '((deckName . "JP::Core"))))
           (options (alist-get 'answerOptions card)))
      (should (= (alist-get 'ansButtonCount card) 4))
      (should (= (length options) 4))
      (should (equal (mapcar (lambda (o) (alist-get 'ease o)) options) '(1 2 3 4)))
      (should (equal (mapcar (lambda (o) (alist-get 'rating o)) options)
                     '("again" "hard" "good" "easy")))
      (dolist (option options)
        (should (stringp (alist-get 'interval option)))
        (should (string-match-p "[0-9]" (alist-get 'interval option))))
      ;; Easy on a card never seen is further out than Again on the same card.
      (should-not (equal (alist-get 'interval (nth 0 options))
                         (alist-get 'interval (nth 3 options)))))))

(ert-deftest emacs-anki-elisp-study-api-test-a-marked-note-says-so ()
  "The note's tags reach the reply, and `marked' is read from them."
  (emacs-anki-elisp-study-api-test--with
    (let ((card (emacs-anki-elisp-dispatch "study_next" '((deckName . "JP::Core")))))
      (should (equal (alist-get 'tags card) '("marked")))
      (should (eq (alist-get 'marked card) t))
      (should (null (alist-get 'leech card))))))

(ert-deftest emacs-anki-elisp-study-api-test-answering-schedules-and-moves-on ()
  "`study_answer' writes the answer and replies with what comes next."
  (emacs-anki-elisp-study-api-test--with
    (let ((next (emacs-anki-elisp-dispatch
                 "study_answer" '((cardId . 100) (ease . 3)))))
      ;; Measured: Anki keeps a new card answered Good in learning rather
      ;; than graduating it, and a learning card inside the collapse window
      ;; is due.  With one card in the collection it comes straight back.
      (should (= (alist-get 'cardId next) 100))
      (let ((row (car (sqlite-select
                       (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                       "select type, queue, reps, usn from cards where id = 100"))))
        (should (= (nth 2 row) 1))
        (should (= (nth 3 row) -1)))
      (should (= (caar (sqlite-select
                        (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                        "select count(*) from revlog")) 1)))))

(ert-deftest emacs-anki-elisp-study-api-test-an-impossible-button-is-refused ()
  "A button number outside one to four is refused before anything is written."
  (emacs-anki-elisp-study-api-test--with
    (should-error (emacs-anki-elisp-dispatch
                   "study_answer" '((cardId . 100) (ease . 9))))
    (should (= (caar (sqlite-select
                      (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                      "select count(*) from revlog")) 0))))

(ert-deftest emacs-anki-elisp-study-api-test-nothing-due-is-nothing ()
  "A deck with nothing due answers nil, which is what the frontend expects."
  (emacs-anki-elisp-study-api-test--with
    (sqlite-execute (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                    "update cards set queue = -1 where id = 100")
    (should (null (emacs-anki-elisp-dispatch "study_next"
                                             '((deckName . "JP::Core")))))))

(ert-deftest emacs-anki-elisp-study-api-test-an-unrenderable-card-is-named ()
  "A template this backend cannot render is reported, not shown half-empty."
  (emacs-anki-elisp-study-api-test--with
    (sqlite-execute
     (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
     "update col set models = ?"
     (list "{\"7\":{\"id\":7,\"name\":\"Basic\",\"type\":0,\"css\":\"\",\
\"flds\":[{\"name\":\"Front\",\"ord\":0},{\"name\":\"Back\",\"ord\":1}],\
\"tmpls\":[{\"name\":\"Card 1\",\"ord\":0,\"qfmt\":\"{{furigana:Front}}\",\
\"afmt\":\"{{Back}}\"}]}}"))
    (let ((err (should-error (emacs-anki-elisp-dispatch
                              "study_next" '((deckName . "JP::Core"))))))
      (should (string-match-p "furigana" (format "%S" err))))))

(ert-deftest emacs-anki-elisp-study-api-test-interval-labels-match-ankis ()
  "Each threshold prints the way Anki prints it.

Measured from Anki 26.8.1's own button labels: `<10m', `3d', `7.5mo',
`1.3y'.  Checked here across all four branches because the card tests above
only ever reach the first two, and a month printed as 228 days or a year as
13.0mo is a label the user reads and mistrusts."
  (should (equal (emacs-anki-elisp--study-interval-label 60) "<1m"))
  (should (equal (emacs-anki-elisp--study-interval-label 600) "<10m"))
  ;; Under a minute still reads as a minute rather than as nothing.
  (should (equal (emacs-anki-elisp--study-interval-label 5) "<1m"))
  (should (equal (emacs-anki-elisp--study-interval-label (* 3 86400)) "3d"))
  (should (equal (emacs-anki-elisp--study-interval-label (* 29 86400)) "29d"))
  ;; 228 days is what Anki prints as 7.5mo, a month being a twelfth of a year.
  (should (equal (emacs-anki-elisp--study-interval-label (* 228 86400)) "7.5mo"))
  (should (equal (emacs-anki-elisp--study-interval-label (* 475 86400)) "1.3y"))
  (should (equal (emacs-anki-elisp--study-interval-label (* 1022 86400)) "2.8y")))

(ert-deftest emacs-anki-elisp-study-api-test-note-update-is-served ()
  "`note_update' is answered, not refused."
  (should (emacs-anki-elisp-serves-p "note_update")))

(ert-deftest emacs-anki-elisp-study-api-test-an-edit-reaches-the-collection ()
  "`note_update' changes the note and answers the way the bridge does.

The fields arrive as an alist of name to text and the tags as a list, which
is what the card editor already sends.  The tags come back ordered, because
Anki orders them and a collection written in the caller\='s order is one Anki
rewrites the moment it opens the note."
  (emacs-anki-elisp-study-api-test--with
    (should (eq (emacs-anki-elisp-dispatch
                 "note_update"
                 '((noteId . 200)
                   (fields . (("Front" . "corrected")))
                   (tags . ("marked" "fixed"))))
                t))
    (let ((row (car (sqlite-select
                     (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                     "select flds, tags, sfld, usn from notes where id = 200"))))
      (should (equal (car (split-string (nth 0 row) (string 31))) "corrected"))
      (should (equal (nth 1 row) " fixed marked "))
      (should (equal (nth 2 row) "corrected"))
      (should (= (nth 3 row) -1)))))

(ert-deftest emacs-anki-elisp-study-api-test-an-edit-takes-the-shape-ir-sends ()
  "`note_update\=' accepts the payload the reading backends actually build.

`emacs-anki-ir-backend-eww.el\=' and its three siblings send
`((IRReadPoint . 1234))\=' -- a symbol for the name, because nothing serialises
the alist when this backend answers in process, and a number for the value,
because it is a buffer position.  The dashboard sends symbols too.  Six
callers in this repository use `note_update\=' and five of them look like this.

`emacs-anki-ir-backend-org.el\=' wraps the call in `condition-case\=' and returns
nil on error, so when this shape was refused the reading position vanished
without a word."
  (emacs-anki-elisp-study-api-test--with
    (should (eq (emacs-anki-elisp-dispatch
                 "note_update"
                 '((noteId . 200) (fields . ((Front . 1234)))))
                t))
    (should (equal (car (split-string
                         (caar (sqlite-select
                                (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                "select flds from notes where id = 200"))
                         (string 31)))
                   "1234"))))

(ert-deftest emacs-anki-elisp-study-api-test-a-refused-edit-is-an-error ()
  "A bad edit reaches the caller as a failure rather than as a false success.

Answering `true' for an edit that wrote nothing is the one outcome a card
editor cannot recover from: it closes the buffer and the text is gone."
  (emacs-anki-elisp-study-api-test--with
    (should-error (emacs-anki-elisp-dispatch
                   "note_update" '((noteId . 200)
                                   (fields . (("Nonexistent" . "x"))))))
    (should-error (emacs-anki-elisp-dispatch
                   "note_update" '((noteId . 999)
                                   (fields . (("Front" . "x"))))))))

;;; Making and removing notes

(ert-deftest emacs-anki-elisp-study-api-test-note-create-and-delete-are-served ()
  (should (emacs-anki-elisp-serves-p "note_create"))
  (should (emacs-anki-elisp-serves-p "notes_delete")))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-answers-as-the-bridge-does ()
  "`note_create' answers noteId, deckId, noteType, cardIds and cardsCreated.

The payload is the one `emacs-anki-ir.el' builds: a deck by name, `notetype'
in lower case, symbol field keys and a list of tags."
  (emacs-anki-elisp-study-api-test--with
    (let* ((answer (emacs-anki-elisp-dispatch
                    "note_create"
                    '((deck . "JP::Core")
                      (notetype . "Basic")
                      (fields . ((Front . "new front") (Back . 7)))
                      (tags . ("ir")))))
           (db (emacs-anki-elisp--db))
           (note-id (alist-get 'noteId answer)))
      (should (integerp note-id))
      (should (= (alist-get 'deckId answer) 2))
      (should (equal (alist-get 'noteType answer) "Basic"))
      (should (= (alist-get 'cardsCreated answer) 1))
      (should (equal (alist-get 'cardIds answer)
                     (mapcar #'car (sqlite-select (emacs-anki-elisp-db-handle db)
                                                  "select id from cards where nid = ?"
                                                  (list note-id)))))
      ;; nil, as the bridge's JSON `false' reads on the frontend.
      (should (assq 'duplicate answer))
      (should-not (alist-get 'duplicate answer))
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select flds from notes where id = ?"
                                          (list note-id)))
                     (concat "new front" (string 31) "7"))))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-takes-each-notetype-key ()
  "`noteType', `notetype' and `model' all name the notetype, and `deckId' a deck."
  (emacs-anki-elisp-study-api-test--with
    (dolist (key '(noteType notetype model))
      (should (equal (alist-get 'noteType
                                (emacs-anki-elisp-dispatch
                                 "note_create"
                                 `((deckId . 2) (,key . "Basic")
                                   (fields . (("Front" . ,(symbol-name key)))))))
                     "Basic")))))

(defconst emacs-anki-elisp-study-api-test--palace-spec
  '((name . "Memory Palace")
    (fields . ["LocusName" "Concept"])
    (templates . [((name . "Card 1")
                   (qfmt . "{{LocusName}}")
                   (afmt . "{{Concept}}"))]))
  "A note type spec shaped like the palace's.")

(ert-deftest emacs-anki-elisp-study-api-test-note-type-ensure-answers-as-the-bridge-does ()
  (emacs-anki-elisp-study-api-test--with
    (should (emacs-anki-elisp-serves-p "note_type_ensure"))
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_ensure"
                    (list (cons 'spec emacs-anki-elisp-study-api-test--palace-spec)))
                   '((name . "Memory Palace") (created . t) (updated . t)
                     (fieldCount . 2) (templateCount . 1))))
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_ensure"
                    (list (cons 'spec emacs-anki-elisp-study-api-test--palace-spec)))
                   '((name . "Memory Palace") (created . nil) (updated . nil)
                     (fieldCount . 2) (templateCount . 1))))))

(ert-deftest emacs-anki-elisp-study-api-test-note-type-ensure-reads-the-note-type-spec-key ()
  "MINOR-3 (review round 4). The bridge's own `note_type_ensure' resolves its
spec via the shared `_note_type_spec_from_args', which reads `spec' first
and falls back to `noteTypeSpec', `notetypeSpec' or `note_type_spec' -- the
handler here read only the first three, refusing \"spec (or noteTypeSpec)
must be an object\" for a caller sending the spec under the snake_case
`note_type_spec' key alone."
  (emacs-anki-elisp-study-api-test--with
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_ensure"
                    (list (cons 'note_type_spec emacs-anki-elisp-study-api-test--palace-spec)))
                   '((name . "Memory Palace") (created . t) (updated . t)
                     (fieldCount . 2) (templateCount . 1))))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-a-non-dict-spec-is-ignored-like-the-bridge ()
  "MINOR-3 (review round 4). `_note_type_spec_from_args' reads `spec' first
whenever the key is present at all -- even holding a non-object value --
and only returns it when it `isinstance(raw, dict)'; a `spec' that is a
bare string is not a dict, so the bridge answers `None', silently ignoring
it rather than falling back to `noteTypeSpec' or crashing.  Reading `spec'
with plain Lisp `or' here could not tell \"present but not a spec\" from
\"absent\": a truthy string flowed straight into code that expects an
alist, and `alist-get'/`consp' calls on it signalled `wrong-type-argument
listp' instead of the note being made in the current (`Basic') note type,
as the bridge does."
  (emacs-anki-elisp-study-api-test--with
    (let ((answer (emacs-anki-elisp-dispatch
                   "note_create"
                   (list '(deck . "Default") '(notetype . "Basic") '(spec . "x")
                         (cons 'noteTypeSpec '((name . "NT A") (fields . ["Front" "Back"])))
                         '(fields . (("Front" . "a") ("Back" . "b")))))))
      (should (equal (alist-get 'noteType answer) "Basic")))))

(ert-deftest emacs-anki-elisp-study-api-test-note-type-ensure-updates-templates-by-default ()
  "MINOR-5/M29. `updateTemplates' defaults to true when the caller omits it
entirely, matching the bridge's own `bool(args.get(\"updateTemplates\",
True))' -- read via `emacs-anki-elisp--json-bool' with a `t' default.  A
second `note_type_ensure' call naming different template text, with no
`updateTemplates' key in ARGS at all, still brings the stored template up
to date."
  (emacs-anki-elisp-study-api-test--with
    (emacs-anki-elisp-dispatch
     "note_type_ensure" (list (cons 'spec emacs-anki-elisp-study-api-test--palace-spec)))
    ;; A deep copy, vectors included: mutating a shallow copy's `templates'
    ;; vector in place would mutate the shared constant other tests read.
    (let ((changed (copy-tree emacs-anki-elisp-study-api-test--palace-spec t)))
      (setf (alist-get 'qfmt (aref (alist-get 'templates changed) 0)) "{{Concept}}")
      (emacs-anki-elisp-dispatch "note_type_ensure" (list (cons 'spec changed)))
      (let ((model (cdr (seq-find
                        (lambda (e) (equal (alist-get 'name (cdr e)) "Memory Palace"))
                        (emacs-anki-elisp-db--col-json (emacs-anki-elisp--db) "models")))))
        (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model))) "{{Concept}}"))))))

(ert-deftest emacs-anki-elisp-study-api-test-json-bool-reads-numeric-0-as-falsy-like-python ()
  "MINOR-7 (review round 4). The bridge reads `updateTemplates'/`updateCss'
with `bool(args.get(k, True))' -- Python `bool(0)' is false, the same as
`bool(False)' -- but `emacs-anki-elisp--json-bool' only treated `nil',
`:false' and `:json-false' as falsy, so `updateTemplates: 0' read as
truthy and applied a template-text update the bridge would have skipped."
  (emacs-anki-elisp-study-api-test--with
    (emacs-anki-elisp-dispatch
     "note_type_ensure" (list (cons 'spec emacs-anki-elisp-study-api-test--palace-spec)))
    (let ((changed (copy-tree emacs-anki-elisp-study-api-test--palace-spec t)))
      (setf (alist-get 'qfmt (aref (alist-get 'templates changed) 0)) "{{Concept}}")
      (let ((answer (emacs-anki-elisp-dispatch
                     "note_type_ensure"
                     (list (cons 'spec changed) '(updateTemplates . 0)))))
        (should-not (alist-get 'updated answer)))
      (let ((model (cdr (seq-find
                        (lambda (e) (equal (alist-get 'name (cdr e)) "Memory Palace"))
                        (emacs-anki-elisp-db--col-json (emacs-anki-elisp--db) "models")))))
        (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model)))
                       (alist-get 'qfmt (aref (alist-get 'templates emacs-anki-elisp-study-api-test--palace-spec) 0))))))))

(ert-deftest emacs-anki-elisp-study-api-test-json-bool-reads-empty-and-zero-float-as-false ()
  "Review round 5 (J2, J3).  Python's `bool' is false for `\"\"' and `0.0'
as well as `0', so `updateTemplates: \"\"' or `0.0' skips the update."
  (should-not (emacs-anki-elisp--json-bool '((updateTemplates . "")) 'updateTemplates t))
  (should-not (emacs-anki-elisp--json-bool '((updateTemplates . 0.0)) 'updateTemplates t))
  (should (emacs-anki-elisp--json-bool '((updateTemplates . "0")) 'updateTemplates nil)))

(ert-deftest emacs-anki-elisp-study-api-test-note-type-ensure-reads-the-notetypespec-key ()
  "Review round 5 (B2b).  `_note_type_spec_from_args' also falls back to the
`notetypeSpec' spelling, so a spec sent under that key alone is ensured."
  (emacs-anki-elisp-study-api-test--with
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_ensure"
                    (list (cons 'notetypeSpec emacs-anki-elisp-study-api-test--palace-spec)))
                   '((name . "Memory Palace") (created . t) (updated . t)
                     (fieldCount . 2) (templateCount . 1))))))

(ert-deftest emacs-anki-elisp-study-api-test-note-type-ensure-honors-json-false ()
  "`updateTemplates'/`updateCss' as `:json-false' -- what `json-parse-string'
gives back for a JSON `false' when a caller does not ask for `:false-object
nil' -- reads as false, not as a non-nil (so truthy) keyword symbol."
  (emacs-anki-elisp-study-api-test--with
    (emacs-anki-elisp-dispatch
     "note_type_ensure" (list (cons 'spec emacs-anki-elisp-study-api-test--palace-spec)))
    ;; A deep copy, vectors included: `append' only shallow-copies the
    ;; top-level alist cons cells, so the `templates' vector below would
    ;; still be the same object the shared constant holds, and `setf'-ing
    ;; into it would mutate that constant for every test that runs after.
    (let* ((changed (copy-tree emacs-anki-elisp-study-api-test--palace-spec t))
           (changed (cons (car changed)
                         (cons (cons 'css ".json-false {}")
                               (cdr changed)))))
      (setf (alist-get 'qfmt (aref (alist-get 'templates changed) 0)) "{{Concept}}")
      (emacs-anki-elisp-dispatch
       "note_type_ensure"
       (list (cons 'spec changed) (cons 'updateTemplates :json-false)
             (cons 'updateCss :json-false)))
      (let ((model (cdr (seq-find
                        (lambda (e) (equal (alist-get 'name (cdr e)) "Memory Palace"))
                        (emacs-anki-elisp-db--col-json (emacs-anki-elisp--db) "models")))))
        (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model))) "{{LocusName}}"))
        (should-not (equal (alist-get 'css model) ".json-false {}"))))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-makes-the-type-it-asks-for ()
  "A `noteTypeSpec' for a note type the collection lacks creates it, then the note."
  (emacs-anki-elisp-study-api-test--with
    (let ((answer (emacs-anki-elisp-dispatch
                   "note_create"
                   (list '(deck . "Default") '(noteType . "Memory Palace")
                         (cons 'noteTypeSpec emacs-anki-elisp-study-api-test--palace-spec)
                         '(fields . (("LocusName" . "Door")))))))
      (should (equal (alist-get 'noteType answer) "Memory Palace"))
      (should (= (alist-get 'cardsCreated answer) 1)))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-reads-the-notetype-key-from-the-spec ()
  "MAJOR-B (review round 3). Measured against the bridge's own `note_create':
when no top-level `noteType'/`notetype'/`model' names a notetype, it falls
back to `ensured.get(\"name\")' -- the *fixed* name `note_type_ensure' just
answered for the spec -- and the spec's own name comes from
`spec.get(\"name\") or spec.get(\"noteType\") or spec.get(\"notetype\")', so a
spec carrying only the `notetype' key still resolves.  A fix that only read
`name'/`noteType' out of the spec (or that used the spec's *raw* name
instead of what `note_type_ensure' actually stored) would leave the note in
whatever note type happened to be current instead."
  (emacs-anki-elisp-study-api-test--with
    (emacs-anki-elisp-dispatch
     "note_type_ensure" (list (cons 'spec '((name . "NT A") (fields . ["Front" "Back"])))))
    (emacs-anki-elisp-dispatch
     "note_type_ensure" (list (cons 'spec '((name . "NT B") (fields . ["Front" "Back"])))))
    (let ((answer (emacs-anki-elisp-dispatch
                   "note_create"
                   (list '(deck . "Default")
                         (cons 'noteTypeSpec '((notetype . "NT A") (fields . ["Front" "Back"])
                                               (templates . [((name . "Card 1")
                                                              (qfmt . "{{Front}}")
                                                              (afmt . "{{Back}}"))])))
                         '(fields . (("Front" . "x") ("Back" . "y")))))))
      (should (equal (alist-get 'noteType answer) "NT A")))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-reads-the-spec-key-directly ()
  "MAJOR-B (review round 3). Measured against the bridge's own `note_create':
`_note_type_spec_from_args' reads the note type spec from `spec' first, and
only falls back to `noteTypeSpec'/`notetypeSpec'/`note_type_spec' when
`spec' is absent -- so a caller sending the spec under the plain `spec' key
(as `note_type_ensure' itself accepts) still creates and uses that note
type, rather than being ignored and falling back to whatever note type is
current."
  (emacs-anki-elisp-study-api-test--with
    (emacs-anki-elisp-dispatch
     "note_type_ensure" (list (cons 'spec '((name . "NT B") (fields . ["Front" "Back"])))))
    (let ((answer (emacs-anki-elisp-dispatch
                   "note_create"
                   (list '(deck . "Default")
                         (cons 'spec '((name . "NT A") (fields . ["Front" "Back"])
                                       (templates . [((name . "Card 1")
                                                      (qfmt . "{{Front}}")
                                                      (afmt . "{{Back}}"))])))
                         '(fields . (("Front" . "x") ("Back" . "y")))))))
      (should (equal (alist-get 'noteType answer) "NT A")))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-name-fallback-is-python-falsy-aware ()
  "MAJOR-1 (review round 4). The bridge's own `note_type_ensure' resolves a
spec's name as `spec.get(\"name\") or spec.get(\"noteType\") or
spec.get(\"notetype\") or \"\"' -- Python `or', so an explicit `name: \"\"',
`name: false' or `name: 0' is exactly as falsy as an absent `name' and falls
through to `noteType'/`notetype'.  `note_create's own implicit-name fallback
must read a spec the same way: a fix that used plain Lisp `or' would treat
`name: \"\"' as already truthy and refuse with \"requires non-empty 'name'\"
instead of falling through to `noteType'."
  (emacs-anki-elisp-study-api-test--with
    (let ((empty (emacs-anki-elisp-dispatch
                  "note_create"
                  (list '(deck . "Default")
                        (cons 'noteTypeSpec '((name . "") (noteType . "NT NCF")
                                              (fields . ["Front" "Back"])))
                        '(fields . (("Front" . "a") ("Back" . "b")))))))
      (should (equal (alist-get 'noteType empty) "NT NCF")))
    (let ((falsey (emacs-anki-elisp-dispatch
                   "note_create"
                   (list '(deck . "Default")
                         (cons 'noteTypeSpec `((name . ,:json-false) (noteType . "NT NCF2")
                                               (fields . ["Front" "Back"])))
                         '(fields . (("Front" . "a") ("Back" . "b")))))))
      (should (equal (alist-get 'noteType falsey) "NT NCF2")))
    (let ((zero (emacs-anki-elisp-dispatch
                 "note_create"
                 (list '(deck . "Default")
                       (cons 'noteTypeSpec '((name . 0) (notetype . "NT NCF3")
                                             (fields . ["Front" "Back"])))
                       '(fields . (("Front" . "a") ("Back" . "b")))))))
      (should (equal (alist-get 'noteType zero) "NT NCF3")))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-through-a-spec-moves-curmodel ()
  "MINOR-6 (review round 3). `note_create's implicit note type is made
through the very same `emacs-anki-elisp-notetype-ensure' that any other
call goes through -- see `emacs-anki-elisp-note-create' in
`emacs-anki-elisp-note.el' -- so creating or updating it through
`note_create' moves `curModel' exactly as a direct `note_type_ensure' call
would, not left on whatever note type was current before."
  (emacs-anki-elisp-study-api-test--with
    (let* ((db (emacs-anki-elisp--db))
           (basic-id (alist-get 'id (cdr (seq-find
                                          (lambda (e) (equal (alist-get 'name (cdr e)) "Basic"))
                                          (emacs-anki-elisp-db--col-json db "models"))))))
      (emacs-anki-elisp-dispatch
       "note_create"
       (list '(deck . "Default")
             (cons 'noteTypeSpec emacs-anki-elisp-study-api-test--palace-spec)
             '(fields . (("LocusName" . "Door")))))
      (should-not (equal (alist-get 'curModel (emacs-anki-elisp-db-config db)) basic-id))
      (should (equal (alist-get 'curModel (emacs-anki-elisp-db-config db))
                     (alist-get 'id (cdr (seq-find
                                          (lambda (e) (equal (alist-get 'name (cdr e))
                                                             "Memory Palace"))
                                          (emacs-anki-elisp-db--col-json db "models")))))))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-applies-spec-css-on-creation ()
  "`note_create' asks `note_type_ensure' for a brand-new note type with
`updateTemplates'/`updateCss' both off -- the bridge's own note_create does,
matching the bridge -- but that only means an already-existing note type's
text and css are left alone; a note type made new here still gets the css
the spec asked for, unlike the bridge, whose note_type_ensure gates even
the creation-time css write behind `updateCss'.  Recorded as a deliberate
difference: withholding the caller's own css from a note type nothing else
has touched looks like a bridge quirk, not a rule worth porting."
  (emacs-anki-elisp-study-api-test--with
    (let* ((spec (append emacs-anki-elisp-study-api-test--palace-spec
                         '((css . ".palace-custom {}"))))
           (answer (emacs-anki-elisp-dispatch
                    "note_create"
                    (list '(deck . "Default") '(noteType . "Memory Palace")
                          (cons 'noteTypeSpec spec)
                          '(fields . (("LocusName" . "Door"))))))
           (model (cdr (seq-find
                       (lambda (e) (equal (alist-get 'name (cdr e)) "Memory Palace"))
                       (emacs-anki-elisp-db--col-json (emacs-anki-elisp--db) "models")))))
      (should (equal (alist-get 'noteType answer) "Memory Palace"))
      (should (equal (alist-get 'css model) ".palace-custom {}")))))

(ert-deftest emacs-anki-elisp-study-api-test-note-create-does-not-touch-an-existing-note-types-text-or-css ()
  "MINOR-5/M27,M41. `note_create' asks `note_type_ensure' with
`updateTemplates'/`updateCss' both off, unconditionally -- read in
`emacs-anki-elisp-note-create' and in the bridge's own `note_create' -- so
a `noteTypeSpec' matching a note type that *already exists* with different
template text or css must leave that text and css exactly as they were,
even though the spec asked for something else.  This is the case the
brand-new-note-type test above cannot cover, since a note type nothing
else has touched yet has no prior text or css to protect."
  (emacs-anki-elisp-study-api-test--with
    (emacs-anki-elisp-dispatch
     "note_type_ensure"
     (list (cons 'spec (append emacs-anki-elisp-study-api-test--palace-spec
                               '((css . ".palace-original {}"))))))
    (let* ((changed-spec (append emacs-anki-elisp-study-api-test--palace-spec
                                 '((css . ".palace-different {}"))))
           (changed-spec (cons (car changed-spec)
                               (cons (cons 'templates
                                          [((name . "Card 1") (qfmt . "{{Concept}}")
                                            (afmt . "{{LocusName}}"))])
                                    (cdr changed-spec)))))
      (emacs-anki-elisp-dispatch
       "note_create"
       (list '(deck . "Default") '(noteType . "Memory Palace")
             (cons 'noteTypeSpec changed-spec)
             '(fields . (("LocusName" . "Door")))))
      (let ((model (cdr (seq-find
                        (lambda (e) (equal (alist-get 'name (cdr e)) "Memory Palace"))
                        (emacs-anki-elisp-db--col-json (emacs-anki-elisp--db) "models")))))
        (should (equal (alist-get 'css model) ".palace-original {}"))
        (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model))) "{{LocusName}}"))))))

(ert-deftest emacs-anki-elisp-study-api-test-a-refused-note-leaves-no-note-type ()
  "The note type and the note are one transaction: a refused note leaves neither."
  (emacs-anki-elisp-study-api-test--with
    (let ((before (caar (sqlite-select (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                       "select models from col"))))
      (should-error (emacs-anki-elisp-dispatch
                     "note_create"
                     (list '(deck . "Default") '(noteType . "Memory Palace")
                           (cons 'noteTypeSpec emacs-anki-elisp-study-api-test--palace-spec)
                           '(fields . (("Nope" . "x")))))
                    :type 'user-error)
      (should (equal (caar (sqlite-select (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                          "select models from col"))
                     before)))))

(ert-deftest emacs-anki-elisp-study-api-test-notes-delete-answers-the-count-asked ()
  "`notes_delete' answers `deleted' as the number asked for, as the bridge does,
and takes the vector `emacs-anki-image-occlusion.el' sends."
  (emacs-anki-elisp-study-api-test--with
    (should (equal (emacs-anki-elisp-dispatch "notes_delete" '((noteIds . [200 999])))
                   '((deleted . 2))))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                    "select count(*) from notes"))
               0))
    (should-error (emacs-anki-elisp-dispatch "notes_delete" '((noteIds . [])))
                  :type 'user-error)))

;;; Batches, as org push and sync send them

(ert-deftest emacs-anki-elisp-study-api-test-batches-are-served ()
  (should (emacs-anki-elisp-serves-p "notes_create_batch"))
  (should (emacs-anki-elisp-serves-p "notes_update_batch")))

(ert-deftest emacs-anki-elisp-study-api-test-a-create-batch-answers-as-the-bridge-does ()
  "Each note is made as `note_create' makes it; with continueOnError a bad one
is reported by index and the rest are still made."
  (emacs-anki-elisp-study-api-test--with
    (let* ((answer (emacs-anki-elisp-dispatch
                    "notes_create_batch"
                    '((notes . [((deck . "JP::Core") (noteType . "Basic")
                                 (fields . (("Front" . "one"))))
                                ((deck . "JP::Core") (noteType . "Basic")
                                 (fields . (("Nope" . "x"))))
                                ((deckId . 2) (noteType . "Basic")
                                 (fields . ((Front . "three"))))])
                      (continueOnError . t))))
           (results (alist-get 'results answer))
           (errors (alist-get 'errors answer)))
      (should (= (alist-get 'count answer) 2))
      (should (= (alist-get 'failed answer) 1))
      (should (equal (mapcar (lambda (r) (alist-get 'index r)) results) '(0 2)))
      (should (integerp (alist-get 'noteId (alist-get 'result (car results)))))
      (should (equal (alist-get 'index (car errors)) 1))
      (should (string-search "Nope" (alist-get 'error (car errors))))
      (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                      "select count(*) from notes"))
                 3)))))

(ert-deftest emacs-anki-elisp-study-api-test-a-batch-without-continue-stops-at-the-bad-note ()
  "Without continueOnError the first failure is raised, as the bridge raises it;
notes made before it stay made."
  (emacs-anki-elisp-study-api-test--with
    (should-error (emacs-anki-elisp-dispatch
                   "notes_create_batch"
                   '((notes . [((deckId . 2) (noteType . "Basic") (fields . (("Front" . "a"))))
                               ((deckId . 2) (noteType . "Basic") (fields . (("Nope" . "b"))))
                               ((deckId . 2) (noteType . "Basic") (fields . (("Front" . "c"))))]))))
    (should (= (caar (sqlite-select (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                    "select count(*) from notes"))
               2))
    (should-error (emacs-anki-elisp-dispatch "notes_create_batch" '((notes . [])))
                  :type 'user-error)))

(ert-deftest emacs-anki-elisp-study-api-test-an-update-batch-answers-as-the-bridge-does ()
  "Each entry is `note_update'; results carry index, noteId and updated."
  (emacs-anki-elisp-study-api-test--with
    (let ((answer (emacs-anki-elisp-dispatch
                   "notes_update_batch"
                   '((notes . [((noteId . 200) (fields . (("Front" . "changed"))))
                               ((noteId . 999) (fields . (("Front" . "x"))))])
                     (continueOnError . t)))))
      (should (= (alist-get 'count answer) 1))
      (should (= (alist-get 'failed answer) 1))
      (should (equal (car (alist-get 'results answer))
                     '((index . 0) (noteId . 200) (updated . t))))
      (should (equal (alist-get 'index (car (alist-get 'errors answer))) 1))
      (should (equal (car (split-string
                           (caar (sqlite-select (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                                                "select flds from notes where id = 200"))
                           (string 31)))
                     "changed")))))

(ert-deftest emacs-anki-elisp-study-api-test-browser-card-answers-as-the-bridge-does ()
  "`browser_card' carries every member the bridge's does, with the same values
for what this collection holds: the deck by name, the queue, fields keyed by
symbol the way the bridge's decoded object is, and the marked flag read off
the note's tags."
  (emacs-anki-elisp-study-api-test--with
    (let ((card (emacs-anki-elisp-dispatch "browser_card" '((cardId . 100)))))
      (dolist (key '(cardId noteId deck queue cardType clozeIndex noteType
                            typedAnswerRequired typedAnswerPrompt
                            typedAnswerExpected flag marked leech fields tags
                            front back questionAudio answerAudio
                            replayQuestionAudioOnAnswer))
        (should (assq key card)))
      (should (equal (alist-get 'cardId card) 100))
      (should (equal (alist-get 'noteId card) 200))
      (should (equal (alist-get 'deck card) "JP::Core"))
      (should (equal (alist-get 'queue card) 0))
      (should (equal (alist-get 'noteType card) "Basic"))
      (should (equal (alist-get 'cardType card) "basic"))
      (should (equal (alist-get 'fields card) '((Front . "front") (Back . "back"))))
      (should (equal (alist-get 'tags card) '("marked")))
      (should (eq (alist-get 'marked card) t))
      (should-not (alist-get 'leech card))
      (should (equal (alist-get 'flag card) 0))
      (should (string-search "front" (alist-get 'front card)))
      (should (string-search "back" (alist-get 'back card))))))

(ert-deftest emacs-anki-elisp-study-api-test-browser-card-refuses-an-unknown-card ()
  "A card id nothing holds is refused with Anki's own `No such card' wording,
which is what AnkiConnect's `cardsInfo' recognises as a missing card."
  (emacs-anki-elisp-study-api-test--with
    (let ((err (should-error (emacs-anki-elisp-dispatch
                              "browser_card" '((cardId . 424242)))
                             :type 'user-error)))
      (should (string-search "No such card" (error-message-string err))))
    (should-error (emacs-anki-elisp-dispatch "browser_card" nil)
                  :type 'user-error)))

(provide 'emacs-anki-elisp-study-api-test)
;;; emacs-anki-elisp-study-api-test.el ends here
