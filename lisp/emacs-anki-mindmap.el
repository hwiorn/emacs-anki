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

(declare-function emacs-anki-study "emacs-anki" (&optional deck))
(declare-function emacs-anki-browser "emacs-anki" (&optional query))
(declare-function emacs-anki-context-actions "emacs-anki-ux" ())
(declare-function emacs-anki-ux--install-context-menu "emacs-anki-ux" ())

(defcustom emacs-anki-mindmap-max-notes-per-branch nil
  "Maximum note leaves shown per branch in mindmap output (nil = unlimited)."
  :type '(choice (const :tag "Unlimited" nil)
                 (integer :tag "Max notes per branch"))
  :group 'emacs-anki-mindmap)

(defvar-local emacs-anki-mindmap--group-mode 'deck
  "Buffer-local grouping mode (`deck' or `tag') for `*mindmap*'.")

(defvar-local emacs-anki-mindmap--filter ""
  "Buffer-local deck filter prefix for `*mindmap*'.")

(defun emacs-anki-mindmap--clean-markup (text)
  "Strip HTML tags, entities, and Anki cloze wrappers from TEXT."
  (let ((s (or text "")))
    (setq s (replace-regexp-in-string
             "{{c[0-9]+::\\([^}:]+\\)\\(?:::[^}]*\\)?}}" "[\\1]" s))
    (setq s (replace-regexp-in-string "<br\\s-*/?>" " " s))
    (setq s (replace-regexp-in-string "<[^>]+>" "" s))
    (setq s (replace-regexp-in-string "&nbsp;" " " s))
    (setq s (replace-regexp-in-string "&amp;" "&" s))
    (setq s (replace-regexp-in-string "&lt;" "<" s))
    (setq s (replace-regexp-in-string "&gt;" ">" s))
    (setq s (replace-regexp-in-string "&quot;" "\"" s))
    (setq s (replace-regexp-in-string "&#39;" "'" s))
    (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " s))))

(defun emacs-anki-mindmap--title-of (note)
  "Return the title of NOTE, a `notes_info' row, per the defcustoms.
The title is the value of the field with order 0, with HTML/cloze markup
stripped and whitespace collapsed to single spaces, truncated to
`emacs-anki-mindmap-title-max' characters."
  (let* ((fields (alist-get 'fields note))
         (first-field (or (cl-find 0 fields
                                   :key (lambda (field)
                                          (alist-get 'order (cdr field))))
                          (car fields)))
         (value (alist-get 'value (cdr first-field)))
         (raw (if (stringp value)
                  (emacs-anki-mindmap--clean-markup value)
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
  (let ((groups nil))
    (dolist (elem list)
      (let* ((key (funcall keyfn elem))
             (cell (assoc key groups)))
        (if cell
            (setcdr cell (cons elem (cdr cell)))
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
  "Render TREE as a styled Graphviz DOT digraph.
Connects hierarchical `::' subdecks under a Collection root hub with clean
short labels and visual hierarchy styling while preserving unique quoted
identifiers for duplicate note titles."
  (let ((emitted-decks (make-hash-table :test 'equal))
        (cap emacs-anki-mindmap-max-notes-per-branch))
    (with-temp-buffer
      (insert "digraph mindmap {\n"
              "  rankdir=LR;\n"
              "  splines=curved;\n"
              "  nodesep=0.25;\n"
              "  ranksep=0.55;\n"
              "  graph [fontname=\"Helvetica\", pad=0.3, bgcolor=\"white\"];\n"
              "  node [shape=box, style=\"filled,rounded\", fontname=\"Helvetica\", fontsize=11, margin=\"0.14,0.08\"];\n"
              "  edge [color=\"#94a3b8\", arrowsize=0.65, penwidth=1.1];\n"
              "  \"__root__\" [fillcolor=\"#1e293b\", color=\"#0f172a\", fontcolor=\"#f8fafc\", penwidth=1.4, label=\"Collection\"];\n")
      (cl-labels
          ((ensure-deck-chain (deck-name)
             (let* ((parts (split-string deck-name "::" t))
                    (parent "\"__root__\"")
                    (accum nil))
               (dolist (part parts)
                 (setq accum (if accum (concat accum "::" part) part))
                 (let ((qid (emacs-anki-mindmap--dot-id accum)))
                   (unless (gethash accum emitted-decks)
                     (puthash accum t emitted-decks)
                     (insert (format "  %s;\n" qid))
                     (insert (format "  %s [fillcolor=\"#dbeafe\", color=\"#3b82f6\", fontcolor=\"#1e3a8a\", label=%s];\n"
                                     qid (emacs-anki-mindmap--dot-quote part)))
                     (insert (format "  %s -> %s;\n" parent qid)))
                   (setq parent qid))))))
        (dolist (deck-group tree)
          (let* ((deck (car deck-group))
                 (deck-id (emacs-anki-mindmap--dot-id deck))
                 (models (cadr deck-group)))
            (ensure-deck-chain deck)
            (dolist (model-group models)
              (let* ((model (car model-group))
                     (model-id (emacs-anki-mindmap--dot-id deck model))
                     (titles (cadr model-group))
                     (visible (if (and cap (> (length titles) cap))
                                  (cl-subseq titles 0 cap)
                                titles))
                     (overflow (if (and cap (> (length titles) cap))
                                   (- (length titles) cap)
                                 0))
                     (used (make-hash-table :test 'equal)))
                (insert (format "  %s [fillcolor=\"#fef3c7\", color=\"#d97706\", fontcolor=\"#78350f\", label=%s];\n"
                                model-id (emacs-anki-mindmap--dot-quote
                                          (format "%s (%d)" model (length titles)))))
                (insert (format "  %s -> %s;\n" deck-id model-id))
                (dolist (title visible)
                  (let ((title-id (emacs-anki-mindmap--unused-dot-id deck model title used)))
                    (insert (format "  %s [label=%s];\n"
                                    title-id (emacs-anki-mindmap--dot-quote title)))
                    (insert (format "  %s [fillcolor=\"#f8fafc\", color=\"#cbd5e1\", fontcolor=\"#0f172a\"];\n"
                                    title-id))
                    (insert (format "  %s -> %s;\n" model-id title-id))))
                (when (> overflow 0)
                  (let ((more-id (emacs-anki-mindmap--dot-id deck model "__more__")))
                    (insert (format "  %s [fillcolor=\"#f1f5f9\", color=\"#94a3b8\", fontcolor=\"#475569\", style=\"dashed,filled,rounded\", label=%s];\n"
                                    more-id (emacs-anki-mindmap--dot-quote
                                             (format "… +%d more" overflow))))
                    (insert (format "  %s -> %s;\n" model-id more-id)))))))))
      (insert "}\n")
      (buffer-string))))

(defvar emacs-anki-mindmap-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'emacs-anki-mindmap-action-at-point)
    (define-key map (kbd "B") #'emacs-anki-mindmap-browse-at-point)
    (define-key map (kbd "v") #'emacs-anki-mindmap-toggle-grouping)
    (define-key map (kbd "/") #'emacs-anki-mindmap-filter)
    (define-key map (kbd "c") #'emacs-anki-mindmap-clear-filter)
    (define-key map (kbd "x") #'emacs-anki-mindmap-export-svg)
    (define-key map (kbd "g") #'emacs-anki-mindmap-refresh)
    (define-key map (kbd "n") #'next-line)
    (define-key map (kbd "p") #'previous-line)
    (define-key map (kbd "a") #'emacs-anki-context-actions)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `emacs-anki-mindmap-mode'.")

(define-derived-mode emacs-anki-mindmap-mode org-mode "Anki-Mindmap"
  "Interactive hierarchical mindmap mode over an Anki collection.
\\{emacs-anki-mindmap-mode-map}"
  (setq buffer-read-only t)
  (setq-local truncate-lines t)
  (when (fboundp 'emacs-anki-ux--install-context-menu)
    (emacs-anki-ux--install-context-menu)))

(defun emacs-anki-mindmap--insert-line (text &rest props)
  "Insert TEXT with text properties PROPS."
  (let ((start (point)))
    (insert text)
    (when props
      (add-text-properties start (point) props))))

(defun emacs-anki-mindmap--render-tag-outline (records)
  "Render tag-grouped outline for RECORDS in the current mindmap buffer."
  (let ((by-tag (make-hash-table :test 'equal)))
    (dolist (rec records)
      (dolist (tag (or (plist-get rec :tags) '("untagged")))
        (push rec (gethash tag by-tag))))
    (let (tags)
      (maphash (lambda (k _v) (push k tags)) by-tag)
      (dolist (tag (sort tags #'string<))
        (let ((recs (nreverse (gethash tag by-tag))))
          (emacs-anki-mindmap--insert-line
           (format "* #%s  [%d notes]\n" tag (length recs))
           'emacs-anki-mindmap-kind 'tag
           'emacs-anki-mindmap-tag tag)
          (dolist (rec recs)
            (emacs-anki-mindmap--insert-line
             (format "** %s\n" (plist-get rec :title))
             'emacs-anki-mindmap-kind 'note
             'emacs-anki-mindmap-deck (plist-get rec :deck)
             'emacs-anki-mindmap-note-id (plist-get rec :note-id))))))))

(defun emacs-anki-mindmap--render-text-buffer (tree &optional records)
  "Render TREE as an interactive Org outline in `*mindmap*' and return it.
Supports hierarchical `::' subdeck nesting, Tag concept-map view, and
direct Study (`RET') / Browser (`B') jump actions."
  (let ((buf (get-buffer-create "*mindmap*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t)
            (mode (or emacs-anki-mindmap--group-mode 'deck))
            (flt (or emacs-anki-mindmap--filter emacs-anki-mindmap-deck-filter ""))
            (emitted (make-hash-table :test 'equal)))
        (erase-buffer)
        (remove-overlays (point-min) (point-max))
        (emacs-anki-mindmap-mode)
        (setq emacs-anki-mindmap--group-mode mode
              emacs-anki-mindmap--filter flt)
        (setq-local header-line-format
                    (format " [RET] study/open  [B] browse  [TAB] fold  [v] group:%s  [/] filter%s  [x] svg  [g] refresh  [a] actions  [q] quit"
                            mode (if (string-empty-p flt) "" (format "=%s" flt))))
        (if (and (eq mode 'tag) records)
            (emacs-anki-mindmap--render-tag-outline records)
          (dolist (deck-group tree)
            (let* ((deck (car deck-group))
                   (models (cadr deck-group))
                   (total (cl-reduce #'+ models :key (lambda (m) (length (cadr m))) :initial-value 0))
                   (parts (split-string deck "::" t))
                   (depth 0)
                   (accum nil))
              (dolist (part parts)
                (setq depth (1+ depth))
                (setq accum (if accum (concat accum "::" part) part))
                (unless (gethash accum emitted)
                  (puthash accum t emitted)
                  (let ((line-start (point)))
                    (emacs-anki-mindmap--insert-line
                     (format "%s %s\n" (make-string depth ?*) part)
                     'emacs-anki-mindmap-kind 'deck
                     'emacs-anki-mindmap-deck accum)
                    (when (equal accum deck)
                      (let ((ov (make-overlay line-start (1- (point)))))
                        (overlay-put ov 'after-string
                                     (propertize (format "  [%d notes]" total)
                                                 'face 'shadow)))))))
              (dolist (model-group models)
                (emacs-anki-mindmap--insert-line
                 (format "%s %s\n" (make-string (1+ depth) ?*) (car model-group))
                 'emacs-anki-mindmap-kind 'model
                 'emacs-anki-mindmap-deck deck)
                (dolist (title (cadr model-group))
                  (emacs-anki-mindmap--insert-line
                   (format "%s %s\n" (make-string (+ depth 2) ?*) title)
                   'emacs-anki-mindmap-kind 'note
                   'emacs-anki-mindmap-deck deck))))))
        (goto-char (point-min))))
    buf))

(defun emacs-anki-mindmap-action-at-point ()
  "Study the deck, browse the tag, or open the note at point in `*mindmap*'."
  (interactive)
  (let ((kind (get-text-property (line-beginning-position) 'emacs-anki-mindmap-kind))
        (deck (get-text-property (line-beginning-position) 'emacs-anki-mindmap-deck))
        (tag (get-text-property (line-beginning-position) 'emacs-anki-mindmap-tag))
        (nid (get-text-property (line-beginning-position) 'emacs-anki-mindmap-note-id)))
    (pcase kind
      ('deck (emacs-anki-study deck))
      ('model (emacs-anki-browser (format "deck:\"%s\"" deck)))
      ('tag (emacs-anki-browser (if (equal tag "untagged") "tag:none" (format "tag:%s" tag))))
      ('note (if nid
                 (emacs-anki-browser (format "nid:%d" nid))
               (emacs-anki-browser (format "deck:\"%s\"" deck))))
      (_ (user-error "Move point to a deck, tag, or note heading")))))

(defun emacs-anki-mindmap-browse-at-point ()
  "Open Card Browser scoped to the deck or tag at point in `*mindmap*'."
  (interactive)
  (let ((deck (get-text-property (line-beginning-position) 'emacs-anki-mindmap-deck))
        (tag (get-text-property (line-beginning-position) 'emacs-anki-mindmap-tag)))
    (cond
     (tag (emacs-anki-browser (if (equal tag "untagged") "tag:none" (format "tag:%s" tag))))
     (deck (emacs-anki-browser (format "deck:\"%s\"" deck)))
     (t (emacs-anki-browser "")))))

(defun emacs-anki-mindmap--fetch-tag-records ()
  "Fetch note records with tags for the Tag concept-map view."
  (let* ((resp (emacs-anki--rpc "browser_search"
                                `((query . ,(emacs-anki-mindmap--search-query))
                                  (limit . ,emacs-anki-mindmap-card-limit))
                                20))
         (cards (append (alist-get 'cards resp) nil))
         (deck-by-nid (make-hash-table :test 'eql))
         (nids nil))
    (dolist (c cards)
      (let ((nid (alist-get 'noteId c)))
        (when (and nid (not (gethash nid deck-by-nid)))
          (puthash nid (or (alist-get 'deck c) "Default") deck-by-nid)
          (push nid nids))))
    (let ((notes (if nids
                     (append (emacs-anki--rpc "notes_info" `((notes . ,(nreverse nids))) 20) nil)
                   nil)))
      (delq nil
            (mapcar (lambda (n)
                      (when (and (listp n) (alist-get 'noteId n))
                        (let ((nid (alist-get 'noteId n)))
                          (list :note-id nid
                                :deck (gethash nid deck-by-nid "Default")
                                :title (emacs-anki-mindmap--title-of n)
                                :tags (append (alist-get 'tags n) nil)))))
                    notes)))))

(defun emacs-anki-mindmap-refresh ()
  "Rebuild and re-render `*mindmap*' from the active Anki collection."
  (interactive)
  (let* ((emacs-anki-mindmap-deck-filter
          (if (derived-mode-p 'emacs-anki-mindmap-mode)
              (or emacs-anki-mindmap--filter "")
            emacs-anki-mindmap-deck-filter))
         (mode (if (derived-mode-p 'emacs-anki-mindmap-mode)
                   emacs-anki-mindmap--group-mode
                 'deck))
         (records (when (eq mode 'tag) (emacs-anki-mindmap--fetch-tag-records)))
         (tree (unless (eq mode 'tag) (emacs-anki-mindmap-build-tree))))
    (emacs-anki-mindmap--render-text-buffer tree records)))

(defun emacs-anki-mindmap-toggle-grouping ()
  "Toggle `*mindmap*' between `deck' hierarchy and `tag' concept map."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-mindmap-mode)
    (user-error "Not in a mindmap buffer"))
  (setq emacs-anki-mindmap--group-mode
        (if (eq emacs-anki-mindmap--group-mode 'deck) 'tag 'deck))
  (emacs-anki-mindmap-refresh)
  (message "Mindmap grouping: %s" emacs-anki-mindmap--group-mode))

(defun emacs-anki-mindmap-filter (deck-prefix)
  "Filter `*mindmap*' to DECK-PREFIX (empty string clears the filter)."
  (interactive "sFilter deck prefix (empty for all): ")
  (unless (derived-mode-p 'emacs-anki-mindmap-mode)
    (user-error "Not in a mindmap buffer"))
  (setq emacs-anki-mindmap--filter (string-trim deck-prefix))
  (emacs-anki-mindmap-refresh))

(defun emacs-anki-mindmap-clear-filter ()
  "Clear the active deck filter in `*mindmap*'."
  (interactive)
  (emacs-anki-mindmap-filter ""))

(defun emacs-anki-mindmap-export-svg (outfile)
  "Export the current mindmap as a styled Graphviz SVG file to OUTFILE."
  (interactive "FSave mindmap SVG to: ")
  (let* ((emacs-anki-mindmap-deck-filter
          (if (derived-mode-p 'emacs-anki-mindmap-mode)
              (or emacs-anki-mindmap--filter "")
            emacs-anki-mindmap-deck-filter))
         (tree (emacs-anki-mindmap-build-tree))
         (res (emacs-anki-mindmap-render tree outfile)))
    (if (stringp res)
        (message "Exported mindmap SVG to %s" res)
      (user-error "Graphviz `dot' is required to export SVG"))))

(defun emacs-anki-mindmap-render (tree &optional outfile)
  "Render TREE to OUTFILE (an SVG) when `dot' is on PATH, else a text buffer.
When OUTFILE is nil and `dot' is available, write to a temporary
file in `temporary-file-directory' and return its path.  When
`dot' is unavailable, ignore OUTFILE and return a text buffer."
  (if (not (emacs-anki-mindmap--dot-available-p))
      (emacs-anki-mindmap--render-text-buffer tree)
    (let* ((dot (emacs-anki-mindmap-render-dot tree))
           (dot-file (make-temp-file "emacs-anki-mindmap-" nil ".dot"))
           (out (if outfile
                    (concat (file-name-sans-extension outfile) ".svg")
                  (concat (file-name-sans-extension dot-file) ".svg"))))
      (with-temp-file dot-file
        (insert dot))
      (let ((rc (unwind-protect
                    (call-process "dot" nil nil nil
                                  "-Tsvg" "-o" out dot-file)
                  (when (file-exists-p dot-file)
                    (delete-file dot-file)))))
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
