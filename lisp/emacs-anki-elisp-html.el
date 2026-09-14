;;; emacs-anki-elisp-html.el --- Turning a field into the text it sorts by -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md
;;
;; A note's fields hold HTML; the text it is sorted and de-duplicated by is
;; that HTML with the markup taken out and the media references kept.  This
;; file does only that, and knows nothing about Anki beyond the shape of the
;; answer.
;;
;; Every rule below was measured from Anki 26.8.1 rather than chosen, and two
;; of them are reproduced although they look like mistakes:
;;
;;   * `&quot;' and `&apos;' are left alone while `&amp;' is decoded;
;;   * a tag ends at the first `>', even one inside an attribute.
;;
;; Both are what Anki stores.  A stripper that improved on either would file
;; the note somewhere Anki does not, and being right about HTML is not the
;; job -- agreeing about sort order is.

;;; Code:

(require 'sgml-mode)

(defconst emacs-anki-elisp-html--blocks
  "<\\(style\\|script\\)[^>]*>\\(?:.\\|\n\\)*?</\\1[^>]*>"
  "A style or script block, which goes with its contents rather than without.")

(defconst emacs-anki-elisp-html--media
  "<\\(?:img\\|object\\)[^>]*?\
\\(?:src\\|data\\)=\\(?:\"\\([^\"]*\\)\"\\|'\\([^']*\\)'\\|\\([^ >]*\\)\\)[^>]*>"
  "An image or object, and the three ways its file can be quoted.")

(defconst emacs-anki-elisp-html--tag "<[^>]*>"
  "Any remaining tag.

Ended by the first `>', which is what makes `<b class=\\='a>b\\='>' strip to
`b\\='>t' -- Anki's own behaviour, reproduced on purpose.")

(defconst emacs-anki-elisp-html--not-decoded '("apos")
  "Named entities Anki leaves alone although it knows the rest.

Measured: `&apos;' survives while `&quot;' and `&copy;' do not.  It is in
Emacs\='s own table, so it has to be taken back out -- and because decoding is
all or nothing (see below), an apostrophe written this way leaves every other
entity in the same field undecoded too.")

(defvar emacs-anki-elisp-html--names nil
  "Named entity to its character, built once from Emacs\='s own SGML table.")

(defun emacs-anki-elisp-html--names ()
  "Return the named entities this decodes, building the table on first use."
  (or emacs-anki-elisp-html--names
      (setq emacs-anki-elisp-html--names
            ;; The table is returned after the loop rather than as the
            ;; `dotimes' result form, which rebinds the counter.
            (let ((table (make-hash-table :test #'equal)))
              (dotimes (code 256)
                (let ((name (aref sgml-char-names code)))
                  (when (and name
                             (not (member name emacs-anki-elisp-html--not-decoded)))
                    ;; A non-breaking space decodes to an ordinary one.
                    (puthash name (if (= code #xA0) " " (string code)) table))))
              table))))

(defconst emacs-anki-elisp-html--entity
  "&\\(?:#\\(x\\)?\\([0-9a-fA-F]+\\)\\|\\([a-zA-Z][a-zA-Z0-9]*\\)\\);"
  "One character reference, numeric or named.")

(defun emacs-anki-elisp-html--decodable-p (text)
  "Return non-nil unless TEXT names an entity this does not know.

Anki decodes a field\='s entities or none of them: a single unknown name
leaves the whole field as it was.  Measured -- `&amp;&apos;\=' comes back
untouched, while `&amp;&quot;\=' comes back fully decoded."
  (let ((names (emacs-anki-elisp-html--names))
        (start 0)
        (ok t))
    (while (and ok (string-match emacs-anki-elisp-html--entity text start))
      (setq start (match-end 0))
      (let ((name (match-string 3 text)))
        (when (and name (not (gethash name names)))
          (setq ok nil))))
    ok))

(defun emacs-anki-elisp-html--decode (text)
  "Return TEXT with its character references decoded, or TEXT unchanged."
  (if (not (emacs-anki-elisp-html--decodable-p text))
      text
    (let ((names (emacs-anki-elisp-html--names)))
      (replace-regexp-in-string
       emacs-anki-elisp-html--entity
       (lambda (match)
         (let ((name (match-string 3 match)))
           (if name
               (gethash name names)
             (let ((code (string-to-number (match-string 2 match)
                                           (if (match-string 1 match) 16 10))))
               ;; U+00A0 is written as an ordinary space, as `&nbsp;' is.
               (if (= code #xA0) " " (string code))))))
       text t t))))

(defun emacs-anki-elisp-html-to-sort-text (field)
  "Return FIELD as the text a note is sorted and de-duplicated by.

Markup removed, media references kept as their filenames surrounded by
spaces, and entities decoded.  Whitespace is left as it is: Anki does not
trim, and a field of spaces sorts under spaces."
  (let ((text (or field "")))
    ;; Blocks first: their contents are not text and would otherwise survive
    ;; the tags being stripped from around them.
    (setq text (replace-regexp-in-string emacs-anki-elisp-html--blocks "" text t t))
    (setq text
          (replace-regexp-in-string
           emacs-anki-elisp-html--media
           (lambda (match)
             (concat " " (or (match-string 1 match)
                             (match-string 2 match)
                             (match-string 3 match)
                             "")
                     " "))
           text t t))
    (setq text (replace-regexp-in-string emacs-anki-elisp-html--tag "" text t t))
    ;; After the tags, not before: decoding `&lt;' first would manufacture
    ;; tags out of text the user wrote.
    (emacs-anki-elisp-html--decode text)))

(defun emacs-anki-elisp-html-blank-p (field)
  "Return non-nil when FIELD is what Anki counts as empty.

Strip the tags; what is left counts unless it is only whitespace.  So `<br>\='
and `<div></div>\=' are empty and `&nbsp;\=' is not -- measured, and the one
rule Anki uses both for `{{#Field}}\=' and for deciding which cards a note
generates."
  (string-empty-p
   (string-trim (replace-regexp-in-string emacs-anki-elisp-html--tag ""
                                          (or field "") t t))))

(provide 'emacs-anki-elisp-html)
;;; emacs-anki-elisp-html.el ends here
