;;; emacs-anki-lpcg.el --- LPCG style/model helpers -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; Author: emacs-anki contributors

(require 'subr-x)
(require 'cl-lib)
(require 'seq)

(defvar emacs-anki-org-lpcg-note-type)

(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))

(declare-function emacs-anki--org-subtree-body-raw "emacs-anki" ())
(declare-function emacs-anki--org-overlap-settings-from-entry "emacs-anki-ovcloze" (&rest _ignored))
(declare-function emacs-anki--org-overlap-settings-resolved "emacs-anki-ovcloze" (&optional value &rest _ignored))
(declare-function emacs-anki--org-ovcloze-segments "emacs-anki-ovcloze" (body source line-end))
(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-entry-put "org" (pom property value))
(declare-function emacs-anki--rpc "emacs-anki-backend" (api &optional args timeout))
(declare-function emacs-anki--mark-dirty "emacs-anki" (&optional reason))
(declare-function emacs-anki--org-prepare-note-specs-for-create "emacs-anki" (notes &optional ensured-cache))

(defconst emacs-anki-lpcg-front-template
  (mapconcat
   #'identity
   '("<div class=\"lpcg-title\">{{Title}}</div>"
     "{{#Author}}<div class=\"lpcg-author\">{{Author}}</div>{{/Author}}"
     "{{#Sequence}}<div class=\"lpcg-sequence\">#{{Sequence}}</div>{{/Sequence}}"
     "<div class=\"lpcg-context\">{{Context}}</div>"
     "<div class=\"lpcg-prompt\">{{#Prompt}}{{Prompt}}{{/Prompt}}{{^Prompt}}[...]{{/Prompt}}</div>")
   "\n")
  "Front template for the generated LPCG note type.")

(defconst emacs-anki-lpcg-back-template
  (mapconcat
   #'identity
   '("{{FrontSide}}"
     "<hr id=answer>"
     "<div class=\"lpcg-line\">{{Line}}</div>")
   "\n")
  "Back template for the generated LPCG note type.")

(defconst emacs-anki-lpcg-css
  (mapconcat
   #'identity
   '(".card {"
     "  text-align: left;"
     "}"
     ""
     ".lpcg-title {"
     "  font-weight: 700;"
     "  margin-bottom: 0.2em;"
     "}"
     ""
     ".lpcg-author,"
     ".lpcg-sequence {"
     "  color: #6b7280;"
     "  margin-bottom: 0.2em;"
     "}"
     ""
     ".lpcg-context,"
     ".lpcg-prompt,"
     ".lpcg-line {"
     "  white-space: pre-wrap;"
     "  line-height: 1.55;"
     "}"
     ""
     ".lpcg-prompt {"
     "  margin-top: 0.5em;"
     "  font-weight: 600;"
     "}"
     ""
     ".lpcg-line {"
     "  margin-top: 0.7em;"
     "}")
   "\n")
  "CSS for the generated LPCG note type.")

(defun emacs-anki-lpcg-note-type-spec (&optional note-type-name)
  "Return LPCG note-type provisioning spec for the bridge."
  (let* ((name (string-trim (or note-type-name emacs-anki-org-lpcg-note-type "")))
         (resolved-name (if (string-empty-p name)
                            "LPCG 1.0"
                          name)))
    `((name . ,resolved-name)
      (type . "basic")
      (fields . ("Line" "Context" "Title" "Author" "Sequence" "Prompt"))
      (templates . (((name . "Card 1")
                     (qfmt . ,emacs-anki-lpcg-front-template)
                     (afmt . ,emacs-anki-lpcg-back-template))))
      (css . ,emacs-anki-lpcg-css))))

(defun emacs-anki--org-ovcloze-lpcg-fields (segments heading settings index)
  "Return the LPCG fields of the note for segment INDEX of SEGMENTS.
INDEX is zero-based.  Line is that segment, Context the preceding N segments
\(N is the context size in SETTINGS) and Sequence the one-based position,
zero-padded.  HEADING is the Title."
  (let* ((context-size (max 0 (or (alist-get 'context settings nil nil #'equal) 0)))
         (context (string-join
                   (cl-subseq segments (max 0 (- index context-size)) index)
                   "\n"))
         (author (string-trim (or (org-entry-get (point) "ANKI_AUTHOR" t) "")))
         (prompt (if (string-empty-p context)
                     "[...]"
                   (format "%s\n[...]" context))))
    `(("Line" . ,(nth index segments))
      ("Context" . ,context)
      ("Title" . ,heading)
      ("Author" . ,author)
      ("Sequence" . ,(format "%03d" (1+ index)))
      ("Prompt" . ,prompt))))

(defun emacs-anki--org-subtree-fields-lpcg (&optional settings)
  "Return the LPCG fields of the heading at point, one note per line.
:fields are those of the first line's note and :extra-line-fields those of
the others, so a heading of one line is the single-note shape."
  (let* ((body (emacs-anki--org-subtree-body-raw))
         (heading (string-trim (org-get-heading t t t t)))
         (resolved-settings (or settings (emacs-anki--org-overlap-settings-from-entry)))
         (source (alist-get 'mode resolved-settings nil nil #'equal))
         (line-end (alist-get 'lineEnd resolved-settings nil nil #'equal))
         (segments (emacs-anki--org-ovcloze-segments body source line-end))
         (line-fields (cl-loop for index below (length segments)
                               collect (emacs-anki--org-ovcloze-lpcg-fields
                                        segments heading resolved-settings index))))
    (list :fields (car line-fields)
          :extra-line-fields (cdr line-fields)
          :settings (emacs-anki--org-overlap-settings-resolved resolved-settings)
          :segments (or segments nil))))

