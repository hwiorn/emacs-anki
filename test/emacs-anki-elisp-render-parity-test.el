;;; emacs-anki-elisp-render-parity-test.el --- Rendering the same as Anki -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-elisp-study.allium
;;
;; The specification for this renderer is not a document.  It is what Anki
;; prints, and `test/data/anki-rendered-cards.json' is a transcript of Anki
;; 26.8.1 rendering sixteen cards across every default notetype: plain fields,
;; HTML in a field, Korean text, a conditional both ways, a typed answer, and
;; cloze with hints, shared ordinals, characters that have to be escaped, and
;; no deletion at all.
;;
;; Each case carries the templates, the fields, the notetype CSS and the two
;; strings Anki produced.  A rendering that differs from them by one byte is a
;; card the user would see differently in Emacs than in Anki, which is the
;; whole thing this backend is trying not to be.
;;
;; Regenerate with `scripts/capture-anki-rendering.py' against an Anki
;; install; do not edit by hand.

;;; Code:

(require 'ert)
(require 'json)
(defconst emacs-anki-elisp-render-parity-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir
                                            emacs-anki-elisp-render-parity-test--root)))
(require 'emacs-anki-elisp-render)

(defun emacs-anki-elisp-render-parity-test--cases ()
  "Return the recorded Anki renderings."
  (let ((path (expand-file-name "test/data/anki-rendered-cards.json"
                                emacs-anki-elisp-render-parity-test--root)))
    (json-parse-string (with-temp-buffer
                         (insert-file-contents path)
                         (buffer-string))
                       :object-type 'alist :array-type 'list)))

(defun emacs-anki-elisp-render-parity-test--render (case)
  "Render CASE, or return the symbol naming why it could not be."
  (condition-case err
      (emacs-anki-elisp-render
       :question-template (alist-get 'qfmt case)
       :answer-template (alist-get 'afmt case)
       :fields (mapcar (lambda (pair) (cons (symbol-name (car pair)) (cdr pair)))
                       (alist-get 'fields case))
       :css (alist-get 'css case)
       :cloze-ordinal (let ((ordinal (alist-get 'cloze_ordinal case)))
                        (and (integerp ordinal) ordinal)))
    (emacs-anki-elisp-render-no-cloze 'no-cloze)
    (error (signal (car err) (cdr err)))))

(ert-deftest emacs-anki-elisp-render-parity-test-every-card-matches-anki ()
  "Every recorded card renders byte for byte as Anki rendered it.

The one card that does not is the cloze note with no deletion, where Anki
shows a translated error in place of the card and this refuses by name
instead.  It is listed here rather than excused so that the count is the
count."
  (let ((cases (emacs-anki-elisp-render-parity-test--cases))
        (matched 0)
        (refused 0)
        (differences nil))
    (should (> (length cases) 10))
    (dolist (case cases)
      (let ((rendered (emacs-anki-elisp-render-parity-test--render case)))
        (cond
         ((eq rendered 'no-cloze) (setq refused (1+ refused)))
         ((and (equal (plist-get rendered :question) (alist-get 'question case))
               (equal (plist-get rendered :answer) (alist-get 'answer case)))
          (setq matched (1+ matched)))
         (t (push (format "%s ord %s"
                          (alist-get 'notetype case) (alist-get 'ord case))
                  differences)))))
    (should (equal differences nil))
    (should (= refused 1))
    (should (= matched (- (length cases) 1)))))

(provide 'emacs-anki-elisp-render-parity-test)
;;; emacs-anki-elisp-render-parity-test.el ends here
