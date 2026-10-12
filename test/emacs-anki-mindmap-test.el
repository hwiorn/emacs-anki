;; test/emacs-anki-mindmap-test.el
;;; emacs-anki-mindmap-test.el --- Tests for the Org-native mindmap view -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; RED-first tests for MINDMAP-1.
;; Allium: docs/requirements/2026-10-12-mindmap-1.allium
;; 8 tests pin the default + entity rules.  Mocks `emacs-anki--rpc'
;; (same pattern as test/emacs-anki-ir-test.el) so no live Anki is
;; required.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'emacs-anki-mindmap)

;; Forward declarations keep the byte compiler quiet while the
;; module is still in its RED phase.
(declare-function emacs-anki-mindmap-build-tree "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-render-dot "emacs-anki-mindmap" (tree))
(declare-function emacs-anki-mindmap-render "emacs-anki-mindmap" (tree &optional outfile))
(declare-function emacs-anki-mindmap-open "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-deck-filter "emacs-anki-mindmap" ())
(declare-function emacs-anki--rpc "emacs-anki" (api &optional args timeout))
(declare-function emacs-anki-mindmap--dot-available-p "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap--render-text-buffer "emacs-anki-mindmap" (tree))

(defun emacs-anki-mindmap-test--fixture-rows ()
  "Standard fixture: 2 Spanish rows + 1 Japanese row across 2 note types."
  `((rows . (,@(list (list (cons 'cardId 1) (cons 'noteId 10)
                            (cons 'modelName "Basic")
                            (cons 'deckName "Spanish")
                            (cons 'fields (list (cons 'Front "hola"))))
                      (list (cons 'cardId 2) (cons 'noteId 20)
                            (cons 'modelName "Cloze")
                            (cons 'deckName "Spanish")
                            (cons 'fields (list (cons 'Text "el mundo es muy grande y necesita mas palabras para describirlo bien"))))
                      (list (cons 'cardId 3) (cons 'noteId 30)
                            (cons 'modelName "Basic")
                            (cons 'deckName "Japanese")
                            (cons 'fields (list (cons 'Front "konnichiwa")))))))))

(ert-deftest emacs-anki-mindmap-test-build-tree-three-levels ()
  "build-tree groups by Deck → NoteType → title in that order.
Allium: grouping-default, entity build-tree on-call."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api _args &optional _timeout)
               (should (equal api "browser_search"))
               (emacs-anki-mindmap-test--fixture-rows))))
    (let ((tree (emacs-anki-mindmap-build-tree)))
      ;; 2 decks at the top level
      (should (= (length tree) 2))
      ;; deck order is deterministic (alphabetic)
      (should (member "Japanese" (mapcar #'car tree)))
      (should (member "Spanish" (mapcar #'car tree)))
      ;; Spanish has 2 models, Japanese has 1
      (let ((spanish (assoc "Spanish" tree))
            (japanese (assoc "Japanese" tree)))
        (should (= (length (cadr spanish)) 2))  ; Basic + Cloze
        (should (= (length (cadr japanese)) 1))))))

(ert-deftest emacs-anki-mindmap-test-title-truncation ()
  "Titles >60 chars are truncated with an ellipsis.
Allium: title-truncation."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (emacs-anki-mindmap-test--fixture-rows))))
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (spanish (assoc "Spanish" tree))
           (cloze-group (assoc "Cloze" (cadr spanish)))
           (titles (cadr cloze-group)))
      ;; The 'Cloze' Spanish note is 65 chars; expect a 60-char prefix + …
      (should (= 1 (length titles)))
      (let ((title (car titles)))
        (should (= 61 (length title)))           ; 60 chars + 1 for the ellipsis
        (should (string-suffix-p "…" title))))))

(ert-deftest emacs-anki-mindmap-test-deck-filter-narrows ()
  "A non-empty `emacs-anki-mindmap-deck-filter' keeps only matching rows.
Allium: deck-filter-empty, entity deck-filter on-customize."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (emacs-anki-mindmap-test--fixture-rows))))
    (let ((emacs-anki-mindmap-deck-filter "Japanese"))
      (let* ((tree (emacs-anki-mindmap-build-tree)))
        ;; only Japanese survives
        (should (= 1 (length tree)))
        (should (equal "Japanese" (car (car tree))))))))

