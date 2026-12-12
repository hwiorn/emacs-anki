;;; emacs-anki-palace-test.el --- Ordered loci and their bindings -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium
;;           (MemoryPalace orders-loci, MemoryPalace binds-one-item-per-locus)
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Task 11)
;;
;; A palace is a route, not a set.  Two measurements against Anki 26.08.1 say
;; the collection will not keep that route for us:
;;
;;   * `find_notes' returns notes in creation order, and every field value is
;;     a string -- so loci come back in whatever order they were made, and
;;     "10" sorts before "2" if anything sorts them as text.
;;   * `duplicate_or_empty' only looks at the first field, and it does not
;;     block the add: two notes claiming the same locus were both stored.
;;
;; So both rules have to be kept here.  Order is restored by reading the index
;; as a number, and one-item-per-locus is a refusal this code makes, because
;; nothing underneath it makes that refusal.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))
    (add-to-list 'load-path (expand-file-name "test" root))))
(require 'emacs-anki-palace)
;; The backend and its fixture, for the tests that read a palace out of a real
;; collection.  `emacs-anki' owns `emacs-anki-collection-path', so it is loaded
;; here, before anything binds it.
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-fixture)
(require 'emacs-anki-real-collection)

(defun emacs-anki-palace-test--note (note-id index name &optional concept symbol)
  "Return a note shaped like `browser_card' returns one.
INDEX is a string, which is what Anki stores and hands back."
  `((noteId . ,note-id)
    (fields . ((LocusName . ,name)
               (PalaceName . "Home")
               (Setting . "the ground floor")
               (LocusIndex . ,index)
               (Concept . ,(or concept ""))
               (Symbol . ,(or symbol ""))))))

(defun emacs-anki-palace-test--palace ()
  "Return a three-locus palace, handed over in the order Anki would.
Creation order here is 10, 2, 1 -- the order the measurement produced."
  (emacs-anki-palace-from-notes
   (list (emacs-anki-palace-test--note 3 "10" "kitchen")
         (emacs-anki-palace-test--note 2 "2" "hall" "T-cell lymphoma" "a knife")
         (emacs-anki-palace-test--note 1 "1" "front door"))))

;;; The note type

(ert-deftest emacs-anki-palace-test-note-type-carries-the-order ()
  "The note type has a place for the index, because the index is the palace.
Without it the notes are a tag bundle that happens to share a name."
  (let ((fields (alist-get 'fields (emacs-anki-palace-note-type-spec))))
    (should (member "LocusIndex" fields))
    (should (member "LocusName" fields))
    (should (member "Concept" fields))))

(ert-deftest emacs-anki-palace-test-note-type-promises-no-imagery ()
  "No field promises a picture, because none is rendered.
A field nothing fills reads as a feature that exists and does not."
  (let ((fields (alist-get 'fields (emacs-anki-palace-note-type-spec))))
    (should-not (cl-find-if (lambda (field)
                              (string-match-p "image\\|picture\\|scene"
                                              (downcase field)))
                            fields))))

;;; orders-loci

(ert-deftest emacs-anki-palace-test-loci-appear-in-defined-order ()
  "Opening a palace walks its loci from first to last.
The notes arrive in creation order; the walk does not follow it."
  (let ((palace (emacs-anki-palace-test--palace)))
    (should (equal (mapcar (lambda (locus) (plist-get locus :index))
                           (emacs-anki-palace-loci palace))
                   '(1 2 10)))
    (should (equal (mapcar (lambda (locus) (plist-get locus :name))
                           (emacs-anki-palace-loci palace))
                   '("front door" "hall" "kitchen")))))

(ert-deftest emacs-anki-palace-test-order-is-numeric-not-lexical ()
  "Locus 10 comes after locus 2, not before it.
Anki stores the index as the string \"10\", which sorts first as text."
  (let* ((palace (emacs-anki-palace-from-notes
                  (list (emacs-anki-palace-test--note 1 "10" "kitchen")
                        (emacs-anki-palace-test--note 2 "2" "hall"))))
         (names (mapcar (lambda (locus) (plist-get locus :name))
                        (emacs-anki-palace-loci palace))))
    (should (equal names '("hall" "kitchen")))))

(ert-deftest emacs-anki-palace-test-render-follows-the-walk ()
  "The rendered palace lists its loci in the same order it walks them."
  (let* ((text (emacs-anki-palace-render (emacs-anki-palace-test--palace)))
         (door (string-match "front door" text))
         (hall (string-match "hall" text))
         (kitchen (string-match "kitchen" text)))
    (should (and door hall kitchen))
    (should (< door hall))
    (should (< hall kitchen))
    (should (string-match-p "Home" text))))

(ert-deftest emacs-anki-palace-test-locus-with-no-place-is-named ()
  "A locus with no usable index is refused by name, not dropped or appended.
Either silent repair invents a position the user never chose."
  (let ((err (should-error
              (emacs-anki-palace-from-notes
               (list (emacs-anki-palace-test--note 1 "1" "front door")
                     (emacs-anki-palace-test--note 2 "" "attic")))
              :type 'user-error)))
    (should (string-match-p "attic" (error-message-string err)))))

(ert-deftest emacs-anki-palace-test-two-loci-in-one-place-is-named ()
  "Two loci claiming one position leave the walk undefined, so it is refused.
Anki stores both without complaint -- measured -- so the refusal is here."
  (let ((err (should-error
              (emacs-anki-palace-from-notes
               (list (emacs-anki-palace-test--note 1 "2" "hall")
                     (emacs-anki-palace-test--note 2 "2" "landing")))
              :type 'user-error)))
    (should (string-match-p "hall" (error-message-string err)))
    (should (string-match-p "landing" (error-message-string err)))))

(ert-deftest emacs-anki-palace-test-two-palaces-are-not-one ()
  "Notes from different palaces are not assembled into a single walk."
  (let* ((other (emacs-anki-palace-test--note 2 "2" "pier"))
         (other (cons (cons 'fields
                            (cons '(PalaceName . "Seafront")
                                  (assq-delete-all
                                   'PalaceName
                                   (copy-alist (alist-get 'fields other)))))
                      (assq-delete-all 'fields (copy-alist other))))
         (err (should-error
               (emacs-anki-palace-from-notes
                (list (emacs-anki-palace-test--note 1 "1" "front door") other))
               :type 'user-error)))
    (should (string-match-p "Seafront" (error-message-string err)))))

(ert-deftest emacs-anki-palace-test-no-notes-is-not-an-empty-palace ()
  "Nothing to open is said in words rather than drawn as a blank walk."
  (should-error (emacs-anki-palace-from-notes nil) :type 'user-error))

;;; binds-one-item-per-locus

(ert-deftest emacs-anki-palace-test-binding-an-empty-locus-holds-it ()
  "An item placed at a free locus is held there, with its mnemonic."
  (let* ((palace (emacs-anki-palace-test--palace))
         (bound (emacs-anki-palace-bind palace 1 "aortic arch" "a door arch")))
    (should (equal (emacs-anki-palace-locus-item bound 1) "aortic arch"))
    (should (equal (plist-get (emacs-anki-palace-locus bound 1) :symbol)
                   "a door arch"))
    ;; And the walk is unchanged by the binding.
    (should (equal (mapcar (lambda (locus) (plist-get locus :index))
                           (emacs-anki-palace-loci bound))
                   '(1 2 10)))))

(ert-deftest emacs-anki-palace-test-occupied-locus-tells-the-user ()
  "Binding onto an occupied locus names the locus and what already sits there.
Replacing in silence loses a binding the user built and cannot get back."
  (let* ((palace (emacs-anki-palace-test--palace))
         (err (should-error (emacs-anki-palace-bind palace 2 "aortic arch")
                            :type 'user-error)))
    (should (string-match-p "hall" (error-message-string err)))
    (should (string-match-p "T-cell lymphoma" (error-message-string err))))
  ;; And nothing was written on the way to the refusal.
  (let ((palace (emacs-anki-palace-test--palace)))
    (ignore-errors (emacs-anki-palace-bind palace 2 "aortic arch"))
    (should (equal (emacs-anki-palace-locus-item palace 2) "T-cell lymphoma"))))

(ert-deftest emacs-anki-palace-test-replacing-is-possible-once-asked ()
  "The refusal is against silence, not against replacing: asked for, it runs."
  (let* ((palace (emacs-anki-palace-test--palace))
         (bound (emacs-anki-palace-bind palace 2 "aortic arch" nil t)))
    (should (equal (emacs-anki-palace-locus-item bound 2) "aortic arch"))
    ;; The palace handed in is left as it was.
    (should (equal (emacs-anki-palace-locus-item palace 2) "T-cell lymphoma"))))

(ert-deftest emacs-anki-palace-test-unknown-locus-is-named ()
  "Binding at a position the palace does not have is refused by number."
  (let ((err (should-error
              (emacs-anki-palace-bind (emacs-anki-palace-test--palace) 7 "x")
              :type 'user-error)))
    (should (string-match-p "7" (error-message-string err)))))

(ert-deftest emacs-anki-palace-test-binding-nothing-is-refused ()
  "An empty item is refused rather than stored as an occupied-looking locus."
  (should-error (emacs-anki-palace-bind (emacs-anki-palace-test--palace) 1 "  ")
                :type 'user-error))

;;; Reading a palace on the pure Emacs backend

(defun emacs-anki-palace-test--pure-collection (body)
  "Call BODY on the pure backend holding two palaces: Home (3 loci) and Office.
The loci of Home are made out of order, and nothing is stubbed."
  (let* ((path (emacs-anki-elisp-fixture-make 11))
         (emacs-anki-backend 'emacs-anki)
         (emacs-anki-collection-path path)
         (emacs-anki-elisp--db nil))
    (unwind-protect
        (progn
          ;; The spec's arrays as vectors, the shape the bridge's JSON gives
          ;; them.  The pure backend reads `templates' only from a vector, so
          ;; the list `emacs-anki-palace-note-type-spec' builds is not read
          ;; there -- a separate matter from reading a palace out.
          (let ((spec (emacs-anki-palace-note-type-spec)))
            (emacs-anki--rpc
             "note_type_ensure"
             `((spec . ,(mapcar (lambda (entry)
                                  (if (memq (car entry) '(fields templates))
                                      (cons (car entry) (vconcat (cdr entry)))
                                    entry))
                                spec)))))
          (dolist (locus '(("Home" "10" "attic") ("Home" "2" "kitchen")
                           ("Home" "1" "door") ("Office" "1" "lobby")))
            (emacs-anki--rpc
             "note_create"
             `((deck . "Default") (noteType . ,emacs-anki-palace-note-type)
               (fields . (("PalaceName" . ,(nth 0 locus))
                          ("LocusIndex" . ,(nth 1 locus))
                          ("LocusName" . ,(nth 2 locus)))))))
          (funcall body))
      (emacs-anki-elisp-close)
      (when (file-exists-p path) (delete-file path)))))

(ert-deftest emacs-anki-palace-test-opens-a-palace-on-the-pure-backend ()
  "`palace-open' queries `\"note:...\" \"PalaceName:...\"', which the pure
backend used to refuse.  Its loci come back as the palace's own, in the order of
their index read as a number, and another palace's loci are not among them."
  (emacs-anki-palace-test--pure-collection
   (lambda ()
     (let ((palace (emacs-anki-palace-from-notes (emacs-anki-palace--notes "Home"))))
       (should (equal (plist-get palace :name) "Home"))
       (should (equal (mapcar (lambda (locus) (plist-get locus :name))
                              (emacs-anki-palace-loci palace))
                      '("door" "kitchen" "attic")))))))

(ert-deftest emacs-anki-palace-test-an-unknown-palace-matches-nothing ()
  "A palace name no note holds, and a note type no collection has, find no
loci, which `palace-open' reports as a missing palace -- not as an error from
a search the backend could not run."
  (emacs-anki-palace-test--pure-collection
   (lambda ()
     (let ((err (should-error (emacs-anki-palace--notes "Nowhere") :type 'user-error)))
       (should (string-search "No palace called" (error-message-string err))))
     (let ((emacs-anki-palace-note-type "No Such Type"))
       (should-error (emacs-anki-palace--notes "Home") :type 'user-error)))))

(defun emacs-anki-palace-test--locus-names (palace-name)
  "Return the LocusName of every locus `palace--notes' finds for PALACE-NAME."
  (mapcar (lambda (note) (emacs-anki-palace--field "LocusName" note))
          (emacs-anki-palace--notes palace-name)))

(ert-deftest emacs-anki-palace-test-a-name-is-searched-literally ()
  "A palace name holding `_', `*' or a backslash finds that palace and no other.

`_' and `*' are wildcards in an Anki search, so the name `My_Home' also
matched the palace `My Home' and the walk stopped with \"These notes are 2
palaces\".  Each pair below differs only in what the wildcard would match."
  (emacs-anki-real-collection-with path
    (let ((spec (emacs-anki-palace-note-type-spec)))
      (emacs-anki--rpc
       "note_type_ensure"
       `((spec . ,(mapcar (lambda (entry)
                            (if (memq (car entry) '(fields templates))
                                (cons (car entry) (vconcat (cdr entry)))
                              entry))
                          spec)))))
    (dolist (locus '(("My_Home" "under-score") ("My Home" "space")
                     ("Star*" "asterisk") ("Starship" "ship")
                     ("Back\\slash" "backslash") ("Back\\\\slash" "double")))
      (emacs-anki--rpc
       "note_create"
       `((deck . "Default") (noteType . ,emacs-anki-palace-note-type)
         (fields . (("PalaceName" . ,(nth 0 locus))
                    ("LocusIndex" . "1")
                    ("LocusName" . ,(nth 1 locus)))))))
    (should (equal (emacs-anki-palace-test--locus-names "My_Home") '("under-score")))
    (should (equal (emacs-anki-palace-test--locus-names "My Home") '("space")))
    (should (equal (emacs-anki-palace-test--locus-names "Star*") '("asterisk")))
    (should (equal (emacs-anki-palace-test--locus-names "Starship") '("ship")))
    (should (equal (emacs-anki-palace-test--locus-names "Back\\slash") '("backslash")))
    (should (equal (emacs-anki-palace-test--locus-names "Back\\\\slash") '("double")))))

(ert-deftest emacs-anki-palace-test-navigation-and-open-locus ()
  "Palace buffer supports next/prev locus navigation, RET open, and header guide."
  (let ((palace '(:name "Home" :setting "Oak hallway"
                  :loci ((:index 1 :name "Door" :concept "A" :symbol "Red" :note-id 101)
                         (:index 2 :name "Kitchen" :concept "B" :symbol "" :note-id 102))))
        (browsed nil))
    (with-temp-buffer
      (emacs-anki-palace-mode)
      (setq emacs-anki-palace--palace palace)
      (emacs-anki-palace--draw)
      (should (stringp header-line-format))
      (goto-char (point-min))
      (emacs-anki-palace-next-locus)
      (should (= (get-text-property (point) 'emacs-anki-palace-locus) 1))
      (emacs-anki-palace-next-locus)
      (should (= (get-text-property (point) 'emacs-anki-palace-locus) 2))
      (cl-letf (((symbol-function 'emacs-anki-browser)
                 (lambda (q) (setq browsed q))))
        (emacs-anki-palace-open-locus-at-point)
        (should (equal browsed "nid:102")))
      (emacs-anki-palace-prev-locus)
      (should (= (get-text-property (point) 'emacs-anki-palace-locus) 1)))))

(ert-deftest emacs-anki-palace-test-walk-mode-unbind-and-cjk-padding ()
  "Walk mode hides concepts until SPC reveal, unbind clears locus, CJK aligns."
  ;; CJK string-width padding: "현관" has display width 4, padded to 24 -> 20 spaces
  (should (= (string-width (emacs-anki-palace--pad-right "현관" 24)) 24))
  (let ((palace '(:name "Home" :setting "Oak hallway"
                  :loci ((:index 1 :name "현관" :concept "Red-Black Tree" :symbol "Red door" :note-id 101)
                         (:index 2 :name "Kitchen" :concept "Dijkstra" :symbol "Path" :note-id 102))))
        (updated nil))
    (with-temp-buffer
      (emacs-anki-palace-mode)
      (setq emacs-anki-palace--palace palace)
      (emacs-anki-palace--draw)
      ;; Toggle walk/recall mode -> concepts masked
      (emacs-anki-palace-toggle-walk-mode)
      (should emacs-anki-palace--walk-mode)
      (should-not (string-search "Red-Black Tree" (buffer-string)))
      (should (string-search "press SPC to reveal" (buffer-string)))
      ;; Move to locus 1 and reveal with SPC
      (goto-char (point-min))
      (emacs-anki-palace-next-locus)
      (emacs-anki-palace-reveal-at-point)
      (should (string-search "Red-Black Tree" (buffer-string)))
      (should-not (string-search "Dijkstra" (buffer-string)))
      ;; Unbind locus 1
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (when (equal api "note_update") (setq updated args))
                   t)))
        (emacs-anki-palace-unbind-at-point)
        (should (= (alist-get 'noteId updated) 101))
        (should (string-search "(nothing bound)" (buffer-string)))))))

(provide 'emacs-anki-palace-test)
;;; emacs-anki-palace-test.el ends here
