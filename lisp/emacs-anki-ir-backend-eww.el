;;; emacs-anki-ir-backend-eww.el --- EWW backend for IR -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; EWW (Emacs Web Wowser) backend for web page reading.
;; Highlights are session-only (not persisted — pages may change).

;;; Code:

(require 'emacs-anki-ir-backend)
(require 'eww)

;; Forward declarations to avoid free-variable warnings
(defvar emacs-anki-ir--session)
(declare-function emacs-anki-ir-session-current-card "emacs-anki-ir-state")
(declare-function emacs-anki-ir--rpc "emacs-anki-ir")

(defface emacs-anki-ir-eww-highlight-face
  '((((class color) (background light))
     :background "#ffffcc" :extend t)
    (((class color) (background dark))
     :background "#3a3a00" :extend t)
    (t :underline t))
  "Face for IR highlighted text in EWW."
  :group 'emacs-anki-ir)

(defface emacs-anki-ir-eww-ignore-face
  '((((class color) (background light))
     :foreground "#999999" :strike-through t)
    (((class color) (background dark))
     :foreground "#666666" :strike-through t)
    (t :strike-through t))
  "Face for IR ignored text in EWW."
  :group 'emacs-anki-ir)

(cl-defmethod emacs-anki-ir-backend-open ((_backend (eql emacs-anki-ir-backend-eww)) source position)
  "Open URL SOURCE in eww and go to POSITION."
  (eww source)
  (when position
    (let* ((parts (split-string position "|"))
           (anchor (car parts))
           (offset (when (cadr parts) (string-to-number (cadr parts)))))
      (goto-char (point-min))
      (or (and (> (length anchor) 0) (search-forward anchor nil t))
          (when offset (goto-char (min offset (point-max))))))))

(cl-defmethod emacs-anki-ir-backend-get-region-text ((_backend (eql emacs-anki-ir-backend-eww)))
  "Return selected text in EWW buffer."
  (when (use-region-p)
    (buffer-substring-no-properties (region-beginning) (region-end))))

(cl-defmethod emacs-anki-ir-backend-get-position ((_backend (eql emacs-anki-ir-backend-eww)))
  "Return position as anchor-text|offset string."
  (let* ((pos (point))
         (anchor-len (min 40 (- (point-max) pos)))
         (anchor (replace-regexp-in-string
                  "\n" " "
                  (buffer-substring-no-properties pos (+ pos anchor-len)))))
    (format "%s|%d" anchor pos)))

(cl-defmethod emacs-anki-ir-backend-get-source-ref ((_backend (eql emacs-anki-ir-backend-eww)))
  "Return source reference for EWW page."
  (list :file (plist-get eww-data :url)
        :title (plist-get eww-data :title)
        :url (plist-get eww-data :url)))

(cl-defmethod emacs-anki-ir-backend-highlight-region ((_backend (eql emacs-anki-ir-backend-eww)) beg end)
  "Add highlight overlay in EWW (session-only)."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-eww-highlight-face)
    (overlay-put ov 'emacs-anki-ir 'highlight)
    ov))

(cl-defmethod emacs-anki-ir-backend-ignore-region ((_backend (eql emacs-anki-ir-backend-eww)) beg end)
  "Add ignore overlay in EWW (session-only)."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-eww-ignore-face)
    (overlay-put ov 'emacs-anki-ir 'ignore)
    ov))

(cl-defmethod emacs-anki-ir-backend-set-read-point ((_backend (eql emacs-anki-ir-backend-eww)) position)
  "Set read-point for EWW. Stored in IR Meta card."
  (let ((pos (or position (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-eww))))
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

(cl-defmethod emacs-anki-ir-backend-get-read-point ((_backend (eql emacs-anki-ir-backend-eww)))
  "Get read-point from IR Meta card fields."
  (when (and (bound-and-true-p emacs-anki-ir--session)
             (emacs-anki-ir-session-current-card emacs-anki-ir--session))
    (let* ((fields (alist-get 'fields
                     (emacs-anki-ir-session-current-card emacs-anki-ir--session)))
           (rp (alist-get 'IRReadPoint fields)))
      (when (and rp (not (string-empty-p rp))) rp))))

(cl-defmethod emacs-anki-ir-backend-split-points ((_backend (eql emacs-anki-ir-backend-eww)))
  "Return positions of horizontal rules as split points."
  (let (points)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^─\\{3,\\}" nil t)
        (push (match-beginning 0) points)))
    (nreverse points)))

(provide 'emacs-anki-ir-backend-eww)
;;; emacs-anki-ir-backend-eww.el ends here
