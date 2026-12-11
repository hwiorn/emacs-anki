;;; emacs-anki-mindmap-test.el --- Tests for the Org-native mindmap view -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Tests for MINDMAP-1.
;; Allium: docs/requirements/2026-10-12-mindmap-1.allium
;; `emacs-anki--rpc' is stubbed (same pattern as test/emacs-anki-ir-test.el)
;; so no live Anki is required, but the stub answers in the shape the
;; backends really use (scripts/emacs_anki_bridge.py `browser_search' and
;; `notes_info', and their Elisp twins in lisp/emacs-anki-elisp.el):
;;
;;   browser_search -> ((total . N) (rows . (ROW...)))
;;     one ROW per CARD: cardId noteId deck front queue due lapses ivl
;;     factor reps -- no modelName, no deckName, no fields.
;;   notes_info     -> one row per requested note id, in request order, nil
;;     for an id that does not resolve; a row is
;;     ((noteId . N) (modelName . M) (tags . T)
;;      (fields . ((NAME . ((value . V) (order . K))) ...)) (cards . C)).
;;
;; test/emacs-anki-mindmap-e2e-test.el runs the same code against a real
;; collection.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'emacs-anki-mindmap)

(declare-function emacs-anki--rpc "emacs-anki" (api &optional args timeout))

(defconst emacs-anki-mindmap-test--long-text
  "el mundo es muy grande y necesita mas palabras para describirlo bien"
  "A 68-character cloze text, longer than the default title cap of 60.")

(defun emacs-anki-mindmap-test--card (card-id note-id deck)
  "Return a `browser_search' row for CARD-ID of NOTE-ID in DECK."
  (list (cons 'cardId card-id) (cons 'noteId note-id) (cons 'deck deck)
        (cons 'front "front") (cons 'queue 0) (cons 'due 1) (cons 'lapses 0)
        (cons 'ivl 0) (cons 'factor 0) (cons 'reps 0)))

(defun emacs-anki-mindmap-test--note (note-id model &rest fields)
  "Return a `notes_info' row for NOTE-ID of MODEL.
FIELDS is a flat list NAME VALUE NAME VALUE ... in note-type order.  The
fields are listed in REVERSE order in the row, each with its `order', so a
reader that takes the first alist entry instead of the field with order 0
gets the wrong title."
  (let ((order -1) (listed nil))
    (while fields
      (cl-incf order)
      (push (cons (intern (pop fields))
                  `((value . ,(pop fields)) (order . ,order)))
            listed))
    `((noteId . ,note-id) (modelName . ,model) (tags . nil)
      (fields . ,listed) (cards . (1)))))

(defvar emacs-anki-mindmap-test--calls nil
  "(API . ARGS) pairs the stub backend received, newest first.")

(defun emacs-anki-mindmap-test--fixture-cards ()
  "Cards of the standard fixture: five cards over four notes.
Spanish: Basic note 10, Cloze note 20 (two cards).  Japanese: Basic note 30
and note 40 (whose first field is empty)."
  (list (emacs-anki-mindmap-test--card 1 10 "Spanish")
        (emacs-anki-mindmap-test--card 2 20 "Spanish")
        (emacs-anki-mindmap-test--card 3 20 "Spanish")
        (emacs-anki-mindmap-test--card 4 30 "Japanese")
        (emacs-anki-mindmap-test--card 5 40 "Japanese")))

(defun emacs-anki-mindmap-test--fixture-notes ()
  "Alist (NOTE-ID . notes_info row) of the standard fixture."
  `((10 . ,(emacs-anki-mindmap-test--note 10 "Basic" "Front" "hola" "Back" "hello"))
    (20 . ,(emacs-anki-mindmap-test--note
            20 "Cloze" "Text" emacs-anki-mindmap-test--long-text "Extra" ""))
    (30 . ,(emacs-anki-mindmap-test--note 30 "Basic" "Front" "konnichiwa" "Back" "hi"))
    (40 . ,(emacs-anki-mindmap-test--note 40 "Basic" "Front" "" "Back" "empty front"))))

