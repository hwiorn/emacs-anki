;;; emacs-anki-mindmap.el --- Org-native mindmap view over the Anki collection -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; Author: emacs-anki contributors
;; Package-Requires: ((emacs "29.1"))
;; Keywords: tools, learning
;;
;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;; Read-only Org-native view over the Anki collection.  Three levels
;; by default: Deck → NoteType → title (truncated 60 chars + "…"), one
;; node per note.  The backends answer `browser_search' per card and
;; without note types or fields, so the deck comes from the cards and
;; the note type and first field from one `notes_info' call;
;; `emacs-anki-mindmap-card-limit' bounds how many cards are read.
;; Renders via Graphviz `dot' when the binary is on `exec-path',
;; otherwise falls back to a plain-text tree buffer.
;;
;; Spec:     docs/specs/2026-10-12-mindmap-1-design.md
;; Allium:   docs/requirements/2026-10-12-mindmap-1.allium
;; Plan:     docs/plans/2026-10-12-mindmap-1-plan.md

;;; Code:

(require 'cl-lib)
(require 'org)

(declare-function emacs-anki--rpc "emacs-anki" (api &optional args timeout))

(defgroup emacs-anki-mindmap nil
  "Org-native mindmap view over the Anki collection."
  :group 'emacs-anki)

(defcustom emacs-anki-mindmap-deck-filter ""
  "If non-empty, only notes in this deck appear in the mindmap."
  :type 'string
  :group 'emacs-anki-mindmap)

(defcustom emacs-anki-mindmap-title-max 60
  "Maximum number of characters kept from a note's title field.
Longer titles are truncated to this many characters and suffixed
with the U+2026 horizontal ellipsis."
  :type 'integer
  :group 'emacs-anki-mindmap)

(defcustom emacs-anki-mindmap-card-limit 5000
  "Maximum number of cards read from the collection for one mindmap.
`browser_search' answers per card, and a note with several cards (cloze,
reversed) uses several of them, so this bounds the work rather than the
number of notes shown.  When more cards match, the mindmap covers the
first ones and says so."
  :type 'integer
  :group 'emacs-anki-mindmap)

;; --- private helpers ----------------------------------------------------

(defun emacs-anki-mindmap--dot-available-p ()
  "Return non-nil if the Graphviz `dot' binary is on `exec-path'."
  (and (executable-find "dot") t))

(defun emacs-anki-mindmap--title-of (note)
  "Return the title of NOTE, a `notes_info' row, per the defcustoms.
The title is the value of the field with order 0, with line breaks and
runs of whitespace collapsed to single spaces so it stays on one line,
truncated to `emacs-anki-mindmap-title-max' characters."
  (let* ((fields (alist-get 'fields note))
         (first-field (or (cl-find 0 fields
                                   :key (lambda (field)
                                          (alist-get 'order (cdr field))))
                          (car fields)))
         (value (alist-get 'value (cdr first-field)))
         (raw (if (stringp value)
                  (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " value))
                "")))
    (if (> (length raw) emacs-anki-mindmap-title-max)
        (concat (substring raw 0 emacs-anki-mindmap-title-max) "…")
      raw)))

(defun emacs-anki-mindmap--group-by (keyfn list)
  "Group LIST by (KEYFN elem).  Returns a list of (KEY . ELEMS) cons cells.
Stable order: the order of first appearance of each key in LIST is
preserved.  `cl-group-by' from `cl-seq' would be cleaner but is not
in `cl-lib'; the project does not require `cl-seq' anywhere else,
so we inline a minimal version that depends only on `cl-lib'."
  (let ((groups nil)
        (order nil))
    (dolist (elem list)
      (let* ((key (funcall keyfn elem))
             (cell (assoc key groups)))
        (if cell
            (setcdr cell (cons elem (cdr cell)))
          (push key order)
          (push (list key elem) groups))))
    (mapcar (lambda (cell)
              (cons (car cell) (nreverse (cdr cell))))
            (nreverse groups))))

(defun emacs-anki-mindmap--search-query ()
  "Return the `browser_search' query for `emacs-anki-mindmap-deck-filter'.
Empty when no deck is filtered.  Only the quote and the backslash are
escaped.  `_' and `*' stay wildcards (the Elisp backend does not read
their escapes) and `deck:' also matches sub-decks; both only widen the
search, and `--card-rows' compares the deck name exactly afterwards."
  (if (string= emacs-anki-mindmap-deck-filter "")
      ""
    (format "deck:\"%s\""
            (replace-regexp-in-string "[\\\"]" "\\\\\\&"
                                      emacs-anki-mindmap-deck-filter))))

(defun emacs-anki-mindmap--card-rows ()
  "Return the `browser_search' rows (one per card) of the filtered deck.
Rows carry `noteId' and `deck' (the card's deck name).  Rows without a
`noteId' are dropped -- mindmap is notes-only -- and so are rows outside
`emacs-anki-mindmap-deck-filter'.  Tells the user when the collection
has more cards than `emacs-anki-mindmap-card-limit'."
  (let* ((resp (emacs-anki--rpc
                "browser_search"
                `((query . ,(emacs-anki-mindmap--search-query))
                  (limit . ,emacs-anki-mindmap-card-limit))))
         (rows (alist-get 'rows resp))
         (total (alist-get 'total resp)))
    (when (and (integerp total) (> total (length rows)))
      (message "Mindmap covers the first %d of %d cards; raise `emacs-anki-mindmap-card-limit' to see more"
               (length rows) total))
    (cl-remove-if-not
     (lambda (row)
       (and (alist-get 'noteId row)
            (or (string= emacs-anki-mindmap-deck-filter "")
                (equal (alist-get 'deck row) emacs-anki-mindmap-deck-filter))))
     rows)))

(defun emacs-anki-mindmap--entries ()
  "Return one (DECK MODEL TITLE) per note, in order of the notes' first card.
A note with several cards appears once, under the deck of its first card.
The model name and title come from a single `notes_info' call; a note it
cannot resolve (nil reply) is left out."
  (let ((seen (make-hash-table))
        (first-cards nil))
    (dolist (row (emacs-anki-mindmap--card-rows))
      (unless (gethash (alist-get 'noteId row) seen)
        (puthash (alist-get 'noteId row) t seen)
        (push row first-cards)))
    (setq first-cards (nreverse first-cards))
    (when first-cards
      (let ((notes (make-hash-table)))
        (dolist (note (emacs-anki--rpc
                       "notes_info"
                       `((notes . ,(mapcar (lambda (row) (alist-get 'noteId row))
                                           first-cards)))))
          (when (and (consp note) (alist-get 'modelName note))
            (puthash (alist-get 'noteId note) note notes)))
        (cl-loop for row in first-cards
                 for note = (gethash (alist-get 'noteId row) notes)
                 when note
                 collect (list (alist-get 'deck row)
                               (alist-get 'modelName note)
                               (emacs-anki-mindmap--title-of note)))))))

;; --- public surface ----------------------------------------------------

(defun emacs-anki-mindmap-build-tree ()
  "Return the outline tree (Deck → NoteType → title) of the collection.
The result is `((DECK ((MODEL (TITLE...)) ...)) ...)', one title per note.
See `emacs-anki-mindmap-card-limit' for how much of the collection is read."
  (let* ((entries (emacs-anki-mindmap--entries))
         (by-deck (emacs-anki-mindmap--group-by #'car entries)))
    (mapcar
     (lambda (deck-group)
       (list (car deck-group)
             (mapcar
              (lambda (model-group)
                (list (car model-group)
                      (mapcar #'caddr (cdr model-group))))
              (emacs-anki-mindmap--group-by #'cadr (cdr deck-group)))))
     by-deck)))

(defun emacs-anki-mindmap--dot-quote (string)
  "Return STRING as one quoted dot string.
The quote and the backslash are escaped, so no deck, note type or title
can end the string early."
  (concat "\""
          (replace-regexp-in-string "[\\\"]" "\\\\\\&" string)
          "\""))

(defun emacs-anki-mindmap--dot-id (&rest parts)
  "Return PARTS joined with \"/\" as one quoted dot identifier."
  (emacs-anki-mindmap--dot-quote (mapconcat #'identity parts "/")))

(defun emacs-anki-mindmap--unused-dot-id (deck model title used)
  "Return the identifier for TITLE under DECK and MODEL not yet in table USED.
It is the plain path while that is free and numbered after it otherwise; the
identifier is recorded in USED."
  (let ((n 1) id)
    (while (gethash (setq id (emacs-anki-mindmap--dot-id
                              deck model
                              (if (= n 1) title (format "%s #%d" title n))))
                    used)
      (cl-incf n))
    (puthash id t used)
    id))

(defun emacs-anki-mindmap-render-dot (tree)
  "Render TREE (as returned by `emacs-anki-mindmap-build-tree') as dot source.
The result is a complete Graphviz digraph, one node per (deck,
model, title) triple.  Edges connect each title to its model and
each model to its deck.  Notes that share a title under one deck and note
type are separate nodes: a title node's identifier carries a running number
from the second one on, and its label is always the title."
  (with-temp-buffer
    (insert "digraph mindmap {\n  rankdir=LR;\n  node [shape=box];\n")
    (dolist (deck-group tree)
      (let* ((deck (car deck-group))
             (deck-id (emacs-anki-mindmap--dot-id deck))
             (models (cadr deck-group)))
        (insert (format "  %s;\n" deck-id))
        (dolist (model-group models)
          (let* ((model (car model-group))
                 (model-id (emacs-anki-mindmap--dot-id deck model))
                 (titles (cadr model-group))
                 (used (make-hash-table :test 'equal)))
            (insert (format "  %s;\n" model-id))
            (insert (format "  %s -> %s;\n" deck-id model-id))
            (dolist (title titles)
              (let ((title-id (emacs-anki-mindmap--unused-dot-id deck model title used)))
                (insert (format "  %s [label=%s];\n"
                                title-id (emacs-anki-mindmap--dot-quote title)))
                (insert (format "  %s -> %s;\n" model-id title-id))))))))
    (insert "}\n")
    (buffer-string)))

(defun emacs-anki-mindmap--render-text-buffer (tree)
  "Render TREE as an Org outline in the `*mindmap*' buffer and return it.
Deck, note type and title are headings of level 1, 2 and 3.  The buffer
is reused: its contents are replaced, not a new buffer made, each time.
No external dependencies; this is the fallback when `dot' is not on PATH."
  (let ((buf (get-buffer-create "*mindmap*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (dolist (deck-group tree)
          (insert (format "* %s\n" (car deck-group)))
          (dolist (model-group (cadr deck-group))
            (insert (format "** %s\n" (car model-group)))
            (dolist (title (cadr model-group))
              (insert (format "*** %s\n" title)))))
        (org-mode)
        (goto-char (point-min)))
      (setq buffer-read-only t))
    buf))

(defun emacs-anki-mindmap-render (tree &optional outfile)
  "Render TREE to OUTFILE (an SVG) when `dot' is on PATH, else a text buffer.
When OUTFILE is nil and `dot' is available, write to a temporary
file in `temporary-file-directory' and return its path.  When
`dot' is unavailable, ignore OUTFILE and return a text buffer."
  (if (not (emacs-anki-mindmap--dot-available-p))
      (emacs-anki-mindmap--render-text-buffer tree)
    (let* ((dot (emacs-anki-mindmap-render-dot tree))
           (target (or outfile
                       (expand-file-name
                        (make-temp-name "emacs-anki-mindmap-")
                        temporary-file-directory))))
      (with-temp-file target
        (insert dot))
      ;; Run `dot -Tsvg <target> -o <target-with-svg>'.
      (let* ((out (concat (file-name-sans-extension target) ".svg"))
             (rc (unwind-protect
                     (call-process "dot" nil nil nil
                                   (concat "-Tsvg") "-o" out target)
                   (when (and (file-exists-p target) (not (equal target out)))
                     (delete-file target)))))
        (if (and (eq rc 0) (file-exists-p out))
            out
          (emacs-anki-mindmap--render-text-buffer tree))))))

(defun emacs-anki-mindmap-open ()
  "Build, render, and display the mindmap of the current Anki collection.
When `dot' is available on a graphic display (or in batch), render to an
SVG file and display it in `*mindmap-svg*'.  In a terminal session or when
`dot' is unavailable, switch to the `*mindmap*' text-tree buffer."
  (interactive)
  (let* ((tree (emacs-anki-mindmap-build-tree))
         (out (if (and (not noninteractive) (not (display-graphic-p)))
                  (emacs-anki-mindmap--render-text-buffer tree)
                (emacs-anki-mindmap-render tree))))
    (if (stringp out)
        (progn
          (switch-to-buffer (get-buffer-create "*mindmap-svg*"))
          (let ((inhibit-read-only t))
            (erase-buffer)
            (if (and (display-graphic-p) (image-type-available-p 'svg))
                (insert-image (create-image out 'svg))
              (insert-file-contents out)
              (shr-render-region (point-min) (point-max))))
          (current-buffer))
      (switch-to-buffer out)
      out)))

(provide 'emacs-anki-mindmap)
;;; emacs-anki-mindmap.el ends here
