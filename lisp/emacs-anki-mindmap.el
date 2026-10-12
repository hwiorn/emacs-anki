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
;; by default: Deck → NoteType → title (truncated 60 chars + "…").
;; Renders via Graphviz `dot' when the binary is on `exec-path',
;; otherwise falls back to a plain-text tree buffer.
;;
;; Spec:     docs/specs/2026-10-12-mindmap-1-design.md
;; Allium:   docs/requirements/2026-10-12-mindmap-1.allium
;; Plan:     docs/plans/2026-10-12-mindmap-1-plan.md

;;; Code:

(require 'cl-lib)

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

(defvar emacs-anki-mindmap--rpc-calls nil
  "List of API names passed to `emacs-anki--rpc' during a mindmap run.
Test-only spy; production code never reads this.  MINDMAP-1 is
read-only — the assertion `no-rpc-mutation' is checked against this
list in the test suite.")

;; --- private helpers ----------------------------------------------------

(defun emacs-anki-mindmap--record-rpc (api)
  "Record API in `emacs-anki-mindmap--rpc-calls' (test spy)."
  (push api emacs-anki-mindmap--rpc-calls))

(defun emacs-anki-mindmap--dot-available-p ()
  "Return non-nil if the Graphviz `dot' binary is on `exec-path'."
  (and (executable-find "dot") t))

(defun emacs-anki-mindmap--title-of (row)
  "Return the first scalar field value of ROW, truncated per the defcustom.
`browser_search' rows are alists with a `fields' alist whose values
are strings.  We take the first field whose value is a non-empty
string; everything else is dropped to keep nodes identifiable."
  (let* ((fields (alist-get 'fields row))
         (raw (or (and (consp fields)
                       (let ((v (cdar fields)))
                         (and (stringp v) (not (string= v "")) v)))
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

(defun emacs-anki-mindmap--rows ()
  "Return the list of `browser_search' rows after applying `deck-filter'.
Card-only rows (no `noteId') are dropped — mindmap is notes-only."
  (let* ((resp (emacs-anki--rpc "browser_search" nil))
         (rows (alist-get 'rows resp))
         (rows (cl-remove-if-not
                (lambda (r) (and (alist-get 'noteId r)
                                  (alist-get 'modelName r)
                                  (alist-get 'deckName r)))
                rows)))
    (emacs-anki-mindmap--record-rpc "browser_search")
    (if (string= emacs-anki-mindmap-deck-filter "")
        rows
      (cl-remove-if-not
       (lambda (r) (equal (alist-get 'deckName r)
                          emacs-anki-mindmap-deck-filter))
       rows))))

;; --- public surface ----------------------------------------------------

(defun emacs-anki-mindmap-build-tree ()
  "Return the outline tree (Deck → NoteType → title) of the collection.
The result is `((DECK ((MODEL (TITLE...)) ...)) ...)'.  Card-only
rows (no `noteId', no `modelName', no `deckName') are dropped."
  (let* ((rows (emacs-anki-mindmap--rows))
         (by-deck (emacs-anki-mindmap--group-by (lambda (r) (alist-get 'deckName r)) rows)))
    (mapcar
     (lambda (deck-group)
       (let* ((deck (car deck-group))
              (deck-rows (cdr deck-group))
              (by-model (emacs-anki-mindmap--group-by (lambda (r) (alist-get 'modelName r))
                                                     deck-rows)))
         (list deck
               (mapcar
                (lambda (model-group)
                  (let* ((model (car model-group))
                         (model-rows (cdr model-group))
                         (titles (mapcar #'emacs-anki-mindmap--title-of model-rows)))
                    (list model titles)))
                by-model))))
     by-deck)))

(defun emacs-anki-mindmap-render-dot (tree)
  "Render TREE (as returned by `emacs-anki-mindmap-build-tree') as dot source.
The result is a complete Graphviz digraph, one node per (deck,
model, title) triple.  Edges connect each title to its model and
each model to its deck."
  (with-temp-buffer
    (insert "digraph mindmap {\n  rankdir=LR;\n  node [shape=box];\n")
    (dolist (deck-group tree)
      (let* ((deck (car deck-group))
             (deck-id (format "\"%s\"" deck))
             (models (cadr deck-group)))
        (insert (format "  %s;\n" deck-id))
        (dolist (model-group models)
          (let* ((model (car model-group))
                 (model-id (format "\"%s/%s\"" deck model))
                 (titles (cadr model-group)))
            (insert (format "  %s;\n" model-id))
            (insert (format "  %s -> %s;\n" deck-id model-id))
            (dolist (title titles)
              (let ((title-id (format "\"%s/%s/%s\"" deck model title)))
                (insert (format "  %s;\n" title-id))
                (insert (format "  %s -> %s;\n" model-id title-id))))))))
    (insert "}\n")
    (buffer-string)))

(defun emacs-anki-mindmap--render-text-buffer (tree)
  "Render TREE as a plain-text outline in a new buffer.
The buffer is named `*mindmap*' and returned.  No external
dependencies; this is the fallback when `dot' is not on PATH."
  (let ((buf (generate-new-buffer "*mindmap*")))
    (with-current-buffer buf
      (dolist (deck-group tree)
        (let* ((deck (car deck-group))
               (models (cadr deck-group)))
          (insert (format "* %s\n" deck))
          (dolist (model-group models)
            (let* ((model (car model-group))
                   (titles (cadr model-group)))
              (insert (format "** %s\n" model))
              (dolist (title titles)
                (insert (format "*** %s\n" title))))))))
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
             (rc (call-process "dot" nil nil nil
                               (concat "-Tsvg") "-o" out target)))
        (if (and (eq rc 0) (file-exists-p out))
            out
          (emacs-anki-mindmap--render-text-buffer tree))))))

(defun emacs-anki-mindmap-open ()
  "Build, render, and display the mindmap of the current Anki collection.
When `dot' is available, render to an SVG file and display it in
the current buffer via `shr-render-region' (terminal + GUI).
Otherwise, switch to the `*mindmap*' text-tree buffer."
  (interactive)
  (let* ((tree (emacs-anki-mindmap-build-tree))
         (out (emacs-anki-mindmap-render tree)))
    (if (stringp out)
        (progn
          (switch-to-buffer (generate-new-buffer "*mindmap-svg*"))
          (insert-file-contents out)
          (shr-render-region (point-min) (point-max))
          (current-buffer))
      (switch-to-buffer out)
      out)))

(provide 'emacs-anki-mindmap)
;;; emacs-anki-mindmap.el ends here
