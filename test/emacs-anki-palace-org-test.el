;;; emacs-anki-palace-org-test.el --- Creating a palace from org -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-palace-creation.allium
;; Plan:     docs/plans/2026-09-15-palace-creation-plan.md

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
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
  "Syncing the buffer yields the three loci, in order, and not the palace."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (let ((entries (emacs-anki--org-collect-entries 'file)))
      (should (equal (mapcar (lambda (entry)
                               (emacs-anki-palace-org-test--field
                                "LocusName" (plist-get entry :spec)))
                             entries)
                     '("Front gate" "Hallway" "Kitchen"))))))

;;; created-by-sync-only

(ert-deftest emacs-anki-palace-org-test-push-refuses-palace ()
  "Push creates without recording note ids, so a second push would duplicate
every locus and leave the palace unopenable.  It refuses and names sync."
  (emacs-anki-palace-org-test--in emacs-anki-palace-org-test--home
    (dolist (scope '(file subtree))
      (goto-char (point-min))
      (re-search-forward "^\\*\\* Hallway$")
      (let ((err (should-error (emacs-anki--org-collect-note-specs scope)
                               :type 'user-error)))
        (should (string-search "emacs-anki-org-sync-buffer"
                               (error-message-string err)))))))

(ert-deftest emacs-anki-palace-org-test-push-still-serves-other-notes ()
  "A buffer with no palace pushes as before."
  (emacs-anki-palace-org-test--in
      (concat "* Capital
:PROPERTIES:
:ANKI_STYLE: heading-body
"
              ":ANKI_DECK: G
:ANKI_NOTE_TYPE: Basic
:END:
Canberra
")
    (let ((emacs-anki-org-export-note-fields-on-push nil))
      (should (= 1 (length (emacs-anki--org-collect-note-specs 'file)))))))

;;; unbound-locus-keeps-binding, through the update that sync sends

(ert-deftest emacs-anki-palace-org-test-sync-update-leaves-concept-alone ()
  "A synced unbound locus is updated without a Concept, so `b' survives."
  (emacs-anki-palace-org-test--in
      (replace-regexp-in-string
       "\\*\\* Front gate\n"
       "** Front gate\n:PROPERTIES:\n:ANKI_NOTE_ID: 501\n:END:\n"
       emacs-anki-palace-org-test--home)
    (let* ((entries (emacs-anki--org-collect-entries 'file))
           (gate (car entries))
           (payload (car (emacs-anki--org-sync-build-update-specs (list gate))))
           (fields (alist-get 'fields payload)))
      (should (equal (plist-get gate :note-id) 501))
      (should (equal (alist-get 'noteId payload) 501))
      (should (assoc "LocusIndex" fields))
      (should-not (assoc "Concept" fields))
      (should-not (assoc "Symbol" fields)))))

;;; locus-owns-its-note-id, note-type-is-the-palace-type

(ert-deftest emacs-anki-palace-org-test-note-id-is-not-inherited ()
  "A note id above the palace is not every locus's note id."
  (emacs-anki-palace-org-test--in
      (concat "* Old note
:PROPERTIES:
:ANKI_NOTE_ID: 77
:END:
"
              (replace-regexp-in-string
               "^\\*" "**"
               (replace-regexp-in-string
                ":END:\nThe house"
                ":ANKI_NOTE_ID: 42\n:END:\nThe house"
                emacs-anki-palace-org-test--home)))
    (let ((ids (mapcar (lambda (entry) (plist-get entry :note-id))
                       (seq-filter
                        (lambda (entry)
                          (equal (alist-get 'style (plist-get entry :spec)) "palace"))
                        (emacs-anki--org-collect-entries 'file)))))
      (should (equal ids '(nil nil nil))))))

(ert-deftest emacs-anki-palace-org-test-note-type-is-not-inherited ()
  "A file-wide ANKI_NOTE_TYPE does not turn loci into Basic notes, which
would add the palace fields to the user's Basic note type."
  (emacs-anki-palace-org-test--in
      (concat "#+PROPERTY: ANKI_NOTE_TYPE Basic\n"
              (replace-regexp-in-string
               ":ANKI_DECK: Palaces\n"
               ":ANKI_DECK: Palaces\n:ANKI_NOTE_TYPE: Basic\n"
               emacs-anki-palace-org-test--home))
    (let ((spec (emacs-anki-palace-org-test--spec-at "Hallway")))
      (should (equal (alist-get 'noteType spec) emacs-anki-palace-note-type))
      (should (equal (alist-get 'name (alist-get 'noteTypeSpec spec))
                     emacs-anki-palace-note-type)))))

;;; refusals-are-visible-for-the-whole-buffer

(ert-deftest emacs-anki-palace-org-test-buffer-sync-shows-refusals ()
  "A refused palace stops the whole sync by name instead of vanishing, or
creating the walk with a place missing."
  (dolist (case '(("** Door\n** Hall\n** Door\n" . "Door")
                  ("** Door\n*** Knob\nbrass\n** Hall\n" . "Knob")))
    (emacs-anki-palace-org-test--in
        (concat "* Other
:PROPERTIES:
:ANKI_STYLE: heading-body
"
                ":ANKI_DECK: G
:ANKI_NOTE_TYPE: Basic
:END:
Body
"
                "* P
:PROPERTIES:
:ANKI_STYLE: palace
:ANKI_DECK: D
:END:
"
                (car case))
      (let ((err (should-error (emacs-anki--org-collect-entries 'file)
                               :type 'user-error)))
        (should (string-search (cdr case) (error-message-string err)))))))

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
   "Childhood home" "is the palace" "emacs-anki-org-sync-buffer"))

(ert-deftest emacs-anki-palace-org-test-refuses-untitled-locus ()
  (emacs-anki-palace-org-test--refuses
   "* P\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n** \n** Hall\n"
   "Hall" "P" "no title"))

(ert-deftest emacs-anki-palace-org-test-refuses-untitled-palace ()
  (emacs-anki-palace-org-test--refuses
   "* \n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n** Hall\n"
   "Hall" "no title"))

(ert-deftest emacs-anki-palace-org-test-open-names-a-deleted-locus-as-cause ()
  "Two loci on one position usually means one was deleted from org and still
exists in Anki; the refusal says so."
  (let ((err (should-error
              (emacs-anki-palace--check-distinct-places
               '((:index 1 :name "Front gate") (:index 1 :name "Hallway")))
              :type 'user-error)))
    (should (string-search "Front gate" (error-message-string err)))
    (should (string-search "deleted" (error-message-string err)))))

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

;;; import-leaves-palaces-alone (review 2, N1)

(ert-deftest emacs-anki-palace-org-test-import-skips-palace-notes ()
  "Import has no palace layout: written as field headings and synced back,
a locus had its index wrapped in HTML and the palace could not be opened."
  (with-temp-buffer
    (org-mode)
    (let ((marker (copy-marker (point-max) t))
          said)
      (setq emacs-anki--org-import-job
            (list :pending-card-ids '(10 11) :style 'field-headings
                  :target-marker marker :imported 0 :updated 0 :skipped 0
                  :existing-note-index (make-hash-table :test 'eql) :failed 0))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (_api args &optional _timeout)
                   (if (equal (alist-get 'cardId args) 10)
                       `((noteId . 42) (deck . "Palaces")
                         (noteType . ,emacs-anki-palace-note-type)
                         (fields . (("LocusName" . "Hallway") ("LocusIndex" . "2"))))
                     '((noteId . 43) (deck . "Default") (noteType . "Basic")
                       (fields . (("Front" . "Q") ("Back" . "A")))))))
                ((symbol-function 'message)
                 (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
        (emacs-anki--org-import-process-next))
      (should-not (string-search "LocusIndex" (buffer-string)))
      (should (string-search "Front" (buffer-string)))
      (should (string-search "imported 1" said))
      (should (string-search "1 palace" said)))))

(ert-deftest emacs-anki-palace-org-test-other-style-refuses-palace-note-type ()
  "A heading in another style that names the palace note type is refused,
so field headings written by hand cannot send HTML into a locus either."
  (emacs-anki-palace-org-test--in
      (concat "* Hallway\n:PROPERTIES:\n:ANKI_STYLE: field-headings\n"
              ":ANKI_DECK: Palaces\n:ANKI_NOTE_TYPE: Memory Palace\n:END:\n"
              "** LocusIndex\n2\n")
    (let ((err (should-error (emacs-anki-palace-org-test--spec-at "Hallway")
                             :type 'user-error)))
      (should (string-search "ANKI_STYLE: palace" (error-message-string err))))))

;;; refusals-stop-only-inside-a-palace (review 2, N2, N5)

(ert-deftest emacs-anki-palace-org-test-buffer-outside-palaces-still-skips ()
  "Headings that cannot become notes are still passed over outside a palace."
  (emacs-anki-palace-org-test--in
      (concat "* Loose heading\n:PROPERTIES:\n:ANKI_STYLE: nonsense\n:END:\n"
              "* Capital\n:PROPERTIES:\n:ANKI_STYLE: heading-body\n"
              ":ANKI_DECK: G\n:ANKI_NOTE_TYPE: Basic\n:END:\nCanberra\n")
    (should (= 1 (length (emacs-anki--org-collect-entries 'file))))))

(ert-deftest emacs-anki-palace-org-test-inherited-palace-style-is-not-a-palace ()
  "A file-wide palace style makes no heading a palace, so nothing is refused
as a locus and the other notes still sync."
  (dolist (setup '(property variable))
    (emacs-anki-palace-org-test--in
        (concat (if (eq setup 'property) "#+PROPERTY: ANKI_STYLE palace\n" "")
                "* Loose heading\n"
                "* Capital\n:PROPERTIES:\n:ANKI_STYLE: heading-body\n"
                ":ANKI_DECK: G\n:ANKI_NOTE_TYPE: Basic\n:END:\nCanberra\n")
      (let ((emacs-anki-org-note-style (if (eq setup 'variable) 'palace
                                         emacs-anki-org-note-style)))
        (should (= 1 (length (emacs-anki--org-collect-entries 'file))))))))

;;; every-child-is-a-locus (review 2, N4)

(ert-deftest emacs-anki-palace-org-test-refuses-child-with-own-style ()
  "A child of a palace in another style would take a place in the walk
without being a locus there."
  (emacs-anki-palace-org-test--in
      (concat "* P\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n"
              "** Door\n** Card\n:PROPERTIES:\n:ANKI_STYLE: heading-body\n:END:\nBack\n"
              "** Hall\n")
    (let ((err (should-error (emacs-anki--org-collect-entries 'file)
                             :type 'user-error)))
      (should (string-search "Card" (error-message-string err))))))

;;; Third review: N7, N9

(ert-deftest emacs-anki-palace-org-test-buffer-sync-names-misplaced-palace-note ()
  "A heading naming the palace note type outside palace style stops the
buffer by name instead of being passed over without a word."
  (emacs-anki-palace-org-test--in
      (concat "* Capital\n:PROPERTIES:\n:ANKI_STYLE: heading-body\n"
              ":ANKI_DECK: G\n:ANKI_NOTE_TYPE: Basic\n:END:\nCanberra\n"
              "* Imported note 555\n:PROPERTIES:\n:ANKI_STYLE: field-headings\n"
              ":ANKI_DECK: Palaces\n:ANKI_NOTE_TYPE: Memory Palace\n:END:\n"
              "** LocusIndex\n2\n")
    (let ((err (should-error (emacs-anki--org-collect-entries 'file)
                             :type 'user-error)))
      (should (string-search "Imported note 555" (error-message-string err))))))

(ert-deftest emacs-anki-palace-org-test-empty-child-style-is-a-locus ()
  "An empty ANKI_STYLE in a child's drawer sets no style, so it stays a locus."
  (emacs-anki-palace-org-test--in
      (concat "* P\n:PROPERTIES:\n:ANKI_STYLE: palace\n:ANKI_DECK: D\n:END:\n"
              "** Door\n:PROPERTIES:\n:ANKI_STYLE:\n:END:\n** Hall\n")
    (should (equal (emacs-anki-palace-org-test--field
                    "LocusIndex" (emacs-anki-palace-org-test--spec-at "Hall"))
                   "2"))))

(provide 'emacs-anki-palace-org-test)
;;; emacs-anki-palace-org-test.el ends here
