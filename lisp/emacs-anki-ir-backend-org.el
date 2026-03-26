;;; emacs-anki-ir-backend-org.el --- Org backend for IR -*- lexical-binding: t; -*-

;;; Commentary:
;; Org-mode backend for incremental reading.
;; Handles text selection, read-point (anchor|offset format),
;; highlights/ignores via overlays, and heading-based splitting.

;;; Code:

(require 'emacs-anki-ir-backend)
(require 'org)

;;; Faces

(defface emacs-anki-ir-highlight-face
  '((t :background "#ffffcc" :extend t))
  "Face for IR highlighted text."
  :group 'emacs-anki-ir)

(defface emacs-anki-ir-ignore-face
  '((t :foreground "#999999" :strike-through t))
  "Face for IR ignored text."
  :group 'emacs-anki-ir)

;;; Implementation

(cl-defmethod emacs-anki-ir-backend-open ((_backend (eql emacs-anki-ir-backend-org)) source position)
  "Open org SOURCE file and go to POSITION."
  (find-file source)
  (when position
    (let* ((parts (split-string position "|"))
           (anchor (car parts))
           (offset (when (cadr parts) (string-to-number (cadr parts)))))
      (goto-char (point-min))
      (or (and (> (length anchor) 0) (search-forward anchor nil t))
          (when offset
            (goto-char (min offset (point-max))))))))

(cl-defmethod emacs-anki-ir-backend-get-region-text ((_backend (eql emacs-anki-ir-backend-org)))
  "Return selected text in org buffer."
  (when (use-region-p)
    (buffer-substring-no-properties (region-beginning) (region-end))))

(cl-defmethod emacs-anki-ir-backend-get-position ((_backend (eql emacs-anki-ir-backend-org)))
  "Return position as anchor-text|offset string.
Anchor is first 40 non-newline chars at point for re-anchoring after edits."
  (let* ((pos (point))
         (anchor-len (min 40 (- (point-max) pos)))
         (raw (buffer-substring-no-properties pos (+ pos anchor-len)))
         (anchor (replace-regexp-in-string "\n" " " raw)))
    (format "%s|%d" anchor pos)))

(cl-defmethod emacs-anki-ir-backend-get-source-ref ((_backend (eql emacs-anki-ir-backend-org)))
  "Return source reference for current org buffer."
  (list :file (buffer-file-name)
        :heading (when (org-at-heading-p) (org-get-heading t t t t))
        :id (org-entry-get nil "ID")))

(cl-defmethod emacs-anki-ir-backend-highlight-region ((_backend (eql emacs-anki-ir-backend-org)) beg end)
  "Add highlight overlay from BEG to END."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-highlight-face)
    (overlay-put ov 'emacs-anki-ir 'highlight)
    ov))

(cl-defmethod emacs-anki-ir-backend-ignore-region ((_backend (eql emacs-anki-ir-backend-org)) beg end)
  "Add ignore overlay from BEG to END."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-ignore-face)
    (overlay-put ov 'emacs-anki-ir 'ignore)
    ov))

(cl-defmethod emacs-anki-ir-backend-set-read-point ((_backend (eql emacs-anki-ir-backend-org)) position)
  "Set read-point at POSITION (anchor|offset string) or current point.
Writes to ANKI_IR_READ_POINT org property."
  (let ((pos (or position (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-org))))
    (org-entry-put nil "ANKI_IR_READ_POINT" pos)
    pos))

(cl-defmethod emacs-anki-ir-backend-get-read-point ((_backend (eql emacs-anki-ir-backend-org)))
  "Return stored read-point from org property."
  (org-entry-get nil "ANKI_IR_READ_POINT"))

(cl-defmethod emacs-anki-ir-backend-split-points ((_backend (eql emacs-anki-ir-backend-org)))
  "Return list of child heading positions as split points."
  (let (points)
    (save-excursion
      (when (org-goto-first-child)
        (push (point) points)
        (while (org-get-next-sibling)
          (push (point) points))))
    (nreverse points)))

(provide 'emacs-anki-ir-backend-org)
;;; emacs-anki-ir-backend-org.el ends here
