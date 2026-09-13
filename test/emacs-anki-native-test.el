;;; emacs-anki-native-test.el --- Native API surface -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium
;; Plan:     docs/plans/2026-09-13-native-backend-plan.md (Phase 2)
;;
;; The native backend answers the same API names as the bridge and must answer
;; them in the same shape, because the 55 call sites in emacs-anki.el read
;; those fields by name and none of them know which backend replied.  These
;; tests pin the field names against what the bridge returns.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
;; `emacs-anki' owns `emacs-anki-collection-path' and is what loads the backend
;; in practice, so load it here too: a `defvar' with no value makes a variable
;; special only inside its own file, and without the real defcustom the `let'
;; below would bind lexically and the backend would never see it.
(require 'emacs-anki)
(require 'emacs-anki-native)
(require 'emacs-anki-native-db-test)

(defmacro emacs-anki-native-test--with-collection (var &rest body)
  "Open a schema-11 fixture as the native collection for BODY, bound to VAR."
  (declare (indent 1))
  `(let ((,var (emacs-anki-native-db-test--make 11)))
     (unwind-protect
         (let ((emacs-anki-native--db nil)
               (emacs-anki-collection-path ,var))
           (unwind-protect (progn ,@body)
             (emacs-anki-native-close)))
       (when (file-exists-p ,var) (delete-file ,var)))))

;;; Dispatch

(ert-deftest emacs-anki-native-test-ping-needs-no-collection ()
  "The health check answers without opening anything."
  (should (emacs-anki-native-dispatch "bridge_ping")))

(ert-deftest emacs-anki-native-test-unsupported-names-the-api ()
  "An API this backend does not serve is refused by name."
  (let ((err (should-error (emacs-anki-native-dispatch "import_file")
                           :type 'emacs-anki-unsupported)))
    (should (member "import_file" (cdr err)))))

(ert-deftest emacs-anki-native-test-unknown-api-is-refused ()
  "A name outside the contract is refused rather than guessed at."
  (should-error (emacs-anki-native-dispatch "no_such_api")
                :type 'emacs-anki-unsupported))

(ert-deftest emacs-anki-native-test-not-yet-implemented-is-refused ()
  "An API expected to arrive later still refuses today, by name.
`declines-rather-than-degrades': an unimplemented API must not answer with
something empty that a caller reads as success."
  (let ((err (should-error (emacs-anki-native-dispatch "study_next")
                           :type 'emacs-anki-unsupported)))
    (should (member "study_next" (cdr err)))))

;;; Reads, in the bridge's shape

(ert-deftest emacs-anki-native-test-config-get-shape ()
  "config_get reports the current deck under the name the bridge uses."
  (emacs-anki-native-test--with-collection _path
    (let ((conf (emacs-anki-native-dispatch "config_get")))
      (should (assq 'currentDeck conf))
      (should (equal (alist-get 'currentDeck conf) "JP::Core")))))

(defun emacs-anki-native-test--add-cards (path did specs)
  "Insert cards into PATH's deck DID.  SPECS is a list of (QUEUE . DUE)."
  (let ((db (sqlite-open path))
        (id 5000))
    (sqlite-execute db "update col set crt = ?" (list (- (truncate (float-time))
                                                         (* 10 86400))))
    (dolist (spec specs)
      (cl-incf id)
      (sqlite-execute
       db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,0,0,-1,0,?,?,0,2500,0,0,0,0,0,0,'')"
       (list id id did (car spec) (cdr spec))))
    (sqlite-close db)))

(ert-deftest emacs-anki-native-test-counts-are-measured ()
  "Counts come from the cards table, not from a constant.
A test asserting only that the values are integers would pass against any
number, which is how a placeholder zero survives review."
  (let ((path (emacs-anki-native-db-test--make 11)))
    (unwind-protect
        (progn
          ;; deck 2 = JP::Core: 3 new, 2 learning due now, 1 review due today,
          ;; plus cards that must not count -- suspended, buried, and a review
          ;; not due until later.
          (emacs-anki-native-test--add-cards
           path 2 (append (make-list 3 '(0 . 0))
                          (list (cons 1 (truncate (float-time)))
                                (cons 1 (truncate (float-time)))
                                (cons 2 0)
                                (cons 2 9999)
                                (cons -1 0)
                                (cons -2 0))))
          (let ((emacs-anki-native--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-native-dispatch "deck_tree_flat"))
                       (core (cl-find "JP::Core" rows
                                      :key (lambda (r) (alist-get (quote fullname) r))
                                      :test #'equal))
                       (other (cl-find "Default" rows
                                       :key (lambda (r) (alist-get (quote fullname) r))
                                       :test #'equal)))
                  (should (= (alist-get (quote newCount) core) 3))
                  (should (= (alist-get (quote lrnCount) core) 2))
                  (should (= (alist-get (quote revCount) core) 1))
                  ;; A deck with no cards really is all zeroes.
                  (should (= (alist-get (quote newCount) other) 0)))
              (emacs-anki-native-close))))
      (delete-file path))))

(ert-deftest emacs-anki-native-test-deck-tree-flat-shape ()
  "deck_tree_flat returns the field names the deck table reads.
`emacs-anki--deck-entry' takes fullname, newCount, lrnCount and revCount, so
those are the contract, not an implementation detail of the bridge."
  (emacs-anki-native-test--with-collection _path
    (let* ((rows (emacs-anki-native-dispatch "deck_tree_flat"))
           (row (car rows)))
      (should (= (length rows) 4))
      (dolist (field '(fullname newCount lrnCount revCount))
        (should (assq field row)))
      (should (equal (mapcar (lambda (r) (alist-get 'fullname r)) rows)
                     '("Default" "JP" "JP::Core" "JP Extra")))
      (should (cl-every #'integerp
                        (mapcar (lambda (f) (alist-get f row))
                                '(newCount lrnCount revCount)))))))

(ert-deftest emacs-anki-native-test-deck-entry-accepts-native-rows ()
  "A native row renders through the existing deck table code unchanged.
This is the read-parity rule stated as the thing that actually matters: the
UI must not be able to tell which backend answered."
  (emacs-anki-native-test--with-collection _path
    (let* ((rows (emacs-anki-native-dispatch "deck_tree_flat"))
           (entry (emacs-anki--deck-entry
                   (cl-find "JP::Core" rows
                            :key (lambda (r) (alist-get 'fullname r))
                            :test #'equal))))
      (should (equal (car entry) "JP::Core"))
      (should (stringp (aref (cadr entry) 0))))))

(ert-deftest emacs-anki-native-test-refuses-foreign-collection ()
  "Pointing the native backend at a schema-18 collection refuses on open."
  (let ((path (emacs-anki-native-db-test--make 18)))
    (unwind-protect
        (let ((emacs-anki-native--db nil)
              (emacs-anki-collection-path path))
          (should-error (emacs-anki-native-dispatch "config_get") :type 'user-error))
      (delete-file path))))

(provide 'emacs-anki-native-test)
;;; emacs-anki-native-test.el ends here
