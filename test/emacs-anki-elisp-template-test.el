;;; emacs-anki-elisp-template-test.el --- Anki's template parser, ported -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-native-note-type-ensure.allium
;;           (computes-card-requirements-as-anki-does)
;;
;; `test/data/anki-template-requirements.json' holds the `req' Anki 26.08.1
;; computed for each question template, or the error it raised adding it.
;; Regenerate with `scripts/capture-anki-template-requirements.py'.

;;; Code:

(require 'ert)
(require 'json)
(defconst emacs-anki-elisp-template-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(add-to-list 'load-path (expand-file-name "lisp" emacs-anki-elisp-template-test--root))
(require 'emacs-anki-elisp-template)

(defun emacs-anki-elisp-template-test--corpus ()
  (json-parse-string
   (with-temp-buffer
     (insert-file-contents (expand-file-name "test/data/anki-template-requirements.json"
                                             emacs-anki-elisp-template-test--root))
     (buffer-string))
   :object-type 'alist :array-type 'list))

(ert-deftest emacs-anki-elisp-template-test-requirements-are-anki-s ()
  "Every accepted template gets the `req' Anki computed for it."
  (let ((wrong nil) (seen 0))
    (dolist (case (emacs-anki-elisp-template-test--corpus))
      (when (alist-get 'req case)
        (setq seen (1+ seen))
        (let ((got (cons 0 (emacs-anki-elisp-template-requirements
                            (alist-get 'qfmt case) '("A" "B" "C"))))
              (want (car (alist-get 'req case))))
          (unless (equal got want)
            (push (format "%S: Anki %S, this %S" (alist-get 'qfmt case) want got)
                  wrong)))))
    (should (> seen 25))
    (should (equal wrong nil))))

(ert-deftest emacs-anki-elisp-template-test-refuses-what-anki-refuses ()
  "A template Anki would not add is refused; every one it added is accepted."
  (let ((wrong nil))
    (dolist (case (emacs-anki-elisp-template-test--corpus))
      (let ((problem (emacs-anki-elisp-template-problem
                      (alist-get 'qfmt case) "{{FrontSide}}" '("A" "B" "C") nil)))
        (unless (eq (and problem t) (and (alist-get 'error case) t))
          (push (format "%S: Anki %s, this %S" (alist-get 'qfmt case)
                        (or (alist-get 'error case) "accepted") problem)
                wrong))))
    (should (equal wrong nil))))

(ert-deftest emacs-anki-elisp-template-test-a-cloze-type-needs-the-cloze-filter ()
  "A cloze note type's question and answer both need a `cloze:' replacement."
  (should (emacs-anki-elisp-template-problem "{{Text}}" "{{cloze:Text}}" '("Text") t))
  (should-not (emacs-anki-elisp-template-problem "{{cloze:Text}}" "{{cloze:Text}}"
                                                 '("Text") t)))

(ert-deftest emacs-anki-elisp-template-test-an-unclosed-conditional-is-a-parse-error ()
  "A template that does not parse has no requirements and is refused."
  (should (equal (emacs-anki-elisp-template-requirements "{{#A}}{{B}}" '("A" "B"))
                 '("none" nil)))
  (should (emacs-anki-elisp-template-problem "{{#A}}{{B}}" "{{A}}" '("A" "B") nil))
  (should (emacs-anki-elisp-template-problem "{{#A}}{{B}}{{/B}}" "{{A}}" '("A" "B") nil)))

(ert-deftest emacs-anki-elisp-template-test-an-unknown-answer-field-is-refused ()
  (should (emacs-anki-elisp-template-problem "{{A}}" "{{Nope}}" '("A") nil))
  (should-not (emacs-anki-elisp-template-problem "{{A}}" "{{Tags}} {{CardID}}" '("A") nil)))

(provide 'emacs-anki-elisp-template-test)
;;; emacs-anki-elisp-template-test.el ends here
