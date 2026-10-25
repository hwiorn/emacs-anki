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

(provide 'emacs-anki-ir-dashboard-test)
;;; emacs-anki-ir-dashboard-test.el ends here
