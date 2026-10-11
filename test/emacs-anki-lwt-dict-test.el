;; test/emacs-anki-lwt-dict-test.el
;;; emacs-anki-lwt-dict-test.el --- Tests for the LWT dict reader -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;; Spec:     docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;; Plan:     docs/plans/2026-10-11-lwt-learning-with-texts-plan.md
;;
;; Tests for `lisp/emacs-anki-lwt-dict.el'.  Task 1 (TSV) is the
;; first failing batch; Task 2 (EDICT) and Task 3 (pluggable
;; dispatch) are added later in the same file.

;;; Code:

(require 'ert)
(require 'cl-lib)

(defconst emacs-anki-lwt-dict-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-lwt-dict-test--root)))

(require 'emacs-anki-lwt-dict)

(defun emacs-anki-lwt-dict-test--write-temp-tsv (contents)
  "Write CONTENTS to a temp file and return its path."
  (let ((path (make-temp-file "emacs-anki-lwt-dict-tsv-" nil ".txt")))
    (with-temp-file path
      (insert contents))
    path))

(defmacro emacs-anki-lwt-dict-test--with-source (contents &rest body)
  "Write CONTENTS to a temp TSV file, bind it as the dict source,
then run BODY.  Restores the previous source on exit.
Implemented as a macro so the body forms splice in at expansion time."
  `(let* ((path (emacs-anki-lwt-dict-test--write-temp-tsv ,contents))
          (emacs-anki-lwt-dict-source path)
          (emacs-anki-lwt-dict-backend 'tsv))
     (unwind-protect
         (progn ,@body)
       (delete-file path))))

(ert-deftest emacs-anki-lwt-dict-test-tsv-load-reads-four-column-rows ()
  "A well-formed TSV line parses to one entry with all four fields."
  (emacs-anki-lwt-dict-test--with-source
      "hello\t/\t안녕\tgreeting\n"
    (let ((result (emacs-anki-lwt-dict-load)))
      (should (consp result))
      (let ((entries (car result))
            (refused (cdr result)))
        (should (= refused 0))
        (should (= (length entries) 1))
        (let ((entry (car entries)))
          (should (equal (alist-get :word entry) "hello"))
          (should (equal (alist-get :reading entry) "/"))
          (should (equal (alist-get :translation entry) "안녕"))
          (should (equal (alist-get :context entry) "greeting")))))))

(ert-deftest emacs-anki-lwt-dict-test-tsv-load-tolerates-blank-reading-and-context ()
  "Blank reading and context columns parse to empty strings, not nil/missing."
  (emacs-anki-lwt-dict-test--with-source
      "cat\t\t고양이\t\n"
    (let* ((result (emacs-anki-lwt-dict-load))
           (entries (car result))
           (refused (cdr result)))
      (should (= refused 0))
      (should (= (length entries) 1))
      (let ((entry (car entries)))
        (should (equal (alist-get :word entry) "cat"))
        (should (equal (alist-get :reading entry) ""))
        (should (equal (alist-get :translation entry) "고양이"))
        (should (equal (alist-get :context entry) ""))))))

(ert-deftest emacs-anki-lwt-dict-test-tsv-load-refuses-malformed-lines-but-completes ()
  "A line without the expected tab columns is refused and counted,
the well-formed line is still returned."
  (emacs-anki-lwt-dict-test--with-source
      "ship\t/\t배\tvessel\nmalformed-line-no-tabs-here\n"
    (let* ((result (emacs-anki-lwt-dict-load))
           (entries (car result))
           (refused (cdr result)))
      (should (= (length entries) 1))
      (should (= refused 1))
      (let ((entry (car entries)))
        (should (equal (alist-get :word entry) "ship"))))))

(ert-deftest emacs-anki-lwt-dict-test-tsv-lookup-returns-entries-by-surface-form ()
  "After load, lookup by surface form returns the entry; an absent
surface returns nil."
  (emacs-anki-lwt-dict-test--with-source
      "cat\t\t고양이\t\ndog\t/\t개\tanimal\n"
    (emacs-anki-lwt-dict-load)
    (let ((cat (emacs-anki-lwt-dict-lookup "cat"))
          (dog (emacs-anki-lwt-dict-lookup "dog"))
          (absent (emacs-anki-lwt-dict-lookup "absent")))
      (should (consp cat))
      (should (equal (alist-get :word cat) "cat"))
      (should (equal (alist-get :translation cat) "고양이"))
      (should (consp dog))
      (should (equal (alist-get :word dog) "dog"))
      (should (null absent)))))

(provide 'emacs-anki-lwt-dict-test)
;;; emacs-anki-lwt-dict-test.el ends here
