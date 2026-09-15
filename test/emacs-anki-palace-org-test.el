;;; emacs-anki-palace-org-test.el --- Creating a palace from org -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-palace-creation.allium
;; Plan:     docs/plans/2026-09-15-palace-creation-plan.md

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)

(defconst emacs-anki-palace-org-test--home
  (concat "* Childhood home\n"
          ":PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: Palaces\n:END:\n"
          "The house on Elm Street.\n"
          "** Front gate\n"
          "** Hallway\n"
          "Mitochondria\n"
          "** Kitchen\n"
          ":PROPERTIES:\n:ANKI_SYMBOL: a power plant by the stove\n:END:\n"
          "Ribosome\n")
  "A palace of three loci: one unbound, one bound, one bound with a mnemonic.")

(defmacro emacs-anki-palace-org-test--in (text &rest body)
  "Run BODY in an org buffer holding TEXT, point at its start."
  (declare (indent 1) (debug t))
  `(let ((emacs-anki-org-export-note-fields-on-push t))
     (with-temp-buffer
       (insert ,text)
       (org-mode)
       (goto-char (point-min))
       ,@body)))

(defun emacs-anki-palace-org-test--spec-at (heading)
  "Return the note spec of the heading titled HEADING."
  (goto-char (point-min))
  (re-search-forward (format "^\\*+ %s$" (regexp-quote heading)))
  (emacs-anki--org-subtree-note-spec nil))

(defun emacs-anki-palace-org-test--fields (spec)
  (alist-get 'fields spec nil nil #'equal))

(defun emacs-anki-palace-org-test--field (name spec)
  (alist-get name (emacs-anki-palace-org-test--fields spec) nil nil #'equal))

;;; loci-are-notes, order-is-walk, names-from-headings

(ert-deftest emacs-anki-palace-org-test-locus-fields ()
  "A locus takes its name, its palace, the setting and its place in the walk."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (let ((spec (emacs-anki-palace-org-test--spec-at "Hallway")))
      (should (equal (alist-get 'deck spec) "Palaces"))
      (should (equal (alist-get 'noteType spec) emacs-anki-palace-note-type))
      (should (equal (emacs-anki-palace-org-test--field "LocusName" spec) "Hallway"))
      (should (equal (emacs-anki-palace-org-test--field "PalaceName" spec)
                     "Childhood home"))
      (should (equal (emacs-anki-palace-org-test--field "Setting" spec)
                     "The house on Elm Street."))
      (should (equal (emacs-anki-palace-org-test--field "LocusIndex" spec) "2"))
      ;; plain-text-fields: no <p> even with HTML export switched on.
      (should (equal (emacs-anki-palace-org-test--field "Concept" spec)
                     "Mitochondria")))))

(ert-deftest emacs-anki-palace-org-test-index-follows-heading-order ()
  "Every locus is numbered by its position, whatever the headings are called."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (should (equal (mapcar (lambda (name)
                             (emacs-anki-palace-org-test--field
                              "LocusIndex"
                              (emacs-anki-palace-org-test--spec-at name)))
                           '("Front gate" "Hallway" "Kitchen"))
                   '("1" "2" "3")))))

(ert-deftest emacs-anki-palace-org-test-index-ignores-a-property ()
  "An index property does not override the order of the headings."
  (emacs-anki-palace-org-test--in
      (concat "* P\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n"
              "** A\n:PROPERTIES:\n:LocusIndex: 9\n:ANKI_LOCUS_INDEX: 9\n:END:\n"
              "** B\n")
    (should (equal (emacs-anki-palace-org-test--field
                    "LocusIndex" (emacs-anki-palace-org-test--spec-at "A"))
                   "1"))))

;;; unbound-locus-keeps-binding, absent-symbol-keeps-binding

(ert-deftest emacs-anki-palace-org-test-empty-concept-is-not-sent ()
  "An unbound locus sends no Concept and no Symbol, so nothing is erased."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (let ((fields (emacs-anki-palace-org-test--fields
                   (emacs-anki-palace-org-test--spec-at "Front gate"))))
      (should-not (assoc "Concept" fields))
      (should-not (assoc "Symbol" fields))
      (should (assoc "LocusName" fields)))))

(ert-deftest emacs-anki-palace-org-test-symbol-from-property ()
  "A mnemonic comes from ANKI_SYMBOL, and only where one is given."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (let ((kitchen (emacs-anki-palace-org-test--spec-at "Kitchen"))
          (hallway (emacs-anki-palace-org-test--spec-at "Hallway")))
      (should (equal (emacs-anki-palace-org-test--field "Symbol" kitchen)
                     "a power plant by the stove"))
      (should (equal (emacs-anki-palace-org-test--field "Concept" kitchen)
                     "Ribosome"))
      (should-not (assoc "Symbol" (emacs-anki-palace-org-test--fields hallway))))))

;;; note-type-provisioned

(ert-deftest emacs-anki-palace-org-test-carries-note-type-spec ()
  "The note carries the palace note type, so it exists before the note."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (let ((type-spec (alist-get 'noteTypeSpec
                                (emacs-anki-palace-org-test--spec-at "Kitchen"))))
      (should type-spec)
      (should (equal (alist-get 'name type-spec) emacs-anki-palace-note-type))
      (should (equal (alist-get 'fields type-spec) emacs-anki-palace-fields)))))

(ert-deftest emacs-anki-palace-org-test-style-is-parsed-and-named ()
  "ANKI_STYLE palace is understood, and the spec names the style back."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (should (eq (emacs-anki--org-style-from-entry) 'palace))
    (should (equal (alist-get 'style (emacs-anki-palace-org-test--spec-at "Hallway"))
                   "palace"))))

(ert-deftest emacs-anki-palace-org-test-buffer-collects-only-loci ()
  "Pushing the buffer yields the three loci, in order, and not the palace."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (let ((notes (emacs-anki--org-collect-note-specs 'file)))
      (should (equal (mapcar (lambda (spec)
                               (emacs-anki-palace-org-test--field "LocusName" spec))
                             notes)
                     '("Front gate" "Hallway" "Kitchen"))))))

;;; Refusals

(defmacro emacs-anki-palace-org-test--refuses (text heading &rest needles)
  "Assert pushing HEADING in TEXT signals a user-error naming each of NEEDLES."
  `(emacs-anki-palace-org-test--in ,text
     (let ((err (should-error (emacs-anki-palace-org-test--spec-at ,heading)
                              :type 'user-error)))
       (dolist (needle (list ,@needles))
         (should (string-search needle (error-message-string err)))))))

(ert-deftest emacs-anki-palace-org-test-refuses-palace-as-note ()
  (emacs-anki-palace-org-test--refuses
   emacs-anki-palace-org-test--home "Childhood home"
   "Childhood home" "is the palace" "push the buffer"))

(ert-deftest emacs-anki-palace-org-test-refuses-empty-palace ()
  (emacs-anki-palace-org-test--refuses
   "* Bare\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\nNo rooms.\n"
   "Bare" "Bare" "no loci"))

(ert-deftest emacs-anki-palace-org-test-refuses-unopenable-name ()
  (emacs-anki-palace-org-test--refuses
   "* The \"Big\" House\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n** Door\n"
   "Door" "The \"Big\" House" "quote"))

(ert-deftest emacs-anki-palace-org-test-refuses-duplicate-locus ()
  (emacs-anki-palace-org-test--refuses
   "* P\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n** Door\n** Hall\n** Door\n"
   "Hall" "Door"))

(ert-deftest emacs-anki-palace-org-test-refuses-nested-locus ()
  (emacs-anki-palace-org-test--refuses
   "* P\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n** Door\n*** Knob\nbrass\n"
   "Door" "Door" "Knob"))

(provide 'emacs-anki-palace-org-test)
;;; emacs-anki-palace-org-test.el ends here
