;;; emacs-anki-ir-backend-epub.el --- EPUB backend for IR -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; EPUB backend for incremental reading using nov.el.
;; Only loaded when nov-mode is active.

;;; Code:

(require 'emacs-anki-ir-backend)

;; Forward declarations to avoid free-variable warnings
(defvar emacs-anki-ir--session)
(declare-function emacs-anki-ir-session-current-card "emacs-anki-ir-state")
(declare-function emacs-anki-ir--rpc "emacs-anki-ir")

(defface emacs-anki-ir-epub-highlight-face
  '((((class color) (background light))
     :background "#ffffcc" :extend t)
    (((class color) (background dark))
     :background "#3a3a00" :extend t)
    (t :underline t))
  "Face for IR highlighted text in EPUB."
  :group 'emacs-anki-ir)

(defface emacs-anki-ir-epub-ignore-face
  '((((class color) (background light))
     :foreground "#999999" :strike-through t)
    (((class color) (background dark))
     :foreground "#666666" :strike-through t)
    (t :strike-through t))
  "Face for IR ignored text in EPUB."
  :group 'emacs-anki-ir)

(cl-defmethod emacs-anki-ir-backend-open ((_backend (eql emacs-anki-ir-backend-epub)) source position)
  "Open EPUB SOURCE and go to POSITION (chapter|char-pos)."
  (find-file source)
  (when position
    (let* ((parts (split-string position "|"))
           (chapter (string-to-number (car parts)))
           (char-pos (when (cadr parts) (string-to-number (cadr parts)))))
      (when (and (boundp 'nov-documents-index) (fboundp 'nov-goto-document))
        (nov-goto-document chapter))
      (when char-pos
        (goto-char (min char-pos (point-max)))))))

(cl-defmethod emacs-anki-ir-backend-get-region-text ((_backend (eql emacs-anki-ir-backend-epub)))
  "Return selected text in EPUB buffer."
  (when (use-region-p)
    (buffer-substring-no-properties (region-beginning) (region-end))))

(cl-defmethod emacs-anki-ir-backend-get-position ((_backend (eql emacs-anki-ir-backend-epub)))
  "Return position as chapter|char-pos string."
  (format "%d|%d"
          (if (boundp 'nov-documents-index) nov-documents-index 0)
          (point)))

(cl-defmethod emacs-anki-ir-backend-get-source-ref ((_backend (eql emacs-anki-ir-backend-epub)))
  "Return source reference for EPUB."
  (list :file (buffer-file-name)
        :chapter (when (boundp 'nov-documents-index) nov-documents-index)
        :title (when (boundp 'nov-metadata)
                 (cdr (assq 'title nov-metadata)))))

(cl-defmethod emacs-anki-ir-backend-highlight-region ((_backend (eql emacs-anki-ir-backend-epub)) beg end)
  "Add highlight overlay in EPUB."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-epub-highlight-face)
    (overlay-put ov 'emacs-anki-ir 'highlight)
    ov))

(cl-defmethod emacs-anki-ir-backend-ignore-region ((_backend (eql emacs-anki-ir-backend-epub)) beg end)
  "Add ignore overlay in EPUB."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-epub-ignore-face)
    (overlay-put ov 'emacs-anki-ir 'ignore)
    ov))

(cl-defmethod emacs-anki-ir-backend-set-read-point ((_backend (eql emacs-anki-ir-backend-epub)) position)
  "Set read-point for EPUB. Stored in IR Meta card."
  (let ((pos (or position (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-epub))))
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

(cl-defmethod emacs-anki-ir-backend-get-read-point ((_backend (eql emacs-anki-ir-backend-epub)))
  "Get read-point from IR Meta card fields."
  (when (and (bound-and-true-p emacs-anki-ir--session)
             (emacs-anki-ir-session-current-card emacs-anki-ir--session))
    (let* ((fields (alist-get 'fields
                     (emacs-anki-ir-session-current-card emacs-anki-ir--session)))
           (rp (alist-get 'IRReadPoint fields)))
      (when (and rp (not (string-empty-p rp))) rp))))

(cl-defmethod emacs-anki-ir-backend-split-points ((_backend (eql emacs-anki-ir-backend-epub)))
  "Return chapter indices as split points."
  (when (boundp 'nov-documents)
    (cl-loop for i from 0 below (length nov-documents) collect i)))

(provide 'emacs-anki-ir-backend-epub)
;;; emacs-anki-ir-backend-epub.el ends here
