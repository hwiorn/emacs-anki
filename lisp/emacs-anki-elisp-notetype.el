;;; emacs-anki-elisp-notetype.el --- Making a note type -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-native-note-type-ensure.allium
;; Spec:     docs/specs/2026-09-15-native-note-type-ensure-design.md
;;
;; `note_type_ensure' as the pure Emacs backend serves it.  A missing note
;; type is created in the row shape Anki 26.08.1 writes; an existing one has
;; its template text and CSS brought up to date.  What this never does is
;; change a note type's schema -- add a field or a template -- because Anki
;; marks that as needing a one-way full sync, and a backend that did it as a
;; side effect of creating a note would overwrite one side of the user's
;; collection on the next sync.  Measured: adding a note type and changing
;; its text leave `col.scm' alone; adding a field changes it.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'ucs-normalize)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-template)

(defconst emacs-anki-elisp-notetype--default-css
  (concat ".card {\n    font-family: arial;\n    font-size: 20px;\n"
          "    line-height: 1.5;\n    text-align: center;\n    color: black;\n"
          "    background-color: white;\n}\n")
  "The CSS Anki 26.08.1 gives a new note type, read from `models.new'.")

(defconst emacs-anki-elisp-notetype--latex-pre
  (concat "\\documentclass[12pt]{article}\n\\special{papersize=3in,5in}\n"
          "\\usepackage[utf8]{inputenc}\n\\usepackage{amssymb,amsmath}\n"
          "\\pagestyle{empty}\n\\setlength{\\parindent}{0in}\n\\begin{document}\n")
  "Anki's default LaTeX header, as a new note type stores it.")

(defconst emacs-anki-elisp-notetype--latex-post "\\end{document}"
  "Anki's default LaTeX footer.")

(defconst emacs-anki-elisp-notetype--unsent -1
  "The update number marking a row as changed here and not yet sent.")

