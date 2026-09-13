;;; emacs-anki-ir-repair-test.el --- IR defect repair contract -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-verified-defect-repairs.allium (D3, D4)
;;
;; D3  `emacs-anki-ir-split' was bound to C-c i s but its body signalled
;;     "not yet implemented", even though all four backends implement
;;     `emacs-anki-ir-backend-split-points'.
;; D4  `IRAFactor' was written once at creation and never updated, so the
;;     priority a user sets could reorder a day's queue but could never change
;;     how often a card came back.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-ir)

;;; D3 — split region computation

(ert-deftest emacs-anki-ir-repair-test-split-regions-pairs-points ()
  "Split points become consecutive regions covering the span between them."
  (should (equal (emacs-anki-ir--split-regions '(10 20 35) 50)
                 '((10 . 20) (20 . 35) (35 . 50)))))

(ert-deftest emacs-anki-ir-repair-test-split-regions-single-point ()
  "A single split point yields one region running to the limit."
  (should (equal (emacs-anki-ir--split-regions '(10) 50) '((10 . 50)))))

(ert-deftest emacs-anki-ir-repair-test-split-regions-drops-empty ()
  "Points that coincide, or sit at the limit, produce no empty region."
  (should (equal (emacs-anki-ir--split-regions '(10 10 50) 50) '((10 . 50)))))

(ert-deftest emacs-anki-ir-repair-test-split-regions-handles-none ()
  "No split points means no regions."
  (should (null (emacs-anki-ir--split-regions nil 50))))

;;; D3 — split command behaviour

(ert-deftest emacs-anki-ir-repair-test-split-creates-one-extract-per-segment ()
  "Split creates one extract per segment between split points."
  (let ((calls 0))
    (cl-letf (((symbol-function 'emacs-anki-ir-backend--current)
               (lambda () 'emacs-anki-ir-test-backend))
              ((symbol-function 'emacs-anki-ir-backend-split-points)
               (lambda (_backend) (list 1 3 5)))
              ((symbol-function 'emacs-anki-ir-extract)
               (lambda () (cl-incf calls))))
      (with-temp-buffer
        (insert "abcdefgh")
        (emacs-anki-ir-split)))
    (should (= calls 3))))

(ert-deftest emacs-anki-ir-repair-test-split-reports-absence ()
  "With no split points the user is told and nothing is extracted."
  (let ((calls 0) (told nil))
    (cl-letf (((symbol-function 'emacs-anki-ir-backend--current)
               (lambda () 'emacs-anki-ir-test-backend))
              ((symbol-function 'emacs-anki-ir-backend-split-points)
               (lambda (_backend) nil))
              ((symbol-function 'emacs-anki-ir-extract)
               (lambda () (cl-incf calls))))
      (with-temp-buffer
        (insert "abcdefgh")
        (condition-case err (emacs-anki-ir-split)
          (user-error (setq told (error-message-string err))))))
    (should (= calls 0))
    (should told)
    (should (string-match-p "split point" told))))

(ert-deftest emacs-anki-ir-repair-test-split-refuses-unsupported-backend ()
  "A buffer with no IR backend is refused rather than silently doing nothing."
  (let ((told nil))
    (cl-letf (((symbol-function 'emacs-anki-ir-backend--current) (lambda () nil)))
      (with-temp-buffer
        (condition-case err (emacs-anki-ir-split)
          (user-error (setq told (error-message-string err))))))
    (should told)
    (should (string-match-p "backend" told))))

(ert-deftest emacs-anki-ir-repair-test-split-refuses-backend-without-method ()
  "A backend that implements no split-points method is refused with a clear
message, not a raw `cl-no-applicable-method' signal."
  (let ((calls 0) (told nil))
    (cl-letf (((symbol-function 'emacs-anki-ir-backend--current)
               (lambda () 'emacs-anki-ir-test-backend-without-split))
              ((symbol-function 'emacs-anki-ir-extract)
               (lambda () (cl-incf calls))))
      (with-temp-buffer
        (insert "abcdefgh")
        (condition-case err (emacs-anki-ir-split)
          (user-error (setq told (error-message-string err))))))
    (should (= calls 0))
    (should told)
    (should (string-match-p "does not support splitting" told))))

(ert-deftest emacs-anki-ir-repair-test-split-passes-distinct-regions ()
  "Split hands each segment's own text to extract, with no mock in between.

The counting test above proves only that extract was called the right number
of times.  This one runs the real extract against the real org backend, with
only the RPC boundary stubbed, so a region that was never set or that repeated
itself would show up here.  It also covers `transient-mark-mode' being off,
which is the state `emacs -Q' starts in."
  (let ((captured nil)
        (transient-mark-mode nil))
    (cl-letf (((symbol-function 'emacs-anki-ir--rpc)
               (lambda (api args &optional _timeout)
                 (when (member api '("notes_create" "note_create"))
                   (push (alist-get 'fields args) captured))
                 '((noteId . 1) (cardId . 1))))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api _args &optional _timeout) '((noteId . 1) (cardId . 1))))
              ((symbol-function 'emacs-anki-ir--ensure-meta-model) (lambda (&rest _) t))
              ((symbol-function 'emacs-anki-ir-dashboard-sidebar-refresh) (lambda () nil)))
      (with-temp-buffer
        (org-mode)
        (insert "* Source\n** Alpha\nalpha body\n** Beta\nbeta body\n** Gamma\ngamma body\n")
        (goto-char (point-min))
        (emacs-anki-ir-split)
        ;; One extract per segment, each quoting its own segment and no other.
        (let ((quoted nil)
              (text (buffer-string)))
          (with-temp-buffer
            (insert text)
            (goto-char (point-min))
            (while (re-search-forward "#\\+BEGIN_QUOTE\n\\(\\(?:.\\|\n\\)*?\\)#\\+END_QUOTE" nil t)
              (push (string-trim (match-string 1)) quoted)))
          (setq quoted (nreverse quoted))
          (should (equal quoted '("alpha body" "beta body" "gamma body")))
          ;; And the heading line itself must not have been dragged in.
          (should-not (cl-some (lambda (q) (string-match-p "^\\*+ " q)) quoted)))))))

(ert-deftest emacs-anki-ir-repair-test-split-reports-what-it-made ()
  "Split reports extracts it actually created, not segments it considered.

A heading with no body under it yields an empty segment, which is skipped.
Counting candidates instead of results would claim extracts that do not
exist, and on a pure outline would report success having made nothing."
  (let ((calls 0) (said nil))
    (cl-letf (((symbol-function 'emacs-anki-ir-extract) (lambda () (cl-incf calls)))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
      (with-temp-buffer
        (org-mode)
        (insert "* Parent\n** Alpha\nalpha body\n** Empty\n** Gamma\ngamma body\n")
        (goto-char (point-min))
        (emacs-anki-ir-split)))
    (should (= calls 2))
    (should (string-match-p "2 extracts" said))))

(ert-deftest emacs-anki-ir-repair-test-split-outline-makes-nothing ()
  "An outline whose headings have no bodies produces nothing, and says so."
  (let ((calls 0) (told nil))
    (cl-letf (((symbol-function 'emacs-anki-ir-extract) (lambda () (cl-incf calls))))
      (with-temp-buffer
        (org-mode)
        (insert "* Parent\n** Alpha\n** Beta\n")
        (goto-char (point-min))
        (condition-case err (emacs-anki-ir-split)
          (user-error (setq told (error-message-string err))))))
    (should (= calls 0))
    (should told)))

;;; D4 — A-factor

(ert-deftest emacs-anki-ir-repair-test-a-factor-tracks-priority ()
  "A higher priority number (less important) yields a larger A-factor."
  (let ((important (emacs-anki-ir--priority-to-a-factor 0))
        (middling (emacs-anki-ir--priority-to-a-factor 50))
        (trivial (emacs-anki-ir--priority-to-a-factor 100)))
    (should (< important middling))
    (should (< middling trivial))))

(ert-deftest emacs-anki-ir-repair-test-a-factor-stays-bounded ()
  "A-factor is clamped to the configured range for any priority, in or out."
  (dolist (p '(-40 0 25 50 75 100 400))
    (let ((a (emacs-anki-ir--priority-to-a-factor p)))
      (should (>= a emacs-anki-ir-a-factor-min))
      (should (<= a emacs-anki-ir-a-factor-max))))
  (should (> emacs-anki-ir-a-factor-min 1.0)))

(ert-deftest emacs-anki-ir-repair-test-good-persists-a-factor ()
  "Grading Good writes IRAFactor back, not only IRInterval and IRReviewCount."
  (let (written)
    (cl-letf (((symbol-function 'emacs-anki-ir--update-meta-card-fields)
               (lambda (_card fields) (setq written fields)))
              ((symbol-function 'emacs-anki-ir--rpc) (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki-ir--advance) (lambda () nil)))
      (let* ((card '((cardId . 1) (noteId . 2) (irType . "article") (irPriority . 10)
                     (fields . ((IRInterval . "3") (IRAFactor . "2.0")
                                (IRPriority . "10") (IRReviewCount . "1")))))
             (emacs-anki-ir--session
              (make-emacs-anki-ir-session :queue (list card) :current-index 0
                                          :current-card card :stats nil)))
        (emacs-anki-ir-good)))
    (should (assq 'IRAFactor written))
    (should (assq 'IRInterval written))))

(ert-deftest emacs-anki-ir-repair-test-priority-changes-frequency ()
  "Two cards graded Good the same way diverge in interval by priority alone."
  (cl-labels
      ((interval-after (priority rounds)
         (let ((ivl 1.0))
           (dotimes (_ rounds ivl)
             (setq ivl (* ivl (emacs-anki-ir--priority-to-a-factor priority)))))))
    (let ((urgent (interval-after 0 3))
          (background (interval-after 100 3)))
      (should (> background urgent))
      ;; And the interval must still grow in both cases.
      (should (> urgent 1.0)))))

(provide 'emacs-anki-ir-repair-test)
;;; emacs-anki-ir-repair-test.el ends here
