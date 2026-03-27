# IR Dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a SuperMemo-style IR dashboard with standalone browser, session sidebar, and outstanding queue views.

**Architecture:** Single new file `lisp/emacs-anki-ir-dashboard.el` using ewoc for rendering. Data fetched from Anki via `ir_all_cards` bridge API (thin wrapper around existing `ir_due_cards` with `include_suspended=true`). Sidebar hooks into existing IR session lifecycle. Tree assembled from `ParentOrgID` field linkage.

**Tech Stack:** Emacs Lisp, ewoc (built-in), side-window API, emacs-anki bridge RPC

---

### Task 1: Bridge API — `ir_all_cards`

**Files:**
- Modify: `scripts/emacs_anki_bridge.py:2094-2096` (dispatch table)
- Test: manual RPC via emacsclient

- [ ] **Step 1: Add `ir_all_cards` dispatch entry**

In `scripts/emacs_anki_bridge.py`, add before the `raise ValueError` line at the end of `dispatch`:

```python
        if api == "ir_all_cards":
            args["include_suspended"] = True
            return self._ir_due_cards(args)
```

The existing `_ir_due_cards` already handles `include_suspended`: when true, it queries `"deck:{deck}"` (all cards, not just due).

- [ ] **Step 2: Verify via emacsclient**

```bash
SOCK=.run/vanilla-server/emacs-anki-vanilla
emacsclient -s "$SOCK" --eval '
(let ((result (emacs-anki--rpc "ir_all_cards"
               (list (cons (quote deck) "IR")) 10)))
  (list :count (length result)
        :first-type (alist-get (quote IRType)
                      (alist-get (quote fields) (car result)))))'
```

Expected: `(:count N :first-type "article")` where N >= number of IR cards.

- [ ] **Step 3: Commit**

```bash
git add scripts/emacs_anki_bridge.py
git commit -m "feat(bridge): add ir_all_cards API for dashboard"
```

---

### Task 2: Data layer — struct, fetch, tree assembly

**Files:**
- Create: `lisp/emacs-anki-ir-dashboard.el`
- Test: `test/emacs-anki-ir-dashboard-test.el`

- [ ] **Step 1: Write failing test for tree assembly**

Create `test/emacs-anki-ir-dashboard-test.el`:

```elisp
;;; emacs-anki-ir-dashboard-test.el --- Tests for IR dashboard -*- lexical-binding: t; -*-

(require 'ert)
(require 'emacs-anki-ir-dashboard)

(ert-deftest emacs-anki-ir-dashboard-test-build-tree ()
  "Test tree assembly from flat card list."
  (let* ((cards
          (list
           ;; Article (no parent)
           '((cardId . 1) (noteId . 10) (modelName . "IR Meta")
             (fields . ((IRType . "article") (Title . "Article A")
                        (OrgID . "org-1") (ParentOrgID . "")
                        (IRPriority . "30") (IRStatus . "active")
                        (IRInterval . "8.0") (IRAFactor . "2.0")
                        (IRReviewCount . "3") (IRCreated . "2026-03-01")
                        (RefTitle . "Ref") (RefAuthor . "Author")
                        (RefSource . "http://example.com")))
             (due . 2379) (queue . 2) (type . 2) (tags . ("ir")))
           ;; Extract (child of Article A)
           '((cardId . 2) (noteId . 20) (modelName . "IR Meta")
             (fields . ((IRType . "extract") (Title . "Extract from A")
                        (OrgID . "org-2") (ParentOrgID . "org-1")
                        (IRPriority . "45") (IRStatus . "active")
                        (IRInterval . "2.0") (IRAFactor . "2.0")
                        (IRReviewCount . "0") (IRCreated . "2026-03-02")
                        (RefTitle . "") (RefAuthor . "")
                        (RefSource . "")))
             (due . 2379) (queue . 2) (type . 2) (tags . ("ir")))))
         (roots (emacs-anki-ir-dashboard--build-tree cards)))
    ;; Should produce 1 root article
    (should (= 1 (length roots)))
    (let ((article (car roots)))
      (should (equal "article" (emacs-anki-ir-dashboard-item-ir-type article)))
      (should (equal "Article A" (emacs-anki-ir-dashboard-item-title article)))
      (should (= 30 (emacs-anki-ir-dashboard-item-priority article)))
      ;; Should have 1 child extract
      (should (= 1 (length (emacs-anki-ir-dashboard-item-children article))))
      (let ((extract (car (emacs-anki-ir-dashboard-item-children article))))
        (should (equal "extract" (emacs-anki-ir-dashboard-item-ir-type extract)))
        (should (equal "org-1" (emacs-anki-ir-dashboard-item-parent-org-id extract)))))))

(ert-deftest emacs-anki-ir-dashboard-test-filter-outstanding ()
  "Test outstanding view filters to due items only."
  (let* ((items
          (list
           (make-emacs-anki-ir-dashboard-item
            :card-id 1 :ir-type "article" :title "Due"
            :priority 30 :status "active" :queue 2 :review-count 1)
           (make-emacs-anki-ir-dashboard-item
            :card-id 2 :ir-type "article" :title "Suspended"
            :priority 50 :status "done" :queue -1 :review-count 5)))
         (outstanding (emacs-anki-ir-dashboard--filter-outstanding items)))
    ;; queue -1 = suspended, should be excluded
    (should (= 1 (length outstanding)))
    (should (equal "Due" (emacs-anki-ir-dashboard-item-title (car outstanding))))))

(ert-deftest emacs-anki-ir-dashboard-test-filter-pending ()
  "Test pending view filters to new items only."
  (let* ((items
          (list
           (make-emacs-anki-ir-dashboard-item
            :card-id 1 :ir-type "article" :title "New"
            :priority 30 :status "active" :review-count 0)
           (make-emacs-anki-ir-dashboard-item
            :card-id 2 :ir-type "article" :title "Reviewed"
            :priority 50 :status "active" :review-count 3)))
         (pending (emacs-anki-ir-dashboard--filter-pending items)))
    (should (= 1 (length pending)))
    (should (equal "New" (emacs-anki-ir-dashboard-item-title (car pending))))))

(provide 'emacs-anki-ir-dashboard-test)
;;; emacs-anki-ir-dashboard-test.el ends here
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
SOCK=.run/vanilla-server/emacs-anki-vanilla
emacsclient -s "$SOCK" --eval '
(progn
  (add-to-list (quote load-path) "/home/timlee/.config/doom/lisp/emacs-anki/test")
  (load-file "test/emacs-anki-ir-dashboard-test.el")
  (ert-run-tests-batch "^emacs-anki-ir-dashboard-test"))'
```

