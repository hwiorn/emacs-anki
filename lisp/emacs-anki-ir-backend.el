;;; emacs-anki-ir-backend.el --- Backend registry for IR -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Extensible backend system for incremental reading.
;; Each backend handles a specific document format (org, pdf, epub, eww).
;; Backends register by major-mode and implement cl-defgeneric methods.

;;; Code:

(require 'cl-lib)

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
