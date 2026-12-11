;;; emacs-anki-elisp-test.el --- Native API surface -*- lexical-binding: t; -*-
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
(defconst emacs-anki-elisp-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name)))))
  "Repository root, captured at load time.
`load-file-name' is nil while a test runs, so a test needing the root has to
take it here.")
(when (file-directory-p (expand-file-name "lisp" emacs-anki-elisp-test--root))
  (add-to-list 'load-path (expand-file-name "lisp" emacs-anki-elisp-test--root)))
;; `emacs-anki' owns `emacs-anki-collection-path' and is what loads the backend
;; in practice, so load it here too: a `defvar' with no value makes a variable
;; special only inside its own file, and without the real defcustom the `let'
;; below would bind lexically and the backend would never see it.
(require 'emacs-anki)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-sync)
(require 'emacs-anki-loopback-guard)
(require 'emacs-anki-elisp-fixture)
(require 'emacs-anki-elisp-zip)
(require 'emacs-anki-connect)

(defmacro emacs-anki-elisp-test--with-collection (var &rest body)
  "Open a schema-11 fixture as the native collection for BODY, bound to VAR."
  (declare (indent 1))
  `(let ((,var (emacs-anki-elisp-fixture-make 11)))
     (unwind-protect
         (let ((emacs-anki-elisp--db nil)
               (emacs-anki-collection-path ,var))
           (unwind-protect (progn ,@body)
             (emacs-anki-elisp-close)))
       (when (file-exists-p ,var) (delete-file ,var)))))

;;; Dispatch

(ert-deftest emacs-anki-elisp-test-ping-needs-no-collection ()
  "The health check answers without opening anything."
  (should (emacs-anki-elisp-dispatch "bridge_ping")))

(ert-deftest emacs-anki-elisp-test-unsupported-names-the-api ()
  "An API this backend does not serve is refused by name."
  (let ((err (should-error (emacs-anki-elisp-dispatch "import_file")
                           :type 'emacs-anki-unsupported)))
    (should (member "import_file" (cdr err)))))

(ert-deftest emacs-anki-elisp-test-unknown-api-is-refused ()
  "A name outside the contract is refused rather than guessed at."
  (should-error (emacs-anki-elisp-dispatch "no_such_api")
                :type 'emacs-anki-unsupported))

(ert-deftest emacs-anki-elisp-test-not-yet-implemented-is-refused ()
  "An API expected to arrive later still refuses today, by name.
`declines-rather-than-degrades': an unimplemented API must not answer with
something empty that a caller reads as success."
  (let ((err (should-error (emacs-anki-elisp-dispatch "plugins_list")
                           :type 'emacs-anki-unsupported)))
    (should (member "plugins_list" (cdr err)))))

;;; Reads, in the bridge's shape

(ert-deftest emacs-anki-elisp-test-config-get-shape ()
  "config_get reports the current deck under the name the bridge uses."
  (emacs-anki-elisp-test--with-collection _path
    (let ((conf (emacs-anki-elisp-dispatch "config_get")))
      (should (assq 'currentDeck conf))
      (should (equal (alist-get 'currentDeck conf) "JP::Core")))))

(defun emacs-anki-elisp-test--add-cards (path did specs)
  "Insert cards into PATH's deck DID.  SPECS is a list of (QUEUE . DUE)."
  (let* ((db (sqlite-open path))
         ;; Continue from what is already there: a test filling two decks
         ;; calls this twice, and restarting the ids would collide.
         (id (max 5000 (or (caar (sqlite-select db "select max(id) from cards")) 0))))
    (sqlite-execute db "update col set crt = ?" (list (- (truncate (float-time))
                                                         (* 10 86400))))
    (dolist (spec specs)
      (cl-incf id)
      (sqlite-execute
       db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,0,0,-1,0,?,?,0,2500,0,0,0,0,0,0,'')"
       (list id id did (car spec) (cdr spec))))
    (sqlite-close db)))

(ert-deftest emacs-anki-elisp-test-counts-are-measured ()
  "Counts come from the cards table, not from a constant.
A test asserting only that the values are integers would pass against any
number, which is how a placeholder zero survives review."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          ;; deck 2 = JP::Core: 3 new, 2 learning due now, 1 review due today,
          ;; plus cards that must not count -- suspended, buried, and a review
          ;; not due until later.
          (emacs-anki-elisp-test--add-cards
           path 2 (append (make-list 3 '(0 . 0))
                          (list (cons 1 (truncate (float-time)))
                                (cons 1 (truncate (float-time)))
                                (cons 2 0)
                                (cons 2 9999)
                                (cons -1 0)
                                (cons -2 0))))
          (let ((emacs-anki-elisp--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-elisp-dispatch "deck_tree_flat"))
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
              (emacs-anki-elisp-close))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-parent-rolls-up-children ()
  "A parent deck reports what is due beneath it, as Anki's deck tree does.
Anki sums each deck with its descendants (schedv2 `_revForDeck' takes
`childDids', and `_groupChildrenMain' adds each child into its parent), and
the bridge copies those node counts. A parent showing zero while a child holds
forty is the same defect as showing zero for the child, one level up."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-cards path 2 (make-list 40 (quote (0 . 0))))
          (emacs-anki-elisp-test--add-cards path 7 (make-list 5 (quote (0 . 0))))
          (let ((emacs-anki-elisp--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-elisp-dispatch "deck_tree_flat"))
                       (get (lambda (name field)
                              (alist-get field
                                         (cl-find name rows
                                                  :key (lambda (r) (alist-get (quote fullname) r))
                                                  :test #'equal)))))
                  (should (= (funcall get "JP::Core" (quote newCount)) 40))
                  (should (= (funcall get "JP" (quote newCount)) 45))
                  ;; `jp::lower' is a child of `JP' -- Anki treats deck names
                  ;; case-insensitively, so a case-sensitive rollup would drop
                  ;; this subtree out of its parent without reporting it.
                  (should (= (funcall get "jp::lower" (quote newCount)) 5))
                  ;; An unrelated deck is unaffected by the rollup.
                  (should (= (funcall get "Default" (quote newCount)) 0))
                  (should (= (funcall get "JP Extra" (quote newCount)) 0)))
              (emacs-anki-elisp-close))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-learning-follows-anki-cutoff ()
  "Learning counts use Anki's collapse window, for the preview queue too.

Anki counts queue 1 as due when `due < now + collapseTime' (twenty minutes by
default) rather than at the exact second.  Queue 4, the filtered-deck preview
queue, uses the same window and not an unconditional count -- measured
2026-09-13 by read parity against the bundled Anki 26.8.1 on copies of one
schema-11 collection: a preview card due 10 minutes out is counted, one due
30 minutes out is not."
  (let ((path (emacs-anki-elisp-fixture-make 11))
        (now (truncate (float-time))))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-cards
           path 2 (list (cons 1 (+ now 600))     ; due in 10 min: inside the window
                        (cons 1 (+ now 99999))   ; far future: outside
                        (cons 4 0)               ; preview, already due
                        (cons 4 (+ now 99999)))) ; preview, far future: outside
          (let ((emacs-anki-elisp--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-elisp-dispatch "deck_tree_flat"))
                       (core (cl-find "JP::Core" rows
                                      :key (lambda (r) (alist-get (quote fullname) r))
                                      :test #'equal)))
                  (should (= (alist-get (quote lrnCount) core) 2)))
              (emacs-anki-elisp-close))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-review-due-respects-the-day-boundary ()
  "A review due today counts and one due tomorrow does not.
`today' is what decides this, and a fixture using only long-past and
far-future due values never exercises it."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (let* ((db (sqlite-open path))
                 (crt (- (truncate (float-time)) (* 10 86400))))
            (sqlite-execute db "update col set crt = ?" (list crt))
            (sqlite-close db))
          ;; crt is ten days ago, so today is day 10.
          (emacs-anki-elisp-test--add-cards path 2 (list (cons 2 9)    ; yesterday
                                                          (cons 2 10)   ; today
                                                          (cons 2 11))) ; tomorrow
          (let ((emacs-anki-elisp--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let* ((rows (emacs-anki-elisp-dispatch "deck_tree_flat"))
                       (core (cl-find "JP::Core" rows
                                      :key (lambda (r) (alist-get (quote fullname) r))
                                      :test #'equal)))
                  (should (= (alist-get (quote revCount) core) 2)))
              (emacs-anki-elisp-close))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-deck-tree-flat-shape ()
  "deck_tree_flat returns the field names the deck table reads.
`emacs-anki--deck-entry' takes fullname, newCount, lrnCount and revCount, so
those are the contract, not an implementation detail of the bridge."
  (emacs-anki-elisp-test--with-collection _path
    (let* ((rows (emacs-anki-elisp-dispatch "deck_tree_flat"))
           (row (car rows)))
      (should (= (length rows) 7))
      (dolist (field '(fullname newCount lrnCount revCount))
        (should (assq field row)))
      ;; Case-insensitive, hierarchy-preserving: `apple' leads, `jp::lower'
      ;; nests under `JP' despite the differing case, and `JP Extra' follows
      ;; the whole JP subtree rather than splitting it.
      (should (equal (mapcar (lambda (r) (alist-get 'fullname r)) rows)
                     '("apple" "Banana" "Default" "JP" "JP::Core"
                       "jp::lower" "JP Extra")))
      (should (cl-every #'integerp
                        (mapcar (lambda (f) (alist-get f row))
                                '(newCount lrnCount revCount)))))))

(ert-deftest emacs-anki-elisp-test-deck-entry-accepts-native-rows ()
  "A native row renders through the existing deck table code unchanged.
This is the read-parity rule stated as the thing that actually matters: the
UI must not be able to tell which backend answered."
  (emacs-anki-elisp-test--with-collection _path
    (let* ((rows (emacs-anki-elisp-dispatch "deck_tree_flat"))
           (entry (emacs-anki--deck-entry
                   (cl-find "JP::Core" rows
                            :key (lambda (r) (alist-get 'fullname r))
                            :test #'equal))))
      (should (equal (car entry) "JP::Core"))
      (should (stringp (aref (cadr entry) 0))))))

(ert-deftest emacs-anki-elisp-test-refuses-foreign-collection ()
  "Pointing the native backend at a schema-18 collection refuses on open."
  (let ((path (emacs-anki-elisp-fixture-make 18)))
    (unwind-protect
        (let ((emacs-anki-elisp--db nil)
              (emacs-anki-collection-path path))
          (should-error (emacs-anki-elisp-dispatch "config_get") :type 'user-error))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-stats-report-is-served ()
  "stats_report is answered from the review log, not refused.

The bridge returns a page Anki rendered; this backend has no Anki, so its
statistics come from the log. `emacs-anki-stats-retention' was committed for
this and had no caller."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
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
          (let ((emacs-anki-elisp--db nil)
                (emacs-anki-collection-path path))
            (unwind-protect
                (let ((report (emacs-anki-elisp-dispatch "stats_report")))
                  (should (stringp report))
                  ;; Two young reviews, one passed.
                  (should (string-match-p "50" report))
                  (should (string-match-p "[Yy]oung" report))
                  (should (string-match-p "[Mm]ature" report)))
              (emacs-anki-elisp-close))))
      (delete-file path))))

(defun emacs-anki-elisp-test--add-notes (path did specs)
  "Insert a note and its card into PATH\='s deck DID for each of SPECS.
Each spec is (FRONT TAGS QUEUE), where TAGS is a list of tag names.  Schema 11
joins fields with U+001F and stores tags space-padded on both sides, which is
what `tag:\=' has to match against."
  (let* ((db (sqlite-open path))
         ;; Continue from whatever is already there: a test that fills two
         ;; decks calls this twice, and restarting the ids would collide.
         (id (max 9000 (or (caar (sqlite-select db "select max(id) from notes")) 0))))
    (dolist (spec specs)
      (cl-incf id)
      (let ((front (nth 0 spec))
            (tags (nth 1 spec))
            (queue (nth 2 spec)))
        (sqlite-execute
         db "insert into notes (id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data) \
values (?,?,7,0,-1,?,?,?,0,0,'')"
         (list id (format "g%d" id)
               (if tags (concat " " (string-join tags " ") " ") "")
               (concat front "\x1f" "back")
               front))
        (sqlite-execute
         db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,?,0,0,-1,0,?,0,0,2500,0,0,0,0,0,0,'')"
         (list id id did queue))))
    (sqlite-close db)))

(defmacro emacs-anki-elisp-test--searching (path &rest body)
  "Run BODY with the native backend serving the collection at PATH."
  (declare (indent 1))
  `(let ((emacs-anki-elisp--db nil)
         (emacs-anki-collection-path ,path))
     (unwind-protect (progn ,@body)
       (emacs-anki-elisp-close))))

(ert-deftest emacs-anki-elisp-test-note-tags-add-and-remove-roundtrip ()
  "`note_tags_add' and `note_tags_remove' mutate a note's tag list in
place, leaving every other tag alone.  Adding a tag the note already
carries is a no-op (no duplicate); removing a tag the note does not
have is a no-op (idempotent).

The contract is what `emacs-anki-lwt-status-update' depends on: the
LWT reader converges the `Status' field and the `LWT::status::N'
tag by adding the new tag and removing every other `LWT::status::*'
tag, one call at a time, against an existing note."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("seed" ("seed-tag") 0)))
          (emacs-anki-elisp-test--searching path
            ;; Add a tag the note does not yet carry.
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add"
                            '((noteIds . (9001)) (tags . ("fresh-tag"))))
                           '((count . 1) (noteIds . (9001)) (tags . ("fresh-tag")))))
            (let* ((after-add (emacs-anki-elisp-dispatch
                               "notes_info" '((notes . (9001)))))
                   (tags-after-add (alist-get 'tags (car after-add))))
              (should (member "seed-tag" tags-after-add))
              (should (member "fresh-tag" tags-after-add)))
            ;; Adding a tag it already has is a no-op (no duplicate).
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add"
                            '((noteIds . (9001)) (tags . ("seed-tag"))))
                           '((count . 0) (noteIds . (9001)) (tags . ("seed-tag")))))
            (let* ((after-dup (emacs-anki-elisp-dispatch
                               "notes_info" '((notes . (9001)))))
                   (tags-after-dup (alist-get 'tags (car after-dup))))
              (should (= (length tags-after-dup) 2)))
            ;; Remove one tag, keep the other.
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove"
                            '((noteIds . (9001)) (tags . ("fresh-tag"))))
                           '((count . 1) (noteIds . (9001)) (tags . ("fresh-tag")))))
            (let* ((after-remove (emacs-anki-elisp-dispatch
                                  "notes_info" '((notes . (9001)))))
                   (tags-after-remove (alist-get 'tags (car after-remove))))
              (should (equal tags-after-remove '("seed-tag"))))
            ;; Removing a tag the note never had is a no-op (idempotent).
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove"
                            '((noteIds . (9001)) (tags . ("never-set"))))
                           '((count . 0) (noteIds . (9001)) (tags . ("never-set")))))
            (let* ((after-idemp (emacs-anki-elisp-dispatch
                                 "notes_info" '((notes . (9001)))))
                   (tags-after-idemp (alist-get 'tags (car after-idemp))))
              (should (equal tags-after-idemp '("seed-tag"))))))
      (delete-file path))))

(defun emacs-anki-elisp-test--add-card (path card-id note-id)
  "Insert a second card CARD-ID for NOTE-ID into PATH.
`--add-notes' gives every card the id of its note, which cannot tell a card id
from a note id; a card with its own id can."
  (let ((db (sqlite-open path)))
    (sqlite-execute
     db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) values (?,?,1,1,0,-1,0,0,0,0,2500,0,0,0,0,0,0,'')"
     (list card-id note-id))
    (sqlite-close db)))

(defun emacs-anki-elisp-test--note-row (path note-id)
  "Return (TAGS MOD USN) of NOTE-ID in PATH, read straight from the table."
  (let* ((db (sqlite-open path))
         (row (car (sqlite-select db "select tags, mod, usn from notes where id = ?"
                                  (list note-id)))))
    (sqlite-close db)
    row))

(ert-deftest emacs-anki-elisp-test-note-tags-accept-card-ids ()
  "The study screen, card view and browser send `cardIds', never `noteIds'.
Each card maps to its note, two cards of one note count once, and the reply
names the notes, as the bridge's `{count, noteIds, tags}' does."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("one" nil 0) ("two" nil 0)))
          (emacs-anki-elisp-test--add-card path 7777 9001)
          (emacs-anki-elisp-test--searching path
            ;; 9001 and 7777 are cards; 7777 and the first card both belong to
            ;; note 9001, and 9002 is the id of both a card and a note.
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add"
                            '((cardIds . (7777 9001 9002)) (tags . ("viacard"))))
                           '((count . 2) (noteIds . (9001 9002)) (tags . ("viacard")))))
            (dolist (id '(9001 9002))
              (should (equal (alist-get 'tags
                                        (car (emacs-anki-elisp-dispatch
                                              "notes_info" `((notes . (,id))))))
                             '("viacard"))))
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove"
                            '((cardIds . (7777)) (tags . ("viacard"))))
                           '((count . 1) (noteIds . (9001)) (tags . ("viacard")))))
            (should (equal (alist-get 'tags
                                      (car (emacs-anki-elisp-dispatch
                                            "notes_info" '((notes . (9001))))))
                           nil))
            ;; `noteIds' wins over `cardIds', the way the bridge reads them.
            (should (equal (alist-get 'noteIds
                                      (emacs-anki-elisp-dispatch
                                       "note_tags_add"
                                       '((noteIds . (9002)) (cardIds . (7777))
                                         (tags . ("x")))))
                           '(9002)))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-note-tags-read-card-ids-as-the-bridge-does ()
  "The card ids of a tag request are read as every other card API reads them.
A vector, a string of digits and a single `cardId' name cards as the bridge's
`_card_ids' lets them, and a list longer than SQLite's cap on bound variables
is a list like any other: a thousand ids were answered with a refusal."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("one" nil 0) ("two" nil 0)))
          (emacs-anki-elisp-test--add-card path 7777 9001)
          (emacs-anki-elisp-test--searching path
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add" '((cardIds . [7777 9002]) (tags . ("vec"))))
                           '((count . 2) (noteIds . (9001 9002)) (tags . ("vec")))))
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add" '((cardIds . ("7777" " 9002 ")) (tags . ("str"))))
                           '((count . 2) (noteIds . (9001 9002)) (tags . ("str")))))
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove" '((cardId . 7777) (tags . ("vec"))))
                           '((count . 1) (noteIds . (9001)) (tags . ("vec")))))
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove" '((cardId . "9002") (tags . ("str"))))
                           '((count . 1) (noteIds . (9002)) (tags . ("str")))))
            (dolist (ids '(["one"] (0) (-4) (1.5)))
              (should-error (emacs-anki-elisp-dispatch
                             "note_tags_add" `((cardIds . ,ids) (tags . ("t"))))
                            :type 'user-error))
            ;; 40000 cards of one note: more ids than SQLite binds at once.
            (sqlite-execute
             (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
             "with recursive n(i) as (select 100000 union all select i + 1 from n \
where i < 140000) insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,\
reps,lapses,left,odue,odid,flags,data) select i,9001,2,0,0,-1,0,0,0,0,2500,0,0,0,0,0,0,'' \
from n")
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add"
                            `((cardIds . ,(number-sequence 100000 140000)) (tags . ("big"))))
                           '((count . 1) (noteIds . (9001)) (tags . ("big")))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-note-tags-refuse-unknown-or-missing-ids ()
  "A card id no card has is refused, not skipped, and nothing is written."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("one" nil 0)))
          (emacs-anki-elisp-test--searching path
            (should-error (emacs-anki-elisp-dispatch
                           "note_tags_add"
                           '((cardIds . (9001 424242)) (tags . ("t"))))
                          :type 'user-error)
            (should-error (emacs-anki-elisp-dispatch
                           "note_tags_remove"
                           '((cardIds . (424242)) (tags . ("t"))))
                          :type 'user-error)
            (should-error (emacs-anki-elisp-dispatch
                           "note_tags_add" '((tags . ("t"))))
                          :type 'user-error)
            (should (equal (nth 0 (emacs-anki-elisp-test--note-row path 9001)) ""))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-note-tags-case-insensitive-add-writes-nothing ()
  "Anki compares tags ignoring case.  Adding `EMTAG' to a note holding
`emtag' changes nothing, so it must not bump `mod' or `usn' either: that
would queue a note for upload that differs from the server's copy in nothing."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("one" ("emtag") 0)))
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update notes set mod = 55, usn = 3 where id = 9001")
            (sqlite-close db))
          (emacs-anki-elisp-test--searching path
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_add"
                            '((noteIds . (9001)) (tags . ("EMTAG"))))
                           '((count . 0) (noteIds . (9001)) (tags . ("EMTAG")))))
            (should (equal (emacs-anki-elisp-test--note-row path 9001)
                           '(" emtag " 55 3)))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-note-tags-case-insensitive-remove ()
  "Removing `EMTAG' removes `emtag', and a removal that matches nothing
writes nothing."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("one" ("emtag" "keep") 0)))
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update notes set mod = 55, usn = 3 where id = 9001")
            (sqlite-close db))
          (emacs-anki-elisp-test--searching path
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove"
                            '((noteIds . (9001)) (tags . ("absent"))))
                           '((count . 0) (noteIds . (9001)) (tags . ("absent")))))
            (should (equal (emacs-anki-elisp-test--note-row path 9001)
                           '(" emtag keep " 55 3)))
            (should (equal (emacs-anki-elisp-dispatch
                            "note_tags_remove"
                            '((noteIds . (9001)) (tags . ("EMTAG"))))
                           '((count . 1) (noteIds . (9001)) (tags . ("EMTAG")))))
            (should (equal (alist-get 'tags
                                      (car (emacs-anki-elisp-dispatch
                                            "notes_info" '((notes . (9001))))))
                           '("keep")))
            (should (= -1 (nth 2 (emacs-anki-elisp-test--note-row path 9001))))))
      (delete-file path))))

(defconst emacs-anki-elisp-test--apple-spec
  '((name . "apple Cards")
    (fields . ["Word" "Meaning" "Extra"])
    (templates . [((name . "Card 1") (qfmt . "{{Word}}")
                   (afmt . "{{FrontSide}}<hr id=answer>{{Meaning}}"))]))
  "A note type whose lower-case name sorts before the fixture's `Basic'.")

(ert-deftest emacs-anki-elisp-test-note-types-list-names-every-type-in-anki-order ()
  "`note_types_list' answers every note type name, ordered ignoring case.
`apple Cards' sorts before `Basic' only under a case-folding order, which is
what Anki's notetype table uses."
  (emacs-anki-elisp-test--with-collection path
    (emacs-anki-elisp-dispatch "note_type_ensure"
                               `((spec . ,emacs-anki-elisp-test--apple-spec)))
    (should (equal (emacs-anki-elisp-dispatch "note_types_list")
                   '("apple Cards" "Basic")))))

(ert-deftest emacs-anki-elisp-test-note-type-fields-lists-fields-in-order ()
  "`note_type_fields' answers one note type's field names in their stored
order, finds the note type ignoring case and surrounding whitespace, and
accepts `name' as the bridge does."
  (emacs-anki-elisp-test--with-collection path
    (emacs-anki-elisp-dispatch "note_type_ensure"
                               `((spec . ,emacs-anki-elisp-test--apple-spec)))
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_fields" '((modelName . "Basic")))
                   '("Front" "Back")))
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_fields" '((modelName . "  APPLE cards ")))
                   '("Word" "Meaning" "Extra")))
    (should (equal (emacs-anki-elisp-dispatch
                    "note_type_fields" '((name . "Basic")))
                   '("Front" "Back")))))

(ert-deftest emacs-anki-elisp-test-note-type-fields-refuses-missing-and-unknown ()
  "An empty name is not `the current note type' here, and an unknown one is
refused by name: AnkiConnect's `modelFieldNames' answers for a named type."
  (emacs-anki-elisp-test--with-collection path
    (should-error (emacs-anki-elisp-dispatch "note_type_fields" nil)
                  :type 'user-error)
    (should-error (emacs-anki-elisp-dispatch
                   "note_type_fields" '((modelName . "  ")))
                  :type 'user-error)
    (let ((err (should-error (emacs-anki-elisp-dispatch
                              "note_type_fields" '((modelName . "Nope")))
                             :type 'user-error)))
      (should (string-search "Nope" (cadr err))))))

(defconst emacs-anki-elisp-test--cloze-spec
  '((name . "Cloze") (type . "cloze")
    (fields . ["Text" "Back Extra"])
    (templates . [((name . "Cloze") (qfmt . "{{cloze:Text}}")
                   (afmt . "{{cloze:Text}}<br>{{Back Extra}}"))]))
  "A cloze note type whose only cloze field is `Text'.")

(defun emacs-anki-elisp-test--can-add (model deck fields &optional options)
  "Return (CAN-ADD . ERROR) `notes_can_add' answers for one note."
  (let ((row (car (emacs-anki-elisp-dispatch
                   "notes_can_add"
                   `((notes . (((modelName . ,model) (deckName . ,deck)
                                (fields . ,fields)
                                ,@(when options `((options . ,options)))))))))))
    (cons (alist-get 'canAdd row) (alist-get 'error row))))

(defconst emacs-anki-elisp-test--can-add-cases
  ;; Expected values measured against Anki 26.08.1 through the bridge's own
  ;; `notes_can_add', on a collection holding Basic `dup' in Parent, `inchild'
  ;; in Parent::Child, `inother' in Other, and a Cloze `{{c1::cl}}' in Parent
  ;; (here JP, JP::Core and JP Extra).  Varying the options, the note type and
  ;; the deck is what tells the scope rules apart: a corpus of plain
  ;; duplicates agrees with every wrong rule.
  '(("empty first field" "Basic" "JP" (("Front" . "") ("Back" . "x")) nil nil
     "cannot create note because it is empty")
    ("a bare br is empty" "Basic" "JP" (("Front" . "<br>") ("Back" . "x")) nil nil
     "cannot create note because it is empty")
    ("a zero width space is not" "Basic" "JP" (("Front" . "​") ("Back" . "x")) nil t nil)
    ("a duplicate" "Basic" "JP" (("Front" . "dup")) nil nil
     "cannot create note because it is a duplicate")
    ("a duplicate, allowed" "Basic" "JP" (("Front" . "dup")) ((allowDuplicate . t)) t nil)
    ("field names match ignoring case" "Basic" "JP" (("front" . "dup")) nil nil
     "cannot create note because it is a duplicate")
    ("a duplicate in another deck is one by default" "Basic" "JP Extra"
     (("Front" . "dup")) nil nil "cannot create note because it is a duplicate")
    ("deck scope, same deck" "Basic" "JP" (("Front" . "dup"))
     ((duplicateScope . "deck")) nil "cannot create note because it is a duplicate")
    ("deck scope, other deck" "Basic" "JP Extra" (("Front" . "dup"))
     ((duplicateScope . "deck")) t nil)
    ("deck scope ignores children" "Basic" "JP" (("Front" . "inchild"))
     ((duplicateScope . "deck")) t nil)
    ("deck scope with children" "Basic" "JP" (("Front" . "inchild"))
     ((duplicateScope . "deck") (duplicateScopeOptions . ((checkChildren . t))))
     nil "cannot create note because it is a duplicate")
    ("deck scope named deck" "Basic" "JP Extra" (("Front" . "dup"))
     ((duplicateScope . "deck") (duplicateScopeOptions . ((deckName . "JP"))))
     nil "cannot create note because it is a duplicate")
    ("deck scope named deck that is missing" "Basic" "JP Extra" (("Front" . "dup"))
     ((duplicateScope . "deck") (duplicateScopeOptions . ((deckName . "Nope"))))
     t nil)
    ("all models" "Cloze" "JP" (("Text" . "dup"))
     ((duplicateScopeOptions . ((checkAllModels . t))))
     nil "cannot create note because it is a duplicate")
    ("another model is not a duplicate by default" "Cloze" "JP"
     (("Text" . "{{c1::dup}}")) nil t nil)
    ;; The scoped path takes Python's strip of the raw text, not Anki's
    ;; markup-stripping emptiness test.
    ("deck scope: a bare br is not empty" "Basic" "JP" (("Front" . "<br>"))
     ((duplicateScope . "deck")) t nil)
    ("deck scope: spaces are empty" "Basic" "JP" (("Front" . "   "))
     ((duplicateScope . "deck")) nil "cannot create note because it is empty")
    ("deck scope skips the cloze check" "Basic" "JP" (("Front" . "{{c1::x}}"))
     ((duplicateScope . "deck")) t nil)
    ("a cloze in a basic note" "Basic" "JP" (("Front" . "{{c1::x}}")) nil nil
     "cannot create note for unknown reason")
    ("a cloze note with no cloze" "Cloze" "JP" (("Text" . "plain")) nil nil
     "cannot create note for unknown reason")
    ("a cloze note with one" "Cloze" "JP" (("Text" . "{{c1::z}}")) nil t nil)
    ("a cloze in the other field" "Cloze" "JP"
     (("Text" . "{{c1::a}}") ("Back Extra" . "{{c2::b}}")) nil nil
     "cannot create note for unknown reason")
    ("an unclosed cloze is text" "Basic" "JP" (("Front" . "{{c1::x")) nil t nil)
    ("a cloze duplicate" "Cloze" "JP" (("Text" . "{{c1::cl}}")) nil nil
     "cannot create note because it is a duplicate")
    ("unknown note type" "Nope" "JP" (("Front" . "x")) nil nil
     "model was not found: Nope")
    ("unknown deck" "Basic" "Nope" (("Front" . "x")) nil nil
     "deck was not found: Nope")
    ("note type and deck match ignoring case" "basic" "jp" (("Front" . "fresh"))
     nil t nil)
    ("a field the note type lacks is dropped" "Basic" "JP" (("Nope" . "fresh")) nil nil
     "cannot create note because it is empty")
    ("a null field is empty" "Basic" "JP" (("Front" . nil)) nil nil
     "cannot create note because it is empty")
    ("a number is its digits" "Basic" "JP" (("Front" . 42)) nil t nil))
  "Each case is (LABEL MODEL DECK FIELDS OPTIONS CAN-ADD ERROR).")

(ert-deftest emacs-anki-elisp-test-notes-can-add-agrees-with-anki ()
  "`notes_can_add' answers what the bridge answers, case by case, so
AnkiConnect's `addNote' refuses on this backend exactly what it refuses there."
  (emacs-anki-elisp-test--with-collection path
    (dolist (note '(("dup" "JP") ("inchild" "JP::Core") ("inother" "JP Extra")))
      (emacs-anki-elisp-dispatch
       "note_create" `((deck . ,(cadr note)) (noteType . "Basic")
                       (fields . (("Front" . ,(car note)) ("Back" . "b"))))))
    (emacs-anki-elisp-dispatch
     "note_create" `((deck . "JP") (noteTypeSpec . ,emacs-anki-elisp-test--cloze-spec)
                     (fields . (("Text" . "{{c1::cl}}")))))
    (dolist (case emacs-anki-elisp-test--can-add-cases)
      (pcase-let ((`(,label ,model ,deck ,fields ,options ,can-add ,error) case))
        (should (equal (list label (emacs-anki-elisp-test--can-add
                                    model deck fields options))
                       (list label (cons can-add error))))))))

(ert-deftest emacs-anki-elisp-test-notes-can-add-answers-every-note ()
  "One malformed note does not abort the batch, an empty batch answers none,
and a `notes' that is no list is refused."
  (emacs-anki-elisp-test--with-collection path
    (should (equal (emacs-anki-elisp-dispatch "notes_can_add" '((notes . nil))) nil))
    (should (equal (emacs-anki-elisp-dispatch
                    "notes_can_add"
                    '((notes . (5 ((modelName . "Basic") (deckName . "JP")
                                   (fields . (("Front" . "ok"))))))))
                   '(((canAdd . nil) (error . "note must be an object"))
                     ((canAdd . t) (error . nil)))))
    (should (equal (emacs-anki-elisp-dispatch
                    "notes_can_add"
                    `((notes . ,(vector '((modelName . "Basic") (deckName . "JP")
                                          (fields . (("Front" . "ok"))))))))
                   '(((canAdd . t) (error . nil)))))
    (should-error (emacs-anki-elisp-dispatch "notes_can_add" '((notes . "ab")))
                  :type 'user-error)))

;;; Auto-sync on the pure Emacs backend

(defmacro emacs-anki-elisp-test--auto-sync-with (bodies &rest body)
  "Run BODY on the pure backend with one unsent card and a stub server.
BODIES is a cons cell collecting the (METHOD . BODY) requests made; the
credentials are configured so no prompt can be reached, and the session looks
idle.  No bridge process exists, which is the point."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "emacs-anki-auto" t))
          (path (expand-file-name "collection.anki2" dir)))
     (unwind-protect
         (progn
           (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
           (let ((db (sqlite-open path)))
             (sqlite-execute db "update cards set usn = -1")
             (sqlite-close db))
           (let ((emacs-anki-backend 'emacs-anki)
                 (emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                 (emacs-anki-collection-path path)
                 (emacs-anki-elisp--db nil)
                 (emacs-anki-auth-email "a@b.c")
                 (emacs-anki-sync-password "pw")
                 (emacs-anki--proc nil)
                 (emacs-anki--sync-running nil)
                 (emacs-anki--sync-dirty t)
                 (emacs-anki--sync-last-dirty-at nil)
                 (emacs-anki--sync-last-dirty-reason nil)
                 (emacs-anki--startup-sync-done nil)
                 (emacs-anki--startup-sync-timer nil)
                 (emacs-anki-auto-sync-on-exit t)
                 (emacs-anki-elisp-sync--transport
                  (emacs-anki-elisp-test--recording-incremental ,bodies)))
             (cl-letf (((symbol-function 'current-idle-time) (lambda () 60))
                       ((symbol-function 'window-buffer)
                        (lambda (&rest _) (current-buffer))))
               (unwind-protect (progn ,@body)
                 (emacs-anki-elisp-close)))))
       (delete-directory dir t))))

(defun emacs-anki-elisp-test--pushed-p (bodies)
  "Return non-nil when BODIES records the rows having gone up to the server."
  (let ((raw (cdr (assoc "applyChunk" (car bodies)))))
    (when raw
      (let ((decoded (if (emacs-anki-elisp-sync--zstd-magic-p raw)
                         (emacs-anki-elisp-sync--zstd-decompress raw)
                       raw)))
        (string-match-p "\"cards\":\\[\\[500," decoded)))))

(ert-deftest emacs-anki-elisp-test-periodic-auto-sync-fires-without-a-bridge-process ()
  "The periodic auto-sync used to need `emacs-anki--process-live-p', and the
pure backend has no process, so it never ran there.  It now asks whether the
active backend can serve, and the sync goes through the synchronous path."
  (let ((bodies (cons nil nil)))
    (emacs-anki-elisp-test--auto-sync-with bodies
      (should-not (emacs-anki--process-live-p))
      (emacs-anki--maybe-auto-sync)
      (should (emacs-anki-elisp-test--pushed-p bodies))
      (should-not emacs-anki--sync-dirty))))

(ert-deftest emacs-anki-elisp-test-startup-auto-sync-fires-without-a-bridge-process ()
  "The startup auto-sync gives up and retries later when the backend is not
ready.  Without a process the pure backend never was, so it never synced."
  (let ((bodies (cons nil nil)))
    (emacs-anki-elisp-test--auto-sync-with bodies
      (emacs-anki--startup-auto-sync-run)
      (should (emacs-anki-elisp-test--pushed-p bodies))
      (should emacs-anki--startup-sync-done))))

(ert-deftest emacs-anki-elisp-test-exit-auto-sync-fires-without-a-bridge-process ()
  "Leaving Emacs with unsent changes syncs them on the pure backend too."
  (let ((bodies (cons nil nil)))
    (emacs-anki-elisp-test--auto-sync-with bodies
      (emacs-anki--sync-on-exit)
      (should (emacs-anki-elisp-test--pushed-p bodies))
      (should-not emacs-anki--sync-dirty))))

(ert-deftest emacs-anki-elisp-test-auto-sync-refusals-are-logged-not-raised-from-a-timer ()
  "A sync the pure backend refuses -- AnkiWeb before its sync path is verified --
is logged by an automatic run and left for the next one, not signalled out of a
timer function every interval.  Nothing reaches the server."
  (let ((bodies (cons nil nil)))
    (emacs-anki-elisp-test--auto-sync-with bodies
      (let ((emacs-anki-sync-endpoint "https://sync.ankiweb.net/")
            (emacs-anki-sync-ankiweb-verified nil))
        (emacs-anki--maybe-auto-sync)
        (emacs-anki--startup-auto-sync-run))
      (should-not (car bodies))
      (should emacs-anki--sync-dirty)
      (with-current-buffer (emacs-anki--sync-buffer)
        (goto-char (point-min))
        (should (search-forward "auto-sync failed" nil t))
        (should (search-forward "AnkiWeb has not been shown" nil t))))))

(ert-deftest emacs-anki-elisp-test-auto-sync-waits-for-a-collection-to-open ()
  "The pure backend is ready when it has a collection to open, and not before:
with no path set, nothing is started, because opening would only fail."
  (let ((bodies (cons nil nil)))
    (emacs-anki-elisp-test--auto-sync-with bodies
      (let ((emacs-anki-collection-path ""))
        (emacs-anki--maybe-auto-sync)
        (emacs-anki--sync-on-exit)
        (emacs-anki--startup-auto-sync-run))
      (should-not (car bodies))
      (should emacs-anki--sync-dirty)
      (should-not emacs-anki--startup-sync-done))))

;;; Logging in

(ert-deftest emacs-anki-elisp-test-login-refuses-before-asking-for-anything ()
  "`emacs-anki-login' on the pure backend with AnkiWeb unverified refuses before
it prompts for an email or a password, and nothing is sent.  It used to ask for
both, call the backend, and only then be refused -- the same wasted prompt
`emacs-anki-sync-start' already avoids by running the host check first."
  (let ((calls 0) (prompts nil)
        (emacs-anki-backend 'emacs-anki)
        (emacs-anki-sync-endpoint "https://sync.ankiweb.net/")
        (emacs-anki-sync-ankiweb-verified nil)
        (emacs-anki-auth-email nil)
        (emacs-anki-sync-password ""))
    (cl-letf (((symbol-function 'read-string)
               (lambda (&rest _) (push 'read-string prompts) "a@b.c"))
              ((symbol-function 'read-passwd)
               (lambda (&rest _) (push 'read-passwd prompts) "pw"))
              ((symbol-function 'emacs-anki--auth-source-password)
               (lambda (&rest _) nil)))
      (let ((emacs-anki-elisp-sync--transport
             (lambda (&rest _) (cl-incf calls) (cons 200 "null"))))
        (should-error (call-interactively #'emacs-anki-login)
                      :type 'emacs-anki-sync-failed)
        (should-error (emacs-anki-login "a@b.c" "pw")
                      :type 'emacs-anki-sync-failed)))
    (should (= calls 0))
    (should-not prompts)))

(ert-deftest emacs-anki-elisp-test-login-refuses-a-backend-that-cannot-sync-before-asking ()
  "A backend that serves no `sync_login' is refused by name before any prompt."
  (let ((prompts nil))
    (cl-letf (((symbol-function 'read-string)
               (lambda (&rest _) (push 'read-string prompts) "a@b.c"))
              ((symbol-function 'read-passwd)
               (lambda (&rest _) (push 'read-passwd prompts) "pw"))
              ((symbol-function 'emacs-anki-backend-supports-p) (lambda (&rest _) nil)))
      (let ((err (should-error (call-interactively #'emacs-anki-login)
                               :type 'emacs-anki-unsupported)))
        (should (member "sync_login" (cdr err)))))
    (should-not prompts)))

(ert-deftest emacs-anki-elisp-test-login-still-logs-in-when-allowed ()
  "With the endpoint usable the login is made as before."
  (let ((seen nil)
        (emacs-anki-backend 'emacs-anki)
        (emacs-anki-sync-endpoint "http://127.0.0.1:1/")
        (emacs-anki-auth-email nil)
        (emacs-anki--sync-auth-ready nil))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args &rest _) (push (cons api args) seen) t))
              ((symbol-function 'emacs-anki--auth-source-store) (lambda (&rest _) nil)))
      (emacs-anki-login "a@b.c" "pw"))
    (should (equal (car seen) '("sync_login" . ((email . "a@b.c") (password . "pw")))))
    (should emacs-anki--sync-auth-ready)))

;;; An incremental sync's own bookkeeping

(defconst emacs-anki-elisp-test--quiet-server-replies
  '(("start" . "{\"cards\":[],\"decks\":[],\"notes\":[]}")
    ("applyGraves" . "null")
    ("applyChanges" . "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}")
    ("chunk" . "{\"done\":true}")
    ("applyChunk" . "null")
    ("sanityCheck2" . "{\"status\":\"ok\",\"c\":null,\"s\":null}")
    ("finish" . "1789313154849"))
  "What a server with nothing of its own to add answers at each step.")

(ert-deftest emacs-anki-elisp-test-incremental-sync-stamps-what-it-sent-with-the-servers-number ()
  "After a normal incremental sync every row that was waiting at -1 carries the
server's update number, and a row an earlier sync had already stamped keeps its
own.  A row left at -1 is sent again on every later sync; one stamped with the
wrong number is skipped by a sync that should have carried it.

Offline: the server is a transport that answers each step, so this runs in the
ordinary suite instead of only against a live server, where it skips."
  (emacs-anki-elisp-test--with-collection path
    (emacs-anki-elisp-test--add-notes path 2 '(("sent before" nil 0) ("pending" nil 0)))
    (let ((db (sqlite-open path)))
      (sqlite-execute db "update notes set usn = 3 where id = 9001")
      (sqlite-execute db "update cards set usn = 3 where id = 9001")
      (sqlite-execute db "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) \
values (1000,9002,-1,3,1,0,2500,1000,0)")
      (sqlite-execute db "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) \
values (900,9001,3,3,1,0,2500,1000,0)")
      (sqlite-close db))
    (let ((emacs-anki-elisp-sync--transport
           (lambda (url _body)
             (cons 200 (or (cdr (assoc (file-name-nondirectory url)
                                       emacs-anki-elisp-test--quiet-server-replies))
                           "null")))))
      (let ((answer (emacs-anki-elisp--sync-incrementally
                     "key" "session" '((usn . 9) (mod . 100)))))
        (should (equal (alist-get 'status answer) "synced"))
        (should (= (alist-get 'sent answer) 3))))
    (let ((handle (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))))
      (should (equal (sqlite-select handle "select id, usn from notes order by id")
                     '((9001 3) (9002 9))))
      (should (equal (sqlite-select handle "select id, usn from cards order by id")
                     '((9001 3) (9002 9))))
      (should (equal (sqlite-select handle "select id, usn from revlog order by id")
                     '((900 3) (1000 9))))
      (should (equal (caar (sqlite-select handle "select usn from col")) 10)))
    (should-not (emacs-anki-elisp--pending-local-changes-p))))

;;; Media written by a client

(defmacro emacs-anki-elisp-test--with-media (dir &rest body)
  "Run BODY serving a collection whose media folder is bound to DIR.
The folder and the record beside the collection go with it."
  (declare (indent 1))
  `(emacs-anki-elisp-test--with-collection path
     (let ((,dir (file-name-as-directory (concat (file-name-sans-extension path) ".media"))))
       (unwind-protect (progn ,@body)
         (when (file-directory-p ,dir) (delete-directory ,dir t))
         (let ((record (concat (file-name-sans-extension path) ".media.db2")))
           (when (file-exists-p record) (delete-file record)))))))

(defun emacs-anki-elisp-test--media-bytes (dir name)
  "Return the bytes of NAME in the media folder DIR."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally (expand-file-name name dir))
    (buffer-string)))

(defconst emacs-anki-elisp-test--all-bytes
  (apply #'unibyte-string (number-sequence 0 255))
  "Every byte value once, which no text encoding round-trips.")

(ert-deftest emacs-anki-elisp-test-media-write-batch-writes-text-as-utf-8 ()
  "`media_write_batch' writes each file's text as UTF-8 and counts them, as the
bridge's `col.media.write_data(name, data.encode(\"utf-8\"))' does.  Line
endings, a NUL and non-ASCII text arrive as written."
  (emacs-anki-elisp-test--with-media dir
    (should (equal (emacs-anki-elisp-dispatch
                    "media_write_batch"
                    `((files . ,(vector '((name . "one.svg") (data . "<svg/>\r\n한글\0end"))
                                        '((name . "two.svg") (data . ""))))))
                   '((written . 2))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "one.svg")
                   (encode-coding-string "<svg/>\r\n한글\0end" 'utf-8)))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "two.svg") ""))))

(ert-deftest emacs-anki-elisp-test-media-write-batch-is-binary-safe ()
  "A unibyte string is bytes, not text: all 256 values come back untouched,
where encoding it as text would turn every byte above 127 into two."
  (emacs-anki-elisp-test--with-media dir
    (emacs-anki-elisp-dispatch
     "media_write_batch"
     `((files . (((name . "all.bin") (data . ,emacs-anki-elisp-test--all-bytes))))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "all.bin")
                   emacs-anki-elisp-test--all-bytes))))

(ert-deftest emacs-anki-elisp-test-media-write-batch-refuses-as-the-bridge-does ()
  "An empty list, a nameless entry and a name with a path separator are each
refused with the bridge's wording.  Entries before the refused one stay
written, as in the bridge, which writes as it validates."
  (emacs-anki-elisp-test--with-media dir
    (dolist (case `((nil . "files list is required and must not be empty")
                    (,(vector '((data . "x"))) . "each file entry requires a 'name'")
                    (,(vector '((name . "  ") (data . "x")))
                     . "each file entry requires a 'name'")))
      (let ((err (should-error (emacs-anki-elisp-dispatch
                                "media_write_batch" `((files . ,(car case))))
                               :type 'user-error)))
        (should (equal (cadr err) (cdr case)))))
    (let ((err (should-error
                (emacs-anki-elisp-dispatch
                 "media_write_batch"
                 `((files . ,(vector '((name . "ok.svg") (data . "x"))
                                     '((name . "sub/dir.svg") (data . "y"))))))
                :type 'user-error)))
      (should (equal (cadr err) "filename must not include path separators: sub/dir.svg")))
    (should (file-exists-p (expand-file-name "ok.svg" dir)))
    (should-not (file-exists-p (expand-file-name "dir.svg" dir)))))

(ert-deftest emacs-anki-elisp-test-media-write-batch-names-files-as-anki-does ()
  "The name is stripped, normalised and, when it collides with other bytes,
given a checksum -- the same `write_data' rules `media_write_file' follows."
  (emacs-anki-elisp-test--with-media dir
    (emacs-anki-elisp-dispatch
     "media_write_batch"
     `((files . ,(vector '((name . " Mixed.SVG ") (data . "1"))
                         '((name . "mixed.svg") (data . "2"))))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "mixed.svg") "1"))
    (should (equal (emacs-anki-elisp-test--media-bytes
                    dir (concat "mixed-" (secure-hash 'sha1 "2") ".svg"))
                   "2"))))

(ert-deftest emacs-anki-elisp-test-media-write-file-round-trips-base64 ()
  "`media_write_file' decodes base64 to bytes -- all 256 values, untouched --
and answers the name it wrote."
  (emacs-anki-elisp-test--with-media dir
    (should (equal (emacs-anki-elisp-dispatch
                    "media_write_file"
                    `((name . "all.bin") (encoding . "base64")
                      (data . ,(base64-encode-string emacs-anki-elisp-test--all-bytes t))))
                   '((filename . "all.bin"))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "all.bin")
                   emacs-anki-elisp-test--all-bytes))
    ;; Output wrapped at a fixed width, a common encoder default, is accepted.
    (emacs-anki-elisp-dispatch
     "media_write_file"
     `((name . "wrapped.bin") (encoding . "b64")
       (data . ,(base64-encode-string emacs-anki-elisp-test--all-bytes nil))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "wrapped.bin")
                   emacs-anki-elisp-test--all-bytes))
    ;; A character outside the alphabet is discarded, not a refusal: Python's
    ;; non-validating b64decode does the same.
    (emacs-anki-elisp-dispatch
     "media_write_file"
     '((name . "stray.txt") (encoding . "base64") (data . "a*Gk=")))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "stray.txt") "hi"))))

(ert-deftest emacs-anki-elisp-test-media-write-file-defaults-to-utf-8-text ()
  "Without an `encoding' the data is text and is written as UTF-8."
  (emacs-anki-elisp-test--with-media dir
    (should (equal (emacs-anki-elisp-dispatch
                    "media_write_file" '((name . "note.txt") (data . "한글\r\n")))
                   '((filename . "note.txt"))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "note.txt")
                   (encode-coding-string "한글\r\n" 'utf-8)))))

(ert-deftest emacs-anki-elisp-test-media-write-file-replaces-unless-told-not-to ()
  "`deleteExisting' defaults to true: a name already held is replaced and keeps
its name.  With it false the new bytes go under the checksum name and the old
file stays, and the answer names which."
  (emacs-anki-elisp-test--with-media dir
    (emacs-anki-elisp-dispatch "media_write_file" '((name . "a.txt") (data . "old")))
    (should (equal (emacs-anki-elisp-dispatch
                    "media_write_file" '((name . "a.txt") (data . "new")))
                   '((filename . "a.txt"))))
    (should (equal (emacs-anki-elisp-test--media-bytes dir "a.txt") "new"))
    (let ((answer (emacs-anki-elisp-dispatch
                   "media_write_file"
                   '((name . "a.txt") (data . "newer") (deleteExisting . :false)))))
      (should (equal (alist-get 'filename answer)
                     (concat "a-" (secure-hash 'sha1 "newer") ".txt")))
      (should (equal (emacs-anki-elisp-test--media-bytes dir "a.txt") "new")))))

(ert-deftest emacs-anki-elisp-test-media-write-file-refuses-as-the-bridge-does ()
  "Each refusal the bridge makes, with its wording, and nothing is written."
  (emacs-anki-elisp-test--with-media dir
    (dolist (case '((((data . "x")) . "name is required")
                    (((name . "  ") (data . "x")) . "name is required")
                    (((name . "a/b") (data . "x"))
                     . "filename must not include path separators: a/b")
                    (((name . "a\0b") (data . "x"))
                     . "filename must not include path separators: a\0b")
                    (((name . ".") (data . "x")) . "filename must not be . or ..: .")
                    (((name . "..") (data . "x")) . "filename must not be . or ..: ..")
                    (((name . "a.txt")) . "data is required")
                    (((name . "a.txt") (data . "")) . "data is required")
                    (((name . "a.txt") (data . "x") (encoding . "latin1"))
                     . "unsupported encoding: latin1")))
      (let ((err (should-error (emacs-anki-elisp-dispatch "media_write_file" (car case))
                               :type 'user-error)))
        (should (equal (cadr err) (cdr case)))))
    (should-not (and (file-directory-p dir) (directory-files dir nil "\\`[^.]")))))

(ert-deftest emacs-anki-elisp-test-media-write-file-refuses-undecodable-base64 ()
  "Text that is not ASCII is not base64; the refusal names what was wrong."
  (emacs-anki-elisp-test--with-media dir
    (let ((err (should-error (emacs-anki-elisp-dispatch
                              "media_write_file"
                              '((name . "a.bin") (data . "한글") (encoding . "base64")))
                             :type 'user-error)))
      (should (string-prefix-p "data is not valid base64: " (cadr err))))
    (should-not (file-exists-p (expand-file-name "a.bin" dir)))))

(defconst emacs-anki-elisp-test--field-search-cases
  ;; Each query and the first fields of the cards it finds, measured against
  ;; Anki 26.08.1 (`col.find_cards') on this corpus.  What the cases settle:
  ;; a field search is the whole raw field, not a substring and not stripped of
  ;; markup; `*' is any run and `_' one character, `\*' and `\_' are
  ;; themselves, and `?' is just a question mark; case is folded for ASCII only
  ;; (`front:\u00e9cole' does not find `\u00c9COLE'); a query is NFC-normalized; the
  ;; field name is a glob too, so `*:dog' reads every field; a name no field
  ;; has finds nothing; and `note:' is a glob on the note type's name.
  '(
    ("front:dog" . ("dog" "dog"))
    ("FRONT:DOG" . ("dog" "dog"))
    ("front:*dog*" . ("<b>dog</b>" "Dog food" "back dog" "dog" "dog"))
    ("front:d*" . ("Dog food" "dog" "dog"))
    ("front:d_g" . ("dog" "dog"))
    ("front:_og" . ("dog" "dog"))
    ("front:" . ())
    ("front:_*" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "dog" "multi\nline" "stra\u00dfe" "x:y" "\u00c9COLE" "\u00e9"))
    ("\"front:dog food\"" . ("Dog food"))
    ("front:dog*food" . ("Dog food"))
    ("front:a\\*b" . ("a*b"))
    ("front:a\\_b" . ("a_b"))
    ("front:a*b" . ("a*b" "a_b" "adb"))
    ("front:*" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "dog" "multi\nline" "stra\u00dfe" "x:y" "\u00c9COLE" "\u00e9"))
    ("fr*:dog" . ("dog" "dog"))
    ("*:dog" . ("back dog" "dog" "dog"))
    ("back:dog" . ("back dog"))
    ("-front:dog" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "door" "multi\nline" "roof" "stra\u00dfe" "window" "x:y" "{{c1::dog}}" "\u00c9COLE" "\u00e9"))
    ("front:dog back:x" . ("dog"))
    ("front:e\u0301" . ("\u00e9"))
    ("front:\u00e9" . ("\u00e9"))
    ("front:strasse" . ("STRASSE"))
    ("front:STRA\u00dfE" . ("stra\u00dfe"))
    ("front:\u00e9cole" . ())
    ("front:\u00c9COLE" . ("\u00c9COLE"))
    ("front:x:y" . ("x:y"))
    ("\"front:x:y\"" . ("x:y"))
    ("front:multi*line" . ("multi\nline"))
    ("front:multi?line" . ())
    ("front:*line" . ("multi\nline"))
    ("palacename:alpha" . ("door" "window"))
    ("\"PalaceName:Alpha\"" . ("door" "window"))
    ("\"note:Palace Note\" \"PalaceName:alpha\"" . ("door" "window"))
    ("concept:" . ("roof"))
    ("concept:_*" . ("door" "window"))
    ("nope:dog" . ())
    ("front:dog OR note:cloze" . ("dog" "dog" "{{c1::dog}}"))
    ("note:Palace*" . ("door" "roof" "window"))
    ("note:\"Palace Note\"" . ("door" "roof" "window"))
    ("note:Palace_Note" . ("door" "roof" "window"))
    ("note:Palace\\_Note" . ())
    ("note:Basic" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "multi\nline" "stra\u00dfe" "x:y" "\u00c9COLE" "\u00e9"))
    ("note:basic" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "multi\nline" "stra\u00dfe" "x:y" "\u00c9COLE" "\u00e9"))
    ("note:Bas*" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "multi\nline" "stra\u00dfe" "x:y" "\u00c9COLE" "\u00e9"))
    ("note:*" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "dog" "door" "multi\nline" "roof" "stra\u00dfe" "window" "x:y" "{{c1::dog}}" "\u00c9COLE" "\u00e9"))
    ("note:" . ())
    ("note:\"Reversed Basic\"" . ("dog"))
    ("NOTE:Basic" . ("<b>dog</b>" "Dog food" "STRASSE" "a*b" "a_b" "adb" "back dog" "dog" "multi\nline" "stra\u00dfe" "x:y" "\u00c9COLE" "\u00e9"))
    ("-note:Basic" . ("dog" "door" "roof" "window" "{{c1::dog}}"))
    ("note:Basic front:dog" . ("dog")))
  "Each is (QUERY . FIRST-FIELDS-OF-THE-CARDS-FOUND), sorted.")


(defconst emacs-anki-elisp-test--reversed-spec
  '((name . "Reversed Basic")
    (fields . ["Front" "Back"])
    (templates . [((name . "Card 1") (qfmt . "{{Front}}") (afmt . "{{FrontSide}}"))]))
  "A second note type with the fixture Basic's field names.")

(defconst emacs-anki-elisp-test--palace-spec
  '((name . "Palace Note")
    (fields . ["LocusName" "PalaceName" "Concept"])
    (templates . [((name . "Card 1") (qfmt . "{{LocusName}}") (afmt . "{{FrontSide}}"))]))
  "A note type shaped like the one `palace-open' searches.")

(defun emacs-anki-elisp-test--field-corpus ()
  "Fill the held collection with the notes `--field-search-cases' were measured on."
  (pcase-dolist (`(,type ,spec ,names . ,values)
                 `(("Basic" nil ("Front" "Back") "dog" "x")
                   ("Basic" nil ("Front" "Back") "Dog food" "y")
                   ("Basic" nil ("Front" "Back") "<b>dog</b>" "")
                   ("Reversed Basic" ,emacs-anki-elisp-test--reversed-spec
                    ("Front" "Back") "dog" "r")
                   ("Basic" nil ("Front" "Back") "a*b" "z")
                   ("Basic" nil ("Front" "Back") "adb" "z2")
                   ("Basic" nil ("Front" "Back") "a_b" "z3")
                   ("Basic" nil ("Front" "Back") "é" "nfd")
                   ("Basic" nil ("Front" "Back") "STRASSE" "up")
                   ("Basic" nil ("Front" "Back") "straße" "sharp")
                   ("Basic" nil ("Front" "Back") "ÉCOLE" "school")
                   ("Basic" nil ("Front" "Back") "x:y" "colon")
                   ("Basic" nil ("Front" "Back") "back dog" "dog")
                   ("Basic" nil ("Front" "Back") "multi\nline" "m")
                   ("Palace Note" ,emacs-anki-elisp-test--palace-spec
                    ("LocusName" "PalaceName" "Concept") "door" "Alpha" "c")
                   ("Palace Note" ,emacs-anki-elisp-test--palace-spec
                    ("LocusName" "PalaceName" "Concept") "window" "alpha" "c")
                   ("Palace Note" ,emacs-anki-elisp-test--palace-spec
                    ("LocusName" "PalaceName" "Concept") "roof" "Beta" "")
                   ("Cloze" ,emacs-anki-elisp-test--cloze-spec
                    ("Text" "Back Extra") "{{c1::dog}}" "extra")))
    (emacs-anki-elisp-dispatch
     "note_create"
     `((deck . "Default") (noteType . ,type)
       ,@(when spec `((noteTypeSpec . ,spec)))
       (fields . ,(cl-mapcar #'cons names values))))))

(defun emacs-anki-elisp-test--search-fronts (query)
  "Return the first fields of the cards QUERY finds, sorted."
  (sort (mapcar (lambda (row) (alist-get 'front row))
                (alist-get 'rows (emacs-anki-elisp-dispatch
                                  "browser_search"
                                  `((query . ,query) (limit . 1000)))))
        #'string<))

(ert-deftest emacs-anki-elisp-test-search-field-and-note-terms-agree-with-anki ()
  "`Field:value' and `note:Name' find what Anki finds, query by query.
`palace-open' searches `\"note:Palace Note\" \"PalaceName:...\"', which the
backend used to refuse outright."
  (emacs-anki-elisp-test--with-collection path
    (emacs-anki-elisp-test--field-corpus)
    (pcase-dolist (`(,query . ,fronts) emacs-anki-elisp-test--field-search-cases)
      (should (equal (list query (emacs-anki-elisp-test--search-fronts query))
                     (list query fronts))))))

(defconst emacs-anki-elisp-test--field-prefilter-queries
  '("front:100%" "front:100%*" "front:*%*" "front:50\\_%" "front:50_%" "front:a\\\\b" "front:*\\\\*"
    "front:\\*" "front:*\\**" "front:\\_" "front:_" "front:__" "front:b_c" "front:B\\_C"
    "front:%" "front:%%" "front:_%" "front:x\\:y" "front:\\-a"
    "front:Ünï*" "front:ünï*" "front:UNÏ*" "front:üni*" "front:*é*"
    "front:needle*" "front:NEEDLE" "front:*eEdL*" "front:ne*dle" "front:n_edle"
    "back:100%" "*:100%*" "fr*:b_c" "front:100%*sure" "front:*sure" "front:sure*")
  "Value globs that a SQL pre-filter on the note's fields must not narrow.
Each carries a character LIKE reads as its own -- `%', `_' and the backslash --
or one Anki reads as a pattern, or a letter whose case or accents differ.")

(defun emacs-anki-elisp-test--field-prefilter-notes ()
  "Add the notes `--field-prefilter-queries' are asked of, to the held collection."
  (dolist (front '("100%" "100% sure" "1000 sure" "50_%" "50x%" "a\\b" "ab" "a*b" "b_c" "bxc"
                   "B_C" "%" "%%" "x" "xy" "(x)" "x:y" "-a" "a\"b" "Ünï" "ünïcode"
                   "UNÏCODE" "ünicode" "café" "café" "needle" "NEEDLE" "Needle haystack"
                   "multi\nneedle" "_" "__" "*" "**"))
    (emacs-anki-elisp-dispatch
     "note_create" `((deck . "Default") (noteType . "Basic")
                     (fields . (("Front" . ,front) ("Back" . "100%")))))))

(ert-deftest emacs-anki-elisp-test-search-field-prefilter-never-narrows-the-result ()
  "A field search finds what matching every note of the type finds.
Narrowing the notes in SQL before the glob is matched is only allowed to save
work: the answer is the one the glob gives over all of them, for globs made of
the characters the narrowing reads in a way of its own."
  (emacs-anki-elisp-test--with-collection path
    (emacs-anki-elisp-test--field-corpus)
    (emacs-anki-elisp-test--field-prefilter-notes)
    (let ((db (emacs-anki-elisp--db)))
      (dolist (query emacs-anki-elisp-test--field-prefilter-queries)
        (let* ((name-glob (substring query 0 (string-match ":" query)))
               (value-glob (substring query (1+ (string-match ":" query))))
               (name-regexp (emacs-anki-elisp--search-glob
                             (ucs-normalize-NFC-string name-glob) query))
               (value-regexp (emacs-anki-elisp--search-glob
                              (ucs-normalize-NFC-string value-glob) query))
               (expected nil))
          ;; Every note, every field of every note type: no narrowing at all.
          (dolist (entry (emacs-anki-elisp-db-models db))
            (let ((indices (let ((at -1))
                             (delq nil (mapcar
                                        (lambda (field-name)
                                          (setq at (1+ at))
                                          (and (emacs-anki-elisp--search-glob-match-p
                                                name-regexp field-name)
                                               at))
                                        (emacs-anki-elisp-note--field-names (cdr entry)))))))
              (dolist (row (sqlite-select (emacs-anki-elisp-db-handle db)
                                          "select id, cast(flds as blob) from notes where mid = ?"
                                          (list (alist-get 'id (cdr entry)))))
                (let ((fields (split-string (emacs-anki-elisp-db-text (nth 1 row)) (string 31))))
                  (when (cl-some (lambda (index)
                                   (and (nth index fields)
                                        (emacs-anki-elisp--search-glob-match-p
                                         value-regexp (nth index fields))))
                                 indices)
                    (push (nth 0 row) expected))))))
          (should (equal (list query
                               (sort (mapcar (lambda (row) (alist-get 'noteId row))
                                             (alist-get 'rows (emacs-anki-elisp-dispatch
                                                               "browser_search"
                                                               `((query . ,query) (limit . 1000)))))
                                     #'<))
                         (list query (sort (delete-dups expected) #'<)))))))))

(defun emacs-anki-elisp-test--long-glob-search (query)
  "Return the lengths of the first fields QUERY finds, sorted, or `refused'."
  (condition-case nil
      (sort (mapcar #'length (mapcar (lambda (row) (alist-get 'front row))
                                     (alist-get 'rows (emacs-anki-elisp-dispatch
                                                       "browser_search"
                                                       `((query . ,query) (limit . 1000))))))
            #'<)
    (emacs-anki-unsupported 'refused)))

(ert-deftest emacs-anki-elisp-test-search-field-globs-near-sqlite-like-limit-agree-with-anki ()
  "A field glob of tens of thousands of bytes is answered or refused as Anki does.
Measured against Anki 26.8.1 on notes of 49,990, 49,999 and 50,000 `a's: a
value glob is answered up to the SQLite LIKE limit, 50,000 bytes counting the
two Anki adds, with `\\_' as two bytes and a letter with an accent as two; past
it Anki's own search fails with `LIKE or GLOB pattern too complex', which is
a refusal here.  The glob is far longer than Emacs compiles into a regexp, so
it is also matched without one."
  (emacs-anki-elisp-test--with-collection path
    (dolist (length '(20000 49990 49999 50000))
      (emacs-anki-elisp-dispatch
       "note_create" `((deck . "Default") (noteType . "Basic")
                       (fields . (("Front" . ,(make-string length ?a)) ("Back" . "x"))))))
    (cl-flet ((a (n) (make-string n ?a)))
      (pcase-dolist (`(,query . ,expected)
                     `((,(concat "front:" (a 20000)) . (20000))
                       (,(concat "front:" (a 49990)) . (49990))
                       (,(concat "front:*" (a 49996) "*") . (49999 50000))
                       (,(concat "front:" (make-string 20000 ?\u00e9)) . nil)
                       (,(concat "front:" (a 49999)) . refused)
                       (,(concat "front:*" (a 49997) "*") . refused)
                       (,(concat "front:" (string-join (make-list 16667 "a\\_") "")) . refused)
                       (,(concat "front:" (make-string 25000 ?\u00e9)) . refused)))
        (should (equal (emacs-anki-elisp-test--long-glob-search query) expected))))))

(ert-deftest emacs-anki-elisp-test-search-like-narrowing-stays-under-sqlite-limit ()
  "No LIKE pattern is made for a glob whose pattern SQLite would silently drop.
SQLite takes 50,000 bytes of LIKE pattern and past that `sqlite-select' answers
nil without an error, as if nothing matched.  A narrowing pattern that long
would lose every note, so a glob of 60,000 characters is not narrowed, and an
ordinary one still is."
  (let ((db (sqlite-open))
        (text (make-string 60000 ?a)))
    (should (sqlite-select db "select 1 where ? like ? escape (char(92))"
                           (list text (concat "%" (make-string 49998 ?a) "%"))))
    (should-not (sqlite-select db "select 1 where ? like ? escape (char(92))"
                               (list text (concat "%" (make-string 49999 ?a) "%"))))
    (sqlite-close db))
  (should-not (emacs-anki-elisp--search-glob-like (make-string 60000 ?a) "t"))
  (should (equal (emacs-anki-elisp--search-glob-like "needle*" "t") "%needle%%")))

(ert-deftest emacs-anki-elisp-test-search-glob-matcher-agrees-with-the-regexp ()
  "A glob too big for a regexp is matched by a function that agrees with the regexp.
Both fold ASCII letters only, read `_' as one character of any kind, a newline
included, and `*' as any run, and must reach the end of the text."
  (dolist (glob '("a*b" "a_b" "*" "_" "" "A*" "*b*" "a**b" "*_*" "x*y*z" "\\*a" "\\_" "é*"
                  "É" "a_" "_a" "__" "a*a*a"))
    (let ((regexp (emacs-anki-elisp--search-glob glob glob))
          (matcher (emacs-anki-elisp--search-glob-matcher
                    (emacs-anki-elisp--search-glob-parts glob glob))))
      (dolist (text '("" "a" "ab" "aXb" "AB" "a\nb" "ba" "xyz" "xaybz" "xyzz" "aaa" "aa" "*a"
                      "_" "é" "É" "éa" "abab" "b"))
        (should (equal (list glob text (and (funcall matcher text) t))
                       (list glob text
                             (and (emacs-anki-elisp--search-glob-match-p regexp text) t))))))))

(ert-deftest emacs-anki-elisp-test-search-field-matches-only-the-notes-that-hold-the-literal ()
  "A field search does not match every note of the type against its glob.
`front:needle*' can only find a note whose fields hold `needle', so the other
notes are not read and matched one by one -- which is what made one term cost
a second on fifty thousand notes."
  (emacs-anki-elisp-test--with-collection path
    (dotimes (n 300)
      (emacs-anki-elisp-dispatch
       "note_create" `((deck . "Default") (noteType . "Basic")
                       (fields . (("Front" . ,(format "word %d" n)) ("Back" . "x"))))))
    (emacs-anki-elisp-dispatch
     "note_create" `((deck . "Default") (noteType . "Basic")
                     (fields . (("Front" . "Needle in it") ("Back" . "x")))))
    (let ((matches 0)
          (original (symbol-function 'emacs-anki-elisp--search-glob-match-p)))
      (cl-letf (((symbol-function 'emacs-anki-elisp--search-glob-match-p)
                 (lambda (regexp text)
                   (cl-incf matches)
                   (funcall original regexp text))))
        (should (equal (emacs-anki-elisp-test--search-fronts "front:needle*")
                       '("Needle in it"))))
      (should (< matches 20)))))

(ert-deftest emacs-anki-elisp-test-search-refuses-the-terms-it-cannot-compile-by-name ()
  "Anki's other `key:value' terms, in any case, and the regex and
no-combining forms of a field value are refused by name, not read as a field
named `flag' or a field holding the text `re:...' -- both of which would answer
an empty or wrong result as if it were the right one.  An escape Anki does not
define is refused as it refuses it."
  (emacs-anki-elisp-test--with-collection path
    (emacs-anki-elisp-test--field-corpus)
    (dolist (query '("front:re:^dog$" "front:nc:dog" "flag:1" "FLAG:1" "added:1" "edited:1"
                     "rated:1" "introduced:1" "resched:1" "card:1" "w:dog" "re:dog"
                     "nc:dog" "prop:ivl>1" "dupe:1,dog" "has-cd:x" "mid:1" "cid:1" "did:1"
                     "preset:default" "Deck:Default" "TAG:x" "Is:new" "NID:1"
                     ":dog" "front:a\\b" "front:a\\" "note:Bas\\ic"))
      (let ((err (should-error (emacs-anki-elisp-dispatch
                                "browser_search" `((query . ,query)))
                               :type 'emacs-anki-unsupported)))
        (should (equal (list query (cadr err))
                       (list query "browser_search")))))))

(ert-deftest emacs-anki-elisp-test-search-filters-by-deck ()
  "`deck:\=' selects a deck and its descendants, as Anki\='s own search does."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("core one" nil 0)
                                                      ("core two" nil 0)))
          (emacs-anki-elisp-test--add-notes path 1 '(("elsewhere" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((result (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "deck:JP::Core")))))
              (should (= (alist-get 'total result) 2))
              (should (equal (sort (mapcar (lambda (r) (alist-get 'front r))
                                           (alist-get 'rows result))
                                   #'string<)
                             '("core one" "core two"))))
            ;; The parent selects the child too; a deck with no cards of its
            ;; own would otherwise look empty while holding a full subtree.
            (should (= (alist-get 'total (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "deck:JP"))))
                       2))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-filters-by-tag-and-text ()
  "`tag:\=', bare text and negation each narrow the result."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("kanji card" ("kanji" "jp") 0)
                    ("vocab card" ("vocab") 0)
                    ("kanji extra" ("kanji") 0)))
          (emacs-anki-elisp-test--searching path
            (let ((tagged (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "tag:kanji")))))
              (should (= (alist-get 'total tagged) 2)))
            ;; A tag that is a prefix of another must not match it.
            (should (= (alist-get 'total (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "tag:kan"))))
                       0))
            (should (= (alist-get 'total (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "vocab"))))
                       1))
            (should (= (alist-get 'total (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "-tag:kanji"))))
                       1))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-row-shape-matches-the-bridge ()
  "A row carries the field names the browser reads, whichever backend answered."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("only" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((row (car (alist-get 'rows (emacs-anki-elisp-dispatch
                                              "browser_search" '((query . "")))))))
              (dolist (field '(cardId noteId deck front queue due
                                      lapses ivl factor reps))
                (should (assq field row)))
              ;; The browser's configurable columns read these by name, and a
              ;; column the backend does not supply is refused rather than
              ;; blanked -- so their absence would be a visible failure.
              (should (integerp (alist-get 'lapses row)))
              (should (integerp (alist-get 'reps row)))
              (should (equal (alist-get 'deck row) "JP::Core"))
              (should (equal (alist-get 'front row) "only"))
              (should (integerp (alist-get 'cardId row))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-refuses-what-it-cannot-compile ()
  "An unsupported search term is named and refused, not silently dropped.

Dropping `prop:lapses>7\=' would answer a different question than the one
asked and report it as success -- the caller sees a plausible result set and
has no way to tell it is the wrong one."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("only" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((err (should-error
                        (emacs-anki-elisp-dispatch
                         "browser_search" '((query . "deck:JP prop:lapses>7")))
                        :type 'emacs-anki-unsupported)))
              (should (cl-some (lambda (part)
                                 (and (stringp part) (string-match-p "prop:" part)))
                               (cdr err))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-limits-and-offsets ()
  "`limit\=' and `offset\=' page the rows while `total\=' stays the whole count."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("a" nil 0) ("b" nil 0) ("c" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((page (emacs-anki-elisp-dispatch
                         "browser_search" '((query . "") (offset . 1) (limit . 1)))))
              (should (= (alist-get 'total page) 3))
              (should (= (length (alist-get 'rows page)) 1)))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-filters-by-note-id ()
  "`nid:\=' selects the card belonging to a single note id.

CRITICAL-R9-1: `emacs-anki--org-sync-batch-fetch-import-hashes' asks
`browser_search' for `nid:A OR nid:B \\=...' to resolve a whole sync
batch in one round trip; a backend that refuses `nid:\=' outright makes
that round trip fail for every note in the batch, not just the one this
test asks about on its own."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("first" nil 0) ("second" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let* ((all (alist-get 'rows (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "")))))
                   (id (alist-get 'noteId (car all)))
                   (result (emacs-anki-elisp-dispatch
                            "browser_search"
                            `((query . ,(format "nid:%d" id))))))
              (should (= (alist-get 'total result) 1))
              (should (= (alist-get 'noteId (car (alist-get 'rows result))) id)))
            ;; An id nothing holds is an empty result, not an error: the
            ;; same as any other search that matches nothing.
            (should (= (alist-get 'total (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "nid:999999"))))
                       0))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-nid-or-nid-combines-two-notes ()
  "A bare `OR\=' between two `nid:\=' terms unions their results.

CRITICAL-R9-1: this is the exact combinator
`emacs-anki--org-sync-batch-fetch-import-hashes' builds for a
multi-note batch (`nid:A OR nid:B OR \\=...'); without it a two-note
sync's own prefetch round trip fails and every note in the batch is
treated as an unresolved conflict, not just a single-note batch."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("first" nil 0) ("second" nil 0) ("third" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let* ((all (alist-get 'rows (emacs-anki-elisp-dispatch
                                          "browser_search" '((query . "")))))
                   (id1 (alist-get 'noteId (nth 0 all)))
                   (id2 (alist-get 'noteId (nth 1 all)))
                   (result (emacs-anki-elisp-dispatch
                            "browser_search"
                            `((query . ,(format "nid:%d OR nid:%d" id1 id2)))))
                   (ids (sort (mapcar (lambda (r) (alist-get 'noteId r))
                                      (alist-get 'rows result))
                              #'<)))
              (should (= (alist-get 'total result) 2))
              (should (equal ids (sort (list id1 id2) #'<))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-quoted-or-is-a-literal-not-a-combinator ()
  "MAJOR-R10-2 (reviewer probe-a-search.el, scenario A2): a QUOTED `OR'
must stay a text term, the same as Anki's own search grammar (quoting
makes it literal).  Before this fix the tokenizer stripped the quote
marks without remembering a token had been quoted, so `\"OR\"' read
back identically to a bare combinator `OR' and the whole query silently
compiled to match-all instead of the one note whose Front literally
contains the word."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" ("kanji") 0) ("beta OR gamma" nil 0) ("delta" ("vocab") 0)))
          (emacs-anki-elisp-test--searching path
            (let* ((result (emacs-anki-elisp-dispatch "browser_search" '((query . "\"OR\""))))
                   (fronts (mapcar (lambda (r) (alist-get 'front r)) (alist-get 'rows result))))
              (should (= (alist-get 'total result) 1))
              (should (equal fronts '("beta OR gamma"))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-quoted-phrase-containing-or-still-matches-literally ()
  "A quoted PHRASE that happens to contain `OR' (`\"beta OR gamma\"') is
one multi-word text term, same as any other quoted phrase -- must keep
matching the note it always matched, not be affected by the quoted-`OR'
fix at all."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" nil 0) ("beta OR gamma" nil 0) ("delta" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((result (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "\"beta OR gamma\"")))))
              (should (= (alist-get 'total result) 1)))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-dangling-or-is-refused-not-match-all ()
  "MAJOR-R10-2 (reviewer probe-a-search.el, scenarios A4/A6/A7; Anki
itself treats a dangling `OR' as a syntax error): a trailing, leading,
lone, or doubled bare `OR' leaves an empty AND-group on one side of the
split.  Before this fix `emacs-anki-elisp--compile-and-group' compiled
an empty group to the unconditional-true SQL literal `1\=', which OR'd
with any other group is still unconditional-true -- silently returning
the whole collection instead of refusing a query this backend cannot
make sense of, the same way it already refuses anything else it cannot
compile (`emacs-anki-elisp--search-refuse')."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" ("kanji") 0) ("beta OR gamma" nil 0) ("delta" ("vocab") 0)))
          (emacs-anki-elisp-test--searching path
            (dolist (query '("deck:JP::Core OR" "OR deck:JP::Core" "OR"
                              "tag:kanji OR OR tag:vocab"))
              (should-error (emacs-anki-elisp-dispatch "browser_search" `((query . ,query)))
                            :type 'emacs-anki-unsupported))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-plain-or-between-two-terms-still-works ()
  "The ordinary, non-dangling case -- `OR\=' with a real group on both
sides -- must keep working exactly as
`emacs-anki-elisp-test-search-nid-or-nid-combines-two-notes' already
pins for `nid:\=': the dangling-OR refusal must not overreach into
refusing every group that started from a split."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" ("kanji") 0) ("beta OR gamma" nil 0) ("delta" ("vocab") 0)))
          (emacs-anki-elisp-test--searching path
            (let ((result (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "tag:kanji OR tag:vocab")))))
              (should (= (alist-get 'total result) 2)))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-case-insensitive-or-combines-groups ()
  "MAJOR-R11-2 (reviewer probe-search.el, scenario S4): Anki's own search
grammar reads `or\=' and `OR\=' as the same combinator (case-insensitive),
but `emacs-anki-elisp--search-split-or\=' only recognized the exact
string `OR\=', so a lowercase `alpha or delta\=' silently compiled `or\='
as a third AND'd text term instead of splitting into two groups --
returning FEWER notes than the query described, with no error at all to
say so.  A lowercase, uppercase, or mixed-case `or\=' must now split
exactly like the existing uppercase-only case already does."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" ("kanji") 0) ("beta OR gamma" nil 0) ("delta" ("vocab") 0)))
          (emacs-anki-elisp-test--searching path
            (dolist (query '("alpha or delta" "alpha Or delta" "alpha oR delta"))
              (let ((result (emacs-anki-elisp-dispatch
                             "browser_search" `((query . ,query)))))
                (should (= (alist-get 'total result) 2))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-bare-and-is-refused-not-a-text-term ()
  "MAJOR-R11-2 (reviewer probe-search.el, scenario S4): a bare, unquoted
`AND\=' (or lowercase `and\=') is Anki's OTHER combinator -- already the
implicit join between terms inside one AND-group here -- but before this
fix it fell through the ordinary term branch and compiled as a literal
text search for the word \"AND\=\", so `tag:kanji AND deck:JP::Core\='
silently searched for notes whose FIELDS contain the text \"AND\=\"
\(almost always none) joined with the tag/deck terms, instead of the
conjunction the query actually described -- returning FEWER notes with
no error to say the query could not be honoured.  Refused by name now,
the same policy this module already applies to a dangling `OR\=' and to
everything else it cannot compile (`emacs-anki-elisp--search-refuse')."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" ("kanji") 0) ("delta" ("vocab") 0)))
          (emacs-anki-elisp-test--searching path
            (dolist (query '("tag:kanji AND deck:JP::Core" "alpha and delta"))
              (let ((err (should-error
                          (emacs-anki-elisp-dispatch
                           "browser_search" `((query . ,query)))
                          :type 'emacs-anki-unsupported)))
                (should (cl-some (lambda (part)
                                   (and (stringp part)
                                        (string-match-p "AND" part)))
                                 (cdr err)))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-large-nid-or-chain-does-not-exceed-sqlite-expression-depth ()
  "MAJOR-R10-4 (reviewer probe-e.el): `emacs-anki--org-sync-batch-fetch-
import-hashes' compiles a whole sync batch's ids into one `nid:A OR
nid:B OR \\=...' query (CRITICAL-R9-1) so a large batch prefetch costs
one round trip, not one per note.  Compiled as nested boolean `or's the
ordinary way, a chain above SQLite's own parser depth limit (1000)
makes the whole prefetch fail with a `Database error: Expression tree
is too large', which -- combined with CRITICAL-R10-1's old \"a failed
prefetch reads as nothing needed re-fetching\" -- turned into every
note in the batch refusing forever.  An id count comfortably above
1000 must still resolve correctly, not merely avoid erroring."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 (mapcar (lambda (i) (list (format "n%d" i) nil 0))
                          (number-sequence 1 1100)))
          (emacs-anki-elisp-test--searching path
            (let* ((ids (mapcar (lambda (r) (alist-get 'noteId r))
                                (alist-get 'rows (emacs-anki-elisp-dispatch
                                                  "browser_search"
                                                  '((query . "") (limit . 1100))))))
                   (query (mapconcat (lambda (id) (format "nid:%d" id)) ids " OR "))
                   (result (emacs-anki-elisp-dispatch
                            "browser_search" `((query . ,query) (limit . 1100)))))
              (should (= (length ids) 1100))
              (should (= (alist-get 'total result) 1100))
              (should (equal (sort (mapcar (lambda (r) (alist-get 'noteId r))
                                           (alist-get 'rows result))
                                    #'<)
                             (sort (copy-sequence ids) #'<))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-wildcard-matches-prefix-suffix-and-interior ()
  "ELISP-SEARCH-WILDCARD-1: `*\=' compiles as a SQL wildcard, the same as
Anki's own grammar (measured: `alph*\=' -> 2, `alpha*\=' -> 1, `*star\=' ->
1 against the bundled Anki, docs/specs/2026-09-19-elisp-search-
wildcard-design.md)."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha star" nil 0) ("alph*literal" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((r1 (emacs-anki-elisp-dispatch
                       "browser_search" '((query . "alph*"))))
                  (r2 (emacs-anki-elisp-dispatch
                       "browser_search" '((query . "alpha*"))))
                  (r3 (emacs-anki-elisp-dispatch
                       "browser_search" '((query . "*star")))))
              (should (= 2 (alist-get 'total r1)))
              (should (= 1 (alist-get 'total r2)))
              (should (= 1 (alist-get 'total r3))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-wildcard-expands-inside-a-quoted-term ()
  "Quoting a term does not suppress `*\=' expansion (measured: `\"alph*\"\=
still matches 2 against the bundled Anki -- only a backslash does,
Non-goals in the design doc)."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha star" nil 0) ("alph*literal" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((result (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "\"alph*\"")))))
              (should (= 2 (alist-get 'total result))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-wildcard-does-not-affect-a-plain-term ()
  "A term with no `*\=' compiles exactly as before -- no accidental
widening."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha star" nil 0) ("beta" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let ((result (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "alpha")))))
              (should (= 1 (alist-get 'total result))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-parenthesized-group-is-refused-not-empty ()
  "ELISP-SEARCH-WILDCARD-1: a paren-grouped term is refused by name
instead of silently matching nothing -- this module's compiler has no
representation for real nested precedence (design doc, Approach 2)."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" nil 0) ("delta" nil 0)))
          (emacs-anki-elisp-test--searching path
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "(alpha or delta)")))
                          :type 'emacs-anki-unsupported)
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "deck:(JP::Core)")))
                          :type 'emacs-anki-unsupported)))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-quoted-parens-in-deck-name-are-literal ()
  "CRITICAL-1 (round-1 review): a deck name holding literal parens,
quoted the way the browser actually builds it -- `deck:\"NAME\"\=',
`emacs-anki.el\=' and `emacs-anki-ir.el\=' -- must not be refused as a
structural paren group; only an UNQUOTED paren is structural (design
doc, Approach 2).

MINOR-R2-1 (round-2 review): also covers the negated form,
`-deck:\"NAME\"\=' -- `--compile-and-group\=''s docstring claims
QUOTED-P travels with its term into `--search-term' even across a
leading `-\=', but nothing exercised that claim: a mutation dropping
QUOTED-P whenever the term is negated (`(and quoted (not negated))')
passed the full suite unnoticed.  Asserting this compiles without
signalling closes that gap -- a stripped QUOTED-P would send the
unquoted-paren-looking text to `--search-term\=' with QUOTED nil,
which refuses it as a structural group the same way `-(alpha)\=' is
refused."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("front" nil 0)))
          (let ((db (sqlite-open path)))
            (sqlite-execute
             db "update col set decks = ?"
             (list (replace-regexp-in-string
                    "JP::Core" "JP (Core 2k)"
                    (caar (sqlite-select db "select decks from col")))))
            (sqlite-close db))
          (emacs-anki-elisp-test--searching path
            (let ((result (emacs-anki-elisp-dispatch
                           "browser_search"
                           '((query . "deck:\"JP (Core 2k)\"")))))
              (should (= 1 (alist-get 'total result))))
            (let ((negated-result
                   (emacs-anki-elisp-dispatch
                    "browser_search"
                    '((query . "-deck:\"JP (Core 2k)\"")))))
              (should (= 0 (alist-get 'total negated-result))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-quoted-text-and-tag-parens-are-literal ()
  "MAJOR-3 (round-1 review), the same root cause as CRITICAL-1: a quoted
text term or a quoted `tag:\=' value holding literal parens must match,
not refuse -- `--search-split-or\=' used to drop the QUOTED-P flag
`--search-tokens\=' already computed, leaving `--search-term\=' no way
to tell a quoted literal paren from an unquoted structural one."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("smile (happy)" ("foo(bar)") 0)))
          (emacs-anki-elisp-test--searching path
            (let ((text-result (emacs-anki-elisp-dispatch
                                 "browser_search"
                                 '((query . "\"smile (happy)\""))))
                  (tag-result (emacs-anki-elisp-dispatch
                               "browser_search"
                               '((query . "tag:\"foo(bar)\"")))))
              (should (= 1 (alist-get 'total text-result)))
              (should (= 1 (alist-get 'total tag-result))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-negated-unquoted-parens-still-refused ()
  "Regression guard for CRITICAL-1's fix: negation must not let an
UNQUOTED, structural paren group slip past the refusal -- only the
QUOTED-P flag exempts a term, never a leading `-\='."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha" nil 0) ("delta" nil 0)))
          (emacs-anki-elisp-test--searching path
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "-(alpha)")))
                          :type 'emacs-anki-unsupported)))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-quoted-token-with-trailing-unquoted-paren-is-refused ()
  "MAJOR-R2-1 (round-2 review): `--search-tokens\=' used to record
QUOTED-P as \"this token had a quote character somewhere\", not
\"this paren sat inside an active quote\" -- so a closing quote
followed with no space by an unquoted paren
\(`deck:\"JP (Core 2k)\"(alpha)\=', a shape the browser can build
combining a deck search with a parenthesized group) let that
trailing, genuinely-unquoted paren ride along as quoted and skip the
paren refusal entirely, silently compiling `deck:\='s substring to a
deck name nothing has (SQL `\"0\"\=') instead of refusing by name.
Measured against the bundled Anki: `deck:\"JP (Core 2k)\"(alpha)\='
matches 3 notes there (it splits the token at the closing quote and
ANDs the trailing group in); this module has no representation for
that split (documented Non-goal, same as real nested-precedence
groups), so it now refuses this shape by name instead of silently
returning 0. The empty-quote variant (`\"\"(alpha)\=') is refused the
same way -- the bundled Anki itself rejects it outright (empty double
quotes) rather than returning a plausible count, so refusing here is
no less correct than before, only no longer silent. A pure literal
with every paren INSIDE the quotes (`\"(alpha or delta)\"\=') has no
unquoted paren at all and still compiles as ordinary literal text,
unaffected (CRITICAL-1, round-1 review)."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha one" nil 0) ("alpha two" nil 0)
                     ("no match here" nil 0) ("just delta" nil 0)
                     ("(alpha)" nil 0)))
          (let ((db (sqlite-open path)))
            (sqlite-execute
             db "update col set decks = ?"
             (list (replace-regexp-in-string
                    "JP::Core" "JP (Core 2k)"
                    (caar (sqlite-select db "select decks from col")))))
            (sqlite-close db))
          (emacs-anki-elisp-test--searching path
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search"
                           '((query . "deck:\"JP (Core 2k)\"(alpha)")))
                          :type 'emacs-anki-unsupported)
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "\"\"(alpha)")))
                          :type 'emacs-anki-unsupported)
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search" '((query . "\"alpha\"(delta)")))
                          :type 'emacs-anki-unsupported)
            (let ((literal-result
                   (emacs-anki-elisp-dispatch
                    "browser_search"
                    '((query . "\"(alpha or delta)\"")))))
              (should (= 0 (alist-get 'total literal-result))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-quoted-token-with-trailing-unquoted-paren-is-refused-mid-query ()
  "MAJOR-R3-1 (round-3 review): `--search-tokens\=' finalizes a token at
two sites -- a whitespace boundary (mid-query) and end-of-string (the
query's last token) -- and both apply the same
\(current-quoted . current-loose-paren) refusal.  Every round-2 test for
this refusal
\(`emacs-anki-elisp-test-search-quoted-token-with-trailing-unquoted-paren-is-refused\=')
put the fused token at the very end of the query, so only the
end-of-string site (MAJOR-R2-1) was ever exercised; deleting the
whitespace-boundary check left the full suite green. This test puts the
fused token in a NON-terminal position, followed by another search term,
so the query must be finalized at the whitespace boundary instead --
exercising the other site."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes
           path 2 '(("alpha one" nil 0) ("alpha two" nil 0)))
          (let ((db (sqlite-open path)))
            (sqlite-execute
             db "update col set decks = ?"
             (list (replace-regexp-in-string
                    "JP::Core" "JP (Core 2k)"
                    (caar (sqlite-select db "select decks from col")))))
            (sqlite-close db))
          (emacs-anki-elisp-test--searching path
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search"
                           '((query . "deck:\"JP (Core 2k)\"(alpha) beta")))
                          :type 'emacs-anki-unsupported)))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-search-nid-or-chain-with-parens-is-refused ()
  "MAJOR-1 (round-1 review): `nid:(1) OR nid:(2)\=' must refuse by name,
the same as a lone `nid:(1)\=' already does.  The OR-chain fast path
\(`emacs-anki-elisp--compile-nid-or-chain\=') used to run ahead of the
ordinary paren refusal and silently compile it to `c.nid in (0, 0)\=' --
wrapping the same refused term in `OR\=' made the refusal disappear."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("n1" nil 0)))
          (emacs-anki-elisp-test--searching path
            (should-error (emacs-anki-elisp-dispatch
                           "browser_search"
                           '((query . "nid:(1) OR nid:(2)")))
                          :type 'emacs-anki-unsupported)))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-notes-info-shape-matches-the-bridge ()
  "`notes_info\=' reports fields (with each one's order), tags and the
notetype name for every requested id, in the shape
`emacs-anki--org-sync-notes-info-fields' reads (CRITICAL-R9-1: this is
the other RPC `emacs-anki--org-sync-batch-fetch-import-hashes' needs,
alongside `browser_search', to re-fetch a note's real Anki-side hash
under this backend; without it the batch prefetch silently gets nothing
back and the M6 conflict check treats an unchanged note as an
unresolvable conflict forever)."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("front text" ("kanji") 0)))
          (emacs-anki-elisp-test--searching path
            (let* ((id (alist-get 'noteId
                                  (car (alist-get 'rows (emacs-anki-elisp-dispatch
                                                         "browser_search" '((query . "")))))))
                   (rows (emacs-anki-elisp-dispatch "notes_info" `((notes . (,id))))))
              (should (= (length rows) 1))
              (let* ((row (car rows))
                     (fields (alist-get 'fields row)))
                (should (equal (alist-get 'noteId row) id))
                (should (equal (alist-get 'modelName row) "Basic"))
                (should (equal (alist-get 'tags row) '("kanji")))
                (should (equal (alist-get 'value (alist-get 'Front fields)) "front text"))
                (should (equal (alist-get 'order (alist-get 'Front fields)) 0))
                (should (equal (alist-get 'value (alist-get 'Back fields)) "back"))
                (should (equal (alist-get 'order (alist-get 'Back fields)) 1))
                ;; MAJOR-R10-3: the bridge's own `notes_info' row
                ;; (scripts/emacs_anki_bridge.py) always carries a fifth
                ;; key, `cards' -- every card id belonging to the note --
                ;; alongside noteId/modelName/tags/fields.  Missing it here
                ;; does not look like a shape mismatch by itself (this
                ;; single-card fixture happens to give the note the same id
                ;; as its one card), so it is asserted for explicitly.
                (should (equal (alist-get 'cards row) (list id)))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-notes-info-cards-lists-every-card-of-a-multi-card-note ()
  "MAJOR-R10-3 (reviewer probe-b-notesinfo.el, scenario B1): a note with
MORE than one card -- the shape a cloze or a conditional note type gives
--  must report every one of its card ids in `notes_info's `cards',
sorted the same way the note id equalling its single card's id in every
other test here cannot tell apart from `cards' being silently omitted
or truncated to one."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("front text" nil 0)))
          (let* ((db (sqlite-open path))
                 (note-id (caar (sqlite-select db "select id from notes"))))
            (sqlite-execute
             db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,\
factor,reps,lapses,left,odue,odid,flags,data) values \
(?,?,2,1,0,-1,0,0,0,0,2500,0,0,0,0,0,0,'')"
             (list (+ note-id 500000) note-id))
            (sqlite-close db)
            (emacs-anki-elisp-test--searching path
              (let* ((row (car (emacs-anki-elisp-dispatch
                                "notes_info" `((notes . (,note-id))))))
                     (cards (sort (copy-sequence (alist-get 'cards row)) #'<)))
                (should (equal cards (sort (list note-id (+ note-id 500000)) #'<))))))
          )
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-connect-notes-info-reports-real-cards-not-an-empty-list ()
  "MAJOR-R10-3 (reviewer probe-f.el): `notes_info' being registered as
implemented lets `emacs-anki-backend-supports-p' answer non-nil for it,
which lets `emacs-anki-connect--serve's pre-dispatch gate stop refusing
AnkiConnect's `notesInfo' against the pure Emacs backend -- so a missing
`cards' key here does not surface as a clean refusal any more, it
surfaces as AnkiConnect silently telling a caller like Yomitan a real
note has NO cards at all.  Runs through `emacs-anki-connect--serve'
itself, the same entry point a real AnkiConnect client reaches, not
`emacs-anki-elisp--notes-info' directly."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("front text" nil 0)))
          (let* ((db (sqlite-open path))
                 (note-id (caar (sqlite-select db "select id from notes"))))
            (sqlite-execute
             db "insert into cards (id,nid,did,ord,mod,usn,type,queue,due,ivl,\
factor,reps,lapses,left,odue,odid,flags,data) values \
(?,?,2,1,0,-1,0,0,0,0,2500,0,0,0,0,0,0,'')"
             (list (+ note-id 500000) note-id))
            (sqlite-close db)
            (emacs-anki-elisp-test--searching path
              (let* ((emacs-anki-backend 'emacs-anki)
                     (reply (emacs-anki-connect--serve
                             "notesInfo" `((notes . (,note-id)))))
                     (cards (sort (append (alist-get 'cards (aref reply 0)) nil) #'<)))
                (should (equal cards (sort (list note-id (+ note-id 500000)) #'<))))))
          )
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-notes-info-answers-nil-at-an-unresolvable-id ()
  "An id nothing holds answers nil at that position, not an error and not
a shorter list -- `emacs-anki--org-sync-batch-fetch-import-hashes' walks
the reply positionally against the ids it asked for, and a shifted or
dropped position would silently stamp the wrong note's hash onto a
different heading."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-notes path 2 '(("only" nil 0)))
          (emacs-anki-elisp-test--searching path
            (let* ((id (alist-get 'noteId
                                  (car (alist-get 'rows (emacs-anki-elisp-dispatch
                                                         "browser_search" '((query . "")))))))
                   (rows (emacs-anki-elisp-dispatch
                          "notes_info" `((notes . (999999 ,id))))))
              (should (= (length rows) 2))
              (should (null (nth 0 rows)))
              (should (equal (alist-get 'noteId (nth 1 rows)) id)))))
      (delete-file path))))

(defun emacs-anki-elisp-test--add-revlog (path days-ago-list)
  "Insert one revlog row per entry of DAYS-AGO-LIST into PATH.
`revlog.id' is the review time in epoch milliseconds, which is how a period
window has to be measured."
  (let ((db (sqlite-open path)))
    (dolist (days days-ago-list)
      (sqlite-execute
       db "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) \
values (?,1,-1,3,10,10,2500,1000,1)"
       (list (truncate (* 1000 (- (float-time) (* days 86400)))))))
    (sqlite-close db)))

(ert-deftest emacs-anki-elisp-test-stats-report-honours-the-period ()
  "The period the user chose is the period the report covers.

The bridge passes `period' to Anki, which reports 31 days, 52 weeks or the
whole history.  Ignoring it here would answer a different question than the
one asked and report it as success -- the reader sees a lifetime figure and
believes it is this month\='s."
  (let ((path (emacs-anki-elisp-fixture-make 11)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--add-revlog path '(5 100 500))
          (emacs-anki-elisp-test--searching path
            (let ((month (emacs-anki-elisp-dispatch "stats_report" '((period . 0))))
                  (year (emacs-anki-elisp-dispatch "stats_report" '((period . 1))))
                  (life (emacs-anki-elisp-dispatch "stats_report" '((period . 2)))))
              ;; One review inside 31 days, two inside 52 weeks, three overall.
              (should (string-match-p "of 1<" (concat month "<")))
              (should (string-match-p "of 2<" (concat year "<")))
              (should (string-match-p "of 3<" (concat life "<"))))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-stats-report-labels-days-by-the-collection-day ()
  "The history is headed with an ISO date and split at the collection's day.

It used to head each row with `time-to-days\=', a number like 739914 that no
reader can place, and to split days at local midnight whatever hour the
collection's day begins at."
  (let ((path (emacs-anki-elisp-fixture-make 11))
        (crt (truncate (float-time (encode-time 0 0 4 1 6 2026)))))
    (unwind-protect
        (progn
          (let ((db (sqlite-open path))
                (id 0))
            (sqlite-execute db "update col set crt = ?" (list crt))
            ;; 23:00 on the 1st and 03:30 on the 2nd are one study day.
            (dolist (offset '(68400 84600 90000))
              (cl-incf id)
              (sqlite-execute
               db "insert into revlog (id,cid,usn,ease,ivl,lastIvl,factor,time,type) \
values (?,1,-1,3,10,10,2500,1000,1)"
               (list (* 1000 (+ crt offset id)))))
            (sqlite-close db))
          (emacs-anki-elisp-test--searching path
            (let ((report (emacs-anki-elisp-dispatch "stats_report" '((period . 2)))))
              (should (string-match-p "2026-06-01 █▒" report))
              (should-not (string-match-p "[0-9]\\{5,6\\} " report)))))
      (delete-file path))))

(ert-deftest emacs-anki-elisp-test-unimplemented-and-impossible-read-differently ()
  "A feature that is coming and one that never will say different things.

`emacs-anki-backend--native-cannot' draws that distinction deliberately.  A
user waiting for sync should not be told it is unavailable in the sense that
zip export is."
  (let ((planned (should-error (emacs-anki-elisp-dispatch "plugins_list")
                               :type 'emacs-anki-unsupported))
        (never (should-error (emacs-anki-elisp-dispatch "import_file")
                             :type 'emacs-anki-unsupported)))
    (should (string-match-p "yet" (nth 2 planned)))
    (should-not (string-match-p "yet" (nth 2 never)))))

(defun emacs-anki-elisp-test--write-collection (path &rest rows)
  "Create a schema-11 collection at PATH containing ROWS.

ROWS is a plist of :cards, :notes and :revlog counts.  Rows are written as
already synced (`usn\=' 0); a test that wants unsent local changes sets
`usn\=' to -1 itself, because that is the state being tested rather than the
state a collection is normally in."
  (let ((db (sqlite-open path)))
    (sqlite-execute db "create table col (id integer primary key, crt integer, \
mod integer, scm integer, ver integer, dty integer, usn integer, ls integer, \
conf text, models text, decks text, dconf text, tags text)")
    (sqlite-execute db "create table cards (id integer primary key, nid integer, \
did integer, ord integer, mod integer, usn integer, type integer, queue integer, \
due integer, ivl integer, factor integer, reps integer, lapses integer, \
left integer, odue integer, odid integer, flags integer, data text)")
    (sqlite-execute db "create table notes (id integer primary key, guid text, \
mid integer, mod integer, usn integer, tags text, flds text, sfld integer, \
csum integer, flags integer, data text)")
    (sqlite-execute db "create table revlog (id integer primary key, cid integer, \
usn integer, ease integer, ivl integer, lastIvl integer, factor integer, \
time integer, type integer)")
    (sqlite-execute db "create table graves (usn integer, oid integer, type integer)")
    (sqlite-execute db "insert into col values (1,0,42,7,11,0,0,0,'{}','{}','{}','{}','{}')")
    (dotimes (i (or (plist-get rows :cards) 0))
      (sqlite-execute db (format "insert into cards (id,nid,did,ord,mod,usn,type,\
queue,due,ivl,factor,reps,lapses,left,odue,odid,flags,data) \
values (%d,%d,1,0,0,0,0,0,0,0,2500,0,0,0,0,0,0,'')" (+ 500 i) (+ 500 i))))
    (dotimes (i (or (plist-get rows :notes) 0))
      (sqlite-execute db (format "insert into notes (id,guid,mid,mod,usn,tags,flds,\
sfld,csum,flags,data) values (%d,'g%d',7,0,0,'','f%d',%d,0,0,'')"
                                 (+ 700 i) i i i)))
    (dotimes (i (or (plist-get rows :revlog) 0))
      (sqlite-execute db (format "insert into revlog values (%d,1,0,3,10,10,2500,100,1)"
                                 (+ 900 i))))
    (sqlite-close db)
    path))

(defun emacs-anki-elisp-test--write-schema-11 (path &rest rows)
  "Create a schema-11 collection at PATH with mod 42 and scm 7.

Every table a real collection has, because the code that decides whether a
download would destroy anything reads cards, notes and revlog -- a fixture
missing them tests a shape that cannot exist.  ROWS is passed through to
`emacs-anki-elisp-test--write-collection\='."
  (apply #'emacs-anki-elisp-test--write-collection path rows))

(defun emacs-anki-elisp-test--schema-11-bytes ()
  "Return the bytes of a minimal schema-11 collection."
  (let ((path (make-temp-file "emacs-anki-api" nil ".anki2")))
    (emacs-anki-elisp-test--write-schema-11 path)
    (unwind-protect
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (let ((coding-system-for-read 'binary))
            (insert-file-contents-literally path))
          (buffer-substring-no-properties (point-min) (point-max)))
      (delete-file path))))

;;; Sync

(ert-deftest emacs-anki-elisp-test-sync-is-served ()
  "The three sync APIs are served rather than refused."
  (dolist (api '("sync_login" "sync_start" "sync_run"))
    (should (emacs-anki-elisp-serves-p api))))

(ert-deftest emacs-anki-elisp-test-sync-run-refuses-ankiweb-before-using-credentials ()
  "The AnkiWeb gate stops the sync before the password is put on the wire.

Order matters here, not just outcome: refusing after sending is not refusing.
`refuses-unverified-server' says nothing is sent, and a test that only
checked for an error would pass while the password had already gone."
  (let ((sent nil))
    (let ((emacs-anki-sync-endpoint "https://sync.ankiweb.net/")
          (emacs-anki-sync-ankiweb-verified nil)
          (emacs-anki-elisp-sync--transport
           (lambda (&rest _) (setq sent t) (cons 200 "{}"))))
      (should-error (emacs-anki-elisp-dispatch
                     "sync_run" '((email . "a@b.c") (password . "pw")))
                    :type 'emacs-anki-sync-failed))
    (should-not sent)))

(ert-deftest emacs-anki-elisp-test-sync-run-downloads-when-nothing-is-held ()
  "With no collection yet, the first sync fetches and never pushes.

Contract rule `downloads-before-uploading'.  An upload cannot be undone from
here, and a backend with nothing to offer has nothing worth uploading."
  (let* ((dir (make-temp-file "emacs-anki-sync-api" t))
         (path (expand-file-name "collection.anki2" dir))
         (methods nil)
         (bytes (emacs-anki-elisp-test--schema-11-bytes)))
    (unwind-protect
        (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
              (emacs-anki-collection-path path)
              (emacs-anki-elisp--db nil)
              (emacs-anki-elisp-sync--transport
               (lambda (url _body)
                 (push (file-name-nondirectory url) methods)
                 (cond
                  ((string-suffix-p "hostKey" url) (cons 200 "{\"key\":\"K\"}"))
                  ((string-suffix-p "meta" url)
                   (cons 200 (format "{\"mod\":9,\"scm\":8,\"usn\":0,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                     (truncate (float-time)))))
                  ((string-suffix-p "download" url) (cons 200 bytes))
                  (t (cons 404 "unexpected"))))))
          (emacs-anki-elisp-dispatch "sync_run" '((email . "a@b.c") (password . "pw")))
          (should (member "download" methods))
          (should-not (member "upload" methods))
          (should (file-exists-p path)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-sync-run-names-what-it-cannot-do ()
  "A full sync it cannot resolve is named, rather than guessed at.

Incremental sync is implemented now, so the case left here is the other one:
the schemas differ and both sides hold cards, which means choosing one copy
over the other -- and that is the user\='s decision, not this backend\='s."
  (let* ((dir (make-temp-file "emacs-anki-sync-api" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-schema-11 path :cards 3 :notes 3)
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (lambda (url _body)
                   (cond
                    ((string-suffix-p "hostKey" url) (cons 200 "{\"key\":\"K\"}"))
                    ;; Different schema stamp, with cards on both sides: the
                    ;; case that needs a person to choose.
                    ((string-suffix-p "meta" url)
                     (cons 200 (format "{\"mod\":999,\"scm\":8,\"usn\":0,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                       (truncate (float-time)))))
                    (t (cons 404 "should not be reached"))))))
            (let ((err (should-error
                        (emacs-anki-elisp-dispatch
                         "sync_run" '((email . "a@b.c") (password . "pw")))
                        :type 'emacs-anki-sync-failed)))
              (should (string-match-p "has to be chosen" (format "%s" err))))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-content-is-more-than-cards ()
  "Notes and review history count as content, not just cards.

A download replaces the collection.  Deciding it is safe because there are no
*cards* threw away 300 notes in testing -- a collection mid-import, or one
whose cards were all deleted, holds work that took longer to make than the
cards did."
  (let* ((dir (make-temp-file "emacs-anki-content" t)))
    (unwind-protect
        (dolist (case '((:cards 1) (:notes 1) (:revlog 1)))
          (let ((path (expand-file-name (format "c%s.anki2" (car case)) dir)))
            (apply #'emacs-anki-elisp-test--write-collection path case)
            (let ((emacs-anki-collection-path path)
                  (emacs-anki-elisp--db nil))
              (unwind-protect
                  (should-not (emacs-anki-elisp--collection-empty-p))
                (emacs-anki-elisp-close)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-truly-empty-collection-is-empty ()
  "A collection with nothing in it, and a path with no file, are both empty.
Otherwise the first sync of a new install would refuse to fetch anything."
  (let ((dir (make-temp-file "emacs-anki-content" t)))
    (unwind-protect
        (progn
          (let ((emacs-anki-collection-path (expand-file-name "absent.anki2" dir))
                (emacs-anki-elisp--db nil))
            (should (emacs-anki-elisp--collection-empty-p)))
          (let ((path (expand-file-name "empty.anki2" dir)))
            (emacs-anki-elisp-test--write-collection path)
            (let ((emacs-anki-collection-path path)
                  (emacs-anki-elisp--db nil))
              (unwind-protect
                  (should (emacs-anki-elisp--collection-empty-p))
                (emacs-anki-elisp-close)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-unreadable-collection-is-not-called-empty ()
  "A collection that cannot be read is not reported as having nothing in it.

It was.  `condition-case' turned every failure -- including a desktop Anki
collection at schema 18 -- into \"empty\", which decided a full download,
which replaced it.  For an operation with no undo the answer to \"I cannot
tell\" has to be no."
  (let* ((dir (make-temp-file "emacs-anki-content" t))
         (path (expand-file-name "schema18.anki2" dir)))
    (unwind-protect
        (progn
          (let ((db (sqlite-open path)))
            (sqlite-execute db "create table col (id integer primary key, \
mod integer, scm integer, ver integer, ls integer)")
            (sqlite-execute db "insert into col values (1,42,7,18,0)")
            (sqlite-close db))
          (let ((emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (should-error (emacs-anki-elisp--collection-empty-p))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-sync-refuses-a-collection-it-cannot-read ()
  "Sync stops rather than replacing a collection it could not understand."
  (let* ((dir (make-temp-file "emacs-anki-content" t))
         (path (expand-file-name "schema18.anki2" dir)))
    (unwind-protect
        (progn
          (let ((db (sqlite-open path)))
            (sqlite-execute db "create table col (id integer primary key, \
mod integer, scm integer, ver integer, ls integer)")
            (sqlite-execute db "insert into col values (1,42,7,18,0)")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (lambda (url _b)
                   (cond
                    ((string-suffix-p "hostKey" url) (cons 200 "{\"key\":\"K\"}"))
                    ((string-suffix-p "meta" url)
                     (cons 200 (format "{\"mod\":9,\"scm\":8,\"usn\":0,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                       (truncate (float-time)))))
                    (t (cons 500 "must not be reached"))))))
            (should-error (emacs-anki-elisp-dispatch
                           "sync_run" '((email . "a@b.c") (password . "pw"))))
            ;; And the file is exactly as it was.
            (let ((db (sqlite-open path)))
              (unwind-protect
                  (should (= (caar (sqlite-select db "select ver from col")) 18))
                (sqlite-close db)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-crash-does-not-print-the-password ()
  "No failure inside a sync prints the password.

Emacs prints a backtrace on an unhandled error in batch, and a backtrace
carries every frame's arguments -- which for a login is the password itself.
Measured before this guard: five occurrences in one crash.  The probe script
already defended against exactly this; the path a user runs every day did
not."
  (let* ((script (make-temp-file "emacs-anki-crash" nil ".el"))
         (errfile (make-temp-file "emacs-anki-crash-err"))
         (output nil))
    (unwind-protect
        (progn
          (with-temp-file script
            (insert (format "(add-to-list 'load-path %S)\n"
                            (expand-file-name "lisp" emacs-anki-elisp-test--root)))
            (insert "(require 'emacs-anki-elisp)\n")
            (insert "(require 'emacs-anki-elisp-sync)\n")
            (insert "(setq emacs-anki-sync-endpoint \"http://127.0.0.1:1/\")\n")
            (insert "(setq emacs-anki-elisp-sync--transport\n")
            (insert "      (lambda (&rest _) (error \"transport blew up\")))\n")
            (insert "(emacs-anki-elisp-dispatch \"sync_login\"\n")
            (insert "  '((email . \"victim@example.com\") (password . \"S3cretHunter2\")))\n"))
          ;; Both streams: a backtrace goes to stderr, which is exactly where
          ;; a test capturing only stdout would miss it.
          (setq output
                (with-temp-buffer
                  (call-process (expand-file-name invocation-name
                                                  invocation-directory)
                                nil (list (current-buffer) errfile) nil
                                "-Q" "--batch" "-l" script)
                  (goto-char (point-max))
                  (insert-file-contents errfile)
                  (buffer-string)))
          (should (string-match-p "transport blew up" output))
          (should-not (string-match-p "S3cretHunter2" output)))
      (delete-file script)
      (delete-file errfile))))

;;; Incremental sync: the refusal that keeps it honest

(ert-deftest emacs-anki-elisp-test-pending-local-changes-are-seen ()
  "A row marked as changed here and not yet sent is found, wherever it sits.

Anki writes `usn = -1' on anything changed locally until a sync assigns the
real number.  This backend cannot upload, so that marker is the difference
between a sync that is safe and one that strands work."
  (let ((dir (make-temp-file "emacs-anki-pending" t)))
    (unwind-protect
        (dolist (table '("cards" "notes" "graves"))
          (let ((path (expand-file-name (format "%s.anki2" table) dir)))
            (emacs-anki-elisp-test--write-collection path :cards 2 :notes 2)
            (let ((db (sqlite-open path)))
              ;; A deletion made here is a row in `graves' that no sync has
              ;; taken, so it needs one to exist before it can be marked.
              (when (equal table "graves")
                (sqlite-execute db "insert into graves values (0, 123, 0)"))
              (sqlite-execute db (format "update %s set usn = -1" table))
              (sqlite-close db))
            (let ((emacs-anki-collection-path path)
                  (emacs-anki-elisp--db nil))
              (unwind-protect
                  (should (emacs-anki-elisp--pending-local-changes-p))
                (emacs-anki-elisp-close)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-synced-collection-has-nothing-pending ()
  "A collection whose rows all carry a server number has nothing to send."
  (let* ((dir (make-temp-file "emacs-anki-pending" t))
         (path (expand-file-name "clean.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 2 :notes 2 :revlog 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 5")
            (sqlite-execute db "update notes set usn = 5")
            (sqlite-close db))
          (let ((emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (unwind-protect
                (should-not (emacs-anki-elisp--pending-local-changes-p))
              (emacs-anki-elisp-close))))
      (delete-directory dir t))))

;; `sync-refuses-to-strand-local-changes' lived here.  It asserted that every
;; sync refuses while anything is unsent, which was right while this backend
;; could only download and is wrong now that it can send.  The rule it pinned
;; is superseded in docs/requirements/2026-09-14-sync-upload.allium, and the
;; half of it that survives -- a download still discards -- is pinned by
;; `a-download-that-would-discard-still-refuses' below.

(defun emacs-anki-elisp-test--incremental-transport (&optional chunks bad-sanity)
  "Return a transport that plays a whole incremental exchange.
CHUNKS is a list of chunk reply bodies, served in order.  BAD-SANITY makes
the server disagree about the counts."
  (let ((remaining (or chunks (list "{\"done\":true}"))))
    (lambda (url _body)
      (let ((method (file-name-nondirectory url)))
        (cons 200
              (pcase method
                ("hostKey" "{\"key\":\"K\"}")
                ("meta" (format "{\"mod\":999,\"scm\":7,\"usn\":4,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                (truncate (float-time))))
                ("start" "{\"cards\":[],\"decks\":[],\"notes\":[]}")
                ("applyGraves" "null")
                ("applyChanges" "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}")
                ("chunk" (or (pop remaining) "{\"done\":true}"))
                ("applyChunk" "null")
                ("sanityCheck2"
                 (if bad-sanity
                     "{\"status\":\"bad\",\"c\":[[0,0,0],9,9,0,0,1,1,1],\"s\":[[0,0,0],1,1,0,0,1,1,1]}"
                   "{\"status\":\"ok\",\"c\":null,\"s\":null}"))
                ("finish" "1789313154849")
                (_ "null")))))))

(ert-deftest emacs-anki-elisp-test-incremental-sync-pulls-what-the-server-has ()
  "An incremental sync writes the server's rows into the local collection.

This is what the whole plan is for: the collection ends up current without
being downloaded again, and without the local copy being thrown away."
  (let* ((dir (make-temp-file "emacs-anki-incr" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--incremental-transport
                  (list (concat "{\"done\":false,\"cards\":[[900,901,1,0,0,4,0,0,0,0,2500,0,0,0,0,0,0,\"\"]],"
                                "\"notes\":[[901,\"g901\",7,0,4,\"\",\"pulled front\\u001fback\",\"\",\"\",0,\"\"]]}")
                        "{\"done\":true}"))))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should (equal (alist-get 'status reply) "synced")))
            (emacs-anki-elisp-close))
          ;; The server's note is here, with its fields intact.
          (let ((db (sqlite-open path)))
            (unwind-protect
                (progn
                  (should (= (caar (sqlite-select db "select count(*) from notes")) 2))
                  (should (equal (caar (sqlite-select
                                        db "select sfld from notes where id = 901"))
                                 "pulled front"))
                  ;; And the stamps came from the server.
                  (should (= (caar (sqlite-select db "select ls from col")) 1789313154849))
                  (should (= (caar (sqlite-select db "select usn from col")) 5)))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-incremental-sync-asks-until-the-server-is-done ()
  "Chunks are requested until the server says it has finished sending.
Stopping at the first would leave a collection silently missing whatever the
server had not got to yet."
  (let* ((dir (make-temp-file "emacs-anki-incr" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path)
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--incremental-transport
                  (list "{\"done\":false,\"notes\":[[1,\"g1\",7,0,4,\"\",\"one\",\"\",\"\",0,\"\"]]}"
                        "{\"done\":false,\"notes\":[[2,\"g2\",7,0,4,\"\",\"two\",\"\",\"\",0,\"\"]]}"
                        "{\"done\":true,\"notes\":[[3,\"g3\",7,0,4,\"\",\"three\",\"\",\"\",0,\"\"]]}"))))
            (emacs-anki-elisp-dispatch "sync_run" '((email . "a@b.c") (password . "pw")))
            (emacs-anki-elisp-close))
          (let ((db (sqlite-open path)))
            (unwind-protect
                (should (= (caar (sqlite-select db "select count(*) from notes")) 3))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-bad-sanity-check-changes-nothing ()
  "When the server disagrees about the counts, the collection is left alone.

Everything written during the sync is rolled back, so the collection is still
the one the user had rather than a half-merged one."
  (let* ((dir (make-temp-file "emacs-anki-incr" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :notes 1)
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--incremental-transport
                  (list "{\"done\":true,\"notes\":[[77,\"g77\",7,0,4,\"\",\"should vanish\",\"\",\"\",0,\"\"]]}")
                  :bad)))
            (let ((err (should-error (emacs-anki-elisp-dispatch
                                      "sync_run" '((email . "a@b.c") (password . "pw")))
                                     :type 'emacs-anki-sync-failed)))
              (should (string-match-p "full download" (format "%s" err))))
            (emacs-anki-elisp-close))
          (let ((db (sqlite-open path)))
            (unwind-protect
                (progn
                  (should (= (caar (sqlite-select db "select count(*) from notes")) 1))
                  (should-not (caar (sqlite-select
                                     db "select id from notes where id = 77"))))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-server-that-never-finishes-is-stopped ()
  "A server that keeps saying it has more never hangs the sync.

`done' arriving false for ever -- a bug on the other end, a proxy repeating a
cached reply -- would otherwise loop without limit, inside an open
transaction, growing the collection until something else broke."
  (let* ((dir (make-temp-file "emacs-anki-runaway" t))
         (path (expand-file-name "collection.anki2" dir))
         (asked 0))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path)
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (lambda (url _body)
                   (let ((method (file-name-nondirectory url)))
                     (when (equal method "chunk") (cl-incf asked))
                     (cons 200
                           (pcase method
                             ("hostKey" "{\"key\":\"K\"}")
                             ("meta" (format "{\"mod\":999,\"scm\":7,\"usn\":4,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                             (truncate (float-time))))
                             ("start" "{\"cards\":[],\"decks\":[],\"notes\":[]}")
                             ("applyChanges" "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}")
                             ;; Never done.
                             ("chunk" "{\"done\":false}")
                             (_ "null")))))))
            (let ((err (should-error (emacs-anki-elisp-dispatch
                                      "sync_run" '((email . "a@b.c") (password . "pw")))
                                     :type 'emacs-anki-sync-failed)))
              (should (string-match-p "never said it was done" (format "%s" err))))
            (should (<= asked (1+ emacs-anki-elisp-sync-chunk-limit)))
            (emacs-anki-elisp-close)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-chunks-are-fetched-before-the-write-lock ()
  "The collection is not held locked while chunks are downloaded.

Every request inside the transaction is time the user's collection cannot be
written by anything else, and a chunk download is the unbounded part of a
sync.  They are collected first; the transaction covers applying them."
  (let* ((dir (make-temp-file "emacs-anki-lock" t))
         (path (expand-file-name "collection.anki2" dir))
         (in-transaction nil)
         (chunk-during-transaction nil))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path)
          (cl-letf* ((real-tx (symbol-function 'emacs-anki-elisp-db-transaction))
                     ((symbol-function 'emacs-anki-elisp-db-transaction)
                      (lambda (db thunk)
                        (setq in-transaction t)
                        (unwind-protect (funcall real-tx db thunk)
                          (setq in-transaction nil)))))
            (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                  (emacs-anki-collection-path path)
                  (emacs-anki-elisp--db nil)
                  (emacs-anki-elisp-sync--transport
                   (lambda (url _body)
                     (let ((method (file-name-nondirectory url)))
                       (when (and (equal method "chunk") in-transaction)
                         (setq chunk-during-transaction t))
                       (cons 200
                             (pcase method
                               ("hostKey" "{\"key\":\"K\"}")
                               ("meta" (format "{\"mod\":999,\"scm\":7,\"usn\":4,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                               (truncate (float-time))))
                               ("start" "{\"cards\":[],\"decks\":[],\"notes\":[]}")
                               ("applyChanges" "{\"models\":[],\"decks\":[[],[]],\"tags\":[]}")
                               ("chunk" "{\"done\":true,\"notes\":[[5,\"g5\",7,0,4,\"\",\"x\",\"\",\"\",0,\"\"]]}")
                               ("sanityCheck2" "{\"status\":\"ok\",\"c\":null,\"s\":null}")
                               ("finish" "1789313154849")
                               (_ "null")))))))
              (emacs-anki-elisp-dispatch "sync_run" '((email . "a@b.c") (password . "pw")))
              (emacs-anki-elisp-close)))
          (should-not chunk-during-transaction)
          ;; And the note still arrived.
          (let ((db (sqlite-open path)))
            (unwind-protect
                (should (= (caar (sqlite-select db "select count(*) from notes")) 1))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-deletions-alone-are-still-not-nothing ()
  "A collection holding only unsent deletions is still not safe to download.

Emptiness counts cards, notes and review history -- not deletions -- so a
collection whose content was all deleted locally reads as empty and is
offered a full download.  The deletions would go with the file.

This began as a test that such a collection could not be synced at all.  An
incremental sync carries deletions now; a download still discards them, so
that is where the refusal stayed."
  (let* ((dir (make-temp-file "emacs-anki-graves" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "insert into graves (usn, oid, type) values (-1, 123, 0)")
            (sqlite-close db))
          (let ((emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil))
            (unwind-protect
                (progn
                  (should (emacs-anki-elisp--collection-empty-p))
                  (should (= (emacs-anki-elisp--pending-local-changes-p) 1)))
              (emacs-anki-elisp-close))))
      (delete-directory dir t))))

;; `the-sync-refusal-accounts-for-studying' lived here.  It pinned the wording
;; of a refusal that no longer happens: a collection with unsent rows is now
;; synced rather than refused.  What it was really about -- that studying
;; must not leave the collection stranded -- is pinned by
;; `incremental-sync-sends-what-has-not-been-sent'.

(defun emacs-anki-elisp-test--recording-incremental (bodies)
  "Return a transport playing an incremental exchange, recording into BODIES.
BODIES is a cons cell whose car collects (METHOD . BODY) in order."
  (let ((inner (emacs-anki-elisp-test--incremental-transport)))
    (lambda (url body)
      (push (cons (file-name-nondirectory url) body) (car bodies))
      (funcall inner url body))))

(ert-deftest emacs-anki-elisp-test-incremental-sync-sends-what-has-not-been-sent ()
  "An incremental sync uploads the rows no server has, and marks them sent.

This is the whole point of the upload half.  Before it, a collection that had
been studied in Emacs could not be synced at all; the guard that said so is
now narrowed to the one path that still discards."
  (let* ((dir (make-temp-file "emacs-anki-up" t))
         (path (expand-file-name "collection.anki2" dir))
         (bodies (cons nil nil)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1 :revlog 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = -1")
            (sqlite-execute db "update notes set usn = -1")
            (sqlite-execute db "update revlog set usn = -1")
            (sqlite-execute db "insert into graves (usn, oid, type) values (-1, 77, 1)")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--recording-incremental bodies)))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should (equal (alist-get 'status reply) "synced"))
              (should (= (alist-get 'sent reply) 3)))
            (emacs-anki-elisp-close))
          (let* ((sent (nreverse (car bodies)))
                 (decode (lambda (b)
                           (if (and b (emacs-anki-elisp-sync--zstd-magic-p b))
                               (emacs-anki-elisp-sync--zstd-decompress b)
                             b)))
                 (chunk (funcall decode (cdr (assoc "applyChunk" sent))))
                 (graves (funcall decode (cdr (assoc "applyGraves" sent)))))
            ;; The rows went up, carrying the server's number rather than -1.
            (should (string-match-p "\"cards\":\\[\\[500," chunk))
            (should (string-match-p "\"notes\":\\[\\[700," chunk))
            (should (string-match-p "\"revlog\":\\[\\[900," chunk))
            (should (string-match-p "\"done\":true" chunk))
            (should-not (string-match-p "-1" chunk))
            ;; And so did the deletion.
            (should (string-match-p "\"notes\":\\[77\\]" graves))
            ;; Media is a separate exchange this backend does not make, so a
            ;; note referencing an image travels as text and the file does not
            ;; travel at all.  Asserted on the requests rather than left as a
            ;; sentence in the README.
            (dolist (call sent)
              (should-not (string-match-p "msync\\|media" (car call)))))
          (let ((db (sqlite-open path)))
            (unwind-protect
                (dolist (table '("cards" "notes" "revlog" "graves"))
                  (should (= (caar (sqlite-select
                                    db (format "select usn from %s" table)))
                             4)))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-nothing-to-send-still-says-done ()
  "A collection with nothing unsent still tells the server it has finished.

Skipping the step is how a protocol stops matching the one on the other end,
and `applyChunk' is where the server stops waiting."
  (let* ((dir (make-temp-file "emacs-anki-up" t))
         (path (expand-file-name "collection.anki2" dir))
         (bodies (cons nil nil)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--recording-incremental bodies)))
            (should (= (alist-get 'sent (emacs-anki-elisp-dispatch
                                         "sync_run"
                                         '((email . "a@b.c") (password . "pw"))))
                       0))
            (emacs-anki-elisp-close))
          (let ((sent (nreverse (car bodies))))
            (should (string-match-p "\"done\":true" (cdr (assoc "applyChunk" sent))))
            ;; Nothing to delete, so the step for deletions is not made at all.
            (should-not (assoc "applyGraves" sent))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-download-that-would-discard-still-refuses ()
  "A full download is still refused while the collection holds unsent rows.

A download replaces the file, and rows that reached nobody go with it.  The
guard did not disappear when uploading arrived; it moved onto the one path
where it is still true.  A collection holding only deletions is the case that
makes this more than theory: it counts as empty, so it is exactly the one a
download is offered for."
  (let* ((dir (make-temp-file "emacs-anki-discard" t))
         (path (expand-file-name "collection.anki2" dir))
         (sent nil))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "insert into graves (usn, oid, type) values (-1, 5, 1)")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (lambda (url body)
                   (let ((method (file-name-nondirectory url)))
                     (unless (member method '("hostKey" "meta"))
                       (setq sent t))
                     (ignore body)
                     (cons 200
                           (pcase method
                             ("hostKey" "{\"key\":\"K\"}")
                             ;; A different schema time, so the decision is a
                             ;; full download.
                             ("meta" (format "{\"mod\":999,\"scm\":12345,\"usn\":4,\"ts\":%d,\"msg\":\"\",\"cont\":true,\"empty\":false,\"media_usn\":0}"
                                             (truncate (float-time))))
                             (_ "null")))))))
            (let ((err (should-error (emacs-anki-elisp-dispatch
                                      "sync_run" '((email . "a@b.c") (password . "pw")))
                                     :type 'emacs-anki-sync-failed)))
              (should (string-match-p "1 row" (format "%s" err))))
            (should-not sent)
            (emacs-anki-elisp-close)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-failed-stamp-leaves-the-rows-unsent ()
  "If the sync cannot finish, every row it meant to send is still unsent.

That is the safe direction to fail in: the next sync carries them again and
the server merges by id, so a resend is not a duplicate.  A row marked sent
by a sync that did not finish is a row no later sync will ever look at."
  (let* ((dir (make-temp-file "emacs-anki-up" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = -1")
            (sqlite-execute db "update notes set usn = -1")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--incremental-transport nil t)))
            (should-error (emacs-anki-elisp-dispatch
                           "sync_run" '((email . "a@b.c") (password . "pw")))
                          :type 'emacs-anki-sync-failed)
            (emacs-anki-elisp-close))
          (let ((db (sqlite-open path)))
            (unwind-protect
                (progn
                  (should (= (caar (sqlite-select db "select usn from cards")) -1))
                  (should (= (caar (sqlite-select db "select usn from notes")) -1)))
              (sqlite-close db))))
      (delete-directory dir t))))

(defun emacs-anki-elisp-test--multipart-payload (body)
  "Return the `data' part of multipart BODY, as bytes."
  (let* ((marker "application/octet-stream\r\n\r\n")
         (start (+ (string-search marker body) (length marker)))
         (end (string-search "\r\n--Anki-sync-boundary--" body start)))
    (substring body start end)))

(defun emacs-anki-elisp-test--media-archive ()
  "Return the archive Anki's own sync server sent, as bytes."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally
     (expand-file-name "test/data/media-download.zip"
                       emacs-anki-elisp-test--root))
    (buffer-string)))

(defun emacs-anki-elisp-test--media-transport (&rest options)
  "Return a transport playing a collection sync and then a media one.

OPTIONS carries `:changes', the triples `mediaChanges' answers with, and
`:sanity', what `mediaSanity' says.  The archive served is the real one."
  (let ((inner (emacs-anki-elisp-test--incremental-transport))
        (served nil))
    (lambda (url body)
      (let ((method (file-name-nondirectory url)))
        (cond
         ((not (string-match-p "/msync/" url)) (funcall inner url body))
         ((equal method "begin")
          (cons 200 "{\"data\":{\"usn\":9,\"sk\":\"K\"},\"err\":\"\"}"))
         ((equal method "mediaChanges")
          ;; Answered once; an empty list afterwards ends the loop.
          (if served
              (cons 200 "{\"data\":[],\"err\":\"\"}")
            (setq served t)
            ;; Vectors inside as well as out: `json-serialize' reads a list
            ;; as an alist and demands symbol keys, so a change written as a
            ;; list fails on its own filename.
            ;; Vectors inside as well as out: `json-serialize' reads a list
            ;; as an alist and demands symbol keys, so a change written as a
            ;; list fails on its own filename.  And `:null-object nil' so a
            ;; deletion goes out as the `null' the server really sends rather
            ;; than as an empty array that happens to parse back the same.
            (cons 200 (json-serialize
                       `((data . ,(vconcat
                                   (mapcar #'vconcat
                                           (plist-get options :changes))))
                         (err . ""))
                       :null-object nil))))
         ((equal method "downloadFiles")
          (cons 200 (emacs-anki-elisp-test--media-archive)))
         ((equal method "uploadChanges")
          (push body (car (or (plist-get options :uploads) (list nil))))
          (cons 200 "{\"data\":[1,11],\"err\":\"\"}"))
         ((equal method "mediaSanity")
          (cons 200 (format "{\"data\":\"%s\",\"err\":\"\"}"
                            (or (plist-get options :sanity) "OK"))))
         (t (cons 200 "{\"data\":null,\"err\":\"\"}")))))))

(defun emacs-anki-elisp-test--archive-checksums ()
  "Return the real filenames in the fixture archive and their checksums."
  (let* ((entries (emacs-anki-elisp-zip-entries
                   (emacs-anki-elisp-test--media-archive)))
         (meta (json-parse-string (cdr (assoc "_meta" entries))
                                  :object-type 'alist)))
    ;; Computed from the archive rather than written down, so the test cannot
    ;; drift away from the fixture it is about.
    (mapcar (lambda (pair)
              (let ((name (cdr pair))
                    (bytes (cdr (assoc (symbol-name (car pair)) entries))))
                (list name (secure-hash 'sha1 bytes))))
            meta)))

(ert-deftest emacs-anki-elisp-test-media-arrives-after-the-collection ()
  "A sync brings the media down and says how many files came.

The files land in the folder the frontend already resolves, so a card that
references one displays it."
  (let* ((dir (make-temp-file "emacs-anki-media-sync" t))
         (path (expand-file-name "collection.anki2" dir))
         (checksums (emacs-anki-elisp-test--archive-checksums)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--media-transport
                  :changes (list (list (nth 0 (nth 0 checksums)) 8
                                       (nth 1 (nth 0 checksums)))
                                 (list (nth 0 (nth 1 checksums)) 9
                                       (nth 1 (nth 1 checksums)))))))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should (equal (alist-get 'status reply) "synced"))
              (should (= (alist-get 'mediaDownloaded reply) 2))
              (should-not (alist-get 'mediaError reply)))
            (emacs-anki-elisp-close))
          (let ((media-dir (expand-file-name "collection.media" dir)))
            (should (file-directory-p media-dir))
            (should (file-exists-p (expand-file-name "pic.png" media-dir)))
            ;; The bytes, not just the name: a reader that drops the last byte
            ;; of every entry passes "the file exists".
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally
               (expand-file-name "pic.png" media-dir))
              (should (= (length (buffer-string)) 75))
              (should (equal (append (substring (buffer-string) 0 4) nil)
                             '(137 80 78 71))))))
      (delete-directory dir t))))

(defun emacs-anki-elisp-test--capped-media-bytes (name)
  "Return the bytes the capped server holds under NAME."
  (encode-coding-string (concat "contents of " name) 'utf-8))

(defun emacs-anki-elisp-test--capped-media-transport (names cap requests &optional missing)
  "Return a transport for a server holding the media NAMES and capping archives.
A `downloadFiles' answer holds the first CAP of the requested names the server
has, as when its archive, which it stops filling at a size, holds only some of
what was asked for.  MISSING names the ones it no longer has.  The names asked
for in each request are pushed onto the list in REQUESTS, a cons cell."
  (let ((inner (emacs-anki-elisp-test--incremental-transport))
        (served nil))
    (lambda (url body)
      (let ((method (file-name-nondirectory url)))
        (cond
         ((not (string-match-p "/msync/" url)) (funcall inner url body))
         ((equal method "begin") (cons 200 "{\"data\":{\"usn\":9,\"sk\":\"K\"},\"err\":\"\"}"))
         ((equal method "mediaChanges")
          (if served
              (cons 200 "{\"data\":[],\"err\":\"\"}")
            (setq served t)
            (cons 200 (json-serialize
                       `((data . ,(vconcat
                                   (cl-loop for name in names for usn from 1
                                            collect (vector name usn
                                                            (secure-hash 'sha1 (emacs-anki-elisp-test--capped-media-bytes name))))))
                         (err . ""))))))
         ((equal method "downloadFiles")
          (let* ((asked (append (alist-get 'files
                                           (json-parse-string
                                            (emacs-anki-elisp-test--multipart-payload body)
                                            :object-type 'alist))
                                nil))
                 (held (seq-take (seq-remove (lambda (name) (member name missing)) asked) cap)))
            (push asked (car requests))
            (cons 200 (emacs-anki-elisp-zip-write
                       (append (cl-loop for name in held for index from 0
                                        collect (cons (number-to-string index)
                                                      (emacs-anki-elisp-test--capped-media-bytes name)))
                               (list (cons "_meta"
                                           (encode-coding-string
                                            (json-serialize
                                             (cl-loop for name in held for index from 0
                                                      collect (cons (intern (number-to-string index)) name)))
                                            'utf-8))))))))
         ((equal method "mediaSanity") (cons 200 "{\"data\":\"OK\",\"err\":\"\"}"))
         (t (cons 200 "{\"data\":null,\"err\":\"\"}")))))))

(defun emacs-anki-elisp-test--sync-capped-media (names cap &optional missing)
  "Sync a collection whose server holds NAMES with archives capped at CAP files.
Return (REPLY REQUESTS FILES): the sync's reply, the names asked for by each
`downloadFiles' request in order, and the media files that ended up on disk,
each as (NAME . BYTES).  MISSING names files the server no longer has."
  (let* ((dir (make-temp-file "emacs-anki-media-cap" t))
         (path (expand-file-name "collection.anki2" dir))
         (requests (list nil))
         reply)
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--capped-media-transport names cap requests missing)))
            (setq reply (emacs-anki-elisp-dispatch
                         "sync_run" '((email . "a@b.c") (password . "pw"))))
            (emacs-anki-elisp-close))
          (list reply (reverse (car requests))
                (let ((media-dir (expand-file-name "collection.media" dir)))
                  (and (file-directory-p media-dir)
                       (sort (cl-loop for file in (directory-files media-dir nil "\\`[^.]")
                                      collect (cons file
                                                    (with-temp-buffer
                                                      (set-buffer-multibyte nil)
                                                      (insert-file-contents-literally
                                                       (expand-file-name file media-dir))
                                                      (buffer-string))))
                             (lambda (a b) (string< (car a) (car b))))))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-media-download-converges-when-the-server-caps-its-archives ()
  "A server fills an archive up to a size and leaves out what does not fit.
Asked for twenty-five files it sent seven.  The sync must ask again for the
ones that did not come, and only those, until it has them all: dropping the
whole batch left them out for good and made the sanity check fail on every
sync."
  (let* ((names (cl-loop for n from 1 to 60 collect (format "f%02d.png" n)))
         (outcome (emacs-anki-elisp-test--sync-capped-media names 7)))
    (should-not (alist-get 'mediaError (nth 0 outcome)))
    (should (= (alist-get 'mediaDownloaded (nth 0 outcome)) 60))
    (should (equal (nth 2 outcome)
                   (mapcar (lambda (name) (cons name (emacs-anki-elisp-test--capped-media-bytes name)))
                           names)))
    ;; Nothing fetched twice: each request starts at the first name still missing.
    (let ((requests (nth 1 outcome)) (got nil))
      (should (= (length requests) 9))
      (dolist (request requests)
        (should-not (cl-intersection request got :test #'equal))
        (setq got (append (seq-take request 7) got))))))

(ert-deftest emacs-anki-elisp-test-media-download-stops-asking-for-what-the-server-no-longer-has ()
  "A file the server was asked for and did not send, over and over, is given up.
The ones it can send all arrive, and the sync does not loop on the others."
  (let* ((names (cl-loop for n from 1 to 30 collect (format "f%02d.png" n)))
         (missing '("f03.png" "f04.png"))
         (outcome (emacs-anki-elisp-test--sync-capped-media names 100 missing)))
    (should (= (alist-get 'mediaDownloaded (nth 0 outcome)) 28))
    (should (equal (mapcar #'car (nth 2 outcome))
                   (seq-remove (lambda (name) (member name missing)) names)))
    (should (= (length (nth 1 outcome)) 3))
    (should (equal (car (last (nth 1 outcome))) missing))))

(ert-deftest emacs-anki-elisp-test-media-download-ends-when-an-archive-holds-nothing-asked-for ()
  (let* ((names (cl-loop for n from 1 to 60 collect (format "f%02d.png" n)))
         (outcome (emacs-anki-elisp-test--sync-capped-media names 0)))
    (should (= (alist-get 'mediaDownloaded (nth 0 outcome)) 0))
    (should-not (nth 2 outcome))
    (should (= (length (nth 1 outcome)) 3))))

(ert-deftest emacs-anki-elisp-test-media-deletions-are-applied ()
  "A file the server reports as deleted stops being here."
  (let* ((dir (make-temp-file "emacs-anki-media-del" t))
         (path (expand-file-name "collection.anki2" dir))
         (media-dir (expand-file-name "collection.media" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (make-directory media-dir t)
          (with-temp-file (expand-file-name "old.png" media-dir) (insert "stale"))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--media-transport
                  :changes (list (list "old.png" 9 nil)))))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should (= (alist-get 'mediaRemoved reply) 1)))
            (emacs-anki-elisp-close))
          (should-not (file-exists-p (expand-file-name "old.png" media-dir))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-media-failure-leaves-the-collection-synced ()
  "Media failing does not undo a collection sync that worked.

Losing a review is losing study history; a missing image is a card with a gap
in it.  They are not the same loss and do not share an outcome."
  (let* ((dir (make-temp-file "emacs-anki-media-fail" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let* ((inner (emacs-anki-elisp-test--incremental-transport))
                 (emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                 (emacs-anki-collection-path path)
                 (emacs-anki-elisp--db nil)
                 (emacs-anki-elisp-sync--transport
                  (lambda (url body)
                    (if (string-match-p "/msync/" url)
                        (cons 200 "{\"err\":\"media db locked\"}")
                      (funcall inner url body)))))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should (equal (alist-get 'status reply) "synced"))
              (should (string-match-p "media db locked"
                                      (alist-get 'mediaError reply))))
            (emacs-anki-elisp-close))
          ;; The collection sync really did land.
          (let ((db (sqlite-open path)))
            (unwind-protect
                (should (= (caar (sqlite-select db "select ls from col"))
                           1789313154849))
              (sqlite-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-failed-collection-sync-tries-no-media ()
  "When the collection sync fails, no media call is made at all.

Which files are needed is a question about a collection whose state is now
unknown."
  (let* ((dir (make-temp-file "emacs-anki-media-skip" t))
         (path (expand-file-name "collection.anki2" dir))
         (media-called nil))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let* ((inner (emacs-anki-elisp-test--incremental-transport nil t))
                 (emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                 (emacs-anki-collection-path path)
                 (emacs-anki-elisp--db nil)
                 (emacs-anki-elisp-sync--transport
                  (lambda (url body)
                    (when (string-match-p "/msync/" url) (setq media-called t))
                    (funcall inner url body))))
            (should-error (emacs-anki-elisp-dispatch
                           "sync_run" '((email . "a@b.c") (password . "pw")))
                          :type 'emacs-anki-sync-failed)
            (should-not media-called)
            (emacs-anki-elisp-close)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-bad-media-check-clears-the-record ()
  "A sanity check the server calls bad rebuilds the local media record.

The record is this backend's bookkeeping about what it holds.  When the
server disagrees, the bookkeeping is what is wrong, and the next sync
rebuilds it from the server rather than from the same wrong numbers."
  (let* ((dir (make-temp-file "emacs-anki-media-sanity" t))
         (path (expand-file-name "collection.anki2" dir))
         (checksums (emacs-anki-elisp-test--archive-checksums)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--media-transport
                  :changes (list (list (nth 0 (nth 0 checksums)) 8
                                       (nth 1 (nth 0 checksums))))
                  :sanity "mediaSanity")))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should (equal (alist-get 'status reply) "synced"))
              (should (string-match-p "rebuilt" (alist-get 'mediaError reply))))
            (emacs-anki-elisp-close))
          ;; The record was cleared; the files themselves were left alone.
          (let ((record (sqlite-open (expand-file-name "collection.media.db2" dir))))
            (unwind-protect
                (progn
                  (should (= (caar (sqlite-select record "select count(*) from media")) 0))
                  (should (= (caar (sqlite-select record "select lastUsn from meta")) 0)))
              (sqlite-close record)))
          (should (file-exists-p
                   (expand-file-name (concat "collection.media/"
                                             (nth 0 (nth 0 checksums)))
                                     dir))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-a-file-dropped-in-the-folder-is-uploaded ()
  "A file put into the media folder by hand reaches the server.

Nothing in this backend creates an image, so this is how media gets into a
collection: the user copies it in.  A sync that only downloaded would leave
it here forever."
  (let* ((dir (make-temp-file "emacs-anki-media-up" t))
         (path (expand-file-name "collection.anki2" dir))
         (media-dir (expand-file-name "collection.media" dir))
         (uploads (list nil)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (make-directory media-dir t)
          (let ((coding-system-for-write 'binary))
            (with-temp-file (expand-file-name "byhand.png" media-dir)
              (set-buffer-multibyte nil)
              (insert (unibyte-string 137 80 78 71 0 255))))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--media-transport :uploads uploads)))
            (let ((reply (emacs-anki-elisp-dispatch
                          "sync_run" '((email . "a@b.c") (password . "pw")))))
              (should-not (alist-get 'mediaError reply))
              (should (= (alist-get 'mediaUploaded reply) 1)))
            (emacs-anki-elisp-close))
          ;; The archive really carried the file and named it.
          (let* ((body (car (car uploads)))
                 (entries (emacs-anki-elisp-zip-entries
                           (emacs-anki-elisp-test--multipart-payload body)))
                 (meta (json-parse-string
                        (decode-coding-string (cdr (assoc "_meta" entries)) 'utf-8 t)
                        :array-type 'list :null-object nil)))
            (should (equal meta '(("byhand.png" "0"))))
            (should (equal (cdr (assoc "0" entries))
                           (unibyte-string 137 80 78 71 0 255)))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-an-uploaded-file-is-not-sent-twice ()
  "After a sync the file is recorded, so the next one has nothing to send."
  (let* ((dir (make-temp-file "emacs-anki-media-up2" t))
         (path (expand-file-name "collection.anki2" dir))
         (media-dir (expand-file-name "collection.media" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-test--write-collection path :cards 1 :notes 1)
          (let ((db (sqlite-open path)))
            (sqlite-execute db "update cards set usn = 4")
            (sqlite-execute db "update notes set usn = 4")
            (sqlite-close db))
          (make-directory media-dir t)
          (with-temp-file (expand-file-name "once.png" media-dir) (insert "x"))
          (let ((emacs-anki-sync-endpoint "http://127.0.0.1:1/")
                (emacs-anki-collection-path path)
                (emacs-anki-elisp--db nil)
                (emacs-anki-elisp-sync--transport
                 (emacs-anki-elisp-test--media-transport)))
            (should (= (alist-get 'mediaUploaded
                                  (emacs-anki-elisp-dispatch
                                   "sync_run" '((email . "a@b.c") (password . "pw"))))
                       1))
            (should (= (alist-get 'mediaUploaded
                                  (emacs-anki-elisp-dispatch
                                   "sync_run" '((email . "a@b.c") (password . "pw"))))
                       0))
            (emacs-anki-elisp-close)))
      (delete-directory dir t))))

(ert-deftest emacs-anki-elisp-test-deck-set-current ()
  "deck_set_current switches curDeck by deck name, returns nil if unknown."
  (emacs-anki-elisp-test--with-collection _path
    (should (equal (alist-get 'currentDeck (emacs-anki-elisp-dispatch "config_get"))
                   "JP::Core"))
    (should (eq (emacs-anki-elisp-dispatch "deck_set_current" '((deck . "Banana"))) t))
    (should (equal (alist-get 'currentDeck (emacs-anki-elisp-dispatch "config_get"))
                   "Banana"))
    (should-not (emacs-anki-elisp-dispatch "deck_set_current" '((deck . "No::Such::Deck"))))
    (should (equal (alist-get 'currentDeck (emacs-anki-elisp-dispatch "config_get"))
                   "Banana"))
    (should-error (emacs-anki-elisp-dispatch "deck_set_current" '((deck . "  ")))
                  :type 'user-error)))

(provide 'emacs-anki-elisp-test)
;;; emacs-anki-elisp-test.el ends here