Expected: FAIL — `emacs-anki-ir-dashboard` feature not found.

- [ ] **Step 3: Implement data layer**

Create `lisp/emacs-anki-ir-dashboard.el`:

```elisp
;;; emacs-anki-ir-dashboard.el --- IR Dashboard -*- lexical-binding: t; -*-

;;; Commentary:
;; SuperMemo-style dashboard for incremental reading.
;; Standalone browser + session sidebar + outstanding queue.

;;; Code:

(require 'cl-lib)
(require 'ewoc)
(require 'emacs-anki-ir)

;;; Data structures

(cl-defstruct emacs-anki-ir-dashboard-item
  card-id note-id
  ir-type          ;; "article" | "extract" | "cloze" | "qa"
  title org-id parent-org-id
  priority status interval a-factor
  review-count created
  ref-title ref-author ref-source
  due queue tags
  children         ;; list of child items
  expanded-p       ;; tree fold state
  depth)           ;; nesting level (0=article, 1=extract, 2=cloze/qa)

;;; Data fetch

(defvar emacs-anki-ir-dashboard--cache nil "Cached root items.")
(defvar emacs-anki-ir-dashboard--cache-time nil "Cache timestamp.")

(defun emacs-anki-ir-dashboard--fetch ()
  "Fetch all IR cards from Anki, build tree, return list of root items.
Uses cache if less than 60 seconds old."
  (if (and emacs-anki-ir-dashboard--cache
           emacs-anki-ir-dashboard--cache-time
           (< (float-time (time-subtract (current-time)
                                          emacs-anki-ir-dashboard--cache-time))
              60))
      emacs-anki-ir-dashboard--cache
    (let* ((raw (emacs-anki-ir--rpc "ir_all_cards"
                                     `((deck . ,emacs-anki-ir-deck))
                                     30))
           (roots (emacs-anki-ir-dashboard--build-tree raw)))
      (setq emacs-anki-ir-dashboard--cache roots
            emacs-anki-ir-dashboard--cache-time (current-time))
      roots)))

(defun emacs-anki-ir-dashboard--invalidate-cache ()
  "Clear the dashboard cache."
  (setq emacs-anki-ir-dashboard--cache nil
        emacs-anki-ir-dashboard--cache-time nil))

;;; Tree assembly

