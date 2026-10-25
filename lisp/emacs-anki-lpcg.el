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
  "Create the notes of SPECS in one batch and return their ids, in order.
The id is nil for a spec whose note failed to be created."
  (let* ((response (emacs-anki--rpc
                    "notes_create_batch"
                    `((notes . ,(vconcat (emacs-anki--org-prepare-note-specs-for-create specs)))
                      (continueOnError . t))
                    120))
         (by-index (make-vector (length specs) nil)))
    (dolist (row (append (alist-get 'results response) nil))
      (aset by-index (alist-get 'index row)
            (alist-get 'noteId (alist-get 'result row))))
    (append by-index nil)))

(defun emacs-anki--org-lpcg-update-line-notes (ids specs)
  "Edit the notes IDS in place, one per spec of SPECS, and return those Anki lost.
A note deleted in Anki since the last push cannot be edited; its id is
returned so its line can be created again.  A note that is still there and
still cannot be edited is a real failure, signalled as a `user-error' naming
it."
  (let* ((response (emacs-anki--rpc
                    "notes_update_batch"
                    `((notes . ,(vconcat
                                 (cl-mapcar
                                  (lambda (id spec)
                                    `((noteId . ,id)
                                      (fields . ,(alist-get 'fields spec))))
                                  ids specs)))
                      (continueOnError . t))))
         (failures (mapcar (lambda (row)
                             (cons (nth (alist-get 'index row) ids)
                                   (alist-get 'error row)))
                           (append (alist-get 'errors response) nil))))
    (when failures
      (let* ((infos (append (emacs-anki--rpc
                             "notes_info"
                             `((notes . ,(vconcat (mapcar #'car failures)))))
                            nil))
             (gone (cl-loop for failure in failures
                            for info in infos
                            unless (alist-get 'noteId info)
                              collect (car failure))))
        (dolist (failure failures)
          (unless (memq (car failure) gone)
            (user-error "LPCG note %d could not be updated: %s"
                        (car failure) (cdr failure))))
        gone))))

(defun emacs-anki--org-push-line-notes (specs)
  "Create or update the notes of one LPCG heading, SPECS being one per line.
The notes the heading already has are edited in place, which keeps their
review history; a line whose note Anki no longer has, and lines beyond the
recorded notes, are created.  Notes beyond the lines are deleted, after
asking, as that drops their history.  The ids are written to
`ANKI_LPCG_NOTE_IDS', a line with no note as 0, and the first to
`ANKI_NOTE_ID', also when only some of the new lines were created."
  (save-excursion
    (org-back-to-heading t)
    (let* ((count (length specs))
           (old-ids (emacs-anki--org-lpcg-heading-note-ids))
           (kept (seq-take old-ids count))
           (surplus (seq-drop old-ids count)))
      (when surplus
        (emacs-anki--org-lpcg-confirm-drop surplus count))
      (let* ((gone (when kept (emacs-anki--org-lpcg-update-line-notes kept specs)))
             (slots (cl-loop for index below count
                             for id = (nth index kept)
                             collect (and id (not (memq id gone)) id)))
             (missing (cl-loop for index below count
                               unless (nth index slots) collect index))
             (created (when missing
                        (emacs-anki--org-lpcg-create-line-notes
                         (mapcar (lambda (index) (nth index specs)) missing)))))
        (cl-mapc (lambda (index id) (setf (nth index slots) id)) missing created)
        ;; The heading identifies a note by its place, so the record runs from
        ;; the first line to the last line that holds a note from before or
        ;; the first line that failed, whichever is later.  Notes made after
        ;; that point sit at no recorded line.
        (let* ((last-old (or (cl-loop for index below (length kept)
                                      unless (memq (nth index kept) gone)
                                        maximize index)
                             -1))
               (span (max (length (seq-take-while #'identity slots)) (1+ last-old)))
               (recorded (seq-take slots span))
               (ids (delq nil (copy-sequence recorded)))
               (strays (delq nil (seq-drop slots span)))
               (stale (seq-filter (lambda (id) (> id 0)) gone)))
          (when surplus
            (emacs-anki--rpc "notes_delete" `((noteIds . ,(vconcat surplus)))))
          (when ids
            (org-entry-put (point) "ANKI_LPCG_NOTE_IDS"
                           (mapconcat (lambda (id) (number-to-string (or id 0)))
                                      recorded ","))
            (org-entry-put (point) "ANKI_NOTE_ID" (number-to-string (car ids))))
          (emacs-anki--mark-dirty 'org-create)
          (when strays
            (emacs-anki--rpc "notes_delete" `((noteIds . ,(vconcat strays)))))
          (let ((replaced (if stale
                              (format "; Anki no longer had the notes %s, so their lines got new ones"
                                      (mapconcat #'number-to-string stale ", "))
                            "")))
            (unless (= (length ids) count)
              (user-error "Created %d of %d LPCG line notes%s" (length ids) count replaced))
            (message "LPCG heading pushed as %d line notes%s" count replaced)))))))

(provide 'emacs-anki-lpcg)

;;; emacs-anki-lpcg.el ends here