(define-error 'emacs-anki-lpcg-sync-unsupported
  "LPCG heading with several lines cannot be synced" 'user-error)

(defun emacs-anki--org-expand-line-specs (spec)
  "Return the note specs SPEC stands for, one per line of an LPCG heading.
SPEC holds the first line's note and the others' fields in `extraLineFields'.
A spec without them is returned alone."
  (let ((base (assq-delete-all 'extraLineFields (copy-alist spec))))
    (cons base
          (mapcar (lambda (fields)
                    (mapcar (lambda (pair)
                              (if (eq (car pair) 'fields) (cons 'fields fields) pair))
                            base))
                  (alist-get 'extraLineFields spec)))))

(defun emacs-anki--org-lpcg-heading-note-ids ()
  "Return the note ids the heading at point owns, from a previous push.
`ANKI_LPCG_NOTE_IDS' lists one per line; a heading pushed before there was a
note per line owns just its `ANKI_NOTE_ID'."
  (let ((raw (or (org-entry-get (point) "ANKI_LPCG_NOTE_IDS" nil)
                 (org-entry-get (point) "ANKI_NOTE_ID" nil))))
    (mapcar #'string-to-number (split-string (or raw "") "[, ]+" t))))

(defun emacs-anki--org-lpcg-reviewed-count (note-ids)
  "Return how many of the notes NOTE-IDS have at least one reviewed card."
  (let ((rows (alist-get 'rows
                         (emacs-anki--rpc
                          "browser_search"
                          `((query . ,(mapconcat (lambda (id) (format "nid:%d" id))
                                                 note-ids " OR "))
                            (limit . 100000))))))
    (length (seq-uniq
             (cl-loop for row in (append rows nil)
                      when (> (or (alist-get 'reps row) 0) 0)
                      collect (alist-get 'noteId row))))))

(defun emacs-anki--org-lpcg-confirm-drop (surplus-ids line-count)
  "Ask before the notes SURPLUS-IDS are deleted for a poem of LINE-COUNT lines.
The question says how many of them have been reviewed, the history that goes
with them.  Signal a `user-error' when the answer is no."
  (unless (yes-or-no-p
           (format (concat "The poem has %d lines now: drop %d surplus LPCG notes "
                           "(%d reviewed, their review history is lost)? ")
                   line-count (length surplus-ids)
                   (emacs-anki--org-lpcg-reviewed-count surplus-ids)))
    (user-error "LPCG push cancelled, no notes were changed")))

(defun emacs-anki--org-lpcg-create-line-notes (specs)
  "Create the notes of SPECS in one batch and return (RUN . STRAYS).
RUN is the ids of the notes from the first spec up to the first that failed,
which is what the heading can record, as it identifies a note by its place.
STRAYS are the ids of notes created after a failure: they sit at no recorded
line."
  (let* ((response (emacs-anki--rpc
                    "notes_create_batch"
                    `((notes . ,(vconcat (emacs-anki--org-prepare-note-specs-for-create specs)))
                      (continueOnError . t))
                    120))
         (by-index (make-vector (length specs) nil)))
    (dolist (row (append (alist-get 'results response) nil))
      (aset by-index (alist-get 'index row)
            (alist-get 'noteId (alist-get 'result row))))
    (let* ((ids (append by-index nil))
           (run (seq-take-while #'identity ids)))
      (cons run (delq nil (seq-drop ids (length run)))))))

(defun emacs-anki--org-push-line-notes (specs)
  "Create or update the notes of one LPCG heading, SPECS being one per line.
The notes the heading already has are edited in place, which keeps their
review history; lines beyond them are created.  Notes beyond the lines are
deleted, after asking, as that drops their history.  The ids are written to
`ANKI_LPCG_NOTE_IDS' and the first to `ANKI_NOTE_ID', also when only some of
the new lines were created."
  (save-excursion
    (org-back-to-heading t)
    (let* ((old-ids (emacs-anki--org-lpcg-heading-note-ids))
           (kept (seq-take old-ids (length specs)))
           (surplus (seq-drop old-ids (length specs)))
           (ids kept)
           strays)
      (when surplus
        (emacs-anki--org-lpcg-confirm-drop surplus (length specs)))
      (when kept
        (emacs-anki--rpc
         "notes_update_batch"
         `((notes . ,(vconcat
                      (cl-mapcar
                       (lambda (id spec)
                         `((noteId . ,id)
                           (fields . ,(alist-get 'fields spec))))
                       kept specs))))))
      (if surplus
          (emacs-anki--rpc "notes_delete" `((noteIds . ,(vconcat surplus))))
        (when (< (length kept) (length specs))
          (let ((created (emacs-anki--org-lpcg-create-line-notes
                          (seq-drop specs (length kept)))))
            (setq ids (append kept (car created))
                  strays (cdr created)))))
      (when ids
        (org-entry-put (point) "ANKI_LPCG_NOTE_IDS"
                       (mapconcat #'number-to-string ids ","))
        (org-entry-put (point) "ANKI_NOTE_ID" (number-to-string (car ids))))
      (emacs-anki--mark-dirty 'org-create)
      (when strays
        (emacs-anki--rpc "notes_delete" `((noteIds . ,(vconcat strays)))))
      (unless (= (length ids) (length specs))
        (user-error "Created %d of %d LPCG line notes" (length ids) (length specs)))
      (message "LPCG heading pushed as %d line notes" (length ids)))))

(provide 'emacs-anki-lpcg)

;;; emacs-anki-lpcg.el ends here
