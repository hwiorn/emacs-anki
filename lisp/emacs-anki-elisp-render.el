;;; emacs-anki-elisp-render.el --- Turning a template into a card -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;; Spec:     docs/research/2026-09-14-card-template-rendering.md
;;
;; Anki's template language is open-ended -- any add-on can add a filter --
;; and reimplementing all of it is a large piece of somebody else's program.
;; What the default notetypes use is six shapes, and those are here:
;;
;;   {{Field}}  {{FrontSide}}  {{#Field}}…{{/Field}}  {{^Field}}…{{/Field}}
;;   {{cloze:Field}}  {{type:Field}}
;;
;; Anything else is refused by name.  That is the point of the refusal: a
;; template using a filter this does not implement would otherwise render as a
;; card with a hole where the filter was, and a hole in a card is
;; indistinguishable from a field the user left empty.
;;
;; Every output shape here was measured from Anki 26.8.1 rather than read off
;; the grammar.  The two that are easy to get wrong: the notetype CSS belongs
;; to the rendered string and appears once per side, and `{{FrontSide}}'
;; expands to the question *without* it.
;;
;; No SQL and no scheduling.  This file is given fields and gives back strings.

;;; Code:

(require 'subr-x)

(define-error 'emacs-anki-elisp-render-unsupported
  "This card needs something the pure Emacs backend does not render")

(define-error 'emacs-anki-elisp-render-no-cloze
  "This cloze card has no deletion to hide")

(defconst emacs-anki-elisp-render--filters '("cloze" "type")
  "The filters this renderer implements.

`cloze' is rendered here.  `type' is not rendered by Anki either: it leaves a
marker for whoever is showing the card, which is measured behaviour, not a
shortcut.")

(defconst emacs-anki-elisp-render--tag "{{\\([^{}]*\\)}}"
  "One template tag, without its braces captured.")

;;; Fields

(defun emacs-anki-elisp-render--field (fields name)
  "Return the content of FIELDS entry NAME, or signal that there is none."
  (let ((cell (assoc name fields)))
    (unless cell
      (signal 'emacs-anki-elisp-render-unsupported
              (list (format "no field named %s on this note" name))))
    (or (cdr cell) "")))

(defun emacs-anki-elisp-render--blank-p (value)
  "Return non-nil when VALUE is what Anki counts as an empty field.

Measured from Anki 26.8.1, which applies one rule to conditionals and to
deciding which cards a note generates: strip the tags, and what is left
counts unless it is only whitespace.  So `<br>\=' and `<div></div>\=' are
empty and `&nbsp;\=' is not.

That last one was assumed the other way here, on the reasoning that it is
whitespace a user left behind.  It is text; Anki treats it as text; and a
card whose conditional field held one rendered differently in Emacs than in
Anki until this was measured."
  (string-empty-p
   (string-trim (replace-regexp-in-string "<[^>]*>" "" value))))

;;; The attribute escaping Anki uses inside a cloze span

(defun emacs-anki-elisp-render--escape-attribute (text)
  "Return TEXT escaped the way Anki escapes a cloze answer into an attribute.

Measured, because the rule is stricter than any ordinary HTML escaper and
guessing it produces attributes that differ from Anki's on ordinary text:
everything that is not an ASCII letter or digit and is below U+0100 becomes
an entity, and anything above stays as it is.  So a space becomes `&#x20;'
and a slash `&#x2F;', while `한' is left alone."
  (mapconcat
   (lambda (ch)
     (cond
      ((or (and (>= ch ?a) (<= ch ?z))
           (and (>= ch ?A) (<= ch ?Z))
           (and (>= ch ?0) (<= ch ?9)))
       (string ch))
      ((eq ch ?&) "&amp;")
      ((eq ch ?<) "&lt;")
      ((eq ch ?>) "&gt;")
      ((eq ch ?\") "&quot;")
      ((< ch 256) (format "&#x%02X;" ch))
      (t (string ch))))
   text ""))

;;; Cloze

(defconst emacs-anki-elisp-render--cloze
  "{{c\\([0-9]+\\)::\\(\\(?:.\\|\n\\)*?\\)\\(?:::\\(\\(?:.\\|\n\\)*?\\)\\)?}}"
  "One cloze deletion: its ordinal, its text, and its hint if it has one.")

(defun emacs-anki-elisp-render--cloze-text (text ordinal side)
  "Return TEXT with its cloze deletions rendered for ORDINAL on SIDE.

SIDE is `question' or `answer'.  The card's own ordinal is the one hidden;
every other ordinal is shown, on both sides, marked inactive.  Several
deletions may share an ordinal, and then they are all this card's.

Signals when nothing carries ORDINAL.  Anki generates such a card regardless
-- a cloze note with no markers still gets one, so the note cannot become
unreachable -- and shows an error where the card would be.  Rendering the
field instead would put the entire text on the question side, which is the
answer shown as the question."
  (unless (string-match-p (format "{{c%d::" ordinal) text)
    (signal 'emacs-anki-elisp-render-no-cloze
            (list (format "no cloze %d in this note" ordinal))))
  (replace-regexp-in-string
   emacs-anki-elisp-render--cloze
   (lambda (match)
     (let* ((number (string-to-number (match-string 1 match)))
            (body (match-string 2 match))
            (hint (match-string 3 match)))
       (cond
        ((/= number ordinal)
         (format "<span class=\"cloze-inactive\" data-ordinal=\"%d\">%s</span>"
                 number body))
        ((eq side 'question)
         (format "<span class=\"cloze\" data-cloze=\"%s\" data-ordinal=\"%d\">\
[%s]</span>"
                 (emacs-anki-elisp-render--escape-attribute body)
                 number (or hint "...")))
        (t
         (format "<span class=\"cloze\" data-ordinal=\"%d\">%s</span>"
                 number body)))))
   text t t))

;;; Refusing what is not implemented

(defun emacs-anki-elisp-render--check (template fields)
  "Signal unless every tag in TEMPLATE is one this renderer implements.

Checked over the whole template, including blocks a conditional will drop:
a card that renders today because a field happened to be empty and fails
tomorrow because it was filled in is worse than one that never rendered."
  (let ((start 0))
    (while (string-match emacs-anki-elisp-render--tag template start)
      (setq start (match-end 0))
      (let ((body (string-trim (match-string 1 template))))
        (cond
         ((string-empty-p body)
          (signal 'emacs-anki-elisp-render-unsupported
                  (list "an empty {{}} in the template")))
         ;; A conditional, open or close.  Its field must exist for the same
         ;; reason a plain reference must.
         ((memq (aref body 0) '(?# ?^ ?/))
          (emacs-anki-elisp-render--field fields (string-trim (substring body 1))))
         ((string= body "FrontSide"))
         ((string-match "\\`\\([^:]+\\):\\(.*\\)\\'" body)
          (let ((filter (string-trim (match-string 1 body)))
                (field (string-trim (match-string 2 body))))
            (unless (member filter emacs-anki-elisp-render--filters)
              (signal 'emacs-anki-elisp-render-unsupported
                      (list (format "the %s filter" filter))))
            (emacs-anki-elisp-render--field fields field)))
         (t (emacs-anki-elisp-render--field fields body)))))))

;;; Conditionals

(defun emacs-anki-elisp-render--close (template name from)
  "Return the bounds of the `{{/NAME}}' closing the block open at FROM.

Nesting of the same name is counted, so an inner block does not close an
outer one.  Nil when the template never closes it."
  (let ((depth 0) (start from) (found nil))
    (while (and (not found)
                (string-match emacs-anki-elisp-render--tag template start))
      (let ((body (string-trim (match-string 1 template)))
            (begin (match-beginning 0))
            (end (match-end 0)))
        (setq start end)
        (when (and (> (length body) 1)
                   (string= (string-trim (substring body 1)) name))
          (cond
           ((memq (aref body 0) '(?# ?^)) (setq depth (1+ depth)))
           ((eq (aref body 0) ?/)
            (if (= depth 0)
                (setq found (cons begin end))
              (setq depth (1- depth))))))))
    found))

(defun emacs-anki-elisp-render--conditionals (template fields)
  "Return TEMPLATE with every conditional block resolved against FIELDS."
  (let ((result template) (open nil))
    (while (setq open (string-match "{{\\([#^]\\)\\([^{}]+\\)}}" result))
      ;; Every piece of this match is read before anything that runs a
      ;; regexp of its own, because that would leave `match-end' describing
      ;; some other search.
      (let* ((kind (aref (match-string 1 result) 0))
             (raw (match-string 2 result))
             (body-start (match-end 0))
             (name (string-trim raw))
             (close (emacs-anki-elisp-render--close result name body-start)))
        (unless close
          (signal 'emacs-anki-elisp-render-unsupported
                  (list (format "the {{#%s}} block is never closed" name))))
        (let* ((blank (emacs-anki-elisp-render--blank-p
                       (emacs-anki-elisp-render--field fields name)))
               (keep (if (eq kind ?#) (not blank) blank)))
          (setq result
                (concat (substring result 0 open)
                        (if keep (substring result body-start (car close)) "")
                        (substring result (cdr close)))))))
    result))

;;; Expansion

(defun emacs-anki-elisp-render--expand (template fields side ordinal front-side)
  "Return TEMPLATE rendered over FIELDS for SIDE.

ORDINAL is the cloze deletion this card is for, and FRONT-SIDE the already
rendered question that `{{FrontSide}}' stands for."
  (let ((result (emacs-anki-elisp-render--conditionals template fields)))
    (replace-regexp-in-string
     emacs-anki-elisp-render--tag
     (lambda (match)
       ;; Rendering a tag runs regexps -- picking the filter apart, rendering
       ;; a cloze -- and `replace-regexp-in-string' decides how much of the
       ;; template it consumed from the match data this leaves behind.  Every
       ;; tag after the first one came out truncated until this was here.
       (save-match-data
         (let ((body (string-trim (match-string 1 match))))
           (cond
            ((string= body "FrontSide") (or front-side ""))
            ((string-match "\\`\\([^:]+\\):\\(.*\\)\\'" body)
             (let ((filter (string-trim (match-string 1 body)))
                   (field (string-trim (match-string 2 body))))
               (if (string= filter "type")
                   (format "[[type:%s]]" field)
                 (unless ordinal
                   (signal 'emacs-anki-elisp-render-unsupported
                           (list "a cloze template with no deletion to show")))
                 (emacs-anki-elisp-render--cloze-text
                  (emacs-anki-elisp-render--field fields field) ordinal side))))
            (t (emacs-anki-elisp-render--field fields body))))))
     result t t)))

(defun emacs-anki-elisp-render (&rest options)
  "Render one card.  Return a plist of `:question' and `:answer'.

OPTIONS:
  `:question-template'  the notetype template's front
  `:answer-template'    its back
  `:fields'             an alist of field name to content
  `:css'                the notetype's styling, prepended to each side
  `:cloze-ordinal'      which deletion this card is for, for a cloze notetype

Signals `emacs-anki-elisp-render-unsupported', naming what it was, when the
template asks for something not implemented here."
  (let* ((question-template (plist-get options :question-template))
         (answer-template (plist-get options :answer-template))
         (fields (plist-get options :fields))
         (css (plist-get options :css))
         (ordinal (plist-get options :cloze-ordinal)))
    (emacs-anki-elisp-render--check question-template fields)
    (emacs-anki-elisp-render--check answer-template fields)
    (let* ((question (emacs-anki-elisp-render--expand
                      question-template fields 'question ordinal nil))
           (answer (emacs-anki-elisp-render--expand
                    answer-template fields 'answer ordinal question))
           ;; Measured: the style leads each side, once, and `{{FrontSide}}'
           ;; above was given the body without it.
           (style (if (and css (not (string-empty-p css)))
                      (concat "<style>" css "</style>")
                    "")))
      (list :question (concat style question)
            :answer (concat style answer)))))

(provide 'emacs-anki-elisp-render)
;;; emacs-anki-elisp-render.el ends here
