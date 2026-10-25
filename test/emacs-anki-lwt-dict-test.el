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

(defmacro emacs-anki-lwt-dict-test--with-edict (contents &rest body)
  "Write CONTENTS to a temp EDICT file, bind as source with
`emacs-anki-lwt-dict-backend' set to `edict', then run BODY."
  `(let* ((path (emacs-anki-lwt-dict-test--write-temp-tsv ,contents))
          (emacs-anki-lwt-dict-source path)
          (emacs-anki-lwt-dict-backend 'edict))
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
  "After load, lookup by surface form returns a list of entries
(or nil when the surface is absent).  A singleton list is the
common case; multiple senses produce a longer list, so callers
must iterate."
  (emacs-anki-lwt-dict-test--with-source
      "cat\t\t고양이\t\ndog\t/\t개\tanimal\n"
    (emacs-anki-lwt-dict-load)
    (let ((cat (emacs-anki-lwt-dict-lookup "cat"))
          (dog (emacs-anki-lwt-dict-lookup "dog"))
          (absent (emacs-anki-lwt-dict-lookup "absent")))
      (should (consp cat))
      (should (= (length cat) 1))
      (let ((cat-entry (car cat)))
        (should (equal (alist-get :word cat-entry) "cat"))
        (should (equal (alist-get :translation cat-entry) "고양이")))
      (should (consp dog))
      (let ((dog-entry (car dog)))
        (should (equal (alist-get :word dog-entry) "dog")))
      (should (null absent)))))

(ert-deftest emacs-anki-lwt-dict-test-edict-load-parses-kanji-line ()
  "A single-kanji line with multiple glosses parses to one entry
whose :translation joins the glosses with ` | '."
  (emacs-anki-lwt-dict-test--with-edict
      "食べる [たべる] /(v1,vt) to eat/(v1,vt) to live on (e.g. a salary)/\n"
    (let* ((result (emacs-anki-lwt-dict-load))
           (entries (car result))
           (refused (cdr result)))
      (should (= refused 0))
      (should (= (length entries) 1))
      (let ((entry (car entries)))
        (should (equal (alist-get :word entry) "食べる"))
        (should (equal (alist-get :reading entry) "たべる"))
        (should (equal (alist-get :translation entry)
                       "to eat | to live on (e.g. a salary)"))))))

(ert-deftest emacs-anki-lwt-dict-test-edict-load-parses-kana-only-line ()
  "A kana-only line (no kanji forms before the bracket) parses with
the kana serving as both :word and :reading."
  (emacs-anki-lwt-dict-test--with-edict
      "あめ [あめ] /(n) candy/(n) rain/\n"
    (let* ((result (emacs-anki-lwt-dict-load))
           (entries (car result))
           (refused (cdr result)))
      (should (= refused 0))
      (should (= (length entries) 1))
      (let ((entry (car entries)))
        (should (equal (alist-get :word entry) "あめ"))
        (should (equal (alist-get :reading entry) "あめ"))
        (should (equal (alist-get :translation entry) "candy | rain"))))))

