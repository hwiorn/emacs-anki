;;; emacs-anki-ir-backend-pdf.el --- PDF backend for IR -*- lexical-binding: t; -*-

;;; Commentary:
;; PDF backend for incremental reading, using pdf-tools for viewing
;; and org-noter for annotation integration.
;; Only loaded when pdf-view-mode is active.

;;; Code:

(require 'emacs-anki-ir-backend)

;; pdf-tools functions used (checked at runtime, not compile-time):
;; pdf-view-goto-page, pdf-view-current-page, pdf-view-active-region-text
;; pdf-annot-add-highlight-markup-annotation

(cl-defmethod emacs-anki-ir-backend-open ((_backend (eql emacs-anki-ir-backend-pdf)) source position)
  "Open PDF SOURCE and go to POSITION (page|y-ratio format)."
  (find-file source)
  (when position
    (let* ((parts (split-string position "|"))
           (page (string-to-number (car parts))))
      (when (and (fboundp 'pdf-view-goto-page) (> page 0))
        (pdf-view-goto-page page)))))

(cl-defmethod emacs-anki-ir-backend-get-region-text ((_backend (eql emacs-anki-ir-backend-pdf)))
  "Return selected text in PDF buffer."
  (when (fboundp 'pdf-view-active-region-text)
    (car (pdf-view-active-region-text))))

(cl-defmethod emacs-anki-ir-backend-get-position ((_backend (eql emacs-anki-ir-backend-pdf)))
  "Return position as page|y-ratio string."
  (if (fboundp 'pdf-view-current-page)
      (format "%d|0.0" (pdf-view-current-page))
    "1|0.0"))

(cl-defmethod emacs-anki-ir-backend-get-source-ref ((_backend (eql emacs-anki-ir-backend-pdf)))
  "Return source reference for PDF."
  (list :file (buffer-file-name)
        :page (when (fboundp 'pdf-view-current-page) (pdf-view-current-page))
        :title (file-name-sans-extension (file-name-nondirectory (buffer-file-name)))))

(cl-defmethod emacs-anki-ir-backend-highlight-region ((_backend (eql emacs-anki-ir-backend-pdf)) _beg _end)
  "Highlight in PDF using pdf-tools annotation."
  (when (fboundp 'pdf-annot-add-highlight-markup-annotation)
    (pdf-annot-add-highlight-markup-annotation (pdf-view-active-region nil))))

(cl-defmethod emacs-anki-ir-backend-ignore-region ((_backend (eql emacs-anki-ir-backend-pdf)) _beg _end)
  "Strikeout in PDF using pdf-tools annotation."
  (when (fboundp 'pdf-annot-add-strikeout-markup-annotation)
    (pdf-annot-add-strikeout-markup-annotation (pdf-view-active-region nil))))

(cl-defmethod emacs-anki-ir-backend-set-read-point ((_backend (eql emacs-anki-ir-backend-pdf)) position)
  "Set read-point for PDF."
  (let ((pos (or position (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-pdf))))
    ;; PDF read-point stored in org property of the noter heading, not in PDF itself
    pos))

(cl-defmethod emacs-anki-ir-backend-get-read-point ((_backend (eql emacs-anki-ir-backend-pdf)))
  "Get read-point for PDF."
  nil)  ;; Delegated to org-noter heading property

(cl-defmethod emacs-anki-ir-backend-split-points ((_backend (eql emacs-anki-ir-backend-pdf)))
  "Return page numbers as split points."
  (when (fboundp 'pdf-info-number-of-pages)
    (cl-loop for i from 1 to (pdf-info-number-of-pages) collect i)))

(provide 'emacs-anki-ir-backend-pdf)
;;; emacs-anki-ir-backend-pdf.el ends here