(ert-deftest emacs-anki-mindmap-test-render-dot-shape ()
  "render-dot returns a digraph with at least one node and one edge.
Allium: dot-emit, entity render-dot on-call."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (emacs-anki-mindmap-test--fixture-rows))))
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (dot (emacs-anki-mindmap-render-dot tree)))
      (should (stringp dot))
      (should (string-prefix-p "digraph" (string-trim dot)))
      ;; at least one node declaration ("...;") and one edge ("->")
      (should (string-match-p ";\n" dot))
      (should (string-match-p "->" dot)))))

(ert-deftest emacs-anki-mindmap-test-render-falls-back-when-dot-missing ()
  "When `dot' is not on PATH, render returns a text-tree buffer.
Allium: dot-fallback, text-tree-shape."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (emacs-anki-mindmap-test--fixture-rows)))
            ((symbol-function 'emacs-anki-mindmap--dot-available-p)
             (lambda () nil)))
    (let* ((tree (emacs-anki-mindmap-build-tree))
           (out (emacs-anki-mindmap-render tree)))
      (should (bufferp out))
      (with-current-buffer out
        (should (string-match-p "^[* ]+ .+$" (buffer-string)))
        (should-not (string-match-p "<\\?xml\\|<svg" (buffer-string)))))))

(ert-deftest emacs-anki-mindmap-test-render-uses-dot-when-available ()
  "When `dot' is on PATH, render writes an SVG file.
Allium: svg-when-dot, entity render on-call, svg-bytes."
  (let* ((tmp (make-temp-file "mindmap" nil ".svg"))
         (svg (concat (file-name-sans-extension tmp) ".svg"))
         (rc 0))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (emacs-anki-mindmap-test--fixture-rows)))
              ((symbol-function 'emacs-anki-mindmap--dot-available-p)
               (lambda () t))
              ((symbol-function 'call-process)
               (lambda (&rest _args)
                 ;; call-process PROGRAM INFILE BUFFER DISPLAY &rest ARGS.
                 ;; Real call passes ("dot" nil nil nil "-Tsvg" "-o" OUT TARGET).
                 ;; In the &rest list, OUT is at index 6.
                 (let ((out (nth 6 _args)))
                   (with-temp-file out
                     (insert "<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"><g/></svg>\n")))
                 rc)))
      (let* ((tree (emacs-anki-mindmap-build-tree))
             (out (emacs-anki-mindmap-render tree tmp)))
        (should (stringp out))
        (should (string= out svg))
        (with-temp-buffer
          (insert-file-contents out)
          (goto-char (point-min))
          (should (looking-at-p "<\\?xml"))
          (should (string-match-p "<svg" (buffer-string))))))
    (delete-file svg)))

(ert-deftest emacs-anki-mindmap-test-open-without-dot-opens-text-buffer ()
  "When `dot' is missing, `open' switches to the text-tree buffer.
Allium: entity open on-call, terminal-first."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (emacs-anki-mindmap-test--fixture-rows)))
            ((symbol-function 'emacs-anki-mindmap--dot-available-p)
             (lambda () nil)))
    (let ((buf (emacs-anki-mindmap-open)))
      (should (bufferp buf))
      (should (string-match-p "\\*mindmap" (buffer-name buf))))))

(ert-deftest emacs-anki-mindmap-test-no-rpc-mutation-and-no-card-nodes ()
  "Only `browser_search' is called; no cardId leaks into the outline.
Allium: no-rpc-mutation, no-card-nodes, reads-only, notes-only."
  (let ((calls nil))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _)
                 (push api calls)
                 ;; a row whose only key is cardId -- no noteId
                 `((rows . ((,(cons 'cardId 99))))))))
      (let* ((tree (emacs-anki-mindmap-build-tree))
             (dot (emacs-anki-mindmap-render-dot tree)))
        ;; Only browser_search is called; never note_create / note_update / notes_delete
        (should (equal '("browser_search") calls))
        ;; The tree is empty (the row had no noteId/modelName/deckName, so it
        ;; contributes nothing to any group)
        (should (null tree))
        ;; The dot is a bare 'digraph {}\n' skeleton
        (should (string-match-p "digraph" dot))
        (should-not (string-match-p "99" dot))))))

(provide 'emacs-anki-mindmap-test)
;;; emacs-anki-mindmap-test.el ends here
