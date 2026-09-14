;;; emacs-anki-ir-backend.el --- Backend registry for IR -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Extensible backend system for incremental reading.
;; Each backend handles a specific document format (org, pdf, epub, eww).
;; Backends register by major-mode and implement cl-defgeneric methods.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'thingatpt)

;;; Generic interface

(cl-defgeneric emacs-anki-ir-backend-open (backend source position)
  "Open SOURCE file and navigate to POSITION.")

(cl-defgeneric emacs-anki-ir-backend-get-region-text (backend)
  "Return text of current active region.")

(cl-defgeneric emacs-anki-ir-backend-get-position (backend)
  "Return current cursor position in backend-specific format.")

(cl-defgeneric emacs-anki-ir-backend-get-source-ref (backend)
  "Return source reference plist (:file :page :pos :title).")

(cl-defgeneric emacs-anki-ir-backend-highlight-region (backend beg end)
  "Highlight region from BEG to END.")

(cl-defgeneric emacs-anki-ir-backend-ignore-region (backend beg end)
  "Mark region from BEG to END as ignored (visual de-emphasis).")

(cl-defgeneric emacs-anki-ir-backend-get-read-point (backend)
  "Return stored read-point in backend-specific format.")

(cl-defgeneric emacs-anki-ir-backend-set-read-point (backend position)
  "Store read-point at POSITION.")

(cl-defgeneric emacs-anki-ir-backend-split-points (backend)
  "Return list of split point positions.")

(defun emacs-anki-ir-backend--term (text)
  "Return TEXT as a term to look up, or nil when it is only whitespace.
Newlines inside a selected phrase become single spaces, so a term that
was wrapped across lines is still the phrase the reader selected."
  (when text
    (let ((trimmed (string-trim
                    (replace-regexp-in-string "[ \t\n]+" " " text))))
      (unless (string-empty-p trimmed) trimmed))))

(cl-defgeneric emacs-anki-ir-backend-term-at-point (backend)
  "Return the term BACKEND finds under point, or nil if there is none.

An active region is the term when there is one, so a reader can look up a
phrase; otherwise it is the word at point.

Defined once for every backend rather than per format.  The only part that
differs between a PDF page and an Org buffer is how a selection is read,
and each backend already answers that through
`emacs-anki-ir-backend-get-region-text'."
  (emacs-anki-ir-backend--term
   (or (emacs-anki-ir-backend-get-region-text backend)
       (thing-at-point 'word t))))

;;; Registry

(defcustom emacs-anki-ir-backend-alist
  '((org-mode       . emacs-anki-ir-backend-org)
    (pdf-view-mode  . emacs-anki-ir-backend-pdf)
    (nov-mode       . emacs-anki-ir-backend-epub)
    (eww-mode       . emacs-anki-ir-backend-eww))
  "Alist mapping major-mode symbols to backend symbols."
  :type '(alist :key-type symbol :value-type symbol)
  :group 'emacs-anki-ir)

(defun emacs-anki-ir-backend--resolve (mode)
  "Resolve MODE to a backend symbol, or nil if none registered."
  (alist-get mode emacs-anki-ir-backend-alist))

(defun emacs-anki-ir-backend-register (mode backend)
  "Register BACKEND for MODE."
  (setf (alist-get mode emacs-anki-ir-backend-alist) backend))

(defun emacs-anki-ir-backend--current ()
  "Return backend for current buffer's major-mode, loading if needed.
Returns nil if no backend registered or dependency missing."
  (when-let* ((backend-sym (emacs-anki-ir-backend--resolve major-mode)))
    (require backend-sym nil t)
    backend-sym))

(provide 'emacs-anki-ir-backend)
;;; emacs-anki-ir-backend.el ends here
