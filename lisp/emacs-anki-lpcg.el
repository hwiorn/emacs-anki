;;; emacs-anki-lpcg.el --- LPCG style/model helpers -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; Author: emacs-anki contributors

(require 'subr-x)
(require 'cl-lib)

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

(defun emacs-anki--org-push-line-notes (specs)
  "Create or update the notes of one LPCG heading, SPECS being one per line.
With as many recorded ids as lines the notes are edited in place, which keeps
their review history.  Otherwise the recorded notes are removed and every line
is created anew, as the Image Occlusion Enhanced push does.  The ids are
written to `ANKI_LPCG_NOTE_IDS' and the first to `ANKI_NOTE_ID'."
  (save-excursion
    (org-back-to-heading t)
    (let* ((old-ids (emacs-anki--org-lpcg-heading-note-ids))
           (ids
            (if (= (length old-ids) (length specs))
                (progn
                  (emacs-anki--rpc
                   "notes_update_batch"
                   `((notes . ,(vconcat
                                (cl-mapcar
                                 (lambda (id spec)
                                   `((noteId . ,id)
                                     (fields . ,(alist-get 'fields spec))))
                                 old-ids specs)))))
                  old-ids)
              (when old-ids
                (emacs-anki--rpc "notes_delete" `((noteIds . ,(vconcat old-ids)))))
              (let* ((prepared (emacs-anki--org-prepare-note-specs-for-create specs))
                     (response (emacs-anki--rpc
                                "notes_create_batch"
                                `((notes . ,(vconcat prepared))) 120)))
                (delq nil (mapcar (lambda (row)
                                    (alist-get 'noteId (alist-get 'result row)))
                                  (alist-get 'results response)))))))
      (when ids
        (org-entry-put (point) "ANKI_LPCG_NOTE_IDS"
                       (mapconcat #'number-to-string ids ","))
        (org-entry-put (point) "ANKI_NOTE_ID" (number-to-string (car ids))))
      (emacs-anki--mark-dirty 'org-create)
      (unless (= (length ids) (length specs))
        (user-error "Created %d of %d LPCG line notes" (length ids) (length specs)))
      (message "LPCG heading pushed as %d line notes" (length ids)))))

(provide 'emacs-anki-lpcg)

;;; emacs-anki-lpcg.el ends here
