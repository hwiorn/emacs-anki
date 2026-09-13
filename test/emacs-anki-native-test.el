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
(require 'emacs-anki-native-fixture)

(defmacro emacs-anki-native-test--with-collection (var &rest body)
  "Open a schema-11 fixture as the native collection for BODY, bound to VAR."
  (declare (indent 1))
  `(let ((,var (emacs-anki-native-fixture-make 11)))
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
  (let ((path (emacs-anki-native-fixture-make 11)))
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

(ert-deftest emacs-anki-native-test-parent-rolls-up-children ()
  "A parent deck reports what is due beneath it, as Anki's deck tree does.
Anki sums each deck with its descendants (schedv2 `_revForDeck' takes
`childDids', and `_groupChildrenMain' adds each child into its parent), and
the bridge copies those node counts. A parent showing zero while a child holds
forty is the same defect as showing zero for the child, one level up."
  (let ((path (emacs-anki-native-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-native-test--add-cards path 2 (make-list 40 (quote (0 . 0))))
          (let ((emacs-anki-native--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-native-dispatch "deck_tree_flat"))
                       (get (lambda (name field)
                              (alist-get field
                                         (cl-find name rows
                                                  :key (lambda (r) (alist-get (quote fullname) r))
                                                  :test #'equal)))))
                  (should (= (funcall get "JP::Core" (quote newCount)) 40))
                  (should (= (funcall get "JP" (quote newCount)) 40))
                  ;; An unrelated deck is unaffected by the rollup.
                  (should (= (funcall get "Default" (quote newCount)) 0))
                  (should (= (funcall get "JP Extra" (quote newCount)) 0)))
              (emacs-anki-native-close))))
      (delete-file path))))

(ert-deftest emacs-anki-native-test-learning-follows-anki-cutoff ()
  "Learning counts use Anki's collapse window and include the preview queue.
Anki counts queue 1 as due when `due < now + collapseTime' (twenty minutes by
default) rather than at the exact second, and adds queue 4, the filtered-deck
preview queue."
  (let ((path (emacs-anki-native-fixture-make 11))
        (now (truncate (float-time))))
    (unwind-protect
        (progn
          (emacs-anki-native-test--add-cards
           path 2 (list (cons 1 (+ now 600))    ; due in 10 min: inside the window
                        (cons 1 (+ now 99999))  ; far future: outside
                        (cons 4 0)))            ; preview queue: always counted
          (let ((emacs-anki-native--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-native-dispatch "deck_tree_flat"))
                       (core (cl-find "JP::Core" rows
                                      :key (lambda (r) (alist-get (quote fullname) r))
                                      :test #'equal)))
                  (should (= (alist-get (quote lrnCount) core) 2)))
              (emacs-anki-native-close))))
      (delete-file path))))

(ert-deftest emacs-anki-native-test-review-due-respects-the-day-boundary ()
  "A review due today counts and one due tomorrow does not.
`today' is what decides this, and a fixture using only long-past and
far-future due values never exercises it."
  (let ((path (emacs-anki-native-fixture-make 11)))
    (unwind-protect
        (progn
          (let* ((db (sqlite-open path))
                 (crt (- (truncate (float-time)) (* 10 86400))))
            (sqlite-execute db "update col set crt = ?" (list crt))
            (sqlite-close db))
          ;; crt is ten days ago, so today is day 10.
          (emacs-anki-native-test--add-cards path 2 (list (cons 2 9)    ; yesterday
                                                          (cons 2 10)   ; today
                                                          (cons 2 11))) ; tomorrow
          (let ((emacs-anki-native--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-native-dispatch "deck_tree_flat"))
                       (core (cl-find "JP::Core" rows
                                      :key (lambda (r) (alist-get (quote fullname) r))
                                      :test #'equal)))
                  (should (= (alist-get (quote revCount) core) 2)))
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
  (let ((path (emacs-anki-native-fixture-make 18)))
    (unwind-protect
        (let ((emacs-anki-native--db nil)
              (emacs-anki-collection-path path))
          (should-error (emacs-anki-native-dispatch "config_get") :type 'user-error))
      (delete-file path))))

(ert-deftest emacs-anki-native-test-stats-report-is-served ()
  "stats_report is answered from the review log, not refused.

The bridge returns a page Anki rendered; this backend has no Anki, so its
statistics come from the log. `emacs-anki-stats--retention' was committed for
this and had no caller."
  (let ((path (emacs-anki-native-fixture-make 11)))
    (unwind-protect
        (progn
          (let ((db (sqlite-open path))
                (id 900000))
            ;; Four reviews: one young pass, one young fail, one mature pass,
            ;; one learning entry that must not count as a review.
            (dolist (e '((1 3 5) (1 1 9) (1 2 40) (0 1 30)))
              (cl-incf id)
              (sqlite-execute
               db "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) \
values (?,1,-1,?,0,?,2500,1000,?)"
               (list id (nth 1 e) (nth 2 e) (nth 0 e))))
            (sqlite-close db))
          (let ((emacs-anki-native--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let ((report (emacs-anki-native-dispatch "stats_report")))
                  (should (stringp report))
                  ;; Two young reviews, one passed.
                  (should (string-match-p "50" report))
                  (should (string-match-p "[Yy]oung" report))
                  (should (string-match-p "[Mm]ature" report)))
              (emacs-anki-native-close))))
      (delete-file path))))

(provide 'emacs-anki-native-test)
;;; emacs-anki-native-test.el ends here