(defun emacs-anki-mindmap-test--backend (&optional cards notes total)
  "Return a stub for `emacs-anki--rpc' answering in the real backend shapes.
CARDS and NOTES default to the standard fixture (CARDS may be the symbol
`none' for a collection without cards); TOTAL defaults to the number of
CARDS.  Every call is recorded in
`emacs-anki-mindmap-test--calls'."
  (let ((cards (cond ((eq cards 'none) nil)
                     (cards cards)
                     (t (emacs-anki-mindmap-test--fixture-cards))))
        (notes (or notes (emacs-anki-mindmap-test--fixture-notes))))
    (lambda (api &optional args _timeout)
      (push (cons api args) emacs-anki-mindmap-test--calls)
      (pcase api
        ("browser_search"
         `((total . ,(or total (length cards))) (rows . ,cards)))
        ("notes_info"
         (mapcar (lambda (id) (cdr (assq id notes))) (alist-get 'notes args)))
        (_ (error "emacs-anki-mindmap-test: unexpected RPC %s" api))))))

(defmacro emacs-anki-mindmap-test--with-backend (args &rest body)
  "Run BODY with `emacs-anki--rpc' stubbed by `emacs-anki-mindmap-test--backend'.
ARGS are the stub's arguments (CARDS NOTES TOTAL)."
  (declare (indent 1))
  `(let ((emacs-anki-mindmap-test--calls nil))
     (cl-letf (((symbol-function 'emacs-anki--rpc)
                (emacs-anki-mindmap-test--backend ,@args)))
       ,@body)))

(ert-deftest emacs-anki-mindmap-test-build-tree-three-levels ()
  "build-tree groups notes by Deck → NoteType → title, one node per note.
Allium: grouping-default, entity build-tree on-call.  The cloze note has
two cards and appears once; titles come from the field with order 0, not
from whichever field the row lists first."
  (emacs-anki-mindmap-test--with-backend (nil)
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (spanish (cadr (assoc "Spanish" tree)))
           (japanese (cadr (assoc "Japanese" tree))))
      (should (equal (mapcar #'car tree) '("Spanish" "Japanese")))
      (should (equal (mapcar #'car spanish) '("Basic" "Cloze")))
      (should (equal (mapcar #'car japanese) '("Basic")))
      (should (equal (cadr (assoc "Basic" spanish)) '("hola")))
      (should (= 1 (length (cadr (assoc "Cloze" spanish)))))
      (should (equal (cadr (assoc "Basic" japanese)) '("konnichiwa" ""))))))

(ert-deftest emacs-anki-mindmap-test-title-truncation ()
  "Titles >60 chars are truncated with an ellipsis.
Allium: title-truncation."
  (emacs-anki-mindmap-test--with-backend (nil)
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (titles (cadr (assoc "Cloze" (cadr (assoc "Spanish" tree))))))
      (should (= 1 (length titles)))
      (should (= 61 (length (car titles))))
      (should (string-suffix-p "…" (car titles)))
      (should (string-prefix-p "el mundo es muy grande" (car titles))))))

(ert-deftest emacs-anki-mindmap-test-title-is-one-line ()
  "Line breaks and runs of whitespace in the first field become single spaces.
A raw newline in a title would otherwise start a new Org line."
  (emacs-anki-mindmap-test--with-backend
      ((list (emacs-anki-mindmap-test--card 1 10 "D"))
       (list (cons 10 (emacs-anki-mindmap-test--note
                       10 "Basic" "Front" "one\n* two\t three  " "Back" "b"))))
    (should (equal (cadr (assoc "Basic" (cadr (assoc "D" (emacs-anki-mindmap-build-tree)))))
                   '("one * two three")))))

(ert-deftest emacs-anki-mindmap-test-deck-filter-narrows ()
  "A non-empty `emacs-anki-mindmap-deck-filter' keeps only that deck's notes.
Allium: deck-filter-empty, entity deck-filter on-customize.  The filter is
also sent as a search so the card limit applies to the filtered deck, and
a sub-deck (which `deck:' also matches) is dropped by the exact comparison."
  (emacs-anki-mindmap-test--with-backend
      ((append (emacs-anki-mindmap-test--fixture-cards)
               (list (emacs-anki-mindmap-test--card 6 10 "Japanese::Kanji"))))
    (let* ((emacs-anki-mindmap-deck-filter "Japanese")
           (tree (emacs-anki-mindmap-build-tree))
           (search (cdr (assoc "browser_search" emacs-anki-mindmap-test--calls))))
      (should (equal (mapcar #'car tree) '("Japanese")))
      (should (equal (alist-get 'query search) "deck:\"Japanese\"")))))

(ert-deftest emacs-anki-mindmap-test-deck-filter-query-quotes-only-what-breaks-it ()
  "A quote or backslash in the deck filter is escaped in the query.
`_' and `*' are left alone on purpose: Anki reads them as wildcards, which
can only widen the search (the exact comparison afterwards removes the
extras), whereas the Elisp backend does not understand `\\_' and would
find nothing."
  (emacs-anki-mindmap-test--with-backend (nil)
    (let ((emacs-anki-mindmap-deck-filter "My \"deck\"_*\\"))
      (emacs-anki-mindmap-build-tree)
      (should (equal (alist-get 'query (cdr (assoc "browser_search"
                                                   emacs-anki-mindmap-test--calls)))
                     "deck:\"My \\\"deck\\\"_*\\\\\"")))))

(ert-deftest emacs-anki-mindmap-test-card-limit-is-requested-and-truncation-reported ()
  "The search asks for `emacs-anki-mindmap-card-limit' cards, not the default 200.
When the collection has more cards than that, the user is told the map
is partial instead of silently seeing a prefix."
  (let ((messages nil))
    (emacs-anki-mindmap-test--with-backend (nil nil 12345)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
        (let ((emacs-anki-mindmap-card-limit 777))
          (emacs-anki-mindmap-build-tree)
          (should (equal (alist-get 'limit (cdr (assoc "browser_search"
                                                       emacs-anki-mindmap-test--calls)))
                         777)))))
    (should (= 1 (length messages)))
    (should (string-match-p "5 of 12345" (car messages)))
    (should (string-match-p "emacs-anki-mindmap-card-limit" (car messages)))))

(ert-deftest emacs-anki-mindmap-test-complete-result-is-not-reported-as-truncated ()
  "No message when every matching card was read."
  (let ((messages nil))
    (emacs-anki-mindmap-test--with-backend (nil)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
        (emacs-anki-mindmap-build-tree)))
    (should (null messages))))

(ert-deftest emacs-anki-mindmap-test-notes-are-fetched-once-in-one-batch ()
  "Model names and titles come from one `notes_info' call over unique note ids.
Allium: no-rpc-mutation, reads-only -- only `browser_search' and
`notes_info' are ever called."
  (emacs-anki-mindmap-test--with-backend (nil)
    (emacs-anki-mindmap-build-tree)
    (should (equal (mapcar #'car (reverse emacs-anki-mindmap-test--calls))
                   '("browser_search" "notes_info")))
    (should (equal (alist-get 'notes (cdr (assoc "notes_info"
                                                 emacs-anki-mindmap-test--calls)))
                   '(10 20 30 40)))))

(ert-deftest emacs-anki-mindmap-test-no-card-nodes-and-vanished-notes-are-dropped ()
  "A row without `noteId' and a note `notes_info' cannot resolve add no node.
Allium: no-card-nodes, notes-only.  The reply to the missing note is nil,
as both backends answer it, in the middle of the batch."
  (emacs-anki-mindmap-test--with-backend
      ((list (list (cons 'cardId 99) (cons 'deck "Spanish"))
             (emacs-anki-mindmap-test--card 1 10 "Spanish")
             (emacs-anki-mindmap-test--card 2 777 "Spanish")
             (emacs-anki-mindmap-test--card 3 30 "Spanish")))
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (dot (emacs-anki-mindmap-render-dot tree)))
      (should (equal (cadr (assoc "Basic" (cadr (assoc "Spanish" tree))))
                     '("hola" "konnichiwa")))
      (should-not (string-match-p "99\\|777" dot)))))

(ert-deftest emacs-anki-mindmap-test-empty-collection-reads-no-notes ()
  "No cards means no `notes_info' call and an empty tree."
  (emacs-anki-mindmap-test--with-backend ('none)
    (should (null (emacs-anki-mindmap-build-tree)))
    (should (equal (mapcar #'car emacs-anki-mindmap-test--calls)
                   '("browser_search")))))

(ert-deftest emacs-anki-mindmap-test-render-dot-escapes-quotes-and-backslashes ()
  "A quote or backslash in a deck, note type or title cannot break the dot syntax.
Each is escaped inside its quoted identifier; with the quoted strings
removed nothing but statement syntax is left, which is what makes `dot'
parse the file."
  (let* ((tree '(("De\"ck\\x" (("Mo\"del" ("say \"hi\" \\ bye"))))))
         (dot (emacs-anki-mindmap-render-dot tree))
         (outside-strings
          (replace-regexp-in-string "\"\\(?:[^\"\\]\\|\\\\.\\)*\"" "" dot)))
    (should (string-match-p (regexp-quote "\"De\\\"ck\\\\x\";") dot))
    (should (string-match-p
             (regexp-quote "\"De\\\"ck\\\\x/Mo\\\"del/say \\\"hi\\\" \\\\ bye\";")
             dot))
    (should-not (string-match-p "[\"\\]" outside-strings))))

(ert-deftest emacs-anki-mindmap-test-notes-with-one-title-are-separate-dot-nodes ()
  "Two notes of one deck and note type with the same title are two nodes.
The identifier was the path alone, so Graphviz merged them into one box with
two edges.  Each node keeps the title as its label."
  (emacs-anki-mindmap-test--with-backend
      ((list (emacs-anki-mindmap-test--card 1 10 "D")
             (emacs-anki-mindmap-test--card 2 11 "D")
             (emacs-anki-mindmap-test--card 3 12 "D"))
       (list (cons 10 (emacs-anki-mindmap-test--note 10 "Basic" "Front" "same" "Back" "a"))
             (cons 11 (emacs-anki-mindmap-test--note 11 "Basic" "Front" "same" "Back" "b"))
             (cons 12 (emacs-anki-mindmap-test--note 12 "Basic" "Front" "other" "Back" "c"))))
    (let* ((dot (emacs-anki-mindmap-render-dot (emacs-anki-mindmap-build-tree)))
           (declared (let (ids start)
                       (while (string-match
                               "^  \\(\"[^\"]*\"\\) \\[label=\"\\([^\"]*\\)\"\\];$" dot start)
                         (push (cons (match-string 1 dot) (match-string 2 dot)) ids)
                         (setq start (match-end 0)))
                       (nreverse ids))))
      (should (equal (mapcar #'cdr declared) '("same" "same" "other")))
      (should (= 3 (length (delete-dups (mapcar #'car declared)))))
      (dolist (entry declared)
        (should (= 1 (cl-count-if
                      (lambda (line) (string-suffix-p (concat " -> " (car entry) ";") line))
                      (split-string dot "\n"))))))))

(ert-deftest emacs-anki-mindmap-test-a-title-that-looks-like-a-numbered-duplicate ()
  "A real title `a #2' next to two titles `a' still gets an identifier of its own."
  (let* ((dot (emacs-anki-mindmap-render-dot '(("D" (("M" ("a" "a" "a #2"))))))))
    (should (= 3 (length (delete-dups
                          (let (ids start)
                            (while (string-match "^  \\(\"[^\"]*\"\\) \\[label=" dot start)
                              (push (match-string 1 dot) ids)
                              (setq start (match-end 0)))
                            ids)))))))

(ert-deftest emacs-anki-mindmap-test-dot-label-is-escaped ()
  "A quote or backslash in a title is escaped inside the label as well."
  (let ((dot (emacs-anki-mindmap-render-dot '(("D" (("M" ("a \"b\" \\ c"))))))))
    (should (string-match-p (regexp-quote "[label=\"a \\\"b\\\" \\\\ c\"];") dot))))

(ert-deftest emacs-anki-mindmap-test-render-dot-shape ()
  "render-dot returns a digraph with at least one node and one edge.
Allium: dot-emit, entity render-dot on-call."
  (emacs-anki-mindmap-test--with-backend (nil)
    (let ((dot (emacs-anki-mindmap-render-dot (emacs-anki-mindmap-build-tree))))
      (should (stringp dot))
      (should (string-prefix-p "digraph" (string-trim dot)))
      (should (string-match-p ";\n" dot))
      (should (string-match-p "->" dot)))))

(ert-deftest emacs-anki-mindmap-test-render-falls-back-when-dot-missing ()
  "When `dot' is not on PATH, render returns a text-tree buffer.
Allium: dot-fallback, text-tree-shape."
  (emacs-anki-mindmap-test--with-backend (nil)
    (cl-letf (((symbol-function 'emacs-anki-mindmap--dot-available-p)
               (lambda () nil)))
      (let ((out (emacs-anki-mindmap-render (emacs-anki-mindmap-build-tree))))
        (should (bufferp out))
        (with-current-buffer out
          (should (string-match-p "^[* ]+ .+$" (buffer-string)))
          (should-not (string-match-p "<\\?xml\\|<svg" (buffer-string))))))))

(ert-deftest emacs-anki-mindmap-test-render-uses-dot-when-available ()
  "When `dot' is on PATH, render writes an SVG file.
Allium: svg-when-dot, entity render on-call, svg-bytes."
  (let* ((tmp (make-temp-file "mindmap" nil ".svg"))
         (svg (concat (file-name-sans-extension tmp) ".svg")))
    (emacs-anki-mindmap-test--with-backend (nil)
      (cl-letf (((symbol-function 'emacs-anki-mindmap--dot-available-p)
                 (lambda () t))
                ((symbol-function 'call-process)
                 (lambda (&rest args)
                   ;; Real call: ("dot" nil nil nil "-Tsvg" "-o" OUT TARGET).
                   (with-temp-file (nth 6 args)
                     (insert "<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"><g/></svg>\n"))
                   0)))
        (let ((out (emacs-anki-mindmap-render (emacs-anki-mindmap-build-tree) tmp)))
          (should (stringp out))
          (should (string= out svg))
          (with-temp-buffer
            (insert-file-contents out)
            (should (looking-at-p "<\\?xml"))
            (should (string-match-p "<svg" (buffer-string)))))))
    (delete-file svg)))

(ert-deftest emacs-anki-mindmap-test-open-without-dot-opens-text-buffer ()
  "When `dot' is missing, `open' switches to the text-tree buffer.
Allium: entity open on-call, terminal-first."
  (emacs-anki-mindmap-test--with-backend (nil)
    (cl-letf (((symbol-function 'emacs-anki-mindmap--dot-available-p)
               (lambda () nil)))
      (let ((buf (emacs-anki-mindmap-open)))
        (should (bufferp buf))
        (should (string-match-p "\\*mindmap" (buffer-name buf)))))))

(defmacro emacs-anki-mindmap-test--without-dot (&rest body)
  "Run BODY without Graphviz `dot' and with no `*mindmap*' buffer around."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'emacs-anki-mindmap--dot-available-p)
              (lambda () nil)))
     (when (get-buffer "*mindmap*") (kill-buffer "*mindmap*"))
     (unwind-protect (progn ,@body)
       (when (get-buffer "*mindmap*") (kill-buffer "*mindmap*")))))

(defun emacs-anki-mindmap-test--mindmap-buffers ()
  "Return the live buffers whose name starts with `*mindmap'."
  (cl-remove-if-not (lambda (buf) (string-prefix-p "*mindmap" (buffer-name buf)))
                    (buffer-list)))

(ert-deftest emacs-anki-mindmap-test-text-view-is-an-org-outline ()
  "The no-dot view is an `org-mode' buffer with the tree as Org headings.
A title that starts with `*' stays inside its heading line."
  (emacs-anki-mindmap-test--with-backend
      ((list (emacs-anki-mindmap-test--card 1 10 "Spanish"))
       (list (cons 10 (emacs-anki-mindmap-test--note
                       10 "Basic" "Front" "* not a heading" "Back" "b"))))
    (emacs-anki-mindmap-test--without-dot
      (with-current-buffer (emacs-anki-mindmap-open)
        (should (derived-mode-p 'org-mode))
        (should (equal (buffer-string)
                       "* Spanish\n** Basic\n*** * not a heading\n"))
        (should buffer-read-only)
        (goto-char (point-max))
        (org-back-to-heading t)
        (should (= 3 (org-current-level)))
        (should (equal (org-get-heading t t t t) "* not a heading"))))))

(ert-deftest emacs-anki-mindmap-test-text-view-reuses-one-buffer ()
  "Opening the mindmap again refreshes `*mindmap*' instead of making another.
The second open sees changed data and shows only it, not both."
  (emacs-anki-mindmap-test--without-dot
    (let (first second)
      (emacs-anki-mindmap-test--with-backend (nil)
        (setq first (emacs-anki-mindmap-open)))
      (emacs-anki-mindmap-test--with-backend
          ((list (emacs-anki-mindmap-test--card 1 10 "Latin"))
           (list (cons 10 (emacs-anki-mindmap-test--note 10 "Basic" "Front" "salve" "Back" "hi"))))
        (setq second (emacs-anki-mindmap-open)))
      (should (eq first second))
      (should (equal (emacs-anki-mindmap-test--mindmap-buffers) (list first)))
      (with-current-buffer second
        (should (equal (buffer-string) "* Latin\n** Basic\n*** salve\n"))))))

(ert-deftest emacs-anki-mindmap-test-svg-view-reuses-one-buffer ()
  "Opening the mindmap with `dot' refreshes `*mindmap-svg*', not a new buffer each time.
`shr-render-region' is stood in for: the buffer handling is under test, not
the image display."
  (let ((first-svg (make-temp-file "mindmap-first" nil ".svg" "<svg>first</svg>"))
        (second-svg (make-temp-file "mindmap-second" nil ".svg" "<svg>second</svg>"))
        (out nil) first second)
    (when (get-buffer "*mindmap-svg*") (kill-buffer "*mindmap-svg*"))
    (unwind-protect
        (cl-letf (((symbol-function 'emacs-anki-mindmap-build-tree) (lambda () nil))
                  ((symbol-function 'emacs-anki-mindmap-render) (lambda (&rest _) out))
                  ((symbol-function 'shr-render-region) #'ignore))
          (save-window-excursion
            (setq out first-svg first (emacs-anki-mindmap-open))
            (setq out second-svg second (emacs-anki-mindmap-open))
            (should (eq first second))
            (should (equal (cl-remove-if-not
                            (lambda (buf) (string-prefix-p "*mindmap-svg*" (buffer-name buf)))
                            (buffer-list))
                           (list first)))
            (with-current-buffer second
              (should (equal (buffer-string) "<svg>second</svg>")))))
      (when (get-buffer "*mindmap-svg*") (kill-buffer "*mindmap-svg*"))
      (delete-file first-svg)
      (delete-file second-svg))))

(ert-deftest emacs-anki-mindmap-test-production-carries-no-test-spy ()
  "Recording RPC calls is the test's job (it stubs `emacs-anki--rpc' itself)."
  (should-not (boundp 'emacs-anki-mindmap--rpc-calls))
  (should-not (fboundp 'emacs-anki-mindmap--record-rpc)))

(ert-deftest emacs-anki-mindmap-test-cleans-html-and-cloze-markup ()
  "Titles strip HTML tags/entities and format cloze syntax cleanly."
  (should (equal (emacs-anki-mindmap--clean-markup
                  "<b>Red-Black</b> {{c1::O(log n)::complexity}} &amp; more")
                 "Red-Black [O(log n)] & more")))

(ert-deftest emacs-anki-mindmap-test-dot-builds-subdeck-hierarchy-and-caps-branch ()
  "DOT connects :: subdecks under Collection root and summarizes overflow."
  (let* ((emacs-anki-mindmap-max-notes-per-branch 2)
         (dot (emacs-anki-mindmap-render-dot
               '(("CS::Algorithms" (("Basic" ("A" "B" "C"))))))))
    (should (string-match-p "\"__root__\" -> \"CS\";" dot))
    (should (string-match-p "\"CS\" -> \"CS::Algorithms\";" dot))
    (should (string-match-p "label=\"Algorithms\"" dot))
    (should (string-match-p "label=\"Basic (3)\"" dot))
    (should (string-match-p "\\+1 more" dot))))

(ert-deftest emacs-anki-mindmap-test-interactive-mode-actions-and-tag-view ()
  "Interactive mindmap mode supports nested decks, RET study, and tag grouping."
  (let* ((tree '(("CS::Algorithms" (("Basic" ("Dijkstra"))))))
         (buf (emacs-anki-mindmap--render-text-buffer tree))
         (studied nil))
    (unwind-protect
        (with-current-buffer buf
          (should (derived-mode-p 'emacs-anki-mindmap-mode))
          (should (string-match-p "^\\* CS\n\\*\\* Algorithms\n" (buffer-string)))
          (goto-char (point-min))
          (re-search-forward "^\\*\\* Algorithms")
          (cl-letf (((symbol-function 'emacs-anki-study)
                     (lambda (d) (setq studied d))))
            (emacs-anki-mindmap-action-at-point)
            (should (equal studied "CS::Algorithms")))
          ;; Tag concept map view
          (setq emacs-anki-mindmap--group-mode 'tag)
          (emacs-anki-mindmap--render-text-buffer
           nil
           (list '(:note-id 101 :deck "CS::Algorithms" :model "Basic"
                   :title "Dijkstra" :tags ("algorithms" "graph"))))
          (should (string-match-p "^\\* #algorithms  \\[1 notes\\]" (buffer-string)))
          (should (string-match-p "^\\* #graph  \\[1 notes\\]" (buffer-string))))
      (kill-buffer buf))))

(provide 'emacs-anki-mindmap-test)
;;; emacs-anki-mindmap-test.el ends here