(defconst emacs-anki-elisp-notetype--python-whitespace
  (concat emacs-anki-elisp-template-whitespace (string #x1C #x1D #x1E #x1F))
  "The code points Python's `str.isspace' recognizes, which is what the
bridge's own `str(...).strip()' strips -- `emacs-anki-elisp-template-whitespace'
(Rust's Unicode `White_Space=Yes') plus the four C0 control characters
File/Group/Record/Unit Separator (U+001C-U+001F), which are not
`White_Space=Yes' but do have the Unicode bidirectional class `B', which is
one of the classes Python's `str.isspace' also treats as whitespace.
Measured: `str(chr(0x1f)).isspace()' is true in Python; `char::is_whitespace'
on the same code point is false in Rust.")

(defun emacs-anki-elisp-notetype--python-trim (string)
  "Trim leading and trailing Python whitespace from STRING, as `str.strip'."
  (string-trim string
               (concat "[" emacs-anki-elisp-notetype--python-whitespace "]+")
               (concat "[" emacs-anki-elisp-notetype--python-whitespace "]+")))

(defun emacs-anki-elisp-notetype--random-id ()
  "Return a random signed 64-bit id, as Anki gives fields and templates."
  (- (random (expt 2 64)) (expt 2 63)))

(defun emacs-anki-elisp-notetype--truthy-p (value)
  "Return non-nil when VALUE is truthy the way Python's `or' judges it.

The bridge builds `type' as `spec.get(\"type\") or spec.get(\"modelType\") or
spec.get(\"model_type\") or \"\"' -- Python treats `None', `False', `0', `0.0'
and `\"\"' as falsy, so an explicit `type: 0' falls through to `modelType'
exactly as if `type' had been absent."
  (not (or (null value) (memq value '(:false :json-false))
           (equal value 0) (equal value 0.0) (equal value ""))))

(defun emacs-anki-elisp-notetype--py-or (&rest values)
  "Return the first of VALUES that is truthy under Python's rules, or nil."
  (seq-find #'emacs-anki-elisp-notetype--truthy-p values))

(defun emacs-anki-elisp-notetype--fix-notetype-name (value)
  "Return VALUE as the bridge and Anki fix a note type's own name; refuse if
left empty either way.

The bridge builds `note_type_name = str(...).strip()' before it ever looks
the note type up or creates one -- so a name that is only whitespace is
refused right there, with the same message an absent name gets, and a
padded name finds an unpadded match by `models.by_name' rather than
creating a second, padded note type.  Only once that survives does
`prepare_for_update' in notetype/mod.rs run: it strips only `\"' from a
note type's own name -- fields and templates have their own, stricter
rules -- then NFCs it via `normalize_names'.  A name that is nothing but
quotes survives the first check (it is not whitespace) but is left empty
by the second, and Anki refuses that too, separately -- measured as
\"Empty notetype name\", distinct from the bridge's own earlier message.

The first trim is Python's, not Anki's own: `str(...).strip()' runs in the
bridge, before Anki -- or this backend's own quote-stripping and NFC --
ever sees the name; see `emacs-anki-elisp-notetype--python-whitespace'."
  (let ((stripped (emacs-anki-elisp-notetype--python-trim (format "%s" (or value "")))))
    (when (string-empty-p stripped)
      (user-error "note type spec requires non-empty 'name'"))
    (let ((fixed (ucs-normalize-NFC-string (string-replace "\"" "" stripped))))
      (when (string-empty-p fixed)
        (user-error "Note type name %S leaves no name once fixed" value))
      fixed)))

(defun emacs-anki-elisp-notetype--fix-field-name (raw)
  "Return RAW cleaned the way Anki cleans a field name, or nil to drop it.

Blank once trimmed, RAW is dropped before Anki ever sees it, as the bridge's
own `.strip()' prefilter drops it from the `fields' list it hands Anki.
Otherwise `NoteField::fix_name' in notetype/fields.rs strips `:', `{', `}'
and `\"' anywhere, then trims and strips a leading run of `#', `/', `^' and
whitespace; if nothing is left, the name is refused, not silently dropped.

The first trim below is the bridge's own Python `.strip()' prefilter, not
Anki's Rust-side one; see `emacs-anki-elisp-notetype--python-whitespace'."
  (let ((given (emacs-anki-elisp-notetype--python-trim (format "%s" (or raw "")))))
    (unless (string-empty-p given)
      (let* ((nfc (ucs-normalize-NFC-string given))
             (no-bad-chars (replace-regexp-in-string "[:{}\"]" "" nfc))
             (fixed (string-trim-left
                     (emacs-anki-elisp-template-trim no-bad-chars)
                     (concat "[#/^" emacs-anki-elisp-template-whitespace "]+"))))
        (if (string-empty-p fixed)
            (user-error "Note type field name %S leaves no name once fixed" given)
          fixed)))))

(defun emacs-anki-elisp-notetype--fix-template-name (raw)
  "Return RAW cleaned the way Anki cleans a template name, or nil to drop it.

Blank once trimmed, RAW is dropped before Anki ever sees it -- the bridge
skips a template whose name strips to nothing.  Otherwise
`CardTemplate::fix_name' in notetype/templates.rs strips only `\"'; a name
that is nothing but quotes is refused (\"contains only quotes\"), not
silently dropped.

The first trim below is the bridge's own Python `.strip()' prefilter, not
Anki's Rust-side one; see `emacs-anki-elisp-notetype--python-whitespace'."
  (let ((given (emacs-anki-elisp-notetype--python-trim (format "%s" (or raw "")))))
    (unless (string-empty-p given)
      (let* ((nfc (ucs-normalize-NFC-string given))
             (fixed (string-replace "\"" "" nfc)))
        (if (string-empty-p fixed)
            (user-error "Note type template name %S contains only quotes" given)
          fixed)))))

(defun emacs-anki-elisp-notetype--unique (names)
  "Return NAMES with a `+' appended until none repeats ignoring case."
  (let ((seen nil) (result nil))
    (dolist (name names (nreverse result))
      (while (member-ignore-case name seen)
        (setq name (concat name "+")))
      (push name seen)
      (push name result))))

(defun emacs-anki-elisp-notetype--unique-templates (templates)
  "Return TEMPLATES, a list of plists, with :name deduped ignoring case.

`ensure_names_unique' in notetype/mod.rs runs the same `+'-until-unique rule
over template names as it does over field names, in its own namespace."
  (cl-mapcar (lambda (template name) (plist-put (copy-sequence template) :name name))
             templates
             (emacs-anki-elisp-notetype--unique
              (mapcar (lambda (template) (plist-get template :name)) templates))))

(defun emacs-anki-elisp-notetype--raw-field-name (raw)
  "Return RAW as the bridge's own field loop sees it before Anki fixes it.

The bridge's exact-duplicate check (`field_name not in known_fields') runs
on `str(raw_field or \"\").strip()' -- a Python `.strip()', with none of
`NoteField::fix_name''s colon/brace/quote removal -- so two names that only
collide after Anki's own fixup, such as `Front' and `Front:', are not the
same raw string and both survive to be fixed and uniquified by Anki.

Trimmed with the bridge's own Python whitespace set, not Anki's Rust one;
see `emacs-anki-elisp-notetype--python-whitespace'.  RAW itself is read the
way Python `or' reads it -- `0', `0.0', `:false'/`:json-false' and `nil'
all give \"\", the same as an absent item, rather than becoming a field
literally named `0'; see `emacs-anki-elisp-notetype--truthy-p'."
  (let ((stripped (emacs-anki-elisp-notetype--python-trim
                   (format "%s" (if (emacs-anki-elisp-notetype--truthy-p raw) raw "")))))
    (unless (string-empty-p stripped) stripped)))

(defun emacs-anki-elisp-notetype--raw-templates (rows update-templates)
  "Return ROWS collapsed by raw name, as the bridge's `template_by_name' does.

Each row is an alist with `name', `qfmt' and `afmt'.  The bridge keys
`template_by_name' by the raw, only-`.strip()'d template name; a second row
with the same raw name is not appended as a new card -- it is found in that
dict and, only when UPDATE-TEMPLATES is non-nil, overwrites the first row's
`qfmt'/`afmt' in place (the same `elif update_templates:' branch an update
to an existing note type's template takes).  With UPDATE-TEMPLATES nil the
first occurrence's text survives untouched.  A row whose name strips to
nothing is skipped, as the bridge's own `if not name: continue' skips it.
A row that is not an object at all (a bare string, say) is skipped too, the
way the bridge's own `if not isinstance(row, dict): continue' skips it --
not a crash, which `alist-get' on anything but a proper alist would be.
`qfmt'/`afmt' are read the way Python `or' reads them -- `str(row.get(k) or
\"\")' -- so a row's `afmt: 0' or `afmt: false' becomes `\"\"', the same as
an absent `afmt', rather than the literal string `\"0\"'.

Trimmed with the bridge's own Python whitespace set, not Anki's Rust one;
see `emacs-anki-elisp-notetype--python-whitespace'."
  (let ((table (make-hash-table :test 'equal)) (order nil))
    (dolist (row rows)
      (when (consp row)
        (let ((raw-name (emacs-anki-elisp-notetype--python-trim
                         (format "%s" (or (alist-get 'name row) "")))))
          (unless (string-empty-p raw-name)
            (let ((qfmt (format "%s" (or (emacs-anki-elisp-notetype--py-or
                                          (alist-get 'qfmt row)) "")))
                  (afmt (format "%s" (or (emacs-anki-elisp-notetype--py-or
                                          (alist-get 'afmt row)) "")))
                  (existing (gethash raw-name table)))
              (if existing
                  (when update-templates
                    (setcar (cdr existing) qfmt)
                    (setcar (cddr existing) afmt))
                (let ((entry (list raw-name qfmt afmt)))
                  (puthash raw-name entry table)
                  (push entry order))))))))
    (nreverse order)))

(defun emacs-anki-elisp-notetype--template-rows (value)
  "Return the rows of VALUE, a spec's `templates', or nil when it is no array.
A JSON array decodes to a vector, but the Elisp spec builders write a list
of row alists, so both are arrays here.  A JSON object decodes to an alist of
key/value conses, which is not: every one of its entries has an atom for a
car, where a row of a list has a row (itself an alist) in that place."
  (cond ((vectorp value) (append value nil))
        ((and (consp value)
              (not (seq-every-p (lambda (entry) (and (consp entry) (atom (car entry))))
                                value)))
         value)))

(defun emacs-anki-elisp-notetype--parse-spec (spec update-templates)
  "Return SPEC read the way the bridge reads it, as a plist, or refuse.
UPDATE-TEMPLATES governs how a spec with two same-named templates collapses;
see `emacs-anki-elisp-notetype--raw-templates'.

`:fields' and `:templates' carry the fixed (Anki-style) names an update
writes; `:raw-fields' (a list of (RAW . FIXED) conses) and each template
plist's `:raw-name' carry the raw, only-`.strip()'d names the bridge itself
compares an update against -- see `emacs-anki-elisp-notetype--update'."
  (let* ((name (emacs-anki-elisp-notetype-name spec))
         ;; The bridge refuses unless `isinstance(raw_fields, list)' -- a
         ;; JSON string such as `"Front"' is not a list there, and must not
         ;; be one here either: `append' also accepts a string as a
         ;; sequence and silently explodes it into a list of character
         ;; codes.  Neither a vector nor a proper list is a string, so
         ;; checking both covers whichever shape a JSON array parses to.
         (fields-value (alist-get 'fields spec))
         (raw-fields (seq-uniq
                      (delq nil (mapcar #'emacs-anki-elisp-notetype--raw-field-name
                                        (and (or (vectorp fields-value) (listp fields-value))
                                             (append fields-value nil))))
                      #'equal))
         ;; The bridge's field loop keeps a Python `set' of raw names
         ;; already added and skips a byte-for-byte repeat before it ever
         ;; reaches Anki -- so an exact duplicate is dropped, not
         ;; `+'-suffixed (the dedup above, on `raw-fields', before Anki's
         ;; own fixup ran).  `--unique' here still `+'-suffixes a
         ;; same-fold-case, differently spelled repeat -- including one
         ;; that only collides after Anki's own fixup, such as `Front' and
         ;; `Front:', or an NFD and NFC spelling of the same name -- the
         ;; ones Anki's own `ensure_names_unique' sees.  `--unique' does not
         ;; reorder or drop entries, so `raw-fields' still zips with it 1:1.
         (fields (emacs-anki-elisp-notetype--unique
                  (delq nil (mapcar #'emacs-anki-elisp-notetype--fix-field-name raw-fields))))
         (type-raw (downcase
                    (emacs-anki-elisp-notetype--python-trim
                     (format "%s" (or (emacs-anki-elisp-notetype--py-or
                                       (alist-get 'type spec) (alist-get 'modelType spec)
                                       (alist-get 'model_type spec))
                                      "")))))
         ;; The bridge only reads `templates' when `isinstance(raw_templates,
         ;; list)'; any other shape -- a JSON object among them -- is
         ;; silently ignored and the default `Card 1' template used, same as
         ;; an absent `templates' key.  See `--template-rows' for how the
         ;; two Elisp spellings of an array are told from an object.
         (templates-value (alist-get 'templates spec))
         (templates (emacs-anki-elisp-notetype--unique-templates
                     (or (delq nil
                               (mapcar (lambda (raw)
                                         (let ((tname (emacs-anki-elisp-notetype--fix-template-name
                                                       (nth 0 raw))))
                                           (when tname
                                             (list :name tname :raw-name (nth 0 raw)
                                                   :qfmt (nth 1 raw) :afmt (nth 2 raw)))))
                                       (emacs-anki-elisp-notetype--raw-templates
                                        (emacs-anki-elisp-notetype--template-rows templates-value)
                                        update-templates)))
                         (list (list :name "Card 1" :raw-name "Card 1" :qfmt "{{Front}}"
                                     :afmt "{{FrontSide}}<hr id=answer>{{Back}}"))))))
    (unless fields
      (user-error "note type spec requires non-empty 'fields' list"))
    (list :name name
          :fields fields
          :raw-fields (cl-mapcar #'cons raw-fields fields)
          :type (and (not (string-empty-p type-raw))
                     (if (member type-raw '("cloze" "1" "model_cloze")) 1 0))
          :templates templates
          :css (format "%s" (or (alist-get 'css spec) "")))))

(defun emacs-anki-elisp-notetype--check (name field-names templates cloze)
  "Refuse TEMPLATES of note type NAME as Anki would, naming the problem.

CLOZE only has to hold for the first template: `ensure_cloze_if_cloze_notetype'
in notetype/mod.rs looks at `parsed_templates.first()' alone, so a cloze note
type's later cards may reference fields with no `cloze:' filter."
  (let ((fronts nil) (ord 0))
    (dolist (template templates)
      (let ((qfmt (plist-get template :qfmt)))
        (when (and (member qfmt fronts)
                   (not (string-match-p "{{[[:space:]]*Card[[:space:]]*}}" qfmt)))
          (user-error "Note type %s: card %d has the same question as another card"
                      name (1+ ord)))
        (push qfmt fronts)
        (let ((problem (emacs-anki-elisp-template-problem
                        qfmt (plist-get template :afmt) field-names (and cloze (zerop ord)))))
          (when problem
            (user-error "Note type %s, card %s: %s" name (plist-get template :name) problem))))
      (setq ord (1+ ord)))))

(defun emacs-anki-elisp-notetype--req (field-names tmpls)
  "Return `req' for TMPLS, a list of template rows, over FIELD-NAMES."
  (vconcat
   (seq-map-indexed
    (lambda (tmpl ord)
      (let ((req (emacs-anki-elisp-template-requirements (alist-get 'qfmt tmpl) field-names)))
        (vector ord (car req) (vconcat (cadr req)))))
    tmpls)))

(defun emacs-anki-elisp-notetype--field-row (name ord)
  `((collapsed . :false) (description . "") (excludeFromSearch . :false)
    (font . "Arial") (id . ,(emacs-anki-elisp-notetype--random-id)) (name . ,name)
    (ord . ,ord) (plainText . :false) (preventDeletion . :false) (rtl . :false)
    (size . 20) (sticky . :false) (tag . :null)))

(defun emacs-anki-elisp-notetype--template-row (template ord)
  `((afmt . ,(plist-get template :afmt)) (bafmt . "") (bfont . "") (bqfmt . "")
    (bsize . 0) (did . :null) (id . ,(emacs-anki-elisp-notetype--random-id))
    (name . ,(plist-get template :name)) (ord . ,ord) (qfmt . ,(plist-get template :qfmt))))

(defun emacs-anki-elisp-notetype--set-cur-model (db id)
  "Make ID the collection's `curModel' in DB.
Both creating a note type and writing a change to one make it current --
measured against the bridge, whose `_models_commit_note_type' reaches
`models.save' for either, and `models.save' moves `curModel'."
  (let ((conf (copy-alist (emacs-anki-elisp-db--col-json db "conf" 'array))))
    (setf (alist-get 'curModel conf) id)
    (emacs-anki-elisp-db-set-col-json db "conf" conf)))

(defun emacs-anki-elisp-notetype--create (db models parsed now)
  "Add PARSED as a new note type to MODELS in DB; return its row."
  (let* ((fields (plist-get parsed :fields))
         (templates (plist-get parsed :templates))
         (type (or (plist-get parsed :type) 0))
         (id (* 1000 now)))
    (emacs-anki-elisp-notetype--check (plist-get parsed :name) fields templates (= type 1))
    (while (assq (intern (number-to-string id)) models)
      (setq id (1+ id)))
    (let* ((tmpls (seq-map-indexed #'emacs-anki-elisp-notetype--template-row templates))
           (row `((css . ,(if (string-empty-p (plist-get parsed :css))
                              emacs-anki-elisp-notetype--default-css
                            (plist-get parsed :css)))
                  (did . :null)
                  (flds . ,(vconcat (seq-map-indexed #'emacs-anki-elisp-notetype--field-row fields)))
                  (id . ,id)
                  (latexPost . ,emacs-anki-elisp-notetype--latex-post)
                  (latexPre . ,emacs-anki-elisp-notetype--latex-pre)
                  (latexsvg . :false)
                  (mod . ,now)
                  (name . ,(plist-get parsed :name))
                  (originalStockKind . 1)
                  (req . ,(emacs-anki-elisp-notetype--req fields tmpls))
                  (sortf . 0)
                  (tmpls . ,(vconcat tmpls))
                  (type . ,type)
                  (usn . ,emacs-anki-elisp-notetype--unsent))))
      (emacs-anki-elisp-db-set-col-json
       db "models" (append models (list (cons (intern (number-to-string id)) row))))
      ;; Adding a note type makes it the current one, as Anki's does.
      (emacs-anki-elisp-notetype--set-cur-model db id)
      row)))

(defun emacs-anki-elisp-notetype--update (db models entry parsed now update-templates update-css)
  "Bring ENTRY, a (KEY . ROW) of MODELS, up to PARSED; non-nil if written.

Whether a spec's field or template is \"missing\" -- and so a schema
change -- is judged the way the bridge judges it: by the spec's *raw*,
only-`.strip()'d name against the existing note type's stored (already
Anki-fixed) name, not by the spec's own Anki-fixed name.  A spec field
`Front:' or template `\"Card 1\"' fixes to the same name as an existing
`Front' field or `Card 1' template, but its raw name does not match either
-- the bridge treats that as a genuinely new field or card (and silently
adds it, unguarded); this backend refuses it as the schema change it is,
instead of the fixed-name comparison quietly matching it to the existing
one and letting the spec's field go unadded, or its template's `qfmt'
overwrite the existing card's."
  (let* ((row (copy-tree (cdr entry)))
         (name (plist-get parsed :name))
         (field-names (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds row)))
         (tmpls (append (alist-get 'tmpls row) nil))
         (tmpl-names (mapcar (lambda (tm) (alist-get 'name tm)) tmpls))
         (missing-fields (seq-remove (lambda (pair) (member (car pair) field-names))
                                     (plist-get parsed :raw-fields)))
         (missing-templates (seq-remove
                             (lambda (tp) (member (plist-get tp :raw-name) tmpl-names))
                             (plist-get parsed :templates)))
         (kind-changed (and (plist-get parsed :type)
                           (not (eql (plist-get parsed :type) (alist-get 'type row)))))
         (changed nil))
    (when (or missing-fields missing-templates kind-changed)
      (user-error "Note type %s lacks %s; changing its fields, cards or kind would force a \
full sync, which the pure Emacs backend does not do -- make the change in Anki"
                  name (string-join (append (mapcar #'car missing-fields)
                                            (mapcar (lambda (tp) (plist-get tp :raw-name))
                                                    missing-templates)
                                            (and kind-changed '("its kind")))
                                    ", ")))
    ;; The bridge sets `model["name"] = note_type_name' whenever it differs
    ;; from the note type `by_name' matched -- unconditionally, the same as
    ;; a missing field would be, not gated by `update-templates'/`update-css'.
    ;; Measured by calling the bridge's own `note_type_ensure': the rename
    ;; alone does not move `col.scm' -- but it does move `curModel', through
    ;; `--set-cur-model' below, the same as any other written change does.
    (unless (equal (alist-get 'name row) name)
      (setf (alist-get 'name row) name)
      (setq changed t))
    (when update-templates
      (dolist (template (plist-get parsed :templates))
        (let ((tmpl (seq-find (lambda (tm) (equal (alist-get 'name tm)
                                                   (plist-get template :raw-name)))
                              tmpls)))
          (dolist (side '(qfmt afmt))
            (let ((want (plist-get template (if (eq side 'qfmt) :qfmt :afmt))))
              (unless (equal (alist-get side tmpl) want)
                (setf (alist-get side tmpl) want)
                (setq changed t)))))))
    (when (and update-css (not (string-empty-p (plist-get parsed :css)))
               (not (equal (alist-get 'css row) (plist-get parsed :css))))
      (setf (alist-get 'css row) (plist-get parsed :css))
      (setq changed t))
    (when changed
      (emacs-anki-elisp-notetype--check
       name field-names
       (mapcar (lambda (tm) (list :name (alist-get 'name tm) :qfmt (alist-get 'qfmt tm)
                                  :afmt (alist-get 'afmt tm)))
               tmpls)
       (eql (alist-get 'type row) 1))
      (setf (alist-get 'tmpls row) (vconcat tmpls))
      (setf (alist-get 'req row) (emacs-anki-elisp-notetype--req field-names tmpls))
      (setf (alist-get 'mod row) now)
      (setf (alist-get 'usn row) emacs-anki-elisp-notetype--unsent)
      (emacs-anki-elisp-db-set-col-json
       db "models" (mapcar (lambda (e) (if (eq (car e) (car entry)) (cons (car e) row) e))
                           models))
      ;; Writing a change makes this note type current too, whether the
      ;; change is a rename, template text, css, or all three -- see
      ;; `emacs-anki-elisp-notetype--set-cur-model'.
      (emacs-anki-elisp-notetype--set-cur-model db (alist-get 'id row)))
    changed))

(defun emacs-anki-elisp-notetype-ensure (db spec &rest options)
  "Make sure DB has the note type SPEC describes; return what happened.

OPTIONS: `:update-templates' and `:update-css', both true unless given as
nil, and `:now'.  Answers `:name', `:created', `:updated', `:field-count',
`:template-count' and `:id'.  A schema change is refused; see the file's
commentary.

It writes the note type, the configuration and the collection's modification
time separately, so the caller runs it inside one transaction."
  (let* ((update-templates (if (plist-member options :update-templates)
                               (plist-get options :update-templates) t))
         (parsed (emacs-anki-elisp-notetype--parse-spec spec update-templates))
         (now (or (plist-get options :now) (floor (float-time))))
         (update-css (if (plist-member options :update-css)
                         (plist-get options :update-css) t))
         (models (emacs-anki-elisp-db--col-json db "models" 'array))
         (entry (emacs-anki-elisp-db-find-named models (plist-get parsed :name)))
         (created nil) (updated nil) row)
    (if entry
        (setq updated (emacs-anki-elisp-notetype--update
                       db models entry parsed now update-templates update-css))
      (setq row (emacs-anki-elisp-notetype--create db models parsed now)
            created t updated t))
    (let ((final (or row (cdr (emacs-anki-elisp-db-find-named
                               (emacs-anki-elisp-db--col-json db "models" 'array)
                               (plist-get parsed :name))))))
      (when (or created updated)
        (emacs-anki-elisp-db-touch db))
      (list :name (plist-get parsed :name) :created created :updated (and updated t)
            :field-count (length (alist-get 'flds final))
            :template-count (length (alist-get 'tmpls final))
            :id (alist-get 'id final)))))

(defun emacs-anki-elisp-notetype-name (spec)
  "Return the name SPEC's own `name'/`noteType'/`notetype' key resolves to.

Reads them the way the bridge's own `note_type_ensure' does --
`spec.get(\"name\") or spec.get(\"noteType\") or spec.get(\"notetype\") or
\"\"' -- Python `or', so an explicit `name: \"\"', `name: false' or `name:
0' is exactly as falsy as an absent `name' and falls through to
`noteType'/`notetype'; see `emacs-anki-elisp-notetype--py-or'.  The result
is then fixed the way `emacs-anki-elisp-notetype-ensure' fixes it -- NFCed
and quote-stripped -- before the note type is ever looked up or created, so
a caller who has not called `ensure' yet can still predict the name it will
answer.  Signals the same refusal an empty or quote-only name gets from
`ensure' itself.

This is the *fixed* name, not what the bridge's own `note_create' falls
back to when no explicit notetype is named -- that is `ensured.get(\"name\")',
only Python-`.strip()'d, never NFCed or quote-stripped; see
`emacs-anki-elisp--note-create' in emacs-anki-elisp.el for why a quoted or
NFD spec name is a measured, accepted divergence there, not a bug this
function should reproduce."
  (emacs-anki-elisp-notetype--fix-notetype-name
   (emacs-anki-elisp-notetype--py-or
    (alist-get 'name spec) (alist-get 'noteType spec) (alist-get 'notetype spec))))

(provide 'emacs-anki-elisp-notetype)
;;; emacs-anki-elisp-notetype.el ends here