(defun emacs-anki-ir-dashboard--card-to-item (card depth)
  "Convert an Anki card alist to a `emacs-anki-ir-dashboard-item'.
DEPTH is the nesting level."
  (let ((fields (alist-get 'fields card)))
    (make-emacs-anki-ir-dashboard-item
     :card-id (alist-get 'cardId card)
     :note-id (alist-get 'noteId card)
     :ir-type (or (alist-get 'IRType fields) "article")
     :title (or (alist-get 'Title fields) "(untitled)")
     :org-id (alist-get 'OrgID fields)
     :parent-org-id (let ((pid (alist-get 'ParentOrgID fields)))
                      (if (or (null pid) (string-empty-p pid)) nil pid))
     :priority (string-to-number (or (alist-get 'IRPriority fields) "50"))
     :status (or (alist-get 'IRStatus fields) "active")
     :interval (string-to-number (or (alist-get 'IRInterval fields) "1.0"))
     :a-factor (string-to-number (or (alist-get 'IRAFactor fields) "2.0"))
     :review-count (string-to-number (or (alist-get 'IRReviewCount fields) "0"))
     :created (or (alist-get 'IRCreated fields) "")
     :ref-title (alist-get 'RefTitle fields)
     :ref-author (alist-get 'RefAuthor fields)
     :ref-source (alist-get 'RefSource fields)
     :due (alist-get 'due card)
     :queue (alist-get 'queue card)
     :tags (alist-get 'tags card)
     :children nil
     :expanded-p nil
     :depth depth)))

(defun emacs-anki-ir-dashboard--build-tree (cards)
  "Build tree of `emacs-anki-ir-dashboard-item' from flat CARDS list.
Returns list of root items (articles with no parent)."
  (let ((by-org-id (make-hash-table :test 'equal))
        roots)
    ;; Pass 1: create items, index by org-id
    (dolist (card cards)
      (let ((item (emacs-anki-ir-dashboard--card-to-item card 0)))
        (when (emacs-anki-ir-dashboard-item-org-id item)
          (puthash (emacs-anki-ir-dashboard-item-org-id item) item by-org-id))))
    ;; Pass 2: link children to parents, set depth
    (maphash (lambda (_key item)
               (let* ((pid (emacs-anki-ir-dashboard-item-parent-org-id item))
                      (parent (when pid (gethash pid by-org-id))))
                 (if parent
                     (progn
                       (push item (emacs-anki-ir-dashboard-item-children parent))
                       (setf (emacs-anki-ir-dashboard-item-depth item)
                             (1+ (emacs-anki-ir-dashboard-item-depth parent))))
                   (push item roots))))
             by-org-id)
    ;; Sort: roots by priority, children by priority
    (setq roots (sort roots (lambda (a b)
                              (< (emacs-anki-ir-dashboard-item-priority a)
                                 (emacs-anki-ir-dashboard-item-priority b)))))
    (maphash (lambda (_key item)
               (when (emacs-anki-ir-dashboard-item-children item)
                 (setf (emacs-anki-ir-dashboard-item-children item)
                       (sort (emacs-anki-ir-dashboard-item-children item)
                             (lambda (a b)
                               (< (emacs-anki-ir-dashboard-item-priority a)
                                  (emacs-anki-ir-dashboard-item-priority b)))))))
             by-org-id)
    roots))

;;; View filters

(defun emacs-anki-ir-dashboard--filter-outstanding (items)
  "Filter ITEMS to due items only (queue >= 0)."
  (cl-remove-if (lambda (item)
                  (< (or (emacs-anki-ir-dashboard-item-queue item) -1) 0))
                items))

(defun emacs-anki-ir-dashboard--filter-pending (items)
  "Filter ITEMS to new (unreviewed) items."
  (cl-remove-if-not (lambda (item)
                      (and (equal "active" (emacs-anki-ir-dashboard-item-status item))
                           (= 0 (or (emacs-anki-ir-dashboard-item-review-count item) 0))))
                    items))

(defun emacs-anki-ir-dashboard--filter-dismissed (items)
  "Filter ITEMS to done/dismissed items."
  (cl-remove-if-not (lambda (item)
                      (member (emacs-anki-ir-dashboard-item-status item)
                              '("done" "dismissed")))
                    items))

(provide 'emacs-anki-ir-dashboard)
;;; emacs-anki-ir-dashboard.el ends here
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
emacsclient -s "$SOCK" --eval '
(progn
  (load-file "lisp/emacs-anki-ir-dashboard.el")
  (load-file "test/emacs-anki-ir-dashboard-test.el")
  (ert-run-tests-batch "^emacs-anki-ir-dashboard-test"))'
```

Expected: 3 tests pass.

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-dashboard.el test/emacs-anki-ir-dashboard-test.el
git commit -m "feat(ir-dashboard): data layer with struct, fetch, tree assembly, view filters"
```

---

### Task 3: Faces and ewoc pretty-printer

**Files:**
- Modify: `lisp/emacs-anki-ir-dashboard.el`
- Test: `test/emacs-anki-ir-dashboard-test.el`

- [ ] **Step 1: Write failing test for pretty-printer**

Append to `test/emacs-anki-ir-dashboard-test.el`:

```elisp
(ert-deftest emacs-anki-ir-dashboard-test-pp-article ()
  "Test pretty-printer renders article correctly."
  (let ((item (make-emacs-anki-ir-dashboard-item
               :card-id 1 :ir-type "article" :title "Test Article"
               :priority 30 :status "active" :interval 8.0
               :review-count 3 :ref-title "Reference" :ref-author "Author"
               :tags '("ir" "srs") :children '(placeholder) :expanded-p t
               :depth 0)))
    (with-temp-buffer
      (emacs-anki-ir-dashboard--pp item)
      (let ((text (buffer-substring-no-properties (point-min) (point-max))))
        ;; Should contain fold indicator, type icon, title
        (should (string-match-p "▼" text))
        (should (string-match-p "●" text))
        (should (string-match-p "Test Article" text))
        ;; Should contain priority and interval
        (should (string-match-p "P:30" text))
        ;; Should contain ref info on second line
        (should (string-match-p "Author" text))
        ;; Should contain tags
        (should (string-match-p "#ir" text))))))

(ert-deftest emacs-anki-ir-dashboard-test-pp-extract ()
  "Test pretty-printer renders extract with indentation."
  (let ((item (make-emacs-anki-ir-dashboard-item
               :card-id 2 :ir-type "extract" :title "An Extract"
               :priority 45 :status "active" :interval 2.0
               :review-count 0 :depth 1 :children nil :expanded-p nil)))
    (with-temp-buffer
      (emacs-anki-ir-dashboard--pp item)
      (let ((text (buffer-substring-no-properties (point-min) (point-max))))
        ;; Should have indentation (depth 1 = 2 spaces)
        (should (string-match-p "^  " text))
        ;; Should have extract icon
        (should (string-match-p "◐" text))
        ;; No fold indicator (no children)
        (should-not (string-match-p "[▼▶]" text))))))
```

- [ ] **Step 2: Run tests to verify they fail**

Expected: FAIL — `emacs-anki-ir-dashboard--pp` not defined.

- [ ] **Step 3: Implement faces and pretty-printer**

Add to `lisp/emacs-anki-ir-dashboard.el` before the `(provide ...)` line:

```elisp
;;; Faces

(defface emacs-anki-ir-dashboard-title
  '((t :weight bold))
  "Face for item titles." :group 'emacs-anki-ir)

(defface emacs-anki-ir-dashboard-meta
  '((t :foreground "gray50"))
  "Face for reference info." :group 'emacs-anki-ir)

(defface emacs-anki-ir-dashboard-tag
  '((t :foreground "steel blue"))
  "Face for tags." :group 'emacs-anki-ir)

(defface emacs-anki-ir-dashboard-priority
  '((t :foreground "orange"))
  "Face for priority numbers." :group 'emacs-anki-ir)

(defface emacs-anki-ir-dashboard-due
  '((t :foreground "red" :weight bold))
  "Face for due-today items." :group 'emacs-anki-ir)

(defface emacs-anki-ir-dashboard-done
  '((t :foreground "gray60" :strike-through t))
  "Face for done/dismissed items." :group 'emacs-anki-ir)

;;; Icons

(defun emacs-anki-ir-dashboard--type-icon (ir-type)
  "Return icon string for IR-TYPE."
  (pcase ir-type
    ("article" "●")
    ("extract" "◐")
    (_ "◻")))

(defun emacs-anki-ir-dashboard--fold-icon (item)
  "Return fold icon for ITEM, or space if no children."
  (if (emacs-anki-ir-dashboard-item-children item)
      (if (emacs-anki-ir-dashboard-item-expanded-p item) "▼" "▶")
    " "))

(defun emacs-anki-ir-dashboard--status-icon (status)
  "Return status icon for STATUS."
  (pcase status
    ("done" "✓")
    ("dismissed" "✗")
    (_ nil)))

;;; Pretty-printer

(defun emacs-anki-ir-dashboard--pp (item)
  "Insert rendered representation of ITEM into current buffer."
  (let* ((depth (or (emacs-anki-ir-dashboard-item-depth item) 0))
         (indent (make-string (* 2 depth) ?\s))
         (fold (emacs-anki-ir-dashboard--fold-icon item))
         (type-icon (emacs-anki-ir-dashboard--type-icon
                     (emacs-anki-ir-dashboard-item-ir-type item)))
         (status-icon (emacs-anki-ir-dashboard--status-icon
                       (emacs-anki-ir-dashboard-item-status item)))
         (title (or (emacs-anki-ir-dashboard-item-title item) "(untitled)"))
         (priority (emacs-anki-ir-dashboard-item-priority item))
         (interval (emacs-anki-ir-dashboard-item-interval item))
         (review-count (emacs-anki-ir-dashboard-item-review-count item))
         (done-p (member (emacs-anki-ir-dashboard-item-status item)
                         '("done" "dismissed")))
         (title-face (if done-p 'emacs-anki-ir-dashboard-done
                       'emacs-anki-ir-dashboard-title)))
    ;; Line 1: fold type title    P:nn  ↻d.d  ★n
    (insert indent fold " "
            (or status-icon type-icon) " "
            (propertize (truncate-string-to-width title 40 nil nil "...")
                        'face title-face))
    (when priority
      (insert "  " (propertize (format "P:%d" priority)
                               'face 'emacs-anki-ir-dashboard-priority)))
    (when (and interval (> interval 0))
      (insert (format "  ↻%.1fd" interval)))
    (when (and review-count (> review-count 0))
      (insert (format "  ★%d" review-count)))
    (insert "\n")
    ;; Line 2: ref info (articles/extracts with ref-title only)
    (let ((ref-author (emacs-anki-ir-dashboard-item-ref-author item))
          (ref-title (emacs-anki-ir-dashboard-item-ref-title item)))
      (when (and ref-author (not (string-empty-p ref-author)))
        (let ((ref-line (if (and ref-title (not (string-empty-p ref-title)))
                            (format "%s · %s" ref-author ref-title)
                          ref-author)))
          (insert indent "    "
                  (propertize ref-line 'face 'emacs-anki-ir-dashboard-meta)
                  "\n"))))
    ;; Line 3: tags
    (let ((tags (emacs-anki-ir-dashboard-item-tags item)))
      (when tags
        (insert indent "    "
                (propertize (mapconcat (lambda (t) (concat "#" t)) tags " ")
                            'face 'emacs-anki-ir-dashboard-tag)
                "\n")))))
```

- [ ] **Step 4: Run tests to verify they pass**

Expected: all 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-dashboard.el test/emacs-anki-ir-dashboard-test.el
git commit -m "feat(ir-dashboard): faces and ewoc pretty-printer"
```

---

### Task 4: Standalone mode — buffer, views, keybindings

**Files:**
- Modify: `lisp/emacs-anki-ir-dashboard.el`
- Test: manual + emacsclient

- [ ] **Step 1: Write failing test for standalone buffer creation**

Append to `test/emacs-anki-ir-dashboard-test.el`:

```elisp
(ert-deftest emacs-anki-ir-dashboard-test-populate-ewoc ()
  "Test ewoc population with items."
  (let ((items (list
                (make-emacs-anki-ir-dashboard-item
                 :card-id 1 :ir-type "article" :title "A1"
                 :priority 30 :status "active" :depth 0
                 :children (list
                            (make-emacs-anki-ir-dashboard-item
                             :card-id 2 :ir-type "extract" :title "E1"
                             :priority 45 :status "active" :depth 1))
                 :expanded-p t))))
    (with-temp-buffer
      (let ((ewoc (ewoc-create #'emacs-anki-ir-dashboard--pp "" "" t)))
        (emacs-anki-ir-dashboard--populate-ewoc ewoc items)
        (let ((text (buffer-substring-no-properties (point-min) (point-max))))
          ;; Both article and (expanded) extract should be present
          (should (string-match-p "A1" text))
          (should (string-match-p "E1" text)))))))
```

- [ ] **Step 2: Run test to verify it fails**

Expected: FAIL — `emacs-anki-ir-dashboard--populate-ewoc` not defined.

- [ ] **Step 3: Implement standalone mode**

Add to `lisp/emacs-anki-ir-dashboard.el` before `(provide ...)`:

```elisp
;;; Ewoc population

(defun emacs-anki-ir-dashboard--populate-ewoc (ewoc items)
  "Populate EWOC with ITEMS (tree, recursive)."
  (dolist (item items)
    (ewoc-enter-last ewoc item)
    ;; If expanded, recurse into children
    (when (and (emacs-anki-ir-dashboard-item-expanded-p item)
               (emacs-anki-ir-dashboard-item-children item))
      (emacs-anki-ir-dashboard--populate-ewoc
       ewoc (emacs-anki-ir-dashboard-item-children item)))))

;;; View state

(defvar-local emacs-anki-ir-dashboard--ewoc nil "Buffer-local ewoc instance.")
(defvar-local emacs-anki-ir-dashboard--view 'contents "Current view symbol.")
(defvar-local emacs-anki-ir-dashboard--roots nil "Root items for current buffer.")
(defvar-local emacs-anki-ir-dashboard--stats-visible nil "Whether stats section is shown.")

;;; Header

(defun emacs-anki-ir-dashboard--header ()
  "Return header string for current view."
  (let* ((view emacs-anki-ir-dashboard--view)
         (roots emacs-anki-ir-dashboard--roots)
         (all-items (emacs-anki-ir-dashboard--flatten roots))
         (articles (cl-count "article" all-items
                             :key #'emacs-anki-ir-dashboard-item-ir-type :test #'equal))
         (extracts (cl-count "extract" all-items
                             :key #'emacs-anki-ir-dashboard-item-ir-type :test #'equal)))
    (format "── IR Dashboard: %s (%d articles, %d extracts) ──\n\n"
            (capitalize (symbol-name view)) articles extracts)))

(defun emacs-anki-ir-dashboard--flatten (items)
  "Flatten tree ITEMS into a flat list."
  (let (result)
    (dolist (item items)
      (push item result)
      (when (emacs-anki-ir-dashboard-item-children item)
        (setq result (nconc (nreverse (emacs-anki-ir-dashboard--flatten
                                        (emacs-anki-ir-dashboard-item-children item)))
                            result))))
    (nreverse result)))

;;; Statistics

(defun emacs-anki-ir-dashboard--stats-string (roots)
  "Generate statistics string from ROOTS."
  (let* ((all (emacs-anki-ir-dashboard--flatten roots))
         (articles (cl-remove-if-not (lambda (i) (equal "article" (emacs-anki-ir-dashboard-item-ir-type i))) all))
         (extracts (cl-remove-if-not (lambda (i) (equal "extract" (emacs-anki-ir-dashboard-item-ir-type i))) all))
         (art-active (cl-count "active" articles :key #'emacs-anki-ir-dashboard-item-status :test #'equal))
         (art-done (cl-count "done" articles :key #'emacs-anki-ir-dashboard-item-status :test #'equal))
         (art-dismissed (cl-count "dismissed" articles :key #'emacs-anki-ir-dashboard-item-status :test #'equal))
         (ext-active (cl-count "active" extracts :key #'emacs-anki-ir-dashboard-item-status :test #'equal))
         (ext-done (cl-count "done" extracts :key #'emacs-anki-ir-dashboard-item-status :test #'equal))
         (due (length (emacs-anki-ir-dashboard--filter-outstanding all)))
         (total-reviews (cl-reduce #'+ all :key #'emacs-anki-ir-dashboard-item-review-count))
         (intervals (mapcar #'emacs-anki-ir-dashboard-item-interval
                            (cl-remove-if (lambda (i) (= 0 (or (emacs-anki-ir-dashboard-item-interval i) 0))) all)))
         (avg-interval (if intervals (/ (cl-reduce #'+ intervals) (float (length intervals))) 0)))
    (format "╭─ Statistics ──────────────────────────────────────╮\n│ Articles: %d (%d active, %d done, %d dismissed)%s│\n│ Extracts: %d (%d active, %d done)%s│\n│ Due today: %d   Avg interval: %.1fd%s│\n│ Total reviews: %d%s│\n╰──────────────────────────────────────────────────╯\n\n"
            (length articles) art-active art-done art-dismissed
            (make-string (max 0 (- 11 (length (number-to-string (length articles))))) ?\s)
            (length extracts) ext-active ext-done
            (make-string (max 0 (- 22 (length (number-to-string (length extracts))))) ?\s)
            due avg-interval
            (make-string (max 0 (- 20 (length (format "%d   Avg interval: %.1fd" due avg-interval)))) ?\s)
            total-reviews
            (make-string (max 0 (- 35 (length (number-to-string total-reviews)))) ?\s))))

;;; Buffer refresh

(defun emacs-anki-ir-dashboard--refresh ()
  "Refresh the dashboard buffer with current view."
  (let ((inhibit-read-only t)
        (pos (point)))
    (erase-buffer)
    (let* ((roots emacs-anki-ir-dashboard--roots)
           (view emacs-anki-ir-dashboard--view)
           (display-items
            (pcase view
              ('contents roots)
              ('outstanding (emacs-anki-ir-dashboard--filter-outstanding
                            (emacs-anki-ir-dashboard--flatten roots)))
              ('pending (emacs-anki-ir-dashboard--filter-pending
                        (emacs-anki-ir-dashboard--flatten roots)))
              ('dismissed (emacs-anki-ir-dashboard--filter-dismissed
                          (emacs-anki-ir-dashboard--flatten roots))))))
      ;; Stats section
      (when emacs-anki-ir-dashboard--stats-visible
        (insert (emacs-anki-ir-dashboard--stats-string roots)))
      ;; Ewoc
      (setq emacs-anki-ir-dashboard--ewoc
            (ewoc-create #'emacs-anki-ir-dashboard--pp
                         (emacs-anki-ir-dashboard--header) "" t))
      (emacs-anki-ir-dashboard--populate-ewoc
       emacs-anki-ir-dashboard--ewoc display-items))
    (goto-char (min pos (point-max)))))

;;; Interactive commands

(defun emacs-anki-ir-dashboard--view-contents ()
  "Switch to Contents view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'contents)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--view-outstanding ()
  "Switch to Outstanding view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'outstanding)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--view-pending ()
  "Switch to Pending view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'pending)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--view-dismissed ()
  "Switch to Dismissed view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'dismissed)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--toggle-stats ()
  "Toggle statistics section."
  (interactive)
  (setq emacs-anki-ir-dashboard--stats-visible
        (not emacs-anki-ir-dashboard--stats-visible))
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--refresh-data ()
  "Re-fetch data from Anki and refresh."
  (interactive)
  (emacs-anki-ir-dashboard--invalidate-cache)
  (setq emacs-anki-ir-dashboard--roots (emacs-anki-ir-dashboard--fetch))
  (emacs-anki-ir-dashboard--refresh)
  (message "[IR Dashboard] Refreshed"))

(defun emacs-anki-ir-dashboard--toggle-fold ()
  "Toggle fold state of item at point."
  (interactive)
  (when-let* ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc))
              (item (ewoc-data node)))
    (when (emacs-anki-ir-dashboard-item-children item)
      (setf (emacs-anki-ir-dashboard-item-expanded-p item)
            (not (emacs-anki-ir-dashboard-item-expanded-p item)))
      (emacs-anki-ir-dashboard--refresh))))

(defun emacs-anki-ir-dashboard--toggle-fold-all ()
  "Toggle all folds."
  (interactive)
  (let ((any-expanded nil))
    (dolist (item emacs-anki-ir-dashboard--roots)
      (when (emacs-anki-ir-dashboard-item-expanded-p item)
        (setq any-expanded t)))
    (dolist (item (emacs-anki-ir-dashboard--flatten emacs-anki-ir-dashboard--roots))
      (when (emacs-anki-ir-dashboard-item-children item)
        (setf (emacs-anki-ir-dashboard-item-expanded-p item) (not any-expanded)))))
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--item-at-point ()
  "Return dashboard item at point."
  (when-let* ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
    (ewoc-data node)))

(defun emacs-anki-ir-dashboard--goto-org ()
  "Jump to org heading for item at point."
  (interactive)
  (when-let* ((item (emacs-anki-ir-dashboard--item-at-point))
              (org-id (emacs-anki-ir-dashboard-item-org-id item)))
    (let ((marker (org-id-find org-id 'marker)))
      (if marker
          (progn (pop-to-buffer (marker-buffer marker))
                 (goto-char marker)
                 (org-show-subtree))
        (message "[IR Dashboard] Org heading not found for %s" org-id)))))

(defun emacs-anki-ir-dashboard--action ()
  "Execute view-dependent action on item at point.
Contents: jump to org heading.  Outstanding: start IR session."
  (interactive)
  (if (eq emacs-anki-ir-dashboard--view 'outstanding)
      (emacs-anki-ir-dashboard--start-session)
    (emacs-anki-ir-dashboard--goto-org)))

(defun emacs-anki-ir-dashboard--start-session ()
  "Start IR reading session."
  (interactive)
  (emacs-anki-ir-read))

(defun emacs-anki-ir-dashboard--priority-up ()
  "Increase priority (lower number) of item at point."
  (interactive)
  (when-let* ((item (emacs-anki-ir-dashboard--item-at-point))
              (org-id (emacs-anki-ir-dashboard-item-org-id item)))
    (let ((new-pri (max 1 (- (emacs-anki-ir-dashboard-item-priority item)
                              emacs-anki-ir-priority-step))))
      (setf (emacs-anki-ir-dashboard-item-priority item) new-pri)
      ;; Update Anki
      (emacs-anki-ir--rpc "note_update"
                       `((noteId . ,(emacs-anki-ir-dashboard-item-note-id item))
                         (fields . ((IRPriority . ,(number-to-string new-pri))))) 10)
      (ewoc-invalidate emacs-anki-ir-dashboard--ewoc
                       (ewoc-locate emacs-anki-ir-dashboard--ewoc))
      (message "Priority: %d" new-pri))))

(defun emacs-anki-ir-dashboard--priority-down ()
  "Decrease priority (higher number) of item at point."
  (interactive)
  (when-let* ((item (emacs-anki-ir-dashboard--item-at-point))
              (org-id (emacs-anki-ir-dashboard-item-org-id item)))
    (let ((new-pri (min 100 (+ (emacs-anki-ir-dashboard-item-priority item)
                                emacs-anki-ir-priority-step))))
      (setf (emacs-anki-ir-dashboard-item-priority item) new-pri)
      (emacs-anki-ir--rpc "note_update"
                       `((noteId . ,(emacs-anki-ir-dashboard-item-note-id item))
                         (fields . ((IRPriority . ,(number-to-string new-pri))))) 10)
      (ewoc-invalidate emacs-anki-ir-dashboard--ewoc
                       (ewoc-locate emacs-anki-ir-dashboard--ewoc))
      (message "Priority: %d" new-pri))))

(defun emacs-anki-ir-dashboard--mark-done ()
  "Mark item at point as done."
  (interactive)
  (when-let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (setf (emacs-anki-ir-dashboard-item-status item) "done")
    (emacs-anki-ir--rpc "cards_suspend"
                     `((cardIds . (,(emacs-anki-ir-dashboard-item-card-id item)))) 10)
    (emacs-anki-ir--rpc "note_update"
                     `((noteId . ,(emacs-anki-ir-dashboard-item-note-id item))
                       (fields . ((IRStatus . "done")))) 10)
    (ewoc-invalidate emacs-anki-ir-dashboard--ewoc
                     (ewoc-locate emacs-anki-ir-dashboard--ewoc))
    (message "Marked done")))

(defun emacs-anki-ir-dashboard--dismiss ()
  "Dismiss item at point."
  (interactive)
  (when-let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (setf (emacs-anki-ir-dashboard-item-status item) "dismissed")
    (emacs-anki-ir--rpc "cards_suspend"
                     `((cardIds . (,(emacs-anki-ir-dashboard-item-card-id item)))) 10)
    (emacs-anki-ir--rpc "note_update"
                     `((noteId . ,(emacs-anki-ir-dashboard-item-note-id item))
                       (fields . ((IRStatus . "dismissed")))) 10)
    (ewoc-invalidate emacs-anki-ir-dashboard--ewoc
                     (ewoc-locate emacs-anki-ir-dashboard--ewoc))
    (message "Dismissed")))

(defun emacs-anki-ir-dashboard--reactivate ()
  "Reactivate done/dismissed item at point."
  (interactive)
  (when-let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (setf (emacs-anki-ir-dashboard-item-status item) "active")
    (emacs-anki-ir--rpc "cards_unsuspend"
                     `((cardIds . (,(emacs-anki-ir-dashboard-item-card-id item)))) 10)
    (emacs-anki-ir--rpc "note_update"
                     `((noteId . ,(emacs-anki-ir-dashboard-item-note-id item))
                       (fields . ((IRStatus . "active")))) 10)
    (ewoc-invalidate emacs-anki-ir-dashboard--ewoc
                     (ewoc-locate emacs-anki-ir-dashboard--ewoc))
    (message "Reactivated")))

;;; Keymap

(defvar emacs-anki-ir-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "n") #'ewoc-next)
    (define-key map (kbd "p") #'ewoc-prev)
    (define-key map (kbd "TAB") #'emacs-anki-ir-dashboard--toggle-fold)
    (define-key map (kbd "<backtab>") #'emacs-anki-ir-dashboard--toggle-fold-all)
    (define-key map (kbd "RET") #'emacs-anki-ir-dashboard--action)
    (define-key map (kbd "1") #'emacs-anki-ir-dashboard--view-contents)
    (define-key map (kbd "2") #'emacs-anki-ir-dashboard--view-outstanding)
    (define-key map (kbd "3") #'emacs-anki-ir-dashboard--view-pending)
    (define-key map (kbd "4") #'emacs-anki-ir-dashboard--view-dismissed)
    (define-key map (kbd "s") #'emacs-anki-ir-dashboard--toggle-stats)
    (define-key map (kbd "g") #'emacs-anki-ir-dashboard--refresh-data)
    (define-key map (kbd "o") #'emacs-anki-ir-dashboard--goto-org)
    (define-key map (kbd "L") #'emacs-anki-ir-dashboard--start-session)
    (define-key map (kbd "+") #'emacs-anki-ir-dashboard--priority-up)
    (define-key map (kbd "-") #'emacs-anki-ir-dashboard--priority-down)
    (define-key map (kbd "D") #'emacs-anki-ir-dashboard--mark-done)
    (define-key map (kbd "d") #'emacs-anki-ir-dashboard--dismiss)
    (define-key map (kbd "R") #'emacs-anki-ir-dashboard--reactivate)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "?") #'emacs-anki-ir-dashboard--help)
    map))

;;; Major mode

(define-derived-mode emacs-anki-ir-dashboard-mode special-mode "IR-Dashboard"
  "Major mode for the IR Dashboard buffer."
  :group 'emacs-anki-ir
  (setq truncate-lines t)
  (setq buffer-read-only t))

;;; Help

(defun emacs-anki-ir-dashboard--help ()
  "Show dashboard keybinding help."
  (interactive)
  (let ((buf (get-buffer-create "*IR Dashboard Help*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "IR Dashboard — Key Bindings\n")
        (insert (make-string 40 ?─) "\n\n")
        (insert "VIEWS:\n")
        (insert "  1          Contents (tree)\n")
        (insert "  2          Outstanding (due today)\n")
        (insert "  3          Pending (new items)\n")
        (insert "  4          Dismissed\n")
        (insert "  s          Toggle statistics\n")
        (insert "  g          Refresh from Anki\n\n")
        (insert "NAVIGATION:\n")
        (insert "  n/p        Next/previous item\n")
        (insert "  TAB        Toggle fold\n")
        (insert "  S-TAB      Toggle all folds\n")
        (insert "  RET        Action (view-dependent)\n\n")
        (insert "ACTIONS:\n")
        (insert "  o          Jump to org heading\n")
        (insert "  L          Start IR session\n")
        (insert "  +/-        Priority up/down\n")
        (insert "  D          Mark done\n")
        (insert "  d          Dismiss\n")
        (insert "  R          Reactivate\n")
        (insert "  q          Quit\n")
        (insert "  ?          This help\n")
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buf)))

;;; Entry point

;;;###autoload
(defun emacs-anki-ir-dashboard ()
  "Open the IR Dashboard."
  (interactive)
  (let ((buf (get-buffer-create "*IR Dashboard*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'emacs-anki-ir-dashboard-mode)
        (emacs-anki-ir-dashboard-mode))
      (setq emacs-anki-ir-dashboard--roots (emacs-anki-ir-dashboard--fetch))
      (emacs-anki-ir-dashboard--refresh))
    (pop-to-buffer buf)))
```

- [ ] **Step 4: Run tests**

Expected: all 6 tests pass.

- [ ] **Step 5: Manual verification via emacsclient**

```bash
SOCK=.run/vanilla-server/emacs-anki-vanilla
emacsclient -s "$SOCK" --eval '
(progn
  (load-file "lisp/emacs-anki-ir-dashboard.el")
  (emacs-anki-ir-dashboard)
  (buffer-name (current-buffer)))'
```

Expected: `"*IR Dashboard*"`

- [ ] **Step 6: Commit**

```bash
git add lisp/emacs-anki-ir-dashboard.el test/emacs-anki-ir-dashboard-test.el
git commit -m "feat(ir-dashboard): standalone mode with views, keybindings, actions"
```

---

### Task 5: Sidebar mode

**Files:**
- Modify: `lisp/emacs-anki-ir-dashboard.el`
- Modify: `lisp/emacs-anki-ir.el` (hook points)

- [ ] **Step 1: Implement sidebar**

Add to `lisp/emacs-anki-ir-dashboard.el` before `(provide ...)`:

```elisp
;;; Sidebar mode

(defvar emacs-anki-ir-dashboard-sidebar-width 30
  "Width of the IR sidebar window.")

(defun emacs-anki-ir-dashboard-sidebar--pp (item)
  "Compact single-line pretty-printer for sidebar."
  (let* ((depth (or (emacs-anki-ir-dashboard-item-depth item) 0))
         (indent (make-string (* 2 depth) ?\s))
         (icon (emacs-anki-ir-dashboard--type-icon
                (emacs-anki-ir-dashboard-item-ir-type item)))
         (title (or (emacs-anki-ir-dashboard-item-title item) ""))
         (max-width (- emacs-anki-ir-dashboard-sidebar-width 4 (* 2 depth)))
         (done-p (member (emacs-anki-ir-dashboard-item-status item)
                         '("done" "dismissed")))
         (face (if done-p 'emacs-anki-ir-dashboard-done
                 'emacs-anki-ir-dashboard-title)))
    (insert indent icon " "
            (propertize (truncate-string-to-width title (max 5 max-width) nil nil "...")
                        'face face)
            "\n")))

(defun emacs-anki-ir-dashboard-sidebar-open ()
  "Open or update the IR sidebar for the current session."
  (when emacs-anki-ir--session
    (let* ((buf (get-buffer-create "*IR Sidebar*"))
           (session emacs-anki-ir--session)
           (queue (emacs-anki-ir-session-queue session))
           (idx (emacs-anki-ir-session-current-index session))
           (card (emacs-anki-ir-session-current-card session)))
      (with-current-buffer buf
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (propertize "IR Sidebar\n" 'face 'bold))
          (insert (make-string 28 ?─) "\n\n")
          ;; Queue preview
          (insert (propertize (format "Queue (%d/%d)\n" (1+ idx) (length queue))
                              'face 'emacs-anki-ir-dashboard-meta))
          (cl-loop for i from 0 below (length queue)
                   for c = (nth i queue)
                   for type = (or (alist-get 'irType c) "?")
                   for title = (or (alist-get 'Title (alist-get 'fields c)) "?")
                   for icon = (emacs-anki-ir-dashboard--type-icon type)
                   for marker = (if (= i idx) "→ " "  ")
                   do (insert marker icon " "
                             (truncate-string-to-width title 22 nil nil "...")
                             "\n"))
          (insert "\n")
          ;; Current tree: children of current card
          (when card
            (insert (propertize "Current Tree\n" 'face 'emacs-anki-ir-dashboard-meta))
            (let ((org-id (alist-get 'OrgID (alist-get 'fields card))))
              (when org-id
                (condition-case nil
                    (let ((children (emacs-anki-ir-dashboard--collect-org-children org-id)))
                      (if children
                          (dolist (child children)
                            (emacs-anki-ir-dashboard-sidebar--pp child))
                        (insert "  (no children)\n")))
                  (error (insert "  (org lookup failed)\n"))))))
          ;; Stats line
          (insert "\n" (make-string 28 ?─) "\n")
          (when card
            (let ((pri (alist-get 'irPriority card))
                  (interval (alist-get 'IRInterval (alist-get 'fields card))))
              (insert (format "P:%s  ↻%s"
                              (or (and pri (number-to-string pri)) "?")
                              (or interval "?"))
                      "\n")))
          (goto-char (point-min))
          (special-mode)))
      ;; Display as side window
      (unless (get-buffer-window buf)
        (display-buffer-in-side-window
         buf `((side . left)
               (window-width . ,emacs-anki-ir-dashboard-sidebar-width)
               (slot . 0)))))))

(defun emacs-anki-ir-dashboard--collect-org-children (parent-org-id)
  "Collect child items from org files for PARENT-ORG-ID.
Returns list of `emacs-anki-ir-dashboard-item' for children found."
  (let ((marker (org-id-find parent-org-id 'marker))
        result)
    (when marker
      (with-current-buffer (marker-buffer marker)
        (save-excursion
          (goto-char marker)
          (org-map-entries
           (lambda ()
             (let ((ir-type (org-entry-get nil "ANKI_IR_TYPE"))
                   (ir-from (org-entry-get nil "ANKI_IR_FROM")))
               (when (or (and ir-type
                              (equal (org-entry-get nil "ANKI_IR_PARENT") parent-org-id))
                         (equal ir-from parent-org-id))
                 (push (make-emacs-anki-ir-dashboard-item
                        :ir-type (or ir-type
                                     (if (equal (org-entry-get nil "ANKI_NOTE_TYPE") "Cloze")
                                         "cloze" "qa"))
                        :title (org-get-heading t t t t)
                        :org-id (org-entry-get nil "ID")
                        :depth 1)
                       result))))
           nil 'tree))))
    (nreverse result)))

(defun emacs-anki-ir-dashboard-sidebar-close ()
  "Close the IR sidebar."
  (when-let* ((buf (get-buffer "*IR Sidebar*"))
              (win (get-buffer-window buf)))
    (delete-window win))
  (when-let* ((buf (get-buffer "*IR Sidebar*")))
    (kill-buffer buf)))

(defun emacs-anki-ir-dashboard-sidebar-refresh ()
  "Refresh the sidebar if it exists."
  (when (get-buffer "*IR Sidebar*")
    (emacs-anki-ir-dashboard-sidebar-open)))
```

- [ ] **Step 2: Add hooks to IR session lifecycle**

In `lisp/emacs-anki-ir.el`, add sidebar calls at these locations:

After session starts (in `emacs-anki-ir-read`, after `setq emacs-anki-ir--session`):
```elisp
(when (require 'emacs-anki-ir-dashboard nil t)
  (emacs-anki-ir-dashboard-sidebar-open))
```

In `emacs-anki-ir--advance`, after `emacs-anki-ir--present-card`:
```elisp
(when (require 'emacs-anki-ir-dashboard nil t)
  (emacs-anki-ir-dashboard-sidebar-refresh))
```

In `emacs-anki-ir--end-session`, before `setq emacs-anki-ir--session nil`:
```elisp
(when (require 'emacs-anki-ir-dashboard nil t)
  (emacs-anki-ir-dashboard-sidebar-close)
  ;; Refresh standalone dashboard if open
  (when-let* ((buf (get-buffer "*IR Dashboard*")))
    (with-current-buffer buf
      (emacs-anki-ir-dashboard--refresh-data))))
```

In `emacs-anki-ir-extract`, after `(deactivate-mark)`:
```elisp
(when (require 'emacs-anki-ir-dashboard nil t)
  (emacs-anki-ir-dashboard-sidebar-refresh))
```

In `emacs-anki-ir-cloze`, after `(deactivate-mark)`:
```elisp
(when (require 'emacs-anki-ir-dashboard nil t)
  (emacs-anki-ir-dashboard-sidebar-refresh))
```

In `emacs-anki-ir-qa`, after `(deactivate-mark)`:
```elisp
(when (require 'emacs-anki-ir-dashboard nil t)
  (emacs-anki-ir-dashboard-sidebar-refresh))
```

- [ ] **Step 3: Manual test**

```bash
SOCK=.run/vanilla-server/emacs-anki-vanilla
emacsclient -s "$SOCK" --eval '
(progn
  (load-file "lisp/emacs-anki-ir-dashboard.el")
  (load-file "lisp/emacs-anki-ir.el")
  ;; Check sidebar functions exist
  (list :open (fboundp (quote emacs-anki-ir-dashboard-sidebar-open))
        :close (fboundp (quote emacs-anki-ir-dashboard-sidebar-close))
        :refresh (fboundp (quote emacs-anki-ir-dashboard-sidebar-refresh))))'
```

Expected: `(:open t :close t :refresh t)`

- [ ] **Step 4: Commit**

```bash
git add lisp/emacs-anki-ir-dashboard.el lisp/emacs-anki-ir.el
git commit -m "feat(ir-dashboard): sidebar mode with session lifecycle hooks"
```

---

### Task 6: Integration — require, keybinding, refresh triggers

**Files:**
- Modify: `lisp/emacs-anki-ir.el` (require)
- Modify: `lisp/emacs-anki.el` (decks buffer keybinding)

- [ ] **Step 1: Add require in emacs-anki-ir.el**

At the top of `lisp/emacs-anki-ir.el`, add after existing requires:

```elisp
(require 'emacs-anki-ir-dashboard)
```

- [ ] **Step 2: Add keybinding in decks buffer**

In `lisp/emacs-anki.el`, find the decks keymap where `"I"` is bound to `emacs-anki-ir-read` and add:

```elisp
(define-key map (kbd "C-i") #'emacs-anki-ir-dashboard)
```

- [ ] **Step 3: Run all ERT tests**

```bash
SOCK=.run/vanilla-server/emacs-anki-vanilla
emacsclient -s "$SOCK" --eval '
(progn
  (load-file "lisp/emacs-anki-ir-dashboard.el")
  (load-file "test/emacs-anki-ir-dashboard-test.el")
  (load-file "test/emacs-anki-ir-state-test.el")
  (load-file "test/emacs-anki-ir-test.el")
  (ert-run-tests-batch "^emacs-anki-ir"))'
```

Expected: all tests pass (existing IR tests + new dashboard tests).

- [ ] **Step 4: End-to-end manual test**

```bash
SOCK=.run/vanilla-server/emacs-anki-vanilla
emacsclient -s "$SOCK" --eval '
(progn
  (emacs-anki-ir-dashboard)
  (list :buffer (buffer-name)
        :view emacs-anki-ir-dashboard--view
        :items (length emacs-anki-ir-dashboard--roots)))'
```

Expected: `(:buffer "*IR Dashboard*" :view contents :items N)`

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir.el lisp/emacs-anki.el
git commit -m "feat(ir-dashboard): integration with require and decks keybinding"
```
