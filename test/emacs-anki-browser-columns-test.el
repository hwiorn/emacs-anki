;;; emacs-anki-browser-columns-test.el --- Configurable browser columns -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Task 3)
;;
;; The browser's five columns were fixed in the mode definition.  Several of
;; the ranked addons are, in substance, "show me a different column", so the
;; columns become configuration.
;;
;; Two of these tests are about ways the feature can look finished and be
;; wrong: a numeric column that sorts lexically puts 9 after 10 and nobody
;; notices until they sort by lapses, and a column the backend does not supply
;; renders as an empty cell that reads as a real zero.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)

(ert-deftest emacs-anki-browser-columns-test-format-follows-configuration ()
  "The configured column list is what the table header shows, in that order."
  (let ((format (emacs-anki--browser-list-format '(front deck card))))
    (should (= (length format) 3))
    ;; `tabulated-list-format' holds lists, not vectors, so the label is the car.
    (should (equal (mapcar #'car (append format nil))
                   '("Front" "Deck" "Card")))))

(ert-deftest emacs-anki-browser-columns-test-numeric-columns-sort-numerically ()
  "A numeric column orders by value, not by how the number reads as text.
Lexical ordering puts 10 before 9, which looks plausible enough in a short
list to go unnoticed and makes `sort by lapses' answer the wrong question."
  (let* ((format (emacs-anki--browser-list-format '(lapses)))
         (predicate (nth 2 (append (aref format 0) nil)))
         (a (list "1" (vector "9")))
         (b (list "2" (vector "10"))))
    (should (functionp predicate))
    ;; 9 comes before 10.  Read as text it would not.
    (should (funcall predicate a b))
    (should-not (funcall predicate b a))))

(ert-deftest emacs-anki-browser-columns-test-text-columns-sort-as-text ()
  "A text column still sorts as text; the numeric rule is not applied to names."
  (let* ((format (emacs-anki--browser-list-format '(deck)))
         (sorter (nth 2 (append (aref format 0) nil))))
    ;; `t' means tabulated-list's own string comparison.
    (should (eq sorter t))))

(ert-deftest emacs-anki-browser-columns-test-missing-field-is-named ()
  "A configured column the backend did not supply names itself.

An absent field rendered as an empty cell is indistinguishable from a real
value of zero, so the user would read a wrong number as a true one."
  (let ((row '((cardId . 1) (deck . "JP") (front . "a") (queue . 0) (due . 0))))
    (let ((err (should-error (emacs-anki--browser-row-vector row '(card lapses))
                             :type 'user-error)))
      (should (string-match-p "lapses" (cadr err))))))

(ert-deftest emacs-anki-browser-columns-test-supplied-fields-render ()
  "A row carrying every configured field renders each one in order."
  (let ((row '((cardId . 7) (deck . "JP::Core") (front . "front text")
               (queue . 2) (due . 33) (lapses . 4) (ivl . 21) (factor . 2500)
               (reps . 9))))
    (should (equal (append (emacs-anki--browser-row-vector
                            row '(card deck front lapses ivl factor reps))
                           nil)
                   '("7" "JP::Core" "front text" "4" "21" "2500" "9")))))

(ert-deftest emacs-anki-browser-columns-test-unknown-column-is-named ()
  "A column id no registry entry defines is named rather than skipped."
  (let ((err (should-error (emacs-anki--browser-list-format '(card nonesuch))
                           :type 'user-error)))
    (should (string-match-p "nonesuch" (cadr err)))))

(ert-deftest emacs-anki-browser-columns-test-default-keeps-todays-table ()
  "The default configuration is the table that exists today, unchanged."
  (should (equal (default-value 'emacs-anki-browser-columns)
                 '(card deck front queue due))))

(provide 'emacs-anki-browser-columns-test)
;;; emacs-anki-browser-columns-test.el ends here
