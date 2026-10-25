;;; emacs-anki-ir-dashboard-test.el --- ERT tests for IR Dashboard -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Tests for Tasks 2 & 3: data layer, tree assembly, filters and ewoc renderer.

;;; Code:

(require 'ert)
(require 'emacs-anki-ir-dashboard)

;;; ─── Helpers ───────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard-test--make-card (&rest overrides)
  "Return a minimal raw Anki card alist, with OVERRIDES applied.
OVERRIDES is a plist of keyword → value pairs for easy customisation:
  :card-id :note-id :ir-type :title :org-id :parent-org-id
  :priority :status :interval :a-factor :review-count :created
  :ref-title :ref-author :ref-source :due :is-due :queue :tags
:due is Anki's day number, relative to the collection's creation; :is-due is
the bridge's own answer to whether the card is due now."
  (let* ((card-id      (or (plist-get overrides :card-id)      1))
         (note-id      (or (plist-get overrides :note-id)      101))
         (ir-type      (or (plist-get overrides :ir-type)      "article"))
         (title        (or (plist-get overrides :title)        "Test Article"))
         (org-id       (or (plist-get overrides :org-id)       "org-uuid-1"))
         (parent-id    (or (plist-get overrides :parent-org-id) ""))
         (priority     (or (plist-get overrides :priority)     "50"))
         (status       (or (plist-get overrides :status)       "active"))
         (interval     (or (plist-get overrides :interval)     "4.0"))
         (a-factor     (or (plist-get overrides :a-factor)     "2.0"))
         (rev-count    (or (plist-get overrides :review-count) "0"))
         (created      (or (plist-get overrides :created)      "2026-01-01"))
         (ref-title    (or (plist-get overrides :ref-title)    ""))
         (ref-author   (or (plist-get overrides :ref-author)   ""))
         (ref-source   (or (plist-get overrides :ref-source)   ""))
         (due          (or (plist-get overrides :due)          19900))
         (is-due       (plist-get overrides :is-due))
         (queue        (if (plist-member overrides :queue)
                           (plist-get overrides :queue)
                         2))
         (tags         (or (plist-get overrides :tags)         '("ir"))))
    `((cardId . ,card-id)
      (noteId . ,note-id)
      (due    . ,due)
      (isDue  . ,is-due)
      (queue  . ,queue)
      (tags   . ,tags)
      (fields . ((IRType        . ,ir-type)
                 (Title         . ,title)
                 (OrgID         . ,org-id)
                 (ParentOrgID   . ,parent-id)
                 (IRPriority    . ,priority)
                 (IRStatus      . ,status)
                 (IRInterval    . ,interval)
                 (IRAFactor     . ,a-factor)
                 (IRReviewCount . ,rev-count)
                 (IRCreated     . ,created)
                 (RefTitle      . ,ref-title)
                 (RefAuthor     . ,ref-author)
                 (RefSource     . ,ref-source))))))

;;; ─── Test 1: build-tree from flat cards → 1 root with 1 child ─────────────

(ert-deftest emacs-anki-ir-dashboard-test-build-tree ()
  "build-tree: flat list of two cards produces 1 root with 1 child."
  (let* ((article (emacs-anki-ir-dashboard-test--make-card
                   :card-id 1 :note-id 101
                   :ir-type "article" :title "Root Article"
                   :org-id "uuid-root" :parent-org-id ""
                   :priority "30"))
         (extract (emacs-anki-ir-dashboard-test--make-card
                   :card-id 2 :note-id 102
                   :ir-type "extract" :title "Child Extract"
                   :org-id "uuid-child" :parent-org-id "uuid-root"
                   :priority "20"))
         (roots (emacs-anki-ir-dashboard--build-tree (list article extract))))
    ;; There should be exactly 1 root
    (should (= (length roots) 1))
    (let ((root (car roots)))
      ;; Root is the article
      (should (equal (emacs-anki-ir-dashboard-item-ir-type root) "article"))
      (should (equal (emacs-anki-ir-dashboard-item-org-id root) "uuid-root"))
      (should (= (emacs-anki-ir-dashboard-item-depth root) 0))
      ;; Root has 1 child
      (should (= (length (emacs-anki-ir-dashboard-item-children root)) 1))
      (let ((child (car (emacs-anki-ir-dashboard-item-children root))))
        (should (equal (emacs-anki-ir-dashboard-item-ir-type child) "extract"))
        (should (equal (emacs-anki-ir-dashboard-item-org-id child) "uuid-child"))
        (should (= (emacs-anki-ir-dashboard-item-depth child) 1))))))

;;; ─── Test 2: filter-outstanding excludes suspended (queue < 0) ────────────

(ert-deftest emacs-anki-ir-dashboard-test-filter-outstanding ()
  "filter-outstanding: suspended cards (queue < 0) are excluded."
  (let* ((active   (emacs-anki-ir-dashboard-test--make-card
                    :org-id "a1" :queue 2))
         (due-now  (emacs-anki-ir-dashboard-test--make-card
                    :org-id "a2" :queue 0))
         (suspended (emacs-anki-ir-dashboard-test--make-card
                     :org-id "a3" :queue -1))
         (all-items (mapcar #'emacs-anki-ir-dashboard--card-to-item
                            (list active due-now suspended)))
         (result (emacs-anki-ir-dashboard--filter-outstanding all-items)))
    (should (= (length result) 2))
    (should-not (seq-find (lambda (item)
                            (equal (emacs-anki-ir-dashboard-item-org-id item) "a3"))
                          result))))

;;; ─── Test 3: filter-pending keeps only review-count=0 active items ─────────

(ert-deftest emacs-anki-ir-dashboard-test-filter-pending ()
  "filter-pending: keeps only active items with review-count = 0."
  (let* ((new-active    (emacs-anki-ir-dashboard-test--make-card
                         :org-id "p1" :status "active" :review-count "0"))
         (reviewed      (emacs-anki-ir-dashboard-test--make-card
                         :org-id "p2" :status "active" :review-count "3"))
         (done-card     (emacs-anki-ir-dashboard-test--make-card
                         :org-id "p3" :status "done" :review-count "0"))
         (all-items (mapcar #'emacs-anki-ir-dashboard--card-to-item
                            (list new-active reviewed done-card)))
         (result (emacs-anki-ir-dashboard--filter-pending all-items)))
    (should (= (length result) 1))
    (should (equal (emacs-anki-ir-dashboard-item-org-id (car result)) "p1"))))

;;; ─── Test 4: pp-article renders fold icon, type icon, title, priority ──────

(ert-deftest emacs-anki-ir-dashboard-test-pp-article ()
  "pp renders fold icon, type icon, title and priority for an article."
  (let* ((card (emacs-anki-ir-dashboard-test--make-card
                :ir-type "article" :title "My Article"
                :priority "25" :interval "8.0" :review-count "3"
                :ref-author "John Doe" :ref-title "Some Book"))
         (item (emacs-anki-ir-dashboard--card-to-item card)))
    ;; Give it a child so the fold icon is shown
    (setf (emacs-anki-ir-dashboard-item-children item)
          (list (emacs-anki-ir-dashboard--card-to-item
                 (emacs-anki-ir-dashboard-test--make-card :org-id "child-1"))))
    (setf (emacs-anki-ir-dashboard-item-expanded-p item) t)
    (with-temp-buffer
      (emacs-anki-ir-dashboard--pp item)
      (let ((output (buffer-string)))
        ;; fold icon for expanded item with children
        (should (string-match-p "▼" output))
        ;; article type icon
        (should (string-match-p "●" output))
        ;; title
        (should (string-match-p "My Article" output))
        ;; priority
        (should (string-match-p "P:25" output))
        ;; interval
        (should (string-match-p "↻8\\.0d" output))
        ;; review count
        (should (string-match-p "★3" output))
        ;; author meta line
        (should (string-match-p "John Doe" output))
        (should (string-match-p "Some Book" output))))))

;;; ─── Test 5: pp-extract renders with indentation, no fold icon if no children

(ert-deftest emacs-anki-ir-dashboard-test-pp-extract ()
  "pp renders extract at depth=1 with indentation and space fold icon."
  (let* ((card (emacs-anki-ir-dashboard-test--make-card
                :ir-type "extract" :title "Extracted Thought"
                :priority "15" :interval "2.0" :review-count "1"))
         (item (emacs-anki-ir-dashboard--card-to-item card)))
    ;; Set depth manually (normally set by build-tree)
    (setf (emacs-anki-ir-dashboard-item-depth item) 1)
    ;; No children → fold icon is a space
    (with-temp-buffer
      (emacs-anki-ir-dashboard--pp item)
      (let ((output (buffer-string)))
        ;; 2 spaces of indentation at depth 1
        (should (string-match-p "^  " output))
        ;; space fold icon (no children)
        (should (string-match-p "^   " output))
        ;; extract type icon
        (should (string-match-p "◐" output))
        ;; title
        (should (string-match-p "Extracted Thought" output))
        ;; priority
        (should (string-match-p "P:15" output))
        ;; No author meta line (extract, no ref-author set)
        (should-not (string-match-p "·" output))))))

;;; ─── Due today ─────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard-test--due-today (&rest cards)
  "Return the Due today figure the statistics panel shows for CARDS."
  (let ((stats (emacs-anki-ir-dashboard--stats-string
                (emacs-anki-ir-dashboard--build-tree cards))))
    (should (string-match "Due today: +\\([0-9]+\\)" stats))
    (string-to-number (match-string 1 stats))))

(ert-deftest emacs-anki-ir-dashboard-test-due-today-counts-past-and-today ()
  "Due today counts cards due in the past and today, and no others.
`due' is Anki's day number from the collection's creation, so it is the
bridge's `isDue' that says which cards are due; cards due in 30 and 300 days
used to be counted because `due' was compared with a calendar day count."
  (should (= 2 (emacs-anki-ir-dashboard-test--due-today
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "past" :due 100 :is-due t)
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "today" :due 103 :is-due t)
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "soon" :due 133 :is-due nil)
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "far" :due 403 :is-due nil)))))

(ert-deftest emacs-anki-ir-dashboard-test-due-today-none-when-all-future ()
  "No card is due today when every card is due later."
  (should (= 0 (emacs-anki-ir-dashboard-test--due-today
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "soon" :due 133 :is-due nil)
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "far" :due 403 :is-due nil)))))

(ert-deftest emacs-anki-ir-dashboard-test-due-today-counts-extracts-in-tree ()
  "A due extract under an article is counted, not just the roots."
  (should (= 2 (emacs-anki-ir-dashboard-test--due-today
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "art" :is-due t)
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "ext" :ir-type "extract" :parent-org-id "art"
                 :is-due t)))))

;;; ─── Expansion of an article's org children ────────────────────────────────

(defconst emacs-anki-ir-dashboard-test--article-file
  "* Article
:PROPERTIES:
:ID: art-1
:END:
** Tagged extract
:PROPERTIES:
:ID: ex-1
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir ir-extract
:END:
#+BEGIN_QUOTE
quoted
#+END_QUOTE
** Legacy extract
:PROPERTIES:
:ID: ex-legacy
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir
:END:
#+BEGIN_QUOTE
older quote
#+END_QUOTE
** QA: why
:PROPERTIES:
:ID: qa-1
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir
:END:
** Front
why
** Back
because
** Cloze: key
:PROPERTIES:
:ID: cl-1
:ANKI_NOTE_TYPE: Cloze
:ANKI_TAGS: ir
:END:
a {{c1::key}}
** Other note
:PROPERTIES:
:ID: other-1
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir other
:END:
body
"
  "An article holding every kind of child heading the IR commands write.")

(defmacro emacs-anki-ir-dashboard-test--with-article (&rest body)
  "Run BODY with `art-1' resolvable by `org-id-find' to the article file."
  (declare (indent 0))
  `(let* ((file (make-temp-file "ir-article" nil ".org"))
          (org-id-locations (make-hash-table :test 'equal))
          (org-id-track-globally nil))
     (unwind-protect
         (progn
           (with-temp-file file
             (insert emacs-anki-ir-dashboard-test--article-file))
           (puthash "art-1" file org-id-locations)
           ,@body)
       (when-let* ((buf (find-buffer-visiting file)))
         (with-current-buffer buf (set-buffer-modified-p nil))
         (kill-buffer buf))
       (delete-file file))))

(defun emacs-anki-ir-dashboard-test--child-ids (items)
  "Return the org ids of ITEMS."
  (mapcar #'emacs-anki-ir-dashboard-item-org-id items))

(ert-deftest emacs-anki-ir-dashboard-test-org-children-skip-extracts ()
  "Org children are the QA, cloze and other notes, never the extracts.
An extract is a Basic note too, and was listed as a `qa' row beside the
extract the IR Meta tree already shows."
  (emacs-anki-ir-dashboard-test--with-article
    (let ((children (emacs-anki-ir-dashboard--collect-org-children "art-1")))
      (should (equal (emacs-anki-ir-dashboard-test--child-ids children)
                     '("qa-1" "cl-1" "other-1")))
      (should (equal (mapcar #'emacs-anki-ir-dashboard-item-ir-type children)
                     '("qa" "cloze" "qa"))))))

(ert-deftest emacs-anki-ir-dashboard-test-org-children-skip-known-ids ()
  "A child the IR Meta tree already shows is skipped, whatever its tags."
  (emacs-anki-ir-dashboard-test--with-article
    (let ((children (emacs-anki-ir-dashboard--collect-org-children
                     "art-1" 0 '("other-1"))))
      (should (equal (emacs-anki-ir-dashboard-test--child-ids children)
                     '("qa-1" "cl-1"))))))

(ert-deftest emacs-anki-ir-dashboard-test-expansion-does-not-duplicate-extracts ()
  "Expanding an article adds its QA and cloze rows but no second extract row.
The header's extract count must not move when a row is lazily added for a
note the tree already holds."
  (emacs-anki-ir-dashboard-test--with-article
    (let* ((article (emacs-anki-ir-dashboard-test--make-card
                     :org-id "art-1" :ir-type "article"))
           (extract (emacs-anki-ir-dashboard-test--make-card
                     :card-id 2 :note-id 102 :org-id "ex-1" :ir-type "extract"
                     :parent-org-id "art-1"))
           ;; Its tags do not mark it as an extract, so only the tree's own ids
           ;; can tell the expansion that this one is already shown.
           (untagged (emacs-anki-ir-dashboard-test--make-card
                      :card-id 3 :note-id 103 :org-id "other-1" :ir-type "extract"
                      :parent-org-id "art-1"))
           (emacs-anki-ir-dashboard--roots
            (emacs-anki-ir-dashboard--build-tree (list article extract untagged)))
           (emacs-anki-ir-dashboard--view 'contents)
           (item (car emacs-anki-ir-dashboard--roots)))
      (setf (emacs-anki-ir-dashboard-item-expanded-p item) nil)
      (should (string-match-p "(1 articles, 2 extracts)"
                              (emacs-anki-ir-dashboard--header)))
      (cl-letf (((symbol-function 'emacs-anki-ir-dashboard--item-at-point)
                 (lambda () item))
                ((symbol-function 'emacs-anki-ir-dashboard--refresh) #'ignore))
        (emacs-anki-ir-dashboard--toggle-fold))
      (let ((ids (emacs-anki-ir-dashboard-test--child-ids
                  (emacs-anki-ir-dashboard-item-children item))))
        (should (= (length ids) (length (delete-dups (copy-sequence ids)))))
        (should (equal (sort (copy-sequence ids) #'string<)
                       '("cl-1" "ex-1" "other-1" "qa-1"))))
      (should (string-match-p "(1 articles, 2 extracts)"
                              (emacs-anki-ir-dashboard--header))))))

;;; ─── Flatten order and priority floor ──────────────────────────────────────

(defun emacs-anki-ir-dashboard-test--tree ()
  "Return roots r1 (children a, b) and r2 (children c, d), all expanded."
  (let ((cards (list
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "r1" :priority "10")
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "a" :ir-type "extract" :parent-org-id "r1" :priority "10")
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "b" :ir-type "extract" :parent-org-id "r1" :priority "20")
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "r2" :priority "30")
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "c" :ir-type "extract" :parent-org-id "r2" :priority "10")
                (emacs-anki-ir-dashboard-test--make-card
                 :org-id "d" :ir-type "extract" :parent-org-id "r2" :priority "20"))))
    (emacs-anki-ir-dashboard--build-tree cards)))

(ert-deftest emacs-anki-ir-dashboard-test-flatten-is-document-order ()
  "Flatten lists each parent before its children, children in tree order."
  (should (equal (emacs-anki-ir-dashboard-test--child-ids
                  (emacs-anki-ir-dashboard--flatten
                   (emacs-anki-ir-dashboard-test--tree)))
                 '("r1" "a" "b" "r2" "c" "d"))))

(ert-deftest emacs-anki-ir-dashboard-test-flatten-skips-collapsed-children ()
  "Flatten leaves out the children of a collapsed item."
  (let ((roots (emacs-anki-ir-dashboard-test--tree)))
    (setf (emacs-anki-ir-dashboard-item-expanded-p (car roots)) nil)
    (should (equal (emacs-anki-ir-dashboard-test--child-ids
                    (emacs-anki-ir-dashboard--flatten roots))
                   '("r1" "r2" "c" "d")))))

(ert-deftest emacs-anki-ir-dashboard-test-flatten-all-is-document-order ()
  "Flatten-all agrees with flatten on order, collapsed or not."
  (let ((roots (emacs-anki-ir-dashboard-test--tree)))
    (setf (emacs-anki-ir-dashboard-item-expanded-p (car roots)) nil)
    (should (equal (emacs-anki-ir-dashboard-test--child-ids
                    (emacs-anki-ir-dashboard--flatten-all roots))
                   '("r1" "a" "b" "r2" "c" "d")))))

(ert-deftest emacs-anki-ir-dashboard-test-priority-up-reaches-zero ()
  "Raising priority stops at 0, the session's floor and the top of the scale.
The dashboard stopped at 1, so an item could be raised further in a session
than from the dashboard."
  (let (written)
    (with-temp-buffer
      (let* ((item (emacs-anki-ir-dashboard--card-to-item
                    (emacs-anki-ir-dashboard-test--make-card :priority "5")))
             (emacs-anki-ir-priority-step 10))
        (setq emacs-anki-ir-dashboard--ewoc
              (ewoc-create (lambda (_) nil) nil nil t))
        (ewoc-enter-last emacs-anki-ir-dashboard--ewoc item)
        (goto-char (point-min))
        (cl-letf (((symbol-function 'emacs-anki--rpc)
                   (lambda (api args &optional _timeout)
                     (when (equal api "note_update")
                       (setq written (alist-get 'IRPriority (alist-get 'fields args))))
                     t)))
          (emacs-anki-ir-dashboard--priority-up))
        (should (= (emacs-anki-ir-dashboard-item-priority item) 0))
        (should (equal written "0"))))))

(ert-deftest emacs-anki-ir-dashboard-test-refuses-a-backend-without-ir-all-cards ()
  "The dashboard names what the backend lacks instead of opening empty.
`emacs-anki-ir--rpc' turns a backend failure into nil, which the dashboard
drew as an empty tree."
  (dolist (command '(emacs-anki-ir-dashboard emacs-anki-ir-dashboard--refresh-data))
    (let (fetched)
      (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
                 (lambda (api &optional _backend) (not (equal api "ir_all_cards"))))
                ((symbol-function 'emacs-anki-ir-dashboard--fetch)
                 (lambda () (setq fetched t) nil)))
        (let ((err (should-error (funcall command) :type 'user-error)))
          (should (string-match-p "ir_all_cards" (error-message-string err))))
        (should-not fetched)))))

(ert-deftest emacs-anki-ir-dashboard-test-item-carries-no-unread-due-slot ()
  "An item holds what the dashboard reads: whether it is due, not the day number."
  (should-not (memq 'due (mapcar #'car (cdr (cl-struct-slot-info
                                             'emacs-anki-ir-dashboard-item)))))
  (should (memq 'due-p (mapcar #'car (cdr (cl-struct-slot-info
                                           'emacs-anki-ir-dashboard-item))))))

(provide 'emacs-anki-ir-dashboard-test)
;;; emacs-anki-ir-dashboard-test.el ends here
