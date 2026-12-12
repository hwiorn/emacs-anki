;;; emacs-anki-palace.el --- Ordered loci and their bindings -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;;           (MemoryPalace orders-loci, MemoryPalace binds-one-item-per-locus)
;;
;; A memory palace is a route through places the learner already knows, with
;; one thing left at each place.  The addons this comes from generate scene
;; imagery on top of that; none of it is rendered here, because a terminal
;; shows a picture as its alt text and a half-drawn palace is worse than a
;; listed one.  What is kept is what the technique actually runs on: the
;; order, and the one-item-per-place rule.
;;
;; Two measurements against Anki 26.08.1 decide how both are kept:
;;
;;   * `find_notes' hands notes back in creation order and every field value
;;     is a string, so the walk is not recoverable from the collection's own
;;     ordering and "10" would sort ahead of "2" as text.  The index is read
;;     as a number here, and the loci are ordered by it.
;;   * `duplicate_or_empty' reads the first field only and does not block the
;;     add -- two notes claiming the same locus were both stored.  So Anki
;;     will not refuse a second item at an occupied locus, and this does.
;;
;; A palace is a plist (:name :setting :loci); a locus is a plist
;; (:index :name :concept :symbol :note-id).

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(declare-function emacs-anki--rpc "emacs-anki-backend" (api &optional args timeout))

