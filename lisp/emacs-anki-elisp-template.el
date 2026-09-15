;;; emacs-anki-elisp-template.el --- Anki's template parser, ported -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-native-note-type-ensure.allium
;; Source:   Anki's rslib/src/template.rs and notetype/mod.rs, read 2026-09-15
;;
;; A note type stores `req', the rule deciding which cards a note earns, and
;; Anki computes it from the question templates when the note type is saved.
;; Creating a note type here has to compute the same rule, and refuse the
;; templates Anki refuses, so this is a port of the parts of template.rs that
;; do that -- the tokenizer, the parser, `template_is_empty' and
;; `requirements' -- and of notetype/mod.rs's template checks.  Rendering is
;; elsewhere and is not affected.
;;
;; Checked against `test/data/anki-template-requirements.json', recorded from
;; Anki.
;;
;; A parsed template is a list of nodes: (text . STRING), (comment . STRING),
;; (replacement KEY FILTERS), (conditional KEY CHILDREN) and
;; (negated KEY CHILDREN).

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defconst emacs-anki-elisp-template--alt-directive "{{=<% %>=}}"
  "The directive that switches a template to `<%' and `%>' delimiters.")

(defconst emacs-anki-elisp-template--whitespace
  (string #x9 #xA #xB #xC #xD #x20 #x85 #xA0 #x1680
          #x2000 #x2001 #x2002 #x2003 #x2004 #x2005 #x2006 #x2007
          #x2008 #x2009 #x200A #x2028 #x2029 #x202F #x205F #x3000)
  "The code points Rust's `char::is_whitespace' recognizes (Unicode
White_Space=Yes), which is what `str::trim' and `str::trim_start' strip in
template.rs's `classify_handle' and `tokens' -- not just ASCII space, tab,
newline and CR.")

(defun emacs-anki-elisp-template--trim (string)
  "Trim leading and trailing Unicode whitespace from STRING, as Rust's `trim'."
  (string-trim string
               (concat "[" emacs-anki-elisp-template--whitespace "]+")
               (concat "[" emacs-anki-elisp-template--whitespace "]+")))

(defun emacs-anki-elisp-template--trim-start (string)
  "Trim leading Unicode whitespace from STRING, as Rust's `trim_start'."
  (string-trim-left string (concat "[" emacs-anki-elisp-template--whitespace "]+")))

(defconst emacs-anki-elisp-template--special-fields
  '("FrontSide" "Card" "CardFlag" "Deck" "Subdeck" "Tags" "Type" "CardID")
  "Names a template may use without a field of that name, as rslib lists them.")

