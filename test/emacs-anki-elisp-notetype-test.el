;;; emacs-anki-elisp-notetype-test.el --- Making a note type -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-native-note-type-ensure.allium
;; Spec:     docs/specs/2026-09-15-native-note-type-ensure-design.md

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-notetype-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-notetype-test--root)))
(require 'emacs-anki-elisp-notetype)
(require 'emacs-anki-elisp-fixture)

(defmacro emacs-anki-elisp-notetype-test--with (db &rest body)
  "Bind DB to a fixture collection with a Basic note type and scm 555."
  (declare (indent 1))
  `(let* ((path (emacs-anki-elisp-fixture-make 11 "{\"curModel\":7}"))
          (,db (emacs-anki-elisp-db-open path)))
     (unwind-protect
         (progn
           (sqlite-execute (emacs-anki-elisp-db-handle ,db) "update col set scm = 555")
           ,@body)
       (emacs-anki-elisp-db-close ,db)
       (when (file-exists-p path) (delete-file path)))))

(defconst emacs-anki-elisp-notetype-test--palace
  '((name . "Memory Palace")
    (type . "basic")
    (fields . ["LocusName" "PalaceName" "Concept"])
    (templates . [((name . "Card 1")
                   (qfmt . "{{#Concept}}{{LocusName}}{{/Concept}}")
                   (afmt . "{{FrontSide}}<hr id=answer>{{Concept}}"))])
    (css . ".palace {}"))
  "A spec shaped like the one `emacs-anki-palace-note-type-spec' sends.")

(defun emacs-anki-elisp-notetype-test--model (db name)
  (cdr (seq-find (lambda (entry) (equal (alist-get 'name (cdr entry)) name))
                 (emacs-anki-elisp-db--col-json db "models"))))

(defun emacs-anki-elisp-notetype-test--scm (db)
  (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select scm from col")))

(ert-deftest emacs-anki-elisp-notetype-test-creates-a-missing-note-type-as-anki-writes ()
  "The row has every key Anki writes, in the types it writes them."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db emacs-anki-elisp-notetype-test--palace :now 1000))
           (model (emacs-anki-elisp-notetype-test--model db "Memory Palace"))
           (field (car (alist-get 'flds model)))
           (template (car (alist-get 'tmpls model))))
      (should (equal (plist-get answer :created) t))
      (should (equal (plist-get answer :field-count) 3))
      (should (equal (plist-get answer :template-count) 1))
      (should (equal (sort (mapcar (lambda (e) (symbol-name (car e))) model) #'string<)
                     '("css" "did" "flds" "id" "latexPost" "latexPre" "latexsvg" "mod"
                       "name" "originalStockKind" "req" "sortf" "tmpls" "type" "usn")))
      (should (equal (sort (mapcar (lambda (e) (symbol-name (car e))) field) #'string<)
                     '("collapsed" "description" "excludeFromSearch" "font" "id" "name"
                       "ord" "plainText" "preventDeletion" "rtl" "size" "sticky" "tag")))
      (should (equal (sort (mapcar (lambda (e) (symbol-name (car e))) template) #'string<)
                     '("afmt" "bafmt" "bfont" "bqfmt" "bsize" "did" "id" "name" "ord" "qfmt")))
      (should (equal (alist-get 'req model) '((0 "all" (0 2)))))
      (should (equal (alist-get 'usn model) -1))
      (should (equal (alist-get 'mod model) 1000))
      (should (equal (alist-get 'type model) 0))
      (should (equal (alist-get 'css model) ".palace {}"))
      (should (eq (alist-get 'did model) :null))
      (should (eq (alist-get 'latexsvg model) :false))
      (should (equal (alist-get 'font field) "Arial"))
      (should (equal (alist-get 'size field) 20))
      (should (eq (alist-get 'tag field) :null))
      (should (integerp (alist-get 'id field)))
      (should (equal (mapcar (lambda (f) (alist-get 'ord f)) (alist-get 'flds model)) '(0 1 2)))
      (should (equal (alist-get 'curModel (emacs-anki-elisp-db-config db))
                     (alist-get 'id model)))
      ;; An ordinary change: no full sync.
      (should (= (emacs-anki-elisp-notetype-test--scm db) 555)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-matching-note-type-is-left-alone ()
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((before (emacs-anki-elisp-db--col-json db "models")))
      (should-not (plist-get (emacs-anki-elisp-notetype-ensure
                              db emacs-anki-elisp-notetype-test--palace :now 2000)
                             :updated))
      (should (equal (emacs-anki-elisp-db--col-json db "models") before)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-name-matches-ignoring-case ()
  "A spec whose name differs only in case finds the note type already there.
The bridge looks it up with `models.by_name', which Anki matches ignoring
case -- measured: `basic' and `BASIC' both find `Basic'."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((count (length (emacs-anki-elisp-db--col-json db "models")))
          (answer (emacs-anki-elisp-notetype-ensure
                   db (cons '(name . "memory PALACE")
                            (cdr emacs-anki-elisp-notetype-test--palace))
                   :now 2000)))
      (should-not (plist-get answer :created))
      (should (equal (plist-get answer :field-count) 3))
      (should (= (length (emacs-anki-elisp-db--col-json db "models")) count)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-case-only-match-renames-the-stored-type ()
  "The bridge sets `model[\"name\"]' to the spec's own spelling whenever it
differs from the matched note type's -- measured by calling the bridge's own
`note_type_ensure' (not `update_dict', which the bridge never calls): the
stored name takes the spec's case, `usn' becomes -1, `col.scm' does not move
for a name-only change, and `curModel' moves to this note type, because the
bridge's `_models_commit_note_type' reaches `models.save' for any written
update, the same as it does for a template-text or css change."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db (cons '(name . "memory PALACE")
                            (cdr emacs-anki-elisp-notetype-test--palace))
                    :now 2000)))
      (should (equal (plist-get answer :name) "memory PALACE"))
      (should (plist-get answer :updated))
      (let ((model (emacs-anki-elisp-notetype-test--model db "memory PALACE")))
        (should (equal (alist-get 'name model) "memory PALACE"))
        (should (equal (alist-get 'usn model) -1))
        (should (= (emacs-anki-elisp-notetype-test--scm db) 555))
        (should (equal (alist-get 'curModel (emacs-anki-elisp-db-config db))
                       (alist-get 'id model)))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-case-only-rename-moves-curmodel-off-a-different-current-type ()
  "MINOR-6 (review round 3). The existing
`a-case-only-match-renames-the-stored-type' test only ever creates the one
note type it then renames, so `curModel' already points at it before the
rename -- the assertion that `curModel' ends up there proves nothing about
whether the rename actually *moved* it.  This test creates a second note
type after the first (making it current), then renames the *first* by a
case-only match and checks `curModel' actually moves off the second and
onto the first, the way any other written change does."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((palace-id (alist-get 'id (emacs-anki-elisp-notetype-test--model db "Memory Palace"))))
      (emacs-anki-elisp-notetype-ensure
       db '((name . "NT Other") (fields . ["Front" "Back"])) :now 1500)
      (should-not (equal (alist-get 'curModel (emacs-anki-elisp-db-config db)) palace-id))
      (emacs-anki-elisp-notetype-ensure
       db (cons '(name . "memory PALACE") (cdr emacs-anki-elisp-notetype-test--palace))
       :now 2000)
      (should (equal (alist-get 'curModel (emacs-anki-elisp-db-config db)) palace-id)))))

(ert-deftest emacs-anki-elisp-notetype-test-an-update-that-writes-something-moves-curmodel ()
  "Measured against the bridge (`note_type_ensure', which reaches
`models.save' on any written change): updating a note type that is not the
current one -- even by name or css alone, with no schema change -- moves
`curModel' to it, the same way creating one does."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure
     db '((name . "NT A") (fields . ["Front" "Back"])) :now 1000)
    (let* ((a-id (alist-get 'id (emacs-anki-elisp-notetype-test--model db "NT A"))))
      (emacs-anki-elisp-notetype-ensure
       db '((name . "NT B") (fields . ["Front" "Back"])) :now 1000)
      ;; curModel now points at NT B, not NT A.
      (should-not (equal (alist-get 'curModel (emacs-anki-elisp-db-config db)) a-id))
      (emacs-anki-elisp-notetype-ensure
       db '((name . "NT A") (fields . ["Front" "Back"]) (css . ".changed {}")) :now 2000)
      (should (equal (alist-get 'curModel (emacs-anki-elisp-db-config db)) a-id)))))

(ert-deftest emacs-anki-elisp-notetype-test-an-update-that-writes-nothing-leaves-curmodel ()
  "Measured against the bridge: calling `note_type_ensure' again with a spec
that changes nothing (`:updated' nil) never reaches `models.save', so
`curModel' is left exactly where it was."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure
     db '((name . "NT A") (fields . ["Front" "Back"]) (css . ".x {}")) :now 1000)
    (emacs-anki-elisp-notetype-ensure
     db '((name . "NT B") (fields . ["Front" "Back"])) :now 1000)
    (let ((cur-before (alist-get 'curModel (emacs-anki-elisp-db-config db))))
      (should-not (plist-get
                   (emacs-anki-elisp-notetype-ensure
                    db '((name . "NT A") (fields . ["Front" "Back"]) (css . ".x {}")) :now 2000)
                   :updated))
      (should (equal (alist-get 'curModel (emacs-anki-elisp-db-config db)) cur-before)))))

(ert-deftest emacs-anki-elisp-notetype-test-updates-template-text-and-css ()
  "Text and css change, req follows, the row is unsent, and the schema stays."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    ;; As if a sync had sent it, so the update has to mark it unsent again.
    (emacs-anki-elisp-db-set-col-json
     db "models" (mapcar (lambda (entry)
                           (let ((row (copy-tree (cdr entry))))
                             (setf (alist-get 'usn row) 5)
                             (cons (car entry) row)))
                         (emacs-anki-elisp-db--col-json db "models" 'array)))
    (let ((changed (copy-tree emacs-anki-elisp-notetype-test--palace t)))
      (setf (alist-get 'qfmt (aref (alist-get 'templates changed) 0)) "{{PalaceName}}")
      (setf (alist-get 'css changed) ".changed {}")
      (should (plist-get (emacs-anki-elisp-notetype-ensure db changed :now 2000) :updated))
      (let ((model (emacs-anki-elisp-notetype-test--model db "Memory Palace")))
        (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model))) "{{PalaceName}}"))
        (should (equal (alist-get 'css model) ".changed {}"))
        (should (equal (alist-get 'req model) '((0 "any" (1)))))
        (should (equal (alist-get 'mod model) 2000))
        (should (equal (alist-get 'usn model) -1))
        (should (= (emacs-anki-elisp-notetype-test--scm db) 555)))
      (setf (alist-get 'qfmt (aref (alist-get 'templates changed) 0)) "{{Concept}}")
      (emacs-anki-elisp-notetype-ensure db changed :now 3000 :update-templates nil :update-css nil)
      (should (equal (alist-get 'qfmt (car (alist-get 'tmpls (emacs-anki-elisp-notetype-test--model
                                                              db "Memory Palace"))))
                     "{{PalaceName}}")))))

(ert-deftest emacs-anki-elisp-notetype-test-refuses-a-schema-change ()
  "A field or template the existing note type lacks is refused, naming it."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((before (emacs-anki-elisp-db--col-json db "models"))
          (wider (copy-tree emacs-anki-elisp-notetype-test--palace t)))
      (setf (alist-get 'fields wider) ["LocusName" "PalaceName" "Concept" "Symbol"])
      (let ((err (should-error (emacs-anki-elisp-notetype-ensure db wider :now 2000)
                               :type 'user-error)))
        (should (string-search "Symbol" (error-message-string err)))
        (should (string-search "full sync" (error-message-string err))))
      (should (equal (emacs-anki-elisp-db--col-json db "models") before))
      (should (= (emacs-anki-elisp-notetype-test--scm db) 555)))))

(ert-deftest emacs-anki-elisp-notetype-test-refuses-a-schema-change-by-raw-field-name ()
  "MAJOR-A (review round 3). Measured against the bridge's own
`note_type_ensure': its schema-change detection is `field_name not in
known_fields', where `field_name' is only `.strip()'d, not run through
`NoteField::fix_name' -- so a spec field `Front:' is not the same raw string
as the existing `Front' field, and the bridge treats it as a genuinely new
field (silently adding it, a schema change the bridge does not guard
against).  A fix that compared the *fixed* spec name (`Front:' fixed strips
the colon to `Front') against the existing fixed names would wrongly find a
match and let the change through unrefused."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "NT F9") (fields . ["Front" "Back"])) :now 1000)
    (let ((before (emacs-anki-elisp-db--col-json db "models")))
      (let ((err (should-error (emacs-anki-elisp-notetype-ensure
                                db '((name . "NT F9") (fields . ["Front:" "Back"])) :now 2000)
                               :type 'user-error)))
        (should (string-search "Front:" (error-message-string err))))
      (should (equal (emacs-anki-elisp-db--col-json db "models") before)))))

(ert-deftest emacs-anki-elisp-notetype-test-refuses-a-schema-change-by-raw-template-name ()
  "MAJOR-A (review round 3). Measured against the bridge's own
`note_type_ensure': `template_by_name' is keyed by the raw, only-`.strip()'d
template name -- so a spec template named `\"Card 1\"' (with literal quote
characters) is not the same raw string as the existing `Card 1' template,
and the bridge treats it as a new card (`Card 1+' once Anki uniquifies it),
a schema change.  A fix that matched the *fixed* spec template name (quotes
stripped, so `\"Card 1\"' fixes to `Card 1') against the existing template's
name would wrongly find a match and silently overwrite its `qfmt' instead of
refusing."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure
     db '((name . "NT A") (fields . ["Front" "Back"])
          (templates . [((name . "Card 1") (qfmt . "{{Front}}") (afmt . "{{Back}}"))]))
     :now 1000)
    (let ((before (emacs-anki-elisp-db--col-json db "models")))
      (let ((err (should-error
                  (emacs-anki-elisp-notetype-ensure
                   db '((name . "NT A") (fields . ["Front" "Back"])
                        (templates . [((name . "\"Card 1\"") (qfmt . "<i>{{Front}}</i>")
                                       (afmt . "{{Back}}"))]))
                   :now 2000)
                  :type 'user-error)))
        (should (string-search "Card 1" (error-message-string err))))
      (should (equal (emacs-anki-elisp-db--col-json db "models") before)))))

(ert-deftest emacs-anki-elisp-notetype-test-refuses-templates-anki-refuses ()
  (emacs-anki-elisp-notetype-test--with db
    (dolist (templates (list [((name . "Card 1") (qfmt . "no field") (afmt . "x"))]
                             [((name . "Card 1") (qfmt . "{{A}}") (afmt . "x"))
                              ((name . "Card 2") (qfmt . "{{A}}") (afmt . "y"))]))
      (should-error (emacs-anki-elisp-notetype-ensure
                     db `((name . "Bad") (fields . ["A"]) (templates . ,templates)))
                    :type 'user-error))
    (should-not (emacs-anki-elisp-notetype-test--model db "Bad"))))

(ert-deftest emacs-anki-elisp-notetype-test-only-the-first-cloze-card-needs-the-filter ()
  "rslib's `ensure_cloze_if_cloze_notetype' looks at `parsed_templates.first()'
only: a second card with no `cloze:' filter is accepted."
  (emacs-anki-elisp-notetype-test--with db
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db `((name . "Cloze Two") (type . "cloze") (fields . ["Text" "Extra"])
                        (templates . [((name . "Card 1") (qfmt . "{{cloze:Text}}")
                                       (afmt . "{{cloze:Text}}"))
                                      ((name . "Card 2") (qfmt . "{{Extra}}")
                                       (afmt . "{{Extra}}"))])))))
      (should (plist-get answer :created))
      (should (equal (plist-get answer :template-count) 2)))))

(ert-deftest emacs-anki-elisp-notetype-test-field-names-are-fixed-like-anki ()
  "`NoteField::fix_name' strips `:', `{', `}', `\"' anywhere, and a leading
run of `#', `/', `^' and whitespace -- so a field spelled to look like a
template directive still becomes an ordinary field a template can reference."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "Fixed Fields") (fields . ["a:b" "#x" "{y}" "#Front"])
                         (templates . [((name . "Card 1") (qfmt . "{{Front}}")
                                        (afmt . "{{ab}} {{x}} {{y}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "Fixed Fields")))
      (should (plist-get answer :created))
      (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                     '("ab" "x" "y" "Front"))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-field-name-that-fixes-to-empty-is-refused ()
  "A field named only `#', `/', `^' or whitespace fixes to nothing and is
refused by name, as Anki refuses it -- it is not silently dropped."
  (emacs-anki-elisp-notetype-test--with db
    (let ((err (should-error (emacs-anki-elisp-notetype-ensure
                              db '((name . "Bad Field") (fields . ["Front" "###"])))
                             :type 'user-error)))
      (should (string-search "###" (error-message-string err))))
    (should-not (emacs-anki-elisp-notetype-test--model db "Bad Field"))))

(ert-deftest emacs-anki-elisp-notetype-test-template-names-are-fixed-and-deduped ()
  "`CardTemplate::fix_name' only strips `\"'; template names are then made
unique ignoring case, the same way field names are, so `Card' and `card'
cannot coexist and a duplicate name earns a `+'."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "Dup Templates") (fields . ["Front" "Back"])
                         (templates . [((name . "Card") (qfmt . "{{Front}}") (afmt . "{{Back}}"))
                                       ((name . "card") (qfmt . "{{Back}}") (afmt . "{{Front}}"))])))
                   )
           (model (emacs-anki-elisp-notetype-test--model db "Dup Templates")))
      (should (equal (plist-get answer :template-count) 2))
      (should (equal (mapcar (lambda (tm) (alist-get 'name tm)) (alist-get 'tmpls model))
                     '("Card" "card+"))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-quote-only-template-name-is-refused ()
  "A template name that is only quote characters fixes to empty and is
refused -- Anki's `CardTemplate::fix_name' errors \"contains only quotes\"
rather than the name (and the template) silently vanishing."
  (emacs-anki-elisp-notetype-test--with db
    (should-error (emacs-anki-elisp-notetype-ensure
                   db '((name . "Quote Only")
                        (fields . ["Front" "Back"])
                        (templates . [((name . "\"\"") (qfmt . "{{Front}}") (afmt . "{{Back}}"))])))
                  :type 'user-error)
    (should-not (emacs-anki-elisp-notetype-test--model db "Quote Only"))))

(ert-deftest emacs-anki-elisp-notetype-test-refusal-names-only-what-actually-changed ()
  "\"its kind\" is named only when the kind actually differs -- repeating the
note type's own `type' alongside a missing field must not add it."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((wider (copy-tree emacs-anki-elisp-notetype-test--palace t)))
      (setf (alist-get 'fields wider) ["LocusName" "PalaceName" "Concept" "Symbol"])
      (setf (alist-get 'type wider) "basic")
      (let ((err (should-error (emacs-anki-elisp-notetype-ensure db wider :now 2000)
                               :type 'user-error)))
        (should (string-search "Symbol" (error-message-string err)))
        (should-not (string-search "its kind" (error-message-string err)))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-kind-change-is-refused ()
  "Turning Basic into Cloze is a schema change; refused, naming it."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((clozed (copy-tree emacs-anki-elisp-notetype-test--palace t)))
      (setf (alist-get 'type clozed) "cloze")
      (let ((err (should-error (emacs-anki-elisp-notetype-ensure db clozed :now 2000)
                               :type 'user-error)))
        (should (string-search "its kind" (error-message-string err)))))))

(ert-deftest emacs-anki-elisp-notetype-test-afmt-updates-too ()
  "The update loop brings both `qfmt' and `afmt' up to the spec."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((changed (copy-tree emacs-anki-elisp-notetype-test--palace t)))
      (setf (alist-get 'afmt (aref (alist-get 'templates changed) 0)) "{{PalaceName}}")
      (should (plist-get (emacs-anki-elisp-notetype-ensure db changed :now 2000) :updated))
      (should (equal (alist-get 'afmt (car (alist-get 'tmpls (emacs-anki-elisp-notetype-test--model
                                                              db "Memory Palace"))))
                     "{{PalaceName}}")))))

(ert-deftest emacs-anki-elisp-notetype-test-an-invalid-update-writes-nothing ()
  "The updated text is checked before it is written, and the refusal leaves
the stored note type exactly as it was."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
    (let ((before (emacs-anki-elisp-db--col-json db "models"))
          (bad (copy-tree emacs-anki-elisp-notetype-test--palace t)))
      (setf (alist-get 'qfmt (aref (alist-get 'templates bad) 0)) "no field here")
      (should-error (emacs-anki-elisp-notetype-ensure db bad :now 2000) :type 'user-error)
      (should (equal (emacs-anki-elisp-db--col-json db "models") before)))))

(ert-deftest emacs-anki-elisp-notetype-test-duplicate-fronts-with-the-card-tag-are-allowed ()
  "`{{Card}}' in the question is `ensure_template_fronts_unique''s one
exception: two cards may share it even with an identical `qfmt'."
  (emacs-anki-elisp-notetype-test--with db
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db `((name . "Card Tag") (fields . ["Front" "Back"])
                        (templates . [((name . "Card 1") (qfmt . "{{Front}}{{Card}}") (afmt . "x"))
                                      ((name . "Card 2") (qfmt . "{{Front}}{{Card}}") (afmt . "y"))])))))
      (should (equal (plist-get answer :template-count) 2)))))

(ert-deftest emacs-anki-elisp-notetype-test-creating-or-updating-touches-the-collection ()
  "A written note type advances `col.mod', the change Anki watches for."
  (emacs-anki-elisp-notetype-test--with db
    (let ((mod0 (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select mod from col"))))
      (emacs-anki-elisp-notetype-ensure db emacs-anki-elisp-notetype-test--palace :now 1000)
      (let ((mod1 (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select mod from col"))))
        (should (> mod1 mod0))
        (let ((changed (copy-tree emacs-anki-elisp-notetype-test--palace t)))
          (setf (alist-get 'css changed) ".touch-again {}")
          (emacs-anki-elisp-notetype-ensure db changed :now 2000)
          (let ((mod2 (caar (sqlite-select (emacs-anki-elisp-db-handle db) "select mod from col"))))
            (should (> mod2 mod1))))))))

(ert-deftest emacs-anki-elisp-notetype-test-defaults-match-anki-s-measured-values ()
  "The constants a new note type is written with, measured from Anki
26.08.1's `models.new'/`add_dict': default css verbatim, `sortf' 0,
`originalStockKind' 1, and ids in the signed 64-bit range Anki draws from."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure
     db '((name . "Plain New") (fields . ["Front" "Back"])) :now 1000)
    (let* ((model (emacs-anki-elisp-notetype-test--model db "Plain New"))
           (field (car (alist-get 'flds model)))
           (template (car (alist-get 'tmpls model))))
      (should (equal (alist-get 'css model)
                     ".card {\n    font-family: arial;\n    font-size: 20px;\n\
    line-height: 1.5;\n    text-align: center;\n    color: black;\n\
    background-color: white;\n}\n"))
      (should (equal (alist-get 'sortf model) 0))
      (should (equal (alist-get 'originalStockKind model) 1))
      (should (<= (- (expt 2 63)) (alist-get 'id field) (1- (expt 2 63))))
      (should (<= (- (expt 2 63)) (alist-get 'id template) (1- (expt 2 63)))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-fields-value-that-is-a-string-is-refused ()
  "MINOR-3 (review round 3). Measured against the bridge's own
`note_type_ensure': `raw_fields = spec.get(\"fields\")' is refused with
\"note type spec requires non-empty 'fields' list\" unless it `isinstance(...,
list)' -- a JSON *string* value, such as `\"Front\"' instead of `[\"Front\"]',
is not a list and is refused with that same message.  `append', which
`--parse-spec' used to normalize a vector or list of fields into a list,
also accepts a string as a sequence and silently explodes it into a list of
character codes -- `\"ab\"' became two fields literally named `97' and `98',
not refused."
  (emacs-anki-elisp-notetype-test--with db
    (let ((err (should-error (emacs-anki-elisp-notetype-ensure
                              db '((name . "NT F8") (fields . "Front")))
                             :type 'user-error)))
      (should (string-search "non-empty" (error-message-string err)))
      (should (string-search "fields" (error-message-string err))))
    (should-not (emacs-anki-elisp-notetype-test--model db "NT F8"))))

(ert-deftest emacs-anki-elisp-notetype-test-a-falsy-field-item-is-dropped-like-python-or ()
  "MINOR-3 (review round 3). The bridge's field loop builds each field name
with `field_name = str(raw_field or \"\").strip()' -- Python `or', under
which `0' is falsy, so a fields list item of `0' contributes nothing, the
same as `None' or `\"\"' already do, rather than becoming a field literally
named `0'."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "NT F6") (fields . [0 nil "" "Front" "Back"]))))
           (model (emacs-anki-elisp-notetype-test--model db "NT F6")))
      (should (equal (plist-get answer :field-count) 2))
      (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                     '("Front" "Back"))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-non-alist-template-row-is-skipped-not-a-crash ()
  "MINOR-3 (review round 3). Measured against the bridge's own
`note_type_ensure': a `templates' row that is not a JSON object (a bare
string, say) fails its own `isinstance(row, dict)' guard and is skipped
with `continue', not refused -- the rest of the spec still creates the note
type.  `--raw-templates' called `alist-get' directly on every row, which
signals `wrong-type-argument' for anything that is not a list at all,
crashing instead of skipping."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "NT T9") (fields . ["Front" "Back"])
                         (templates . ["junk" ((name . "Card 1") (qfmt . "{{Front}}")
                                               (afmt . "{{Back}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "NT T9")))
      (should (plist-get answer :created))
      (should (equal (plist-get answer :template-count) 1))
      (should (equal (alist-get 'name (car (alist-get 'tmpls model))) "Card 1")))))

(ert-deftest emacs-anki-elisp-notetype-test-validates-the-spec-as-the-bridge-does ()
  (emacs-anki-elisp-notetype-test--with db
    (should-error (emacs-anki-elisp-notetype-ensure db '((fields . ["A"]))) :type 'user-error)
    (should-error (emacs-anki-elisp-notetype-ensure db '((name . "X") (fields . []))) :type 'user-error)
    (let ((answer (emacs-anki-elisp-notetype-ensure db '((name . "Plain \"Q\"") (fields . ["Front" "Back" "front"])))))
      (should (equal (plist-get answer :name) "Plain Q"))
      (let ((model (emacs-anki-elisp-notetype-test--model db "Plain Q")))
        (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                       '("Front" "Back" "front+")))
        ;; No templates given: one {{Front}} card, as the bridge defaults.
        (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model))) "{{Front}}"))))))

(ert-deftest emacs-anki-elisp-notetype-test-an-exact-duplicate-field-name-is-dropped ()
  "The bridge's own field loop keeps a Python `set' of names already added
and skips a name already in it (`field_name not in known_fields'), so a
byte-for-byte repeated name in the spec's `fields' never reaches Anki's own
`ensure_names_unique' at all -- it is dropped, not `+'-suffixed.  Only a
same-fold-case, differently-spelled repeat (already covered above) reaches
Anki and earns the `+'."
  (emacs-anki-elisp-notetype-test--with db
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db '((name . "Exact Dup") (fields . ["Front" "Back" "Front"])))))
      (should (equal (plist-get answer :field-count) 2))
      (let ((model (emacs-anki-elisp-notetype-test--model db "Exact Dup")))
        (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                       '("Front" "Back")))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-quote-only-name-is-refused ()
  "Measured against the bridge: a name that is nothing but quote characters
(`\"\"') survives the bridge's own `.strip()' presence check (it is not
whitespace), but Anki itself refuses it -- \"Empty notetype name\" -- once
`prepare_for_update' strips the quotes and finds nothing left.  A fix that
only checked emptiness before quote-stripping (the bridge-parity check for
a whitespace-only name) would let this one through and silently create a
note type with an empty name."
  (emacs-anki-elisp-notetype-test--with db
    (should-error (emacs-anki-elisp-notetype-ensure
                   db '((name . "\"\"") (fields . ["Front" "Back"])))
                  :type 'user-error)
    (should-not (emacs-anki-elisp-notetype-test--model db ""))))

(ert-deftest emacs-anki-elisp-notetype-test-a-whitespace-only-name-is-refused ()
  "Measured against the bridge: `note_type_name = str(...).strip()' happens
before the bridge ever checks for a note type, so a name that is nothing
but whitespace refuses with the same message an absent name gets, rather
than creating a note type named by its raw spaces."
  (emacs-anki-elisp-notetype-test--with db
    (let ((err (should-error (emacs-anki-elisp-notetype-ensure
                              db '((name . "   ") (fields . ["Front" "Back"])))
                             :type 'user-error)))
      (should (string-search "non-empty" (error-message-string err))))
    (should-not (emacs-anki-elisp-notetype-test--model db "   "))))

(ert-deftest emacs-anki-elisp-notetype-test-a-padded-name-is-trimmed-and-reuses ()
  "Measured against the bridge: its own `.strip()' on the name happens before
`models.by_name' is even called, so leading/trailing whitespace around an
otherwise-matching name finds and updates the existing note type instead of
creating a second one padded with spaces."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "NT WS") (fields . ["Front" "Back"])))
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db '((name . " NT WS ") (fields . ["Front" "Back"]) (css . ".ws {}")))))
      (should-not (plist-get answer :created))
      (should (equal (plist-get answer :name) "NT WS")))
    (should-not (emacs-anki-elisp-notetype-test--model db " NT WS "))
    (should (equal (alist-get 'css (emacs-anki-elisp-notetype-test--model db "NT WS")) ".ws {}"))
    (should (= (length (emacs-anki-elisp-db--col-json db "models")) 2))))

(ert-deftest emacs-anki-elisp-notetype-test-a-padded-accented-name-is-trimmed ()
  "The same `.strip()' parity, on a name that also needs NFC and has no
quotes to strip -- so the padding is the only thing being measured here."
  (emacs-anki-elisp-notetype-test--with db
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db '((name . " Café X ") (fields . ["Front" "Back"])))))
      (should (equal (plist-get answer :name) "Café X")))
    (should (emacs-anki-elisp-notetype-test--model db "Café X"))
    (should-not (emacs-anki-elisp-notetype-test--model db " Café X "))))

(ert-deftest emacs-anki-elisp-notetype-test-a-unit-separator-padded-name-is-trimmed-and-reuses ()
  "MINOR-1 (review round 3). Measured against the bridge's own
`note_type_ensure': `note_type_name = str(...).strip()' is Python's own
`str.strip()', whose whitespace set is Unicode `char::is_whitespace' *plus*
the C0 control characters U+001C-U+001F (File/Group/Record/Unit
Separator, which have the Unicode bidirectional class `B' Python's
`str.isspace()' also treats as whitespace) -- not just the Rust
`char::is_whitespace' set `emacs-anki-elisp-template-trim' strips.  A name
padded with U+001F must trim to the same, unpadded name and reuse the
existing note type, exactly as ordinary space padding already does; a fix
that only widened the Rust-whitespace-based trim's own call sites would
still leave this specific gap open."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "NT US") (fields . ["Front" "Back"])))
    (let* ((padded (concat (string ?\x1f) "NT US"))
           (answer (emacs-anki-elisp-notetype-ensure
                    db `((name . ,padded) (fields . ["Front" "Back"]) (css . ".us {}")))))
      (should (equal (plist-get answer :name) "NT US"))
      (should-not (plist-get answer :created))
      (should (= (length (emacs-anki-elisp-db--col-json db "models")) 2))
      (should (emacs-anki-elisp-notetype-test--model db "NT US"))
      (should-not (emacs-anki-elisp-notetype-test--model db padded)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-file-separator-padded-name-is-trimmed-and-reuses ()
  "MINOR-6 (review round 4), mutation-survivor coverage. The test above pads
only with U+001F; a mutant dropping U+001C alone from
`emacs-anki-elisp-notetype--python-whitespace' (keeping U+001D-U+001F)
survived every existing test in this suite, because none padded with
U+001C by itself.  Measured against the bridge: `str(chr(0x1c)).isspace()'
is true in Python, so a name padded with the File Separator alone must
trim and reuse the existing note type exactly as U+001F padding does."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "NT FS") (fields . ["Front" "Back"])))
    (let* ((padded (concat (string ?\x1c) "NT FS"))
           (answer (emacs-anki-elisp-notetype-ensure
                    db `((name . ,padded) (fields . ["Front" "Back"]) (css . ".fs {}")))))
      (should (equal (plist-get answer :name) "NT FS"))
      (should-not (plist-get answer :created))
      (should (= (length (emacs-anki-elisp-db--col-json db "models")) 2))
      (should (emacs-anki-elisp-notetype-test--model db "NT FS"))
      (should-not (emacs-anki-elisp-notetype-test--model db padded)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-record-separator-padded-name-is-trimmed-and-reuses ()
  "MINOR-6 (review round 4), mutation-survivor coverage. A mutant dropping
U+001E alone from `emacs-anki-elisp-notetype--python-whitespace' (keeping
U+001C, U+001D and U+001F) survived every existing test, because none
padded with U+001E by itself.  Measured against the bridge:
`str(chr(0x1e)).isspace()' is true in Python, so a name padded with the
Record Separator alone must trim and reuse the existing note type exactly
as U+001F padding does."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "NT RS") (fields . ["Front" "Back"])))
    (let* ((padded (concat (string ?\x1e) "NT RS"))
           (answer (emacs-anki-elisp-notetype-ensure
                    db `((name . ,padded) (fields . ["Front" "Back"]) (css . ".rs {}")))))
      (should (equal (plist-get answer :name) "NT RS"))
      (should-not (plist-get answer :created))
      (should (= (length (emacs-anki-elisp-db--col-json db "models")) 2))
      (should (emacs-anki-elisp-notetype-test--model db "NT RS"))
      (should-not (emacs-anki-elisp-notetype-test--model db padded)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-unit-separator-padded-field-name-matches-raw ()
  "MINOR-1 (review round 3), the same Python-vs-Rust whitespace gap reached
through `--raw-field-name': an update spec field padded with U+001F must
raw-trim to the same name an existing field already has, so the update
path (MAJOR-A's raw-name comparison) recognizes it as the same field
rather than refusing it as a schema change."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "NT USF") (fields . ["Front" "Back"])))
    (should (plist-get
             (emacs-anki-elisp-notetype-ensure
              db `((name . "NT USF")
                   (fields . [,(concat (string ?\x1f) "Front") "Back"])
                   (css . ".usf {}")))
             :updated))
    (should (equal (mapcar (lambda (f) (alist-get 'name f))
                           (alist-get 'flds (emacs-anki-elisp-notetype-test--model db "NT USF")))
                   '("Front" "Back")))))

(ert-deftest emacs-anki-elisp-notetype-test-a-unit-separator-padded-template-name-matches-raw ()
  "MINOR-1/MINOR-5 (review round 3), the raw-template half of the same
Python-vs-Rust whitespace gap: an update spec template name padded with
U+001F must raw-trim to the same name an existing template already has, so
the update path (MAJOR-A's raw-name comparison, via `--raw-templates')
recognizes it as the same card and updates its text, rather than refusing
it as a schema change.  Kills mutant R11 (`--raw-templates''s own trim
widened back to Rust's narrower Unicode-whitespace set, or to plain ASCII)."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure
     db '((name . "NT UST") (fields . ["Front" "Back"])
          (templates . [((name . "Card 1") (qfmt . "{{Front}}") (afmt . "{{Back}}"))])))
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db `((name . "NT UST") (fields . ["Front" "Back"])
                        (templates . [((name . ,(concat (string ?\x1f) "Card 1"))
                                       (qfmt . "<i>{{Front}}</i>") (afmt . "{{Back}}"))]))))
          (model (emacs-anki-elisp-notetype-test--model db "NT UST")))
      (should (plist-get answer :updated))
      (should (equal (plist-get answer :template-count) 1))
      (should (equal (alist-get 'name (car (alist-get 'tmpls model))) "Card 1"))
      (should (equal (alist-get 'qfmt (car (alist-get 'tmpls model))) "<i>{{Front}}</i>")))))

(ert-deftest emacs-anki-elisp-notetype-test-a-colon-variant-field-is-not-collapsed ()
  "Measured against the bridge: its own exact-duplicate check runs on the raw,
only-`.strip()'d field name, before Anki's `NoteField::fix_name' ever strips
`:'/`{'/`}'/`\"' -- so `Front' and `Front:' are *not* the same raw string,
both reach Anki, and only there do they collide and earn the `+'.  A fix
applied before the raw-level dedup would wrongly merge them into one."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "NT FC") (fields . ["Front" "Front:" "Back"]))))
           (model (emacs-anki-elisp-notetype-test--model db "NT FC")))
      (should (equal (plist-get answer :field-count) 3))
      (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                     '("Front" "Front+" "Back"))))))

(ert-deftest emacs-anki-elisp-notetype-test-nfd-and-nfc-field-names-are-not-collapsed ()
  "The same raw-vs-fixed distinction as the colon-variant case, but for
normalization: an NFD and an NFC spelling of the same field name are
different raw strings, so both survive to Anki's own NFC-then-uniquify,
which is what earns the second one its `+' rather than being dropped."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "NT NFD") (fields . ["Front" "Back" ,(string ?C ?a ?f ?e #x301)
                                                       ,(string ?C ?a ?f #xE9)]))))
           (model (emacs-anki-elisp-notetype-test--model db "NT NFD")))
      (should (equal (plist-get answer :field-count) 4))
      (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                     (list "Front" "Back" (string ?C ?a ?f #xE9) (concat (string ?C ?a ?f #xE9) "+")))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-repeated-template-name-collapses-to-one ()
  "Measured against the bridge: its `template_by_name' dict maps the raw,
only-`.strip()'d template name to the row it creates or finds -- so a
second template in the spec with the exact same raw name is not appended
as a new card, it *updates* the first one's qfmt/afmt in place (the same
branch an update to an existing note type's template takes).  With
`updateTemplates' at its default (true), the second occurrence's text
wins."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "NT TDup2") (fields . ["Front" "Back"])
                         (templates . [((name . "Card 1") (qfmt . "{{Front}}") (afmt . "{{Back}}"))
                                       ((name . "Card 1") (qfmt . "{{Back}}") (afmt . "{{Front}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "NT TDup2"))
           (tmpl (car (alist-get 'tmpls model))))
      (should (equal (plist-get answer :template-count) 1))
      (should (equal (mapcar (lambda (tm) (alist-get 'name tm)) (alist-get 'tmpls model)) '("Card 1")))
      (should (equal (alist-get 'qfmt tmpl) "{{Back}}"))
      (should (equal (alist-get 'afmt tmpl) "{{Front}}")))))

(ert-deftest emacs-anki-elisp-notetype-test-a-repeated-template-name-keeps-the-first-when-updates-are-off ()
  "The same collapse, but with `:update-templates nil': the bridge's
`elif update_templates:' branch is what applies a later occurrence's text
to the row a same-named earlier occurrence already created, so with
updates off the *first* occurrence's text survives instead."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "NT TDup3") (fields . ["Front" "Back"])
                         (templates . [((name . "Card 1") (qfmt . "{{Front}}") (afmt . "{{Back}}"))
                                       ((name . "Card 1") (qfmt . "{{Back}}") (afmt . "{{Front}}"))]))
                    :update-templates nil))
           (model (emacs-anki-elisp-notetype-test--model db "NT TDup3"))
           (tmpl (car (alist-get 'tmpls model))))
      (should (equal (plist-get answer :template-count) 1))
      (should (equal (alist-get 'qfmt tmpl) "{{Front}}"))
      (should (equal (alist-get 'afmt tmpl) "{{Back}}")))))

(ert-deftest emacs-anki-elisp-notetype-test-full-unicode-case-folding-is-a-documented-divergence ()
  "MINOR-2 (review round 2). Measured against the bridge's own
`note_type_ensure': naming a spec `STRASSE' after a note type already
called `Straße' exists finds and updates it -- `models.by_name' folds
through Anki's own UniCase table, which maps `ß' and `ss' together.  This
backend's `emacs-anki-elisp-db-find-named' folds with `downcase', a
per-character fold that does not do that, so the two are found not to
match and a second note type is created.  Implementing Anki's full
Unicode case-fold table in Emacs Lisp is out of scope for this backend;
this test locks the accepted divergence in rather than leaving it silent."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure db '((name . "Straße") (fields . ["Front" "Back"])))
    (emacs-anki-elisp-notetype-ensure db '((name . "STRASSE") (fields . ["Front" "Back"])))
    (should (emacs-anki-elisp-notetype-test--model db "Straße"))
    (should (emacs-anki-elisp-notetype-test--model db "STRASSE"))))

(ert-deftest emacs-anki-elisp-notetype-test-field-name-full-case-folding-is-the-same-documented-divergence ()
  "MINOR-2 (review round 2), same root cause as the note-type-name case
above, reached through a different function: `--unique' also folds with
`member-ignore-case' (per-character), not Anki's full Unicode fold.
Measured against the bridge's own `note_type_ensure' with fields `Straße'
and `STRASSE' and a template referencing `{{STRASSE}}': the bridge sends
both raw field names to Anki, whose own `ensure_names_unique' *does* fold
them together and suffixes the second to `STRASSE+' -- so the template's
literal `{{STRASSE}}' reference no longer matches any field, and the whole
call is refused (\"Field 'STRASSE' not found\").  This backend's `--unique'
does not fold them together, so both fields keep their own spelling and
the template resolves -- accepted here rather than fixed, not created."
  (emacs-anki-elisp-notetype-test--with db
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db '((name . "NT SZ") (fields . ["Straße" "STRASSE"])
                        (templates . [((name . "C") (qfmt . "{{Straße}}") (afmt . "{{STRASSE}}"))])))))
      (should (plist-get answer :created))
      (should (equal (plist-get answer :field-count) 2)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-quoted-name-reuses-where-the-bridge-duplicates ()
  "MINOR-3 (review round 2). Measured against the bridge's own
`note_type_ensure' called twice with the *identical* spec named
` Café \"X\" ': the bridge's second call does not find the note type its
first call just made -- it creates a second one (`\"created\": true' again),
which Anki's own uniquify then suffixes to `Café \"X\"+'.  Measured the same
way for a plain-quoted name with no padding at all (`NT \"Q\"' called twice)
and a plain NFD name with no quotes (`Café' called twice, second call only
changing css): both duplicate on the bridge side too, so this is not about
padding -- any name that needed quote-stripping or NFD-normalization
duplicates on a repeat call there, which reads as an inconsistency between
what `models.by_name' matches and what actually got persisted, not
something to chase.  This backend's `--fix-notetype-name' NFCs and strips
quotes once, consistently, at both write and lookup time (an intentional
value-add over the bridge, not a parity bug), so the same repeated call
here correctly reuses instead of duplicating.  What does not match is the
`answer''s `:name' and the stored name itself: the bridge's keeps the
quotes (`Café \"X\"', then `Café \"X\"+'), this backend's does not
(`Café X', reused, never suffixed)."
  (emacs-anki-elisp-notetype-test--with db
    (let ((first (emacs-anki-elisp-notetype-ensure
                  db '((name . " Café \"X\" ") (fields . ["Front" "Back"]))))
          (second (emacs-anki-elisp-notetype-ensure
                   db '((name . " Café \"X\" ") (fields . ["Front" "Back"])))))
      (should (plist-get first :created))
      (should-not (plist-get second :created))
      (should (equal (plist-get first :name) "Café X"))
      (should (equal (plist-get second :name) "Café X"))
      (should (= (length (emacs-anki-elisp-db--col-json db "models")) 2)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-repeated-spec-re-applies-not-a-stale-cached-answer ()
  "MINOR-4 (review round 3), a documented divergence, not a bug to fix.
Measured against the bridge's own `note_type_ensure' called three times on
the same note type name: spec1 (css `.one{}'), spec2 (css `.two{}'), then
spec1 again, byte-identical to the first call.  The bridge memoizes a
session-level cache keyed on the JSON of `(spec, updateTemplates,
updateCss)': the third call's key matches the *first* call's, already in
the cache from when it ran, so the bridge returns that stale, cached
answer without doing any work at all -- the note type's actual, stored css
stays `.two{}' (from the second call), not reverted to `.one{}' as the
third call's own spec asks for.  This backend implements no such cache: it
always re-consults the actual stored row, so a repeated spec genuinely
re-applies, leaving the stored css matching the caller's own, most recent
call.  Kept as a deliberate improvement over the bridge's session-cache
quirk, not chased to match it."
  (emacs-anki-elisp-notetype-test--with db
    (let ((spec1 '((name . "NT A") (fields . ["Front" "Back"]) (css . ".one{}")))
          (spec2 '((name . "NT A") (fields . ["Front" "Back"]) (css . ".two{}"))))
      (emacs-anki-elisp-notetype-ensure db spec1 :now 1000)
      (emacs-anki-elisp-notetype-ensure db spec2 :now 2000)
      (should (plist-get (emacs-anki-elisp-notetype-ensure db spec1 :now 3000) :updated))
      (should (equal (alist-get 'css (emacs-anki-elisp-notetype-test--model db "NT A"))
                     ".one{}")))))

(ert-deftest emacs-anki-elisp-notetype-test-an-explicit-type-0-is-falsy-like-python ()
  "MINOR-5/N04. The bridge builds `type' with Python `or': `spec.get(\"type\")
or spec.get(\"modelType\") or ...' -- Python treats `0' as falsy, so an
explicit `type: 0' falls through to `modelType' exactly as if `type' were
absent, rather than pinning the note type to \"not cloze\"."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "N04") (type . 0) (modelType . "cloze")
                         (fields . ["Text"])
                         (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                                        (afmt . "{{cloze:Text}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "N04")))
      (should (plist-get answer :created))
      (should (equal (alist-get 'type model) 1)))))

(ert-deftest emacs-anki-elisp-notetype-test-model-type-key-is-read-like-modeltype ()
  "MINOR-5/N17. The bridge's `type' is `spec.get(\"type\") or
spec.get(\"modelType\") or spec.get(\"model_type\") or \"\"' -- a spec that
only carries the snake_case `model_type' key still sets the note type's
kind, the same as `modelType' would."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "N17") (model_type . "cloze") (fields . ["Text"])
                         (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                                        (afmt . "{{cloze:Text}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "N17")))
      (should (plist-get answer :created))
      (should (equal (alist-get 'type model) 1)))))

(ert-deftest emacs-anki-elisp-notetype-test-an-empty-name-falls-through-to-notetype ()
  "MINOR-2 (review round 3). The bridge builds `note_type_name =
str(spec.get(\"name\") or spec.get(\"noteType\") or spec.get(\"notetype\") or
\"\").strip()' -- Python's `or', under which an explicit empty string `\"\"'
is falsy exactly like an absent key, so a spec with `name: \"\"' still
resolves through `noteType'.  `--parse-spec' used plain Lisp `or', which
treats `\"\"' as a truthy, non-nil value, so it never looked past it to
`noteType' and refused the whole call as if the name were genuinely
empty."
  (emacs-anki-elisp-notetype-test--with db
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db '((name . "") (noteType . "NT FB") (fields . ["Front" "Back"])))))
      (should (equal (plist-get answer :name) "NT FB"))
      (should (plist-get answer :created)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-json-false-symbol-is-falsy-in-py-or ()
  "MINOR-5/N05. `--truthy-p' treats both `:false' and `:json-false' as the
falsy JSON `false' -- some callers in this codebase parse JSON with
`:false-object :json-false' by convention, and a `type' read from one of
those must fall through to `modelType' the same as Python's falsy `False'
would, not be read as a truthy value that pins the note type to \"cloze\"."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "N05") (type . :json-false) (modelType . "cloze")
                         (fields . ["Text"])
                         (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                                        (afmt . "{{cloze:Text}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "N05")))
      (should (plist-get answer :created))
      (should (equal (alist-get 'type model) 1)))))

(ert-deftest emacs-anki-elisp-notetype-test-type-trims-python-whitespace ()
  "MINOR-1 (review round 4). `type-raw' in `--parse-spec' trimmed with
`emacs-anki-elisp-template-trim' -- Rust's narrower whitespace set --
instead of the bridge's own Python `.strip()' set, which also treats
U+001C-U+001F as whitespace; see
`emacs-anki-elisp-notetype--python-whitespace'.  A spec `type:
\"cloze\\x1f\"' left `cloze\\x1f' untrimmed, which does not equal `\"cloze\"',
so a brand-new note type came out kind 0 (basic) instead of 1 (cloze)."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "N-T1") (type . ,(concat "cloze" (string #x1f)))
                         (fields . ["Text"])
                         (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                                        (afmt . "{{cloze:Text}}"))]))))
           (model (emacs-anki-elisp-notetype-test--model db "N-T1")))
      (should (plist-get answer :created))
      (should (equal (alist-get 'type model) 1)))))

(ert-deftest emacs-anki-elisp-notetype-test-type-trims-python-whitespace-on-update ()
  "MINOR-1 (review round 4). The untrimmed-U+001F symptom above also shows on
an update to an already-cloze note type: a spec's `type: \"cloze\\x1f\"'
computed kind 0 against the stored kind 1, tripping the schema-change
refusal for a spec that, once trimmed the bridge's own way, asks for no
kind change (or anything else) at all -- measured directly against the
bridge's own `note_type_ensure': the second call answers `updated: false',
not a refusal."
  (emacs-anki-elisp-notetype-test--with db
    (emacs-anki-elisp-notetype-ensure
     db '((name . "N-T2") (type . "cloze") (fields . ["Text"])
          (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                         (afmt . "{{cloze:Text}}"))])))
    (let ((answer (emacs-anki-elisp-notetype-ensure
                   db `((name . "N-T2") (type . ,(concat "cloze" (string #x1f)))
                        (fields . ["Text"])
                        (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                                       (afmt . "{{cloze:Text}}"))])))))
      (should-not (plist-get answer :created))
      (should-not (plist-get answer :updated)))))

(ert-deftest emacs-anki-elisp-notetype-test-a-non-list-templates-value-is-ignored ()
  "MINOR-2 (review round 4). The bridge only reads `templates' when
`isinstance(raw_templates, list)'; any other shape, a JSON object among
them, is silently ignored and the default `Card 1' template used instead.
`--raw-templates' had no such guard: a JSON object such as `{\"qfmt\":
\"x\"}' parses (with `:array-type \\='array') to a one-entry alist whose
sole element is a bare `(qfmt . \"x\")' cons, not a list of rows, and
`alist-get' on that single cons signalled `wrong-type-argument listp'
instead of the row being skipped."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "N-T3") (fields . ["Front" "Back"])
                         (templates . ((qfmt . "x"))))))
           (model (emacs-anki-elisp-notetype-test--model db "N-T3")))
      (should (plist-get answer :created))
      (should (equal (mapcar (lambda (row) (alist-get 'name row)) (alist-get 'tmpls model))
                     '("Card 1"))))))

(ert-deftest emacs-anki-elisp-notetype-test-a-falsy-qfmt-or-afmt-becomes-empty-like-python ()
  "MINOR-2 (review round 4). The bridge builds each template's `qfmt'/`afmt'
with Python `or': `str(row.get(\"qfmt\") or \"\")' -- so a row's `afmt: 0'
(or `false') is exactly as falsy as an absent `afmt' and becomes `\"\"'.
`--raw-templates' read them with plain Lisp `or', under which `0' is
truthy, so `afmt: 0' came out the string `\"0\"' instead of `\"\"'."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db '((name . "N-T4") (fields . ["Front" "Back"])
                         (templates . [((name . "C") (qfmt . "{{Front}}")
                                        (afmt . 0))]))))
           (model (emacs-anki-elisp-notetype-test--model db "N-T4")))
      (should (plist-get answer :created))
      (should (equal (alist-get 'afmt (car (alist-get 'tmpls model))) "")))))

(ert-deftest emacs-anki-elisp-notetype-test-a-field-name-trims-unicode-whitespace ()
  "MINOR-5/N03. `--fix-field-name' trims with
`emacs-anki-elisp-template-trim', the Unicode-whitespace-aware trim
(rslib's `char::is_whitespace'), not just ASCII space/tab/newline -- an
ideographic space (U+3000) around a field name is trimmed the same way."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((answer (emacs-anki-elisp-notetype-ensure
                    db `((name . "N03") (fields . [,(concat "　Front　") "Back"]))))
           (model (emacs-anki-elisp-notetype-test--model db "N03")))
      (should (plist-get answer :created))
      (should (equal (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds model))
                     '("Front" "Back"))))))

(ert-deftest emacs-anki-elisp-notetype-test-the-note-types-own-name-is-nfc-normalized ()
  "MINOR-5/N11. `--fix-notetype-name' NFCs the name via
`ucs-normalize-NFC-string', mirroring Anki's own `normalize_names' -- an
NFD-decomposed spelling (`e' + combining acute) is stored as the single
NFC `é' codepoint, matching a plain NFC name given to a later call."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((nfd-name (concat "Caf" (string ?e #x301)))
           (nfc-name (concat "Caf" (string #xE9)))
           (answer (emacs-anki-elisp-notetype-ensure
                    db `((name . ,nfd-name) (fields . ["Front" "Back"])))))
      (should (equal (plist-get answer :name) nfc-name))
      (should (emacs-anki-elisp-notetype-test--model db nfc-name))
      ;; A later call spelled in plain NFC finds the same note type.
      (should-not (plist-get (emacs-anki-elisp-notetype-ensure
                              db `((name . ,nfc-name) (fields . ["Front" "Back"])))
                             :created)))))

(ert-deftest emacs-anki-elisp-notetype-test-field-ids-are-drawn-fresh-not-constant ()
  "MINOR-5/M32. Each field row's `id' comes from
`--random-id', drawn fresh per field -- two fields in the same note type
never share an id, the way a constant placeholder id would collide."
  (emacs-anki-elisp-notetype-test--with db
    (let* ((model (emacs-anki-elisp-notetype-test--model
                   (progn (emacs-anki-elisp-notetype-ensure
                           db '((name . "M32") (fields . ["Front" "Back"])))
                          db)
                   "M32"))
           (ids (mapcar (lambda (f) (alist-get 'id f)) (alist-get 'flds model))))
      (should (= (length ids) 2))
      (should (= (length (delete-dups (copy-sequence ids))) 2)))))

(provide 'emacs-anki-elisp-notetype-test)
;;; emacs-anki-elisp-notetype-test.el ends here
