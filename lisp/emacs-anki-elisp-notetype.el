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

(defun emacs-anki-elisp-notetype--random-id ()
  "Return a random signed 64-bit id, as Anki gives fields and templates."
  (- (random (expt 2 64)) (expt 2 63)))

(defun emacs-anki-elisp-notetype--name (value)
  "Return VALUE as a name Anki stores: composed, trimmed, no double quote."
  (string-trim (string-replace "\"" ""
                               (ucs-normalize-NFC-string (format "%s" (or value ""))))))

(defun emacs-anki-elisp-notetype--unique (names)
  "Return NAMES with a `+' appended until none repeats ignoring case."
  (let ((seen nil) (result nil))
    (dolist (name names (nreverse result))
      (while (member-ignore-case name seen)
        (setq name (concat name "+")))
      (push name seen)
      (push name result))))

(defun emacs-anki-elisp-notetype--parse-spec (spec)
  "Return SPEC read the way the bridge reads it, as a plist, or refuse."
  (let* ((name (emacs-anki-elisp-notetype--name
                (or (alist-get 'name spec) (alist-get 'noteType spec)
                    (alist-get 'notetype spec))))
         (fields (seq-remove #'string-empty-p
                             (mapcar #'emacs-anki-elisp-notetype--name
                                     (append (alist-get 'fields spec) nil))))
         (type-raw (downcase (string-trim (format "%s" (or (alist-get 'type spec)
                                                           (alist-get 'modelType spec)
                                                           "")))))
         (templates (delq nil
                          (mapcar (lambda (row)
                                    (let ((tname (emacs-anki-elisp-notetype--name
                                                  (alist-get 'name row))))
                                      (unless (string-empty-p tname)
                                        (list :name tname
                                              :qfmt (format "%s" (or (alist-get 'qfmt row) ""))
                                              :afmt (format "%s" (or (alist-get 'afmt row) ""))))))
                                  (append (alist-get 'templates spec) nil)))))
    (when (string-empty-p name)
      (user-error "note type spec requires non-empty 'name'"))
    (unless fields
      (user-error "note type spec requires non-empty 'fields' list"))
    (list :name name
          :fields (emacs-anki-elisp-notetype--unique fields)
          :type (and (not (string-empty-p type-raw))
                     (if (member type-raw '("cloze" "1" "model_cloze")) 1 0))
          :templates (or templates
                         (list (list :name "Card 1" :qfmt "{{Front}}"
                                     :afmt "{{FrontSide}}<hr id=answer>{{Back}}")))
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
      (let ((conf (copy-alist (emacs-anki-elisp-db--col-json db "conf" 'array))))
        (setf (alist-get 'curModel conf) id)
        (emacs-anki-elisp-db-set-col-json db "conf" conf))
      row)))

(defun emacs-anki-elisp-notetype--update (db models entry parsed now update-templates update-css)
  "Bring ENTRY, a (KEY . ROW) of MODELS, up to PARSED; non-nil if written."
  (let* ((row (copy-tree (cdr entry)))
         (name (plist-get parsed :name))
         (field-names (mapcar (lambda (f) (alist-get 'name f)) (alist-get 'flds row)))
         (tmpls (append (alist-get 'tmpls row) nil))
         (missing-fields (seq-remove (lambda (f) (member f field-names))
                                     (plist-get parsed :fields)))
         (missing-templates (seq-remove
                             (lambda (tp) (seq-find (lambda (tm) (equal (alist-get 'name tm)
                                                                        (plist-get tp :name)))
                                                    tmpls))
                             (plist-get parsed :templates)))
         (changed nil))
    (when (or missing-fields missing-templates
              (and (plist-get parsed :type) (not (eql (plist-get parsed :type) (alist-get 'type row)))))
      (user-error "Note type %s lacks %s; changing its fields, cards or kind would force a \
full sync, which the pure Emacs backend does not do -- make the change in Anki"
                  name (string-join (append missing-fields
                                            (mapcar (lambda (tp) (plist-get tp :name))
                                                    missing-templates)
                                            (and (plist-get parsed :type) '("its kind")))
                                    ", ")))
    (when update-templates
      (dolist (template (plist-get parsed :templates))
        (let ((tmpl (seq-find (lambda (tm) (equal (alist-get 'name tm) (plist-get template :name)))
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
                           models)))
    changed))

(defun emacs-anki-elisp-notetype-ensure (db spec &rest options)
  "Make sure DB has the note type SPEC describes; return what happened.

OPTIONS: `:update-templates' and `:update-css', both true unless given as
nil, and `:now'.  Answers `:name', `:created', `:updated', `:field-count',
`:template-count' and `:id'.  A schema change is refused; see the file's
commentary.

It writes the note type, the configuration and the collection's modification
time separately, so the caller runs it inside one transaction."
  (let* ((parsed (emacs-anki-elisp-notetype--parse-spec spec))
         (now (or (plist-get options :now) (floor (float-time))))
         (update-templates (if (plist-member options :update-templates)
                               (plist-get options :update-templates) t))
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

(provide 'emacs-anki-elisp-notetype)
;;; emacs-anki-elisp-notetype.el ends here