(define-error 'emacs-anki-elisp-template-parse-error "Template does not parse")

(defun emacs-anki-elisp-template--classify (inner)
  "Return the token for the text INNER between a pair of delimiters."
  (let ((start (emacs-anki-elisp-template--trim
                (replace-regexp-in-string "\\`{+" "" inner))))
    (cond
     ;; rslib compares the byte length.
     ((< (string-bytes start) 2) (list 'replacement-token start))
     ((string-prefix-p "#" start)
      (list 'open (emacs-anki-elisp-template--trim-start (substring start 1))))
     ((string-prefix-p "/" start)
      (list 'close (emacs-anki-elisp-template--trim-start (substring start 1))))
     ((string-prefix-p "^" start)
      (list 'open-negated (emacs-anki-elisp-template--trim-start (substring start 1))))
     (t (list 'replacement-token start)))))

(defun emacs-anki-elisp-template--tokens (template)
  "Return TEMPLATE's tokens, in order, as template.rs lexes it.

The earliest delimited handlebar or complete comment wins; a start delimiter
with no end after it is text, and so is everything once none remains."
  (let* ((trimmed (emacs-anki-elisp-template--trim-start template))
         (alt (string-prefix-p emacs-anki-elisp-template--alt-directive trimmed))
         (text (if alt
                   (substring trimmed (length emacs-anki-elisp-template--alt-directive))
                 template))
         (open (if alt "<%" "{{"))
         (close (if alt "%>" "}}"))
         (pos 0)
         (tokens nil))
    (while (< pos (length text))
      (let* ((handle (let ((at (string-search open text pos)))
                       (and at (string-search close text (+ at (length open))) at)))
             (comment (let ((at (string-search "<!--" text pos)))
                        (and at (string-search "-->" text (+ at 4)) at)))
             (next (cond ((and handle comment) (min handle comment))
                         (t (or handle comment)))))
        (cond
         ((null next)
          (push (cons 'text (substring text pos)) tokens)
          (setq pos (length text)))
         ((> next pos)
          (push (cons 'text (substring text pos next)) tokens)
          (setq pos next))
         ((eql next handle)
          (let ((end (string-search close text (+ pos (length open)))))
            (push (emacs-anki-elisp-template--classify
                   (substring text (+ pos (length open)) end))
                  tokens)
            (setq pos (+ end (length close)))))
         (t
          (let ((end (string-search "-->" text (+ pos 4))))
            (push (cons 'comment (substring text (+ pos 4) end)) tokens)
            (setq pos (+ end 3)))))))
    (nreverse tokens)))

(defun emacs-anki-elisp-template--parse-inner (tokens open-tag)
  "Parse TOKENS, a list in a cons cell, until OPEN-TAG closes; return nodes."
  (let ((nodes nil) (done nil))
    (while (and (not done) (car tokens))
      (let ((token (pop (car tokens))))
        (pcase (car token)
          ((or 'text 'comment) (push token nodes))
          ('replacement-token
           (let ((parts (split-string (cadr token) ":")))
             (push (list 'replacement (car (last parts)) (reverse (butlast parts)))
                   nodes)))
          ('open
           (push (list 'conditional (cadr token)
                       (emacs-anki-elisp-template--parse-inner tokens (cadr token)))
                 nodes))
          ('open-negated
           (push (list 'negated (cadr token)
                       (emacs-anki-elisp-template--parse-inner tokens (cadr token)))
                 nodes))
          ('close
           (if (equal open-tag (cadr token))
               (setq done t)
             (signal 'emacs-anki-elisp-template-parse-error
                     (list (format "{{/%s}} closes nothing open" (cadr token)))))))))
    (when (and open-tag (not done))
      (signal 'emacs-anki-elisp-template-parse-error
              (list (format "{{#%s}} is never closed" open-tag))))
    (nreverse nodes)))

(defun emacs-anki-elisp-template-parse (template)
  "Return TEMPLATE parsed into nodes.
Signal `emacs-anki-elisp-template-parse-error' when it does not parse."
  (emacs-anki-elisp-template--parse-inner
   (list (emacs-anki-elisp-template--tokens (or template ""))) nil))

(defun emacs-anki-elisp-template--empty-p (nonempty nodes check-negated)
  "Return non-nil when NODES render nothing with the fields in NONEMPTY.
With CHECK-NEGATED nil, a negated conditional yields its children whatever
its key holds, as the legacy requirement cache wants."
  (catch 'renders
    (dolist (node nodes t)
      (pcase (car node)
        ('replacement
         (when (member (nth 1 node) nonempty) (throw 'renders nil)))
        ('conditional
         (when (and (member (nth 1 node) nonempty)
                    (not (emacs-anki-elisp-template--empty-p
                          nonempty (nth 2 node) check-negated)))
           (throw 'renders nil)))
        ('negated
         (unless (and check-negated (member (nth 1 node) nonempty))
           (unless (emacs-anki-elisp-template--empty-p
                    nonempty (nth 2 node) check-negated)
             (throw 'renders nil))))))))

(defun emacs-anki-elisp-template-requirements (template field-names)
  "Return (KIND ORDINALS) for question TEMPLATE over FIELD-NAMES, as in `req'.

KIND is \"any\", \"all\" or \"none\".  Any field that renders the template on
its own makes it \"any\" of those; failing that, the fields that cannot be
removed without the template going empty make it \"all\" of them -- provided
the whole set renders at all.  A template that does not parse requires
\"none\", which no note satisfies."
  (condition-case nil
      (let* ((nodes (emacs-anki-elisp-template-parse template))
             (indexed (seq-map-indexed #'cons field-names))
             (any (cl-loop for (name . ord) in indexed
                           unless (emacs-anki-elisp-template--empty-p (list name) nodes nil)
                           collect ord)))
        (if any
            (list "any" (sort any #'<))
          (let ((all (cl-loop for (name . ord) in indexed
                              when (emacs-anki-elisp-template--empty-p
                                    (remove name field-names) nodes nil)
                              collect ord)))
            (if (and all (not (emacs-anki-elisp-template--empty-p field-names nodes nil)))
                (list "all" (sort all #'<))
              (list "none" nil)))))
    (emacs-anki-elisp-template-parse-error (list "none" nil))))

(defconst emacs-anki-elisp-template--u32-max 4294967295
  "The largest value Rust's `u32::from_str' accepts.")

(defun emacs-anki-elisp-template--cloze-conditional-p (key)
  "Return non-nil when KEY is a card conditional such as `c1'.

rslib's `is_cloze_conditional' strips a leading `c' and parses the rest with
`str::parse::<u32>', which takes an optional leading `+' and rejects a value
over `u32::MAX' -- so `c+1' is a conditional and `c99999999999' is not, and
is left to be checked as an ordinary field name."
  (and (string-prefix-p "c" key)
       (let ((digits (string-remove-prefix "+" (substring key 1))))
         (and (string-match-p "\\`[0-9]+\\'" digits)
              (<= (string-to-number digits) emacs-anki-elisp-template--u32-max)))))

(defun emacs-anki-elisp-template--referenced (nodes cloze-only with-conditionals)
  "Return the field names NODES refer to.
CLOZE-ONLY keeps replacements with a `cloze' filter; WITH-CONDITIONALS adds
conditional keys other than card conditionals."
  (let ((names nil))
    (dolist (node nodes names)
      (pcase (car node)
        ('replacement
         (when (or (not cloze-only) (member "cloze" (nth 2 node)))
           (cl-pushnew (nth 1 node) names :test #'equal)))
        ((or 'conditional 'negated)
         (when (and with-conditionals
                    (not (emacs-anki-elisp-template--cloze-conditional-p (nth 1 node))))
           (cl-pushnew (nth 1 node) names :test #'equal))
         (dolist (name (emacs-anki-elisp-template--referenced
                        (nth 2 node) cloze-only with-conditionals))
           (cl-pushnew name names :test #'equal)))))))

(defun emacs-anki-elisp-template-problem (qfmt afmt field-names cloze)
  "Return why Anki would refuse a card with QFMT and AFMT, or nil.

FIELD-NAMES are the note type's fields; CLOZE is non-nil for a cloze note
type.  The checks are notetype/mod.rs's: both sides parse, the question
refers to at least one field, no side names a field that neither exists nor
is special, and a cloze note type has a `cloze:' replacement on both sides."
  (condition-case err
      (let* ((q (emacs-anki-elisp-template-parse qfmt))
             (a (emacs-anki-elisp-template-parse afmt))
             (q-fields (emacs-anki-elisp-template--referenced q nil t))
             (unknown (seq-find (lambda (name)
                                  (not (or (string-empty-p name)
                                           (member name emacs-anki-elisp-template--special-fields)
                                           (member name field-names))))
                                (append q-fields
                                        (emacs-anki-elisp-template--referenced a nil t)))))
        (cond
         ((null q-fields) "the question uses no field")
         (unknown (format "the template uses %s, which is not a field" unknown))
         ((and cloze (or (null (emacs-anki-elisp-template--referenced q t nil))
                         (null (emacs-anki-elisp-template--referenced a t nil))))
          "a cloze note type needs {{cloze:...}} on both sides")))
    (emacs-anki-elisp-template-parse-error (cadr err))))

(provide 'emacs-anki-elisp-template)
;;; emacs-anki-elisp-template.el ends here
