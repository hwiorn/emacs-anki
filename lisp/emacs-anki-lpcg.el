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

(defun emacs-anki--org-ovcloze-lpcg-fields (segments heading settings)
  (let* ((context-size (max 0 (or (alist-get 'context settings nil nil #'equal) 0)))
         (line (string-join segments "\n"))
         (context-lines (cl-subseq segments 0 (min context-size (length segments))))
         (context (string-join context-lines "\n"))
         (author (string-trim (or (org-entry-get (point) "ANKI_AUTHOR" t) "")))
         (prompt (if (string-empty-p context)
                     "[...]"
                   (format "%s\n[...]" context)))
         fields)
    (push (cons "Line" line) fields)
    (push (cons "Context" context) fields)
    (push (cons "Title" heading) fields)
    (push (cons "Author" author) fields)
    (push (cons "Sequence" "001") fields)
    (push (cons "Prompt" prompt) fields)
    (nreverse fields)))

(defun emacs-anki--org-subtree-fields-lpcg (&optional settings)
  (let* ((body (emacs-anki--org-subtree-body-raw))
         (heading (string-trim (org-get-heading t t t t)))
         (resolved-settings (or settings (emacs-anki--org-overlap-settings-from-entry)))
         (source (alist-get 'mode resolved-settings nil nil #'equal))
         (line-end (alist-get 'lineEnd resolved-settings nil nil #'equal))
         (segments (emacs-anki--org-ovcloze-segments body source line-end))
         (fields (emacs-anki--org-ovcloze-lpcg-fields segments heading resolved-settings)))
    (list :fields fields
          :settings (emacs-anki--org-overlap-settings-resolved resolved-settings)
          :segments (or segments nil))))

(provide 'emacs-anki-lpcg)

;;; emacs-anki-lpcg.el ends here