(defgroup emacs-anki-palace nil
  "Memory palaces over Anki notes."
  :group 'emacs-anki)

(defcustom emacs-anki-palace-note-type "Memory Palace"
  "Name of the Anki note type that holds loci."
  :type 'string
  :group 'emacs-anki-palace)

(defconst emacs-anki-palace-fields
  '("LocusName" "PalaceName" "Setting" "LocusIndex" "Concept" "Symbol")
  "Fields of the palace note type, in the order Anki stores them.

`LocusName' comes first deliberately.  Anki takes the first field as the
sort field and as the only field its duplicate check reads (measured on
26.08.1), so putting the palace name there would mark every locus of a
palace as a duplicate of every other.

There is no field for an image: nothing writes one, and a field nothing
fills reads as a feature that exists and does not.")

(defconst emacs-anki-palace-locus-limit 500
  "Most loci fetched for one palace.

A walk that stopped short without saying so would read as a complete route
with the end missing, which is the one thing a palace must not do.  Going
past this is reported, not truncated.")

(defconst emacs-anki-palace--front-template
  (mapconcat
   #'identity
   '("<div class=\"palace-name\">{{PalaceName}}</div>"
     "{{#Setting}}<div class=\"palace-setting\">{{Setting}}</div>{{/Setting}}"
     "<div class=\"palace-locus\">{{LocusIndex}}. {{LocusName}}</div>")
   "\n")
  "Front template for the generated palace note type.")

(defconst emacs-anki-palace--back-template
  (mapconcat
   #'identity
   '("{{FrontSide}}"
     "<hr id=answer>"
     "<div class=\"palace-concept\">{{Concept}}</div>"
     "{{#Symbol}}<div class=\"palace-symbol\">{{Symbol}}</div>{{/Symbol}}")
   "\n")
  "Back template for the generated palace note type.")

(defconst emacs-anki-palace--css
  (mapconcat
   #'identity
   '(".card {"
     "  text-align: left;"
     "}"
     ""
     ".palace-name {"
     "  font-weight: 700;"
     "}"
     ""
     ".palace-setting {"
     "  color: #6b7280;"
     "}"
     ""
     ".palace-locus {"
     "  margin-top: 0.5em;"
     "  font-weight: 600;"
     "}"
     ""
     ".palace-concept {"
     "  margin-top: 0.7em;"
     "}"
     ""
     ".palace-symbol {"
     "  margin-top: 0.4em;"
     "  color: #6b7280;"
     "}")
   "\n")
  "CSS for the generated palace note type.")

(defun emacs-anki-palace-note-type-spec (&optional note-type-name)
  "Return the palace note-type provisioning spec for the bridge.
NOTE-TYPE-NAME overrides `emacs-anki-palace-note-type'."
  (let* ((name (string-trim (or note-type-name emacs-anki-palace-note-type "")))
         (resolved (if (string-empty-p name) "Memory Palace" name)))
    `((name . ,resolved)
      (type . "basic")
      (fields . ,emacs-anki-palace-fields)
      (templates . (((name . "Card 1")
                     (qfmt . ,emacs-anki-palace--front-template)
                     (afmt . ,emacs-anki-palace--back-template))))
      (css . ,emacs-anki-palace--css))))

;;; Creating a palace from org
;;
;; Contract: docs/requirements/2026-09-15-palace-creation.allium
;;
;; A palace is a heading whose own drawer says ANKI_STYLE palace; its direct
;; children are the loci, and their order is the walk.

(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))
(declare-function org-entry-get "org" (epom property &optional inherit literal-nil))
(declare-function org-end-of-meta-data "org" (&optional full))
(declare-function org-up-heading-safe "org" ())
(declare-function org-goto-first-child "org" (&optional element))
(declare-function org-get-next-sibling "org" ())
(declare-function outline-next-heading "outline" ())

(defun emacs-anki-palace--org-palace-heading-p ()
  "Return non-nil when the heading at point is itself a palace.
Only its own drawer counts: every locus inherits the style, and a locus is
not a palace."
  (equal (downcase (string-trim (or (org-entry-get (point) "ANKI_STYLE") "")))
         "palace"))

(defun emacs-anki-palace--org-within-palace-p ()
  "Return non-nil when the heading at point is a palace or lies inside one.
An inherited palace style alone does not count: `#+PROPERTY' or
`emacs-anki-org-note-style' can say palace without any heading being one."
  (save-excursion
    (org-back-to-heading t)
    (let ((found (emacs-anki-palace--org-palace-heading-p)))
      (while (and (not found) (org-up-heading-safe))
        (setq found (emacs-anki-palace--org-palace-heading-p)))
      found)))

(defun emacs-anki-palace--org-title ()
  "Return the title of the heading at point, trimmed."
  (string-trim (org-get-heading t t t t)))

(defun emacs-anki-palace--org-body ()
  "Return the text of the heading at point up to its first child, trimmed."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (outline-next-heading) (point))))
      (org-end-of-meta-data t)
      (string-trim (buffer-substring-no-properties (min (point) end) end)))))

(defun emacs-anki-palace--org-children ()
  "Return (TITLE . POSITION . OWN-STYLE) for each direct child of the heading
at point, OWN-STYLE being the ANKI_STYLE in the child's own drawer or nil."
  (save-excursion
    (org-back-to-heading t)
    (let (children)
      (when (org-goto-first-child)
        (push (emacs-anki-palace--org-child) children)
        (while (org-get-next-sibling)
          (push (emacs-anki-palace--org-child) children)))
      (nreverse children))))

(defun emacs-anki-palace--org-child ()
  "Return (TITLE . POSITION . OWN-STYLE) for the heading at point."
  (cons (emacs-anki-palace--org-title)
        (cons (point)
              (let ((style (string-trim (or (org-entry-get (point) "ANKI_STYLE") ""))))
                (unless (string-empty-p style) style)))))

(defun emacs-anki-palace--org-check-distinct-names (palace-name children)
  "Signal when a child of the palace PALACE-NAME is untitled or shares a title.
The palace buffer names loci in every message, so an untitled locus or two
of one name would leave the user unable to tell which place is meant."
  (let ((seen (make-hash-table :test 'equal)))
    (dolist (child children)
      (when (string-empty-p (car child))
        (user-error "Palace %S has a locus with no title; name the place"
                    palace-name))
      (when (cddr child)
        (user-error "%S sets its own ANKI_STYLE inside palace %S; every child of a palace is a locus"
                    (car child) palace-name))
      (when (gethash (car child) seen)
        (user-error "Palace %S has two loci called %S" palace-name (car child)))
      (puthash (car child) t seen))))

(defun emacs-anki-palace--org-subtree-fields (&optional allow-palace)
  "Return plist (:fields ALIST) for the locus heading at point.
With ALLOW-PALACE, a palace heading that has loci returns nil rather than
being refused, so walking a whole buffer passes over it.
An empty body sends no Concept and a missing ANKI_SYMBOL sends no Symbol:
`emacs-anki-palace-bind-at-point' writes both to the collection, not to the
file, and a sync must not erase what was bound there."
  (catch 'emacs-anki-palace--not-a-locus
   (save-excursion
    (org-back-to-heading t)
    (let ((locus-name (emacs-anki-palace--org-title))
          (locus-start (point))
          (concept (emacs-anki-palace--org-body))
          (symbol (string-trim (or (org-entry-get (point) "ANKI_SYMBOL") "")))
          (grandchildren (emacs-anki-palace--org-children)))
      (when (emacs-anki-palace--org-palace-heading-p)
        (cond
         ((and grandchildren allow-palace)
          (throw 'emacs-anki-palace--not-a-locus nil))
         (grandchildren
          (user-error "%S is the palace, not a locus; run `emacs-anki-org-sync-buffer' to create its loci"
                      locus-name))
         (t
          (user-error "Palace %S has no loci; add one child heading per place"
                      locus-name))))
      (unless (and (org-up-heading-safe)
                   (emacs-anki-palace--org-palace-heading-p))
        (user-error "%S is not a locus: its parent heading is not a palace"
                    locus-name))
      (let* ((palace-name (emacs-anki-palace--org-title))
             (setting (emacs-anki-palace--org-body))
             (children (emacs-anki-palace--org-children))
             (index (1+ (cl-position locus-start children
                                     :key #'cadr :test #'=))))
        (when (string-empty-p palace-name)
          (user-error "The palace holding %S has no title; name the palace"
                      locus-name))
        (when (string-match-p "\"" palace-name)
          ;; %s, not %S: the name is the quote, and escaping it hides it.
          (user-error "Palace %s: its name contains a double quote, which no query can carry"
                      palace-name))
        (emacs-anki-palace--org-check-distinct-names palace-name children)
        (when grandchildren
          (user-error "Locus %S has headings under it (%s); put its item in the body"
                      locus-name (mapconcat #'car grandchildren ", ")))
        (list :fields
              (append
               `(("LocusName" . ,locus-name)
                 ("PalaceName" . ,palace-name)
                 ("Setting" . ,setting)
                 ("LocusIndex" . ,(number-to-string index)))
               (unless (string-empty-p concept)
                 `(("Concept" . ,concept)))
               (unless (string-empty-p symbol)
                 `(("Symbol" . ,symbol))))))))))

;;; Reading a palace back out of notes

(defun emacs-anki-palace--field (name note)
  "Return field NAME of NOTE as a trimmed string, or an empty string.
Field keys reach here as symbols from the RPC layer and as strings from
callers that built them, and Anki does not fix their case, so both are
matched the way `emacs-anki--study-field-value' matches them."
  (let ((fields (alist-get 'fields note nil nil #'equal))
        (needle (downcase (format "%s" name))))
    (or (catch 'found
          (when (listp fields)
            (dolist (entry fields)
              (when (and (consp entry)
                         (string= needle (downcase (format "%s" (car entry)))))
                (throw 'found (string-trim (format "%s" (or (cdr entry) ""))))))))
        "")))

(defun emacs-anki-palace--index (value)
  "Return VALUE as a locus number, or nil when it is not one.
Anki stores the index as text, so this is where it becomes a number."
  (let ((text (string-trim (format "%s" (or value "")))))
    (and (string-match-p "\\`-?[0-9]+\\'" text)
         (string-to-number text))))

(defun emacs-anki-palace--locus-from-note (note)
  "Return the locus NOTE describes.
A note with no readable index is refused by the name of its place: dropping
it hides a place from the walk, and appending it invents a position the user
never chose."
  (let* ((name (emacs-anki-palace--field "LocusName" note))
         (index (emacs-anki-palace--index
                 (emacs-anki-palace--field "LocusIndex" note))))
    (unless index
      (user-error "Locus %S has no position in the walk (LocusIndex is %S)"
                  (if (string-empty-p name) "(unnamed)" name)
                  (emacs-anki-palace--field "LocusIndex" note)))
    (list :index index
          :name name
          :concept (emacs-anki-palace--field "Concept" note)
          :symbol (emacs-anki-palace--field "Symbol" note)
          :note-id (alist-get 'noteId note nil nil #'equal))))

(defun emacs-anki-palace--check-one-palace (notes)
  "Signal unless every note in NOTES belongs to the same palace."
  (let ((names (delete-dups
                (mapcar (lambda (note)
                          (emacs-anki-palace--field "PalaceName" note))
                        notes))))
    (when (cdr names)
      (user-error "These notes are %d palaces, not one: %s"
                  (length names)
                  (mapconcat (lambda (name)
                               (format "%S" name))
                             (sort names #'string<)
                             ", ")))))

(defun emacs-anki-palace--check-distinct-places (loci)
  "Signal when two of LOCI claim the same position in the walk."
  (let ((seen (make-hash-table :test 'eql)))
    (dolist (locus loci)
      (let* ((index (plist-get locus :index))
             (earlier (gethash index seen)))
        (when earlier
          (user-error "Loci %S and %S both claim position %d; if one was deleted from the org file, delete its note in Anki"
                      earlier (plist-get locus :name) index))
        (puthash index (plist-get locus :name) seen)))))

(defun emacs-anki-palace-from-notes (notes)
  "Return the palace NOTES describe, its loci in their defined order.
NOTES arrive in whatever order the collection kept them, which is creation
order; the walk is rebuilt from the index each note carries."
  (unless notes
    (user-error "No notes for this palace, so there is no walk to open"))
  (emacs-anki-palace--check-one-palace notes)
  (let ((loci (sort (mapcar #'emacs-anki-palace--locus-from-note notes)
                    (lambda (a b) (< (plist-get a :index) (plist-get b :index))))))
    (emacs-anki-palace--check-distinct-places loci)
    (list :name (emacs-anki-palace--field "PalaceName" (car notes))
          :setting (emacs-anki-palace--field "Setting" (car notes))
          :loci loci)))

(defun emacs-anki-palace-loci (palace)
  "Return the loci of PALACE, first to last along the walk."
  (plist-get palace :loci))

(defun emacs-anki-palace-locus (palace index)
  "Return the locus of PALACE at position INDEX, or nil when it has none."
  (cl-find-if (lambda (locus) (eql index (plist-get locus :index)))
              (emacs-anki-palace-loci palace)))

(defun emacs-anki-palace-locus-item (palace index)
  "Return what PALACE holds at position INDEX, or nil when it holds nothing."
  (let ((concept (plist-get (emacs-anki-palace-locus palace index) :concept)))
    (and concept (not (string-empty-p concept)) concept)))

;;; Binding

(defun emacs-anki-palace-bind (palace index concept &optional symbol replace)
  "Return PALACE with CONCEPT bound at position INDEX, mnemonic SYMBOL.
A locus that already holds something is refused by name together with what
it holds, unless REPLACE says the user was told and asked for it anyway.
The item and its mnemonic are one binding, so a nil SYMBOL leaves the locus
without one rather than keeping the mnemonic of whatever was there before.
PALACE itself is left as it was."
  (let ((locus (emacs-anki-palace-locus palace index))
        (item (string-trim (or concept ""))))
    (unless locus
      (user-error "Palace %S has no locus at position %s"
                  (plist-get palace :name) index))
    (when (string-empty-p item)
      (user-error "Nothing to bind at locus %d (%s)"
                  index (plist-get locus :name)))
    (let ((held (emacs-anki-palace-locus-item palace index)))
      (when (and held (not replace))
        (user-error "Locus %d (%s) already holds %S; it was not replaced"
                    index (plist-get locus :name) held)))
    (list :name (plist-get palace :name)
          :setting (plist-get palace :setting)
          :loci (mapcar
                 (lambda (other)
                   (if (eql index (plist-get other :index))
                       (plist-put (plist-put (copy-sequence other)
                                             :concept item)
                                  :symbol (string-trim (or symbol "")))
                     (copy-sequence other)))
                 (emacs-anki-palace-loci palace)))))

;;; Rendering

(defface emacs-anki-palace-header-face
  '((t :inherit bold :height 1.1))
  "Face for the Palace header line."
  :group 'emacs-anki-palace)

(defface emacs-anki-palace-index-face
  '((t :inherit font-lock-constant-face :weight bold))
  "Face for locus numbers."
  :group 'emacs-anki-palace)

(defface emacs-anki-palace-locus-face
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face for locus names."
  :group 'emacs-anki-palace)

(defface emacs-anki-palace-concept-face
  '((t :inherit default :weight semi-bold))
  "Face for bound concepts."
  :group 'emacs-anki-palace)

(defface emacs-anki-palace-symbol-face
  '((t :inherit font-lock-doc-face))
  "Face for mnemonic symbols."
  :group 'emacs-anki-palace)

(defface emacs-anki-palace-empty-face
  '((t :inherit shadow :slant italic))
  "Face for empty loci or masked recall placeholders."
  :group 'emacs-anki-palace)

(defvar-local emacs-anki-palace--walk-mode nil
  "When non-nil, hide concepts/symbols until revealed with SPC.")

(defvar-local emacs-anki-palace--revealed-loci nil
  "List of locus indices revealed during the current walk/recall session.")

(defun emacs-anki-palace--pad-right (text width)
  "Pad TEXT on the right with spaces to display WIDTH using `string-width'."
  (let* ((s (or text ""))
         (pad (max 0 (- width (string-width s)))))
    (if (> pad 0) (concat s (make-string pad ?\s)) s)))

(defun emacs-anki-palace--locus-lines (locus)
  "Return the lines LOCUS contributes to the rendered walk."
  (let* ((index (plist-get locus :index))
         (concept (plist-get locus :concept))
         (empty-p (or (null concept) (string-empty-p concept)))
         (hidden-p (and emacs-anki-palace--walk-mode
                        (not empty-p)
                        (not (memq index emacs-anki-palace--revealed-loci))))
         (item (cond
                (empty-p (propertize "(nothing bound)" 'face 'emacs-anki-palace-empty-face))
                (hidden-p (propertize "[ ??? — press SPC to reveal ]" 'face 'emacs-anki-palace-empty-face))
                (t (propertize concept 'face 'emacs-anki-palace-concept-face))))
         (symbol (unless hidden-p (plist-get locus :symbol)))
         (idx-str (propertize (format "%4d." index) 'face 'emacs-anki-palace-index-face))
         (name-str (propertize (emacs-anki-palace--pad-right (plist-get locus :name) 24)
                               'face 'emacs-anki-palace-locus-face))
         (head (propertize (concat idx-str " " name-str " " item)
                           'emacs-anki-palace-locus index)))
    (if (or (null symbol) (string-empty-p symbol))
        (list head)
      (list head (propertize (concat (make-string 31 ?\s)
                                     (propertize symbol 'face 'emacs-anki-palace-symbol-face))
                             'emacs-anki-palace-locus index)))))

(defun emacs-anki-palace-render (palace)
  "Return PALACE as text: its loci in order, one item each."
  (let ((setting (plist-get palace :setting)))
    (mapconcat
     #'identity
     (append (list (propertize (format "Palace: %s" (plist-get palace :name))
                               'face 'emacs-anki-palace-header-face))
             (unless (or (null setting) (string-empty-p setting))
               (list (propertize (format "Setting: %s" setting) 'face 'shadow)))
             (list "")
             (apply #'append
                    (mapcar #'emacs-anki-palace--locus-lines
                            (emacs-anki-palace-loci palace))))
     "\n")))

;;; The palace buffer

(declare-function emacs-anki-browser "emacs-anki" (&optional query))
(declare-function emacs-anki-context-actions "emacs-anki-ux" ())
(declare-function emacs-anki-ux--install-context-menu "emacs-anki-ux" ())

(defvar-local emacs-anki-palace--palace nil
  "The palace this buffer is showing.")

(defvar emacs-anki-palace-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'emacs-anki-palace-open-locus-at-point)
    (define-key map (kbd "SPC") #'emacs-anki-palace-reveal-at-point)
    (define-key map (kbd "w") #'emacs-anki-palace-toggle-walk-mode)
    (define-key map (kbd "b") #'emacs-anki-palace-bind-at-point)
    (define-key map (kbd "u") #'emacs-anki-palace-unbind-at-point)
    (define-key map (kbd "+") #'emacs-anki-palace-add-locus)
    (define-key map (kbd "B") #'emacs-anki-palace-browse)
    (define-key map (kbd "n") #'emacs-anki-palace-next-locus)
    (define-key map (kbd "p") #'emacs-anki-palace-prev-locus)
    (define-key map (kbd "g") #'emacs-anki-palace-refresh)
    (define-key map (kbd "a") #'emacs-anki-context-actions)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `emacs-anki-palace-mode'.")

(define-derived-mode emacs-anki-palace-mode special-mode "Anki-Palace"
  "Major mode for walking a memory palace.
\\{emacs-anki-palace-mode-map}"
  :group 'emacs-anki-palace
  (setq truncate-lines t)
  (when (fboundp 'emacs-anki-ux--install-context-menu)
    (emacs-anki-ux--install-context-menu)))

(defun emacs-anki-palace--buffer-name (palace-name)
  "Return the buffer name for the palace called PALACE-NAME."
  (format "*Anki Palace: %s*" palace-name))

(defun emacs-anki-palace--notes (palace-name)
  "Return the notes of the palace called PALACE-NAME.
Every locus is one note, so the search rows are resolved one by one; a
result too long for `emacs-anki-palace-locus-limit' is reported rather than
cut, because a walk that stops short reads as a finished one."
  (when (string-match-p "\"" palace-name)
    (user-error "Palace name %S contains a quote, which no query can carry"
                palace-name))
  (let* ((query (format "\"note:%s\" \"PalaceName:%s\""
                        emacs-anki-palace-note-type
                        ;; `*' and `_' are wildcards in an Anki search, and
                        ;; a backslash escapes them: each is made literal so a
                        ;; name matches only itself.
                        (replace-regexp-in-string "[\\*_]" "\\\\\\&" palace-name)))
         (response (emacs-anki--rpc "browser_search"
                                    `((query . ,query)
                                      (limit . ,emacs-anki-palace-locus-limit))
                                    30))
         (rows (alist-get 'rows response nil nil #'equal))
         (total (or (alist-get 'total response nil nil #'equal) 0))
         (seen (make-hash-table :test 'equal))
         (notes nil))
    (unless rows
      (user-error "No palace called %S in the collection" palace-name))
    (when (> total (length rows))
      (user-error "Palace %S has %d loci, more than the %d this shows"
                  palace-name total emacs-anki-palace-locus-limit))
    (dolist (row rows (nreverse notes))
      (let ((note-id (alist-get 'noteId row nil nil #'equal))
            (card-id (alist-get 'cardId row nil nil #'equal)))
        (unless (gethash note-id seen)
          (puthash note-id t seen)
          (push (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 30)
                notes))))))

(defun emacs-anki-palace--draw ()
  "Draw `emacs-anki-palace--palace' into the current buffer."
  (let ((inhibit-read-only t)
        (line (line-number-at-pos)))
    (erase-buffer)
    (insert (emacs-anki-palace-render emacs-anki-palace--palace))
    (setq-local header-line-format
                (format " [w] walk:%s  [SPC] reveal  [b/u] bind/unbind  [+] add locus  [RET] open  [B] browse  [g] refresh  [a] actions  [q] quit"
                        (if emacs-anki-palace--walk-mode "ON" "off")))
    (goto-char (point-min))
    (forward-line (1- line))))

(defun emacs-anki-palace-toggle-walk-mode ()
  "Toggle interactive walk/recall quiz mode (hide concepts until revealed)."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (setq emacs-anki-palace--walk-mode (not emacs-anki-palace--walk-mode)
        emacs-anki-palace--revealed-loci nil)
  (emacs-anki-palace--draw)
  (message "Palace walk/recall mode: %s" (if emacs-anki-palace--walk-mode "ON (press SPC to reveal)" "OFF")))

(defun emacs-anki-palace-reveal-at-point ()
  "In walk mode, reveal the locus at point (or advance if already revealed)."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let ((idx (get-text-property (point) 'emacs-anki-palace-locus)))
    (cond
     ((null idx) (emacs-anki-palace-next-locus))
     ((not emacs-anki-palace--walk-mode) (emacs-anki-palace-next-locus))
     ((memq idx emacs-anki-palace--revealed-loci) (emacs-anki-palace-next-locus))
     (t
      (push idx emacs-anki-palace--revealed-loci)
      (emacs-anki-palace--draw)))))

(defun emacs-anki-palace-unbind-at-point ()
  "Clear the bound concept and symbol from the locus at point."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let* ((idx (or (get-text-property (point) 'emacs-anki-palace-locus)
                  (user-error "Move point to a locus line")))
         (locus (emacs-anki-palace-locus emacs-anki-palace--palace idx))
         (nid (plist-get locus :note-id)))
    (unless nid
      (user-error "Locus %d has no Anki note id to update" idx))
    (emacs-anki--rpc "note_update"
                     `((noteId . ,nid)
                       (fields . (("Concept" . "") ("Symbol" . ""))))
                     20)
    (plist-put locus :concept "")
    (plist-put locus :symbol "")
    (emacs-anki-palace--draw)
    (message "Cleared locus %d (%s)" idx (plist-get locus :name))))

(defun emacs-anki-palace-add-locus (locus-name &optional deck)
  "Append a new locus named LOCUS-NAME to the current memory palace."
  (interactive "sNew locus name: ")
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let* ((trimmed (string-trim (or locus-name "")))
         (palace emacs-anki-palace--palace)
         (pname (plist-get palace :name))
         (setting (or (plist-get palace :setting) ""))
         (loci (emacs-anki-palace-loci palace))
         (next-idx (1+ (apply #'max 0 (mapcar (lambda (l) (plist-get l :index)) loci))))
         (target-deck (or deck "Default")))
    (when (string-empty-p trimmed)
      (user-error "Locus name cannot be empty"))
    (emacs-anki--rpc "note_type_ensure" `((spec . ,(emacs-anki-palace-note-type-spec))) 20)
    (emacs-anki--rpc "note_create"
                     `((deck . ,target-deck)
                       (noteType . ,emacs-anki-palace-note-type)
                       (fields . (("LocusName" . ,trimmed)
                                  ("PalaceName" . ,pname)
                                  ("Setting" . ,setting)
                                  ("LocusIndex" . ,(number-to-string next-idx))
                                  ("Concept" . "")
                                  ("Symbol" . ""))))
                     20)
    (emacs-anki-palace-refresh)
    (message "Added locus %d: %s" next-idx trimmed)))

;;;###autoload
(defun emacs-anki-palace-create (palace-name setting loci-csv &optional deck)
  "Interactively create a memory palace PALACE-NAME without writing Org first.
SETTING describes the environment; LOCI-CSV lists comma-separated loci."
  (interactive
   (list (string-trim (read-string "New palace name: "))
         (string-trim (read-string "Setting (optional): "))
         (read-string "Initial loci (comma-separated, e.g. Front Door, Hallway, Kitchen): ")))
  (when (string-empty-p palace-name)
    (user-error "Palace name cannot be empty"))
  (let* ((loci (delq nil (mapcar (lambda (s)
                                   (let ((tr (string-trim s)))
                                     (unless (string-empty-p tr) tr)))
                                 (split-string (or loci-csv "") ","))))
         (target-deck (or deck "Default"))
         (idx 0))
    (unless loci
      (user-error "Provide at least one locus name"))
    (emacs-anki--rpc "note_type_ensure" `((spec . ,(emacs-anki-palace-note-type-spec))) 20)
    (dolist (loc loci)
      (setq idx (1+ idx))
      (emacs-anki--rpc "note_create"
                       `((deck . ,target-deck)
                         (noteType . ,emacs-anki-palace-note-type)
                         (fields . (("LocusName" . ,loc)
                                    ("PalaceName" . ,palace-name)
                                    ("Setting" . ,setting)
                                    ("LocusIndex" . ,(number-to-string idx))
                                    ("Concept" . "")
                                    ("Symbol" . ""))))
                       20))
    (emacs-anki-palace-open palace-name)))

(defun emacs-anki-palace-next-locus ()
  "Move point to the next distinct locus in the palace buffer."
  (interactive)
  (let ((cur (get-text-property (point) 'emacs-anki-palace-locus))
        (found nil))
    (save-excursion
      (while (and (not found) (zerop (forward-line 1)))
        (let ((idx (get-text-property (point) 'emacs-anki-palace-locus)))
          (when (and idx (not (eql idx cur)))
            (setq found (point))))))
    (if found (goto-char found) (message "At last locus"))))

(defun emacs-anki-palace-prev-locus ()
  "Move point to the previous distinct locus in the palace buffer."
  (interactive)
  (let ((cur (get-text-property (point) 'emacs-anki-palace-locus))
        (found nil))
    (save-excursion
      (while (and (not found) (zerop (forward-line -1)))
        (let ((idx (get-text-property (point) 'emacs-anki-palace-locus)))
          (when (and idx (not (eql idx cur)))
            (while (and (zerop (forward-line -1))
                        (eql (get-text-property (point) 'emacs-anki-palace-locus) idx)))
            (unless (eql (get-text-property (point) 'emacs-anki-palace-locus) idx)
              (forward-line 1))
            (setq found (point))))))
    (if found (goto-char found) (message "At first locus"))))

(defun emacs-anki-palace-open-locus-at-point ()
  "Open the locus card at point in the Anki Card Browser."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let* ((idx (get-text-property (point) 'emacs-anki-palace-locus))
         (locus (and idx (cl-find idx (emacs-anki-palace-loci emacs-anki-palace--palace)
                                  :key (lambda (l) (plist-get l :index)))))
         (nid (and locus (plist-get locus :note-id))))
    (cond
     (nid (emacs-anki-browser (format "nid:%d" nid)))
     (idx (emacs-anki-palace-browse))
     (t (user-error "Move point to a locus line")))))

(defun emacs-anki-palace-browse ()
  "Open the Card Browser scoped to the current memory palace."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let ((name (plist-get emacs-anki-palace--palace :name)))
    (emacs-anki-browser
     (format "\"note:%s\" \"PalaceName:%s\"" emacs-anki-palace-note-type name))))

(defun emacs-anki-palace--list-names ()
  "Return sorted unique palace names currently stored in the collection."
  (condition-case nil
      (let* ((resp (emacs-anki--rpc "browser_search"
                                    `((query . ,(format "\"note:%s\"" emacs-anki-palace-note-type))
                                      (limit . ,emacs-anki-palace-locus-limit))
                                    10))
             (rows (append (alist-get 'rows resp nil nil #'equal) nil))
             (nids (delete-dups (delq nil (mapcar (lambda (r) (alist-get 'noteId r nil nil #'equal)) rows))))
             (notes (when nids (append (emacs-anki--rpc "notes_info" `((notes . ,nids)) 10) nil)))
             (names nil))
        (dolist (n notes)
          (let* ((fields (alist-get 'fields n))
                 (pfield (alist-get 'PalaceName fields))
                 (val (and pfield (string-trim (or (alist-get 'value pfield) "")))))
            (when (and val (not (string-empty-p val)))
              (cl-pushnew val names :test #'equal))))
        (sort names #'string<))
    (error nil)))

(defun emacs-anki-palace-refresh ()
  "Read this palace out of the collection again and redraw it."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let ((name (plist-get emacs-anki-palace--palace :name)))
    (setq emacs-anki-palace--palace
          (emacs-anki-palace-from-notes (emacs-anki-palace--notes name)))
    (emacs-anki-palace--draw)))

;;;###autoload
(defun emacs-anki-palace-open (palace-name)
  "Open the palace called PALACE-NAME and walk its loci in order."
  (interactive
   (let ((names (emacs-anki-palace--list-names)))
     (list (string-trim
            (if names
                (completing-read "Palace: " names nil nil)
              (read-string "Palace: "))))))
  (when (string-empty-p palace-name)
    (user-error "No palace named"))
  (let ((palace (emacs-anki-palace-from-notes
                 (emacs-anki-palace--notes palace-name)))
        (buffer (get-buffer-create (emacs-anki-palace--buffer-name palace-name))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'emacs-anki-palace-mode)
        (emacs-anki-palace-mode))
      (setq emacs-anki-palace--palace palace)
      (emacs-anki-palace--draw))
    (pop-to-buffer buffer)))

;;;###autoload
(defun emacs-anki-palace-bind-at-point ()
  "Bind an item at the locus point is on, and write it to the collection.
An occupied locus is named together with what it holds before anything is
asked for, so replacing one is a thing the user chooses rather than a thing
that happens."
  (interactive)
  (unless (derived-mode-p 'emacs-anki-palace-mode)
    (user-error "This buffer is not showing a palace"))
  (let* ((index (get-text-property (line-beginning-position)
                                   'emacs-anki-palace-locus))
         (palace emacs-anki-palace--palace)
         (locus (and index (emacs-anki-palace-locus palace index))))
    (unless locus
      (user-error "Point is not on a locus of palace %S"
                  (plist-get palace :name)))
    (let ((held (emacs-anki-palace-locus-item palace index)))
      (when (and held
                 (not (y-or-n-p
                       (format "Locus %d (%s) already holds %S.  Replace it? "
                               index (plist-get locus :name) held))))
        (user-error "Locus %d (%s) still holds %S; nothing was bound"
                    index (plist-get locus :name) held))
      (let* ((concept (string-trim
                       (read-string (format "Item at %s: "
                                            (plist-get locus :name))
                                    (or held ""))))
             (symbol (string-trim
                      (read-string "Mnemonic: "
                                   (or (plist-get locus :symbol) ""))))
             (bound (emacs-anki-palace-bind palace index concept symbol t)))
        (emacs-anki--rpc "note_update"
                         `((noteId . ,(plist-get locus :note-id))
                           (fields . ((Concept . ,concept)
                                      (Symbol . ,symbol))))
                         30)
        (setq emacs-anki-palace--palace bound)
        (emacs-anki-palace--draw)
        (message "Locus %d (%s) now holds %s"
                 index (plist-get locus :name) concept)))))

(provide 'emacs-anki-palace)
;;; emacs-anki-palace.el ends here