(ert-deftest emacs-anki-lwt-dict-test-edict-load-parses-multiple-kanji-form-line ()
  "A line with multiple kanji forms (space-separated) parses to one
entry whose :word is the first form and :forms lists every form."
  (emacs-anki-lwt-dict-test--with-edict
      "食べる 喰べる [たべる] /(v1,vt) to eat/\n"
    (let* ((result (emacs-anki-lwt-dict-load))
           (entries (car result))
           (refused (cdr result)))
      (should (= refused 0))
      (should (= (length entries) 1))
      (let ((entry (car entries)))
        (should (equal (alist-get :word entry) "食べる"))
        (should (equal (alist-get :reading entry) "たべる"))
        (should (equal (alist-get :translation entry) "to eat"))
        (should (equal (alist-get :forms entry) '("食べる" "喰べる")))))))

(ert-deftest emacs-anki-lwt-dict-test-edict-load-refuses-malformed-lines ()
  "A line missing the [reading] block is refused; well-formed lines
still load."
  (emacs-anki-lwt-dict-test--with-edict
      "食べる 喰べる /(v1,vt) to eat no reading/\n食べる [たべる] /(v1,vt) to eat/\n"
    (let* ((result (emacs-anki-lwt-dict-load))
           (entries (car result))
           (refused (cdr result)))
      (should (= (length entries) 1))
      (should (= refused 1))
      (should (equal (alist-get :word (car entries)) "食べる")))))

(ert-deftest emacs-anki-lwt-dict-test-edict-lookup-matches-kanji-and-kana ()
  "After load, lookup by kanji form or kana form both return a
list of one entry (kana-only lines register under the kana).
Callers iterate the list; here we extract with `car'."
  (emacs-anki-lwt-dict-test--with-edict
      "食べる 喰べる [たべる] /(v1,vt) to eat/\nあめ [あめ] /(n) candy/\n"
    (emacs-anki-lwt-dict-load)
    (let ((tabe (emacs-anki-lwt-dict-lookup "食べる"))
          (kuu (emacs-anki-lwt-dict-lookup "喰べる"))
          (ame (emacs-anki-lwt-dict-lookup "あめ")))
      (should (consp tabe))
      (let ((tabe-entry (car tabe)))
        (should (equal (alist-get :word tabe-entry) "食べる")))
      (should (consp kuu))
      (let ((kuu-entry (car kuu)))
        (should (equal (alist-get :word kuu-entry) "食べる")))
      (should (consp ame))
      (let ((ame-entry (car ame)))
        (should (equal (alist-get :word ame-entry) "あめ"))))))

(ert-deftest emacs-anki-lwt-dict-test-dispatch-uses-selected-backend-symbol ()
  "When `emacs-anki-lwt-dict-backend' is set to a custom symbol and
a `cl-defmethod emacs-anki-lwt-dict-lookup--raw' is registered for it,
the lookup dispatches to that method (not the default tsv/edict).
The custom method returns a single entry alist; the public
`emacs-anki-lwt-dict-lookup' wraps it in a one-element list so
callers always iterate the same shape."
  (let ((emacs-anki-lwt-dict-backend 'custom-foo))
    (cl-defmethod emacs-anki-lwt-dict-lookup--raw
        (surface (_ (eql custom-foo)))
      (list :custom surface))
    (let ((result (emacs-anki-lwt-dict-lookup "hello")))
      (should (consp result))
      (should (= (length result) 1))
      (let ((entry (car result)))
        (should (eq (car entry) :custom))
        (should (equal (cadr entry) "hello"))))))

(ert-deftest emacs-anki-lwt-dict-test-dispatch-rejects-unregistered-backend ()
  "When `emacs-anki-lwt-dict-backend' is set to a symbol with no
`cl-defmethod' registered, the lookup signals `emacs-anki-unsupported'
naming the variable and the missing method."
  (let ((emacs-anki-lwt-dict-backend 'bogus-backend))
    (should-error (emacs-anki-lwt-dict-lookup "x")
                  :type 'emacs-anki-unsupported)))

(ert-deftest emacs-anki-lwt-dict-test-lookup-loads-configured-source-on-first-use ()
  "A lookup with no dictionary loaded reads `emacs-anki-lwt-dict-source'.
The user configures the source and looks a word up; nothing else has
to call `emacs-anki-lwt-dict-load' first."
  (emacs-anki-lwt-dict-test--with-source
   "alpha\t\tfirst letter\tgreek\n"
   (let ((emacs-anki-lwt-dict--hash nil))
     (let ((entries (emacs-anki-lwt-dict-lookup "alpha")))
       (should (equal (alist-get :translation (car entries)) "first letter"))
       (should emacs-anki-lwt-dict--hash)))))

(ert-deftest emacs-anki-lwt-dict-test-lookup-without-source-says-what-to-configure ()
  "With nothing loaded and no source, the error names the variable to set."
  (let ((emacs-anki-lwt-dict--hash nil)
        (emacs-anki-lwt-dict-source nil)
        (emacs-anki-lwt-dict-backend 'tsv))
    (let ((err (should-error (emacs-anki-lwt-dict-lookup "x")
                             :type 'user-error)))
      (should (string-match-p "emacs-anki-lwt-dict-source"
                              (error-message-string err))))))

(ert-deftest emacs-anki-lwt-dict-test-reload-is-an-interactive-command ()
  "`emacs-anki-lwt-dict-reload' is a command that reads the configured source.
`emacs-anki-lwt-dict-load' is a generic function and Emacs does not
support interactive forms there, so the command wraps it."
  (should (commandp 'emacs-anki-lwt-dict-reload))
  (emacs-anki-lwt-dict-test--with-source
   "alpha\t\tfirst letter\tgreek\nbroken line\n"
   (let ((emacs-anki-lwt-dict--hash nil))
     (call-interactively 'emacs-anki-lwt-dict-reload)
     (should (gethash "alpha" emacs-anki-lwt-dict--hash))
     (should (= 1 emacs-anki-lwt-dict--refused)))))

(provide 'emacs-anki-lwt-dict-test)
;;; emacs-anki-lwt-dict-test.el ends here
