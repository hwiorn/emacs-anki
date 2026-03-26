;;; emacs-anki-ir.el --- Incremental reading for emacs-anki -*- lexical-binding: t; -*-

;;; Commentary:
;; SuperMemo-grade incremental reading where Org stores content/metadata
;; and Anki serves as an invisible SRS scheduling engine.

;;; Code:

(require 'cl-lib)

;;; Configuration

(defcustom emacs-anki-ir-deck "IR"
  "Anki deck name for incremental reading."
  :type 'string :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-priority-step 10
  "Amount to change priority with +/- keys."
  :type 'integer :group 'emacs-anki-ir)

;;; IR Meta Note Type

(defconst emacs-anki-ir-meta-note-type "IR Meta"
  "Name of the Anki note type for IR meta cards.")

(defun emacs-anki-ir--meta-model-spec ()
  "Return IR Meta model specification for provisioning.
Follows existing pattern from `emacs-anki-ovcloze-note-type-spec'."
  `((name . ,emacs-anki-ir-meta-note-type)
    (type . "basic")
    (fields . ("IRType" "Title" "OrgID" "SourcePath" "SourceHash"
               "ParentOrgID" "RefTitle" "RefAuthor" "RefSource"))
    (templates . (((name . "Card 1")
                   (qfmt . "<div class='ir-meta'>
<span class='ir-type'>{{IRType}}</span>
<h2>{{Title}}</h2>
<p class='ir-ref'>{{RefTitle}} &mdash; {{RefAuthor}}</p>
<a href='org-protocol://ir-open?id={{OrgID}}'>Open in Emacs</a>
</div>")
                   (afmt . "<div class='ir-meta-back'>
<p>OrgID: {{OrgID}}</p>
<p>Source: {{SourcePath}}</p>
</div>"))))
    (css . ".ir-meta { font-family: sans-serif; padding: 1em; }
.ir-type { color: #666; text-transform: uppercase; font-size: 0.8em; letter-spacing: 0.05em; }
.ir-ref { color: #999; font-size: 0.9em; margin-top: 0.5em; }
.ir-meta a { display: inline-block; margin-top: 1em; padding: 0.5em 1em; background: #4a90d9; color: white; text-decoration: none; border-radius: 4px; }
.ir-meta a:hover { background: #357abd; }
.ir-meta-back { font-family: monospace; font-size: 0.85em; color: #666; }")))

(defun emacs-anki-ir--ensure-meta-model ()
  "Ensure IR Meta note type exists in Anki.
Uses `note_type_ensure' with spec wrapper, matching existing ovcloze pattern."
  (emacs-anki--rpc "note_type_ensure"
                   `((spec . ,(emacs-anki-ir--meta-model-spec)))
                   20))

;;; Meta card creation helper

(defun emacs-anki-ir--create-meta-card (org-id ir-type title &optional fields-extra)
  "Create an IR meta card in Anki and return the card ID.
ORG-ID is the org-id UUID. IR-TYPE is \"article\" or \"extract\".
TITLE is the display title. FIELDS-EXTRA is an optional alist of additional fields."
  (emacs-anki-ir--ensure-meta-model)
  (let* ((fields `((IRType . ,ir-type)
                   (Title . ,title)
                   (OrgID . ,org-id)))
         (fields (append fields (or fields-extra nil)))
         (result (emacs-anki--rpc "note_create"
                                  `((deck . ,emacs-anki-ir-deck)
                                    (notetype . ,emacs-anki-ir-meta-note-type)
                                    (fields . ,fields)
                                    (tags . ("ir")))
                                  20)))
    ;; Extract card ID from result (note_create returns noteId + cardIds)
    (let ((card-ids (alist-get 'cardIds result)))
      (when card-ids (car card-ids)))))

(provide 'emacs-anki-ir)
;;; emacs-anki-ir.el ends here
