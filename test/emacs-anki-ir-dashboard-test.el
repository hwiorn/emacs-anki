;;; emacs-anki-ir-dashboard-test.el --- ERT tests for IR Dashboard -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Tests for Tasks 2 & 3: data layer, tree assembly, filters and ewoc renderer.

;;; Code:

(require 'ert)
(require 'emacs-anki-ir-dashboard)
(require 'emacs-anki-ir-register)

;;; ─── Helpers ───────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard-test--make-card (&rest overrides)
  "Return a minimal raw Anki card alist, with OVERRIDES applied.
OVERRIDES is a plist of keyword → value pairs for easy customisation:
  :card-id :note-id :ir-type :title :org-id :parent-org-id
  :priority :status :interval :a-factor :review-count :created
  :ref-title :ref-author :ref-source :due :queue :tags"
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
         (queue        (if (plist-member overrides :queue)
                           (plist-get overrides :queue)
                         2))
         (tags         (or (plist-get overrides :tags)         '("ir"))))
    `((cardId . ,card-id)
      (noteId . ,note-id)
      (due    . ,due)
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

;;; ─── LEARN-TEXTS-1C: register-queue stats line ───────────────────────────

(defun emacs-anki-ir-dashboard-test--refresh-text (cards)
  "Return the text `--refresh' renders for CARDS with the stats panel on.
Builds the roots the way `--fetch' does and fails on any RPC attempt."
  (with-temp-buffer
    (let* ((roots (emacs-anki-ir-dashboard--build-tree cards))
           (emacs-anki-ir-dashboard--cache roots))
      (setq emacs-anki-ir-dashboard--roots roots
            emacs-anki-ir-dashboard--stats-visible t)
      (cl-letf (((symbol-function 'emacs-anki-ir--rpc)
                 (lambda (&rest _) (error "Unexpected RPC"))))
        (emacs-anki-ir-dashboard--refresh))
      (buffer-string))))

(defun emacs-anki-ir-dashboard-test--stats-line (cards)
  "Return only the \"Freshly registered\" line `--refresh' renders for CARDS."
  (let ((out (emacs-anki-ir-dashboard-test--refresh-text cards)))
    (should (string-match "^│ Freshly registered:.*$" out))
    (match-string 0 out)))

(defmacro emacs-anki-ir-dashboard-test--with-register (note-ids &rest body)
  "Run BODY with the register queue holding NOTE-IDS, then reset it."
  (declare (indent 1))
  `(progn
     (emacs-anki-ir-register--reset)
     (unwind-protect
         (progn (dolist (id ,note-ids) (emacs-anki-ir-register-term id))
                ,@body)
       (emacs-anki-ir-register--reset))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-shows-register-queue ()
  "refresh: shows count and latest title, above \"Due today\".
Allium: register-stats-line-emitted, register-stats-headline-resolved,
register-stats-no-rpc."
  (emacs-anki-ir-dashboard-test--with-register '(99999)
    (let ((out (emacs-anki-ir-dashboard-test--refresh-text
                (list (emacs-anki-ir-dashboard-test--make-card
                       :note-id 99999 :title "Pushed by LWT")))))
      (should (string-match-p "Freshly registered: 1" out))
      (should (string-match-p "latest: Pushed by LWT" out))
      (should (< (string-match "Freshly registered" out)
                 (string-match "Due today" out))))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-handles-empty-register-queue ()
  "refresh: emits the line with N=0 and latest \"—\" when the queue is empty.
Allium: register-stats-line-unconditional."
  (emacs-anki-ir-dashboard-test--with-register nil
    (let ((out (emacs-anki-ir-dashboard-test--refresh-text
                (list (emacs-anki-ir-dashboard-test--make-card)))))
      (should (string-match-p "Freshly registered: 0" out))
      (should (string-match-p "latest: —" out)))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-resolves-child-item ()
  "refresh: the latest title resolves for an extract nested under a root.
Allium: register-stats-headline-resolved."
  (emacs-anki-ir-dashboard-test--with-register '(66666)
    (let ((out (emacs-anki-ir-dashboard-test--stats-line
                (list (emacs-anki-ir-dashboard-test--make-card)
                      (emacs-anki-ir-dashboard-test--make-card
                       :note-id 66666 :ir-type "extract" :title "Nested extract"
                       :org-id "org-uuid-2" :parent-org-id "org-uuid-1")))))
      (should (string-match-p "latest: Nested extract" out)))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-headline-missing ()
  "refresh: latest is \"—\" when the newest noteId is not a dashboard item.
Allium: register-stats-headline-missing."
  (emacs-anki-ir-dashboard-test--with-register '(88888)
    (let ((out (emacs-anki-ir-dashboard-test--refresh-text
                (list (emacs-anki-ir-dashboard-test--make-card
                       :note-id 77777 :title "Unrelated")))))
      (should (string-match-p "Freshly registered: 1" out))
      (should (string-match-p "latest: —" out)))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-headline-empty-title ()
  "refresh: an empty Title falls back to \"—\" instead of a blank.
Allium: register-stats-headline-missing."
  (emacs-anki-ir-dashboard-test--with-register '(55555)
    (let ((out (emacs-anki-ir-dashboard-test--refresh-text
                (list (emacs-anki-ir-dashboard-test--make-card
                       :note-id 55555 :title "")))))
      (should (string-match-p "latest: —" out)))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-truncates-headline ()
  "refresh: a 200-char title is cut to 40 chars + \"…\".
Allium: register-stats-headline-truncation."
  (emacs-anki-ir-dashboard-test--with-register '(55555)
    (let ((out (emacs-anki-ir-dashboard-test--stats-line
                (list (emacs-anki-ir-dashboard-test--make-card
                       :note-id 55555 :title (make-string 200 ?x))))))
      (should (string-match-p (concat "latest: " (make-string 40 ?x) "…")
                              out))
      (should-not (string-match-p (make-string 41 ?x) out)))))

(ert-deftest emacs-anki-ir-dashboard-test-stats-truncates-by-display-width ()
  "refresh: a double-width title is cut at 40 display columns, not 40 chars.
Allium: register-stats-headline-truncation."
  (emacs-anki-ir-dashboard-test--with-register '(55555)
    (let ((out (emacs-anki-ir-dashboard-test--stats-line
                (list (emacs-anki-ir-dashboard-test--make-card
                       :note-id 55555 :title (make-string 60 ?가))))))
      (should (string-match-p (concat "latest: " (make-string 20 ?가) "…")
                              out))
      (should-not (string-match-p (make-string 21 ?가) out)))))

(provide 'emacs-anki-ir-dashboard-test)
;;; emacs-anki-ir-dashboard-test.el ends here
