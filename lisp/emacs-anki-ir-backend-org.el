;;; emacs-anki-ir-backend-org.el --- Org backend for IR -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Org-mode backend for incremental reading.
;; Handles text selection, read-point (anchor|offset format),
;; highlights/ignores via overlays, and heading-based splitting.

;;; Code:

(require 'emacs-anki-ir-backend)
(require 'org)

;; Forward declarations to avoid free-variable warnings
(defvar emacs-anki-ir--session)
(declare-function emacs-anki-ir-session-current-card "emacs-anki-ir-state")
(declare-function emacs-anki-ir--rpc "emacs-anki-ir")

;;; Faces

(defface emacs-anki-ir-highlight-face
  '((((class color) (background light))
     :background "#ffffcc" :extend t)
    (((class color) (background dark))
     :background "#3a3a00" :extend t)
    (t :underline t))
  "Face for IR highlighted text."
  :group 'emacs-anki-ir)

(defface emacs-anki-ir-ignore-face
  '((((class color) (background light))
     :foreground "#999999" :strike-through t)
    (((class color) (background dark))
     :foreground "#666666" :strike-through t)
    (t :strike-through t))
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
Writes to ANKI_IR_READ_POINT org property and syncs to Anki IR Meta card."
  (let ((pos (or position (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-org))))
    ;; Legacy: still store in org property for compatibility
    (org-entry-put nil "ANKI_IR_READ_POINT" pos)
    ;; v2: also store in Anki IR Meta card
    (when (and (bound-and-true-p emacs-anki-ir--session)
               (emacs-anki-ir-session-current-card emacs-anki-ir--session))
      (let ((note-id (alist-get 'noteId
                       (emacs-anki-ir-session-current-card emacs-anki-ir--session))))
        (when note-id
          (condition-case nil
              (emacs-anki-ir--rpc "note_update"
                               `((noteId . ,note-id)
                                 (fields . ((IRReadPoint . ,pos))))
                               10)
            (error nil)))))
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

;;; Overlay persistence

(defun emacs-anki-ir-backend-org--serialize-overlays (type)
  "Serialize overlays of TYPE (highlight or ignore) to property string.
Format: anchor1|len,anchor2|len,..."
  (let ((ovs (cl-remove-if-not
              (lambda (ov) (eq (overlay-get ov 'emacs-anki-ir) type))
              (overlays-in (point-min) (point-max))))
        parts)
    (dolist (ov ovs)
      (let* ((beg (overlay-start ov))
             (end (overlay-end ov))
             (len (- end beg))
             (anchor-len (min 30 len))
             (anchor (replace-regexp-in-string
                      "\n" " "
                      (buffer-substring-no-properties beg (+ beg anchor-len)))))
        (push (format "%s|%d" anchor len) parts)))
    (when parts (string-join (nreverse parts) ","))))

(defun emacs-anki-ir-backend-org--restore-overlays (prop-value type face)
  "Restore overlays from PROP-VALUE string for TYPE with FACE."
  (when (and prop-value (not (string-empty-p prop-value)))
    (let ((entries (split-string prop-value ",")))
      (dolist (entry entries)
        (let* ((parts (split-string entry "|"))
               (anchor (car parts))
               (len (when (cadr parts) (string-to-number (cadr parts)))))
          (when (and anchor len (> (length anchor) 0))
            (save-excursion
              (goto-char (point-min))
              (if (search-forward anchor nil t)
                  (let* ((beg (match-beginning 0))
                         (end (min (+ beg len) (point-max)))
                         (ov (make-overlay beg end)))
                    (overlay-put ov 'face face)
                    (overlay-put ov 'emacs-anki-ir type))
                (message "[IR] Warning: highlight anchor not found: %s..."
                         (truncate-string-to-width anchor 20 nil nil "..."))))))))))

(defun emacs-anki-ir-backend-org-save-overlays ()
  "Save highlight and ignore overlays to org properties."
  (let ((highlights (emacs-anki-ir-backend-org--serialize-overlays 'highlight))
        (ignores (emacs-anki-ir-backend-org--serialize-overlays 'ignore)))
    (if highlights
        (org-entry-put nil "ANKI_IR_HIGHLIGHTS" highlights)
      (org-entry-delete nil "ANKI_IR_HIGHLIGHTS"))
    (if ignores
        (org-entry-put nil "ANKI_IR_IGNORES" ignores)
      (org-entry-delete nil "ANKI_IR_IGNORES"))))

(defun emacs-anki-ir-backend-org-restore-overlays ()
  "Restore highlight and ignore overlays from org properties.
Overlays already in the buffer are removed first: this runs on every
presentation, and a second restore on top of the first would double each
overlay and then be saved back as a double."
  (dolist (ov (overlays-in (point-min) (point-max)))
    (when (overlay-get ov 'emacs-anki-ir)
      (delete-overlay ov)))
  (let ((highlights (org-entry-get nil "ANKI_IR_HIGHLIGHTS"))
        (ignores (org-entry-get nil "ANKI_IR_IGNORES")))
    (emacs-anki-ir-backend-org--restore-overlays
     highlights 'highlight 'emacs-anki-ir-highlight-face)
    (emacs-anki-ir-backend-org--restore-overlays
     ignores 'ignore 'emacs-anki-ir-ignore-face)))

(provide 'emacs-anki-ir-backend-org)
;;; emacs-anki-ir-backend-org.el ends here
