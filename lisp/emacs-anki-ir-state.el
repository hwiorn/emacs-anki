;;; emacs-anki-ir-state.el --- IR configuration and org-id helper -*- lexical-binding: t; -*-

;;; Commentary:
;; Minimal module retained from v1.  Provides:
;; - Defcustoms shared between emacs-anki-ir.el functions
;; - `emacs-anki-ir-state--ensure-id': safe org-id creation for file and
;;   non-file buffers (used by import, extract, cloze, QA helpers).
;;
;; All v1 property-CRUD, scheduling, article-init, extract-creation,
;; hierarchy-traversal and buffer-flush code was removed in the v2
;; refactor.  SRS state now lives exclusively in Anki IR Meta cards.

;;; Code:

(require 'org)
(require 'org-id)

;;; Configuration

(defcustom emacs-anki-ir-default-priority 50
  "Default priority for new articles (0-100, lower = higher priority)."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-extract-priority-boost 5
  "Priority boost for extracts.
Extract priority = max(0, parent_priority - this value).
Lower number = higher importance."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-initial-interval 1.0
  "Initial interval in days for new articles."
  :type 'float :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-extract-initial-interval 2.0
  "Initial interval in days for new extracts."
  :type 'float :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-default-a-factor 2.0
  "Default interval growth multiplier."
  :type 'float :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-again-interval 1
  "Interval in days for Again grading."
  :type 'integer :group 'emacs-anki-ir)

;;; org-id helper

(defun emacs-anki-ir-state--ensure-id ()
  "Ensure current heading has an ID, return it.
Uses `org-id-get-create' for file-visiting buffers; falls back to
`org-id-new' for temp/non-file buffers (e.g. in tests)."
  (or (org-entry-get nil "ID")
      (if (buffer-file-name)
          (org-id-get-create)
        (let ((id (org-id-new)))
          (org-entry-put nil "ID" id)
          id))))

(provide 'emacs-anki-ir-state)
;;; emacs-anki-ir-state.el ends here
