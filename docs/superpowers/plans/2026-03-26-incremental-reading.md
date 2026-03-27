# Incremental Reading Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement SuperMemo-grade incremental reading for emacs-anki, where Org stores content/metadata and Anki serves as an invisible SRS scheduling engine.

**Architecture:** Org-first design with extensible backend plugin system. IR engine manages reading sessions in Emacs with IR-specific actions (Extract, Cloze, Done, Postpone, etc.). Meta cards in Anki provide interval scheduling via `cards_set_due_date`; content cards (cloze/QA) use native Anki SRS via filtered study deck. Single `IR` deck holds both types.

**Tech Stack:** Emacs Lisp (cl-lib, org, org-id), Python (Anki bridge), ERT (testing)

**Spec:** `docs/superpowers/specs/2026-03-26-incremental-reading-design.md`

---

## File Structure

```
lisp/
├── emacs-anki.el                      ← existing, minimal changes (autoloads + bridge handler)
├── emacs-anki-ir.el                   ← IR core engine: session, queue, grading, actions
├── emacs-anki-ir-state.el             ← Org State Manager: property CRUD, hierarchy, references
├── emacs-anki-ir-backend.el           ← Backend Registry: cl-defgeneric interface + dispatch
├── emacs-anki-ir-backend-org.el       ← Org backend implementation
├── emacs-anki-ir-backend-pdf.el       ← PDF backend (optional pdf-tools/org-noter)
├── emacs-anki-ir-backend-epub.el      ← EPUB backend (optional nov/org-noter)
├── emacs-anki-ir-backend-eww.el       ← EWW backend
scripts/
├── emacs_anki_bridge.py               ← existing, add ir_due_cards handler

test/
├── emacs-anki-ir-test.el              ← IR core + session tests
├── emacs-anki-ir-state-test.el        ← State Manager tests
├── emacs-anki-ir-backend-test.el      ← Backend interface + org backend tests
└── emacs-anki-ir-import-test.el       ← Import pipeline tests
```

**Dependency build order:** Bridge API → Backend Registry → Org State Manager → Org Backend → **Meta Model Provisioning** → IR Core Engine → IR Actions → Import Pipeline → Integration

---

### Task 1: Bridge API — `ir_due_cards` endpoint

**Files:**
- Modify: `scripts/emacs_anki_bridge.py` (add handler)
- Modify: `lisp/emacs-anki.el` (add Elisp wrapper)
- Test: `test/emacs-anki-ir-test.el` (RPC mock test)

- [ ] **Step 1: Write failing test for `ir_due_cards` RPC wrapper**

```elisp
;; test/emacs-anki-ir-test.el
(require 'ert)

(ert-deftest emacs-anki-ir-test-due-cards-rpc ()
  "Test ir_due_cards RPC call returns expected structure."
  (let ((emacs-anki-ir-deck "IR"))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional timeout)
                 (should (equal api "ir_due_cards"))
                 (should (equal (alist-get 'deck args) "IR"))
                 (list (list (cons 'cardId 101)
                             (cons 'noteId 201)
                             (cons 'modelName "IR Meta")
                             (cons 'fields '((IRType . "article")
                                             (Title . "Test Article")
                                             (OrgID . "test-uuid")))
                             (cons 'due 19843)
                             (cons 'queue 2)
                             (cons 'type 2)
                             (cons 'tags '("ir")))))))
      (let ((cards (emacs-anki-ir--fetch-due-cards)))
        (should (= (length cards) 1))
        (should (equal (alist-get 'cardId (car cards)) 101))
        (should (equal (alist-get 'modelName (car cards)) "IR Meta"))))))
```

- [ ] **Step 2: Run test to verify it fails**

Run: `emacs --batch -l ert -l test/emacs-anki-ir-test.el -f ert-run-tests-batch-and-exit`
Expected: FAIL — `emacs-anki-ir--fetch-due-cards` not defined

- [ ] **Step 3: Write Python bridge handler**

In `scripts/emacs_anki_bridge.py`, add handler inside the dispatch dict:

```python
def _ir_due_cards(self, args):
    col = self._col_obj()
    deck = args.get("deck", "IR")
    include_suspended = args.get("include_suspended", False)
    query = f'"deck:{deck}" is:due'
    if include_suspended:
        query = f'"deck:{deck}"'
    card_ids = col.find_cards(query)
    results = []
    for cid in card_ids:
        card = col.get_card(cid)
        note = card.note()
        fields = {}
        for name, val in zip(note.keys(), note.values()):
            fields[name] = val
        results.append({
            "cardId": card.id,
            "noteId": note.id,
            "modelName": note.note_type()["name"],
            "fields": fields,
            "due": card.due,
            "queue": card.queue,
            "type": card.type,
            "tags": note.tags,
        })
    return results
```

Register in dispatch: `"ir_due_cards": self._ir_due_cards,`

- [ ] **Step 4: Write Elisp wrapper function**

In `lisp/emacs-anki.el`, add near the end (before `provide`):

```elisp
;;;###autoload
(defun emacs-anki-ir--fetch-due-cards ()
  "Fetch all due cards from the IR deck via bridge."
  (emacs-anki--rpc "ir_due_cards"
                   `((deck . ,(or (bound-and-true-p emacs-anki-ir-deck) "IR")))
                   30))
```

- [ ] **Step 5: Run test to verify it passes**

Run: `emacs --batch -l ert -l lisp/emacs-anki.el -l test/emacs-anki-ir-test.el -f ert-run-tests-batch-and-exit`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add scripts/emacs_anki_bridge.py lisp/emacs-anki.el test/emacs-anki-ir-test.el
git commit -m "feat(ir): add ir_due_cards bridge endpoint and Elisp wrapper"
```

---

### Task 2: Backend Registry — Generic Interface

**Files:**
- Create: `lisp/emacs-anki-ir-backend.el`
- Test: `test/emacs-anki-ir-backend-test.el`

- [ ] **Step 1: Write failing test for backend dispatch**

```elisp
;; test/emacs-anki-ir-backend-test.el
(require 'ert)
(require 'emacs-anki-ir-backend)

(ert-deftest emacs-anki-ir-backend-test-resolve ()
  "Test backend resolution by major-mode."
  (should (eq (emacs-anki-ir-backend--resolve 'org-mode)
              'emacs-anki-ir-backend-org))
  (should (eq (emacs-anki-ir-backend--resolve 'pdf-view-mode)
              'emacs-anki-ir-backend-pdf))
  (should-not (emacs-anki-ir-backend--resolve 'fundamental-mode)))

(ert-deftest emacs-anki-ir-backend-test-register ()
  "Test custom backend registration."
  (let ((emacs-anki-ir-backend-alist
         (copy-alist emacs-anki-ir-backend-alist)))
    (emacs-anki-ir-backend-register 'custom-mode 'my-backend)
    (should (eq (emacs-anki-ir-backend--resolve 'custom-mode) 'my-backend))))
```

- [ ] **Step 2: Run test to verify it fails**

Run: `emacs --batch -l ert -l test/emacs-anki-ir-backend-test.el -f ert-run-tests-batch-and-exit`
Expected: FAIL — `emacs-anki-ir-backend` not found

- [ ] **Step 3: Implement backend registry**

```elisp
;; lisp/emacs-anki-ir-backend.el
;;; emacs-anki-ir-backend.el --- Backend registry for IR -*- lexical-binding: t; -*-

(require 'cl-lib)

;;; Generic interface

(cl-defgeneric emacs-anki-ir-backend-open (backend source position)
  "Open SOURCE file and navigate to POSITION.")

(cl-defgeneric emacs-anki-ir-backend-get-region-text (backend)
  "Return text of current active region.")

(cl-defgeneric emacs-anki-ir-backend-get-position (backend)
  "Return current cursor position in backend-specific format.")

(cl-defgeneric emacs-anki-ir-backend-get-source-ref (backend)
  "Return source reference plist (:file :page :pos :title).")

(cl-defgeneric emacs-anki-ir-backend-highlight-region (backend beg end)
  "Highlight region from BEG to END.")

(cl-defgeneric emacs-anki-ir-backend-ignore-region (backend beg end)
  "Mark region from BEG to END as ignored (visual de-emphasis).")

(cl-defgeneric emacs-anki-ir-backend-get-read-point (backend)
  "Return stored read-point in backend-specific format.")

(cl-defgeneric emacs-anki-ir-backend-set-read-point (backend position)
  "Store read-point at POSITION.")

(cl-defgeneric emacs-anki-ir-backend-split-points (backend)
  "Return list of split point positions.")

;;; Registry

(defcustom emacs-anki-ir-backend-alist
  '((org-mode       . emacs-anki-ir-backend-org)
    (pdf-view-mode  . emacs-anki-ir-backend-pdf)
    (nov-mode       . emacs-anki-ir-backend-epub)
    (eww-mode       . emacs-anki-ir-backend-eww))
  "Alist mapping major-mode symbols to backend symbols."
  :type '(alist :key-type symbol :value-type symbol)
  :group 'emacs-anki-ir)

(defun emacs-anki-ir-backend--resolve (mode)
  "Resolve MODE to a backend symbol, or nil if none registered."
  (alist-get mode emacs-anki-ir-backend-alist))

(defun emacs-anki-ir-backend-register (mode backend)
  "Register BACKEND for MODE."
  (setf (alist-get mode emacs-anki-ir-backend-alist) backend))

(defun emacs-anki-ir-backend--current ()
  "Return backend for current buffer's major-mode, loading if needed.
Returns nil if no backend registered or dependency missing."
  (when-let* ((backend-sym (emacs-anki-ir-backend--resolve major-mode)))
    (require backend-sym nil t)
    backend-sym))

(provide 'emacs-anki-ir-backend)
;;; emacs-anki-ir-backend.el ends here
```

- [ ] **Step 4: Run test to verify it passes**

Run: `emacs --batch -l ert -l lisp/emacs-anki-ir-backend.el -l test/emacs-anki-ir-backend-test.el -f ert-run-tests-batch-and-exit`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-backend.el test/emacs-anki-ir-backend-test.el
git commit -m "feat(ir): add backend registry with generic interface"
```

---

### Task 3: Org State Manager — Property CRUD & Hierarchy

**Files:**
- Create: `lisp/emacs-anki-ir-state.el`
- Test: `test/emacs-anki-ir-state-test.el`

- [ ] **Step 1: Write failing tests for property CRUD**

```elisp
;; test/emacs-anki-ir-state-test.el
(require 'ert)
(require 'org)
(require 'org-id)
(require 'emacs-anki-ir-state)

(ert-deftest emacs-anki-ir-state-test-set-get-property ()
  "Test IR property set and get."
  (with-temp-buffer
    (org-mode)
    (insert "* Test Heading\n")
    (goto-char (point-min))
    (emacs-anki-ir-state--set-prop "ANKI_IR_TYPE" "article")
    (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "article"))))

(ert-deftest emacs-anki-ir-state-test-init-article ()
  "Test article heading initialization with IR properties."
  (with-temp-buffer
    (org-mode)
    (insert "* Test Article\n")
    (goto-char (point-min))
    (let ((id (emacs-anki-ir-state--init-article
               "Test Article" 50 nil
               '(:ref-title "Source" :ref-author "Author" :ref-source "url"))))
      (should id)
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "article"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "active"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY") "50"))
      (should (org-entry-get nil "ID")))))

(ert-deftest emacs-anki-ir-state-test-create-extract ()
  "Test child extract creation under parent heading."
  (with-temp-buffer
    (org-mode)
    (insert "* Parent Article\n:PROPERTIES:\n:ID: parent-uuid\n:ANKI_IR_TYPE: article\n:ANKI_IR_PRIORITY: 50\n:ANKI_IR_REF_TITLE: Source Title\n:ANKI_IR_REF_AUTHOR: Author\n:END:\nBody text.\n")
    (goto-char (point-min))
    (let ((child-id (emacs-anki-ir-state--create-extract
                     "Extracted text here" nil)))
      (should child-id)
      ;; Navigate to the new child heading
      (org-goto-first-child)
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "extract"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_PARENT") "parent-uuid"))
      ;; Reference propagation
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE") "Source Title"))
      (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_REF_AUTHOR") "Author")))))

(ert-deftest emacs-anki-ir-state-test-status-transitions ()
  "Test status transition: active -> done -> active."
  (with-temp-buffer
    (org-mode)
    (insert "* Test\n:PROPERTIES:\n:ANKI_IR_STATUS: active\n:END:\n")
    (goto-char (point-min))
    (emacs-anki-ir-state--set-status "done")
    (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "done"))
    (emacs-anki-ir-state--set-status "active")
    (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "active"))))

(ert-deftest emacs-anki-ir-state-test-find-children ()
  "Test finding child extracts by parent ID."
  (with-temp-buffer
    (org-mode)
    (insert "* Parent\n:PROPERTIES:\n:ID: parent-1\n:END:\n")
    (insert "** Child 1\n:PROPERTIES:\n:ID: child-1\n:ANKI_IR_PARENT: parent-1\n:END:\n")
    (insert "** Child 2\n:PROPERTIES:\n:ID: child-2\n:ANKI_IR_PARENT: parent-1\n:END:\n")
    (insert "* Other\n:PROPERTIES:\n:ID: other-1\n:END:\n")
    (let ((children (emacs-anki-ir-state--find-children-in-buffer "parent-1")))
      (should (= (length children) 2)))))

(ert-deftest emacs-anki-ir-state-test-scheduling ()
  "Test interval scheduling calculation."
  (should (= (emacs-anki-ir-state--calc-next-interval 1.0 2.0) 2.0))
  (should (= (emacs-anki-ir-state--calc-next-interval 4.0 2.0) 8.0))
  (should (= (emacs-anki-ir-state--calc-next-interval 4.0 1.5) 6.0)))
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `emacs --batch -l ert -l test/emacs-anki-ir-state-test.el -f ert-run-tests-batch-and-exit`
Expected: FAIL — `emacs-anki-ir-state` not found

- [ ] **Step 3: Implement Org State Manager**

```elisp
;; lisp/emacs-anki-ir-state.el
;;; emacs-anki-ir-state.el --- Org state manager for IR -*- lexical-binding: t; -*-

(require 'org)
(require 'org-id)
(require 'cl-lib)

;;; Configuration

(defcustom emacs-anki-ir-default-priority 50
  "Default priority for new articles (0-100, lower = higher priority)."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-extract-priority-boost 5
  "Extract priority = max(0, parent_priority - this value)."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-initial-interval 1.0
  "Initial interval in days for new articles."
  :type 'float :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-extract-initial-interval 2.0
  "Initial interval in days for new extracts."
  :type 'float :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-default-a-factor 2.0
  "Default interval growth multiplier."
  :type 'float :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-again-interval 1
  "Interval in days for Again grading."
  :type 'integer :group 'emacs-anki-ir)

;;; Property CRUD

(defun emacs-anki-ir-state--get-prop (prop)
  "Get IR property PROP at point."
  (org-entry-get nil prop))

(defun emacs-anki-ir-state--set-prop (prop value)
  "Set IR property PROP to VALUE at point."
  (org-entry-put nil prop value))

(defun emacs-anki-ir-state--set-status (status)
  "Set ANKI_IR_STATUS to STATUS at point.
Valid values: \"active\", \"done\", \"dismissed\"."
  (unless (member status '("active" "done" "dismissed"))
    (error "Invalid IR status: %s" status))
  (emacs-anki-ir-state--set-prop "ANKI_IR_STATUS" status))

;;; Scheduling

(defun emacs-anki-ir-state--calc-next-interval (current-interval a-factor)
  "Calculate next interval: CURRENT-INTERVAL * A-FACTOR."
  (* current-interval a-factor))

(defun emacs-anki-ir-state--get-interval ()
  "Get current interval as float, defaulting to initial-interval."
  (let ((val (emacs-anki-ir-state--get-prop "ANKI_IR_INTERVAL")))
    (if val (string-to-number val) emacs-anki-ir-initial-interval)))

(defun emacs-anki-ir-state--get-a-factor ()
  "Get current A-factor as float."
  (let ((val (emacs-anki-ir-state--get-prop "ANKI_IR_A_FACTOR")))
    (if val (string-to-number val) emacs-anki-ir-default-a-factor)))

(defun emacs-anki-ir-state--get-review-count ()
  "Get review count as integer."
  (let ((val (emacs-anki-ir-state--get-prop "ANKI_IR_REVIEW_COUNT")))
    (if val (string-to-number val) 0)))

(defun emacs-anki-ir-state--record-good ()
  "Record Good grading: grow interval, increment review count."
  (let* ((interval (emacs-anki-ir-state--get-interval))
         (a-factor (emacs-anki-ir-state--get-a-factor))
         (new-interval (emacs-anki-ir-state--calc-next-interval interval a-factor))
         (count (emacs-anki-ir-state--get-review-count)))
    (emacs-anki-ir-state--set-prop "ANKI_IR_INTERVAL"
                                   (number-to-string new-interval))
    (emacs-anki-ir-state--set-prop "ANKI_IR_REVIEW_COUNT"
                                   (number-to-string (1+ count)))
    new-interval))

(defun emacs-anki-ir-state--record-again ()
  "Record Again grading: no interval growth, increment review count."
  (let ((count (emacs-anki-ir-state--get-review-count)))
    (emacs-anki-ir-state--set-prop "ANKI_IR_REVIEW_COUNT"
                                   (number-to-string (1+ count)))
    emacs-anki-ir-again-interval))

;;; Article initialization

(defun emacs-anki-ir-state--init-article (title priority source-path refs)
  "Initialize current heading as IR article.
TITLE is display title. PRIORITY is 0-100.
SOURCE-PATH is relative path or nil.
REFS is plist (:ref-title :ref-author :ref-source).
Returns org-id UUID."
  (let ((id (org-id-get-create)))
    (emacs-anki-ir-state--set-prop "ANKI_IR_TYPE" "article")
    (emacs-anki-ir-state--set-prop "ANKI_IR_STATUS" "active")
    (emacs-anki-ir-state--set-prop "ANKI_IR_PRIORITY"
                                   (number-to-string (or priority emacs-anki-ir-default-priority)))
    (emacs-anki-ir-state--set-prop "ANKI_IR_INTERVAL"
                                   (number-to-string emacs-anki-ir-initial-interval))
    (emacs-anki-ir-state--set-prop "ANKI_IR_A_FACTOR"
                                   (number-to-string emacs-anki-ir-default-a-factor))
    (emacs-anki-ir-state--set-prop "ANKI_IR_REVIEW_COUNT" "0")
    (emacs-anki-ir-state--set-prop "ANKI_IR_CREATED"
                                   (format-time-string "%Y-%m-%d"))
    (when source-path
      (emacs-anki-ir-state--set-prop "ANKI_IR_SOURCE" source-path))
    (when (plist-get refs :ref-title)
      (emacs-anki-ir-state--set-prop "ANKI_IR_REF_TITLE" (plist-get refs :ref-title)))
    (when (plist-get refs :ref-author)
      (emacs-anki-ir-state--set-prop "ANKI_IR_REF_AUTHOR" (plist-get refs :ref-author)))
    (when (plist-get refs :ref-source)
      (emacs-anki-ir-state--set-prop "ANKI_IR_REF_SOURCE" (plist-get refs :ref-source)))
    id))

;;; Extract creation

(defun emacs-anki-ir-state--create-extract (text source-ref)
  "Create child extract under current heading.
TEXT is the extracted text. SOURCE-REF is optional position info.
Returns org-id of the new extract."
  (let* ((parent-id (org-entry-get nil "ID"))
         (parent-priority (string-to-number
                           (or (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY") "50")))
         (child-priority (max 0 (- parent-priority emacs-anki-ir-extract-priority-boost)))
         (parent-ref-title (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE"))
         (parent-ref-author (emacs-anki-ir-state--get-prop "ANKI_IR_REF_AUTHOR"))
         (parent-ref-source (emacs-anki-ir-state--get-prop "ANKI_IR_REF_SOURCE"))
         child-id)
    (save-excursion
      (let ((level (1+ (org-outline-level))))  ;; capture level BEFORE moving
        (org-end-of-subtree t t)
        ;; Insert before next heading at same level, or at end
        (unless (bolp) (insert "\n"))
        ;; Create heading at child level
        (insert (make-string level ?*) " "
                (truncate-string-to-width
                 (replace-regexp-in-string "\n" " " text) 60 nil nil "...")
                "\n")
        (forward-line -1)
        (setq child-id (org-id-get-create))
        (emacs-anki-ir-state--set-prop "ANKI_IR_TYPE" "extract")
        (emacs-anki-ir-state--set-prop "ANKI_IR_STATUS" "active")
        (emacs-anki-ir-state--set-prop "ANKI_IR_PRIORITY"
                                       (number-to-string child-priority))
        (emacs-anki-ir-state--set-prop "ANKI_IR_INTERVAL"
                                       (number-to-string emacs-anki-ir-extract-initial-interval))
        (emacs-anki-ir-state--set-prop "ANKI_IR_A_FACTOR"
                                       (number-to-string emacs-anki-ir-default-a-factor))
        (emacs-anki-ir-state--set-prop "ANKI_IR_REVIEW_COUNT" "0")
        (emacs-anki-ir-state--set-prop "ANKI_IR_CREATED"
                                       (format-time-string "%Y-%m-%d"))
        (when parent-id
          (emacs-anki-ir-state--set-prop "ANKI_IR_PARENT" parent-id))
        ;; Reference propagation
        (when parent-ref-title
          (emacs-anki-ir-state--set-prop "ANKI_IR_REF_TITLE" parent-ref-title))
        (when parent-ref-author
          (emacs-anki-ir-state--set-prop "ANKI_IR_REF_AUTHOR" parent-ref-author))
        (when parent-ref-source
          (emacs-anki-ir-state--set-prop "ANKI_IR_REF_SOURCE" parent-ref-source))
        (when source-ref
          (emacs-anki-ir-state--set-prop "NOTER_PAGE" (format "%s" source-ref)))
        ;; Insert quoted text body
        (org-end-of-meta-data t)
        (insert "#+BEGIN_QUOTE\n" text "\n#+END_QUOTE\n")))
    child-id))

;;; Hierarchy traversal

(defun emacs-anki-ir-state--find-children-in-buffer (parent-id)
  "Find all headings with ANKI_IR_PARENT matching PARENT-ID in current buffer.
Returns list of plists (:id :title :type :priority :point)."
  (let (children)
    (org-map-entries
     (lambda ()
       (when (equal (org-entry-get nil "ANKI_IR_PARENT") parent-id)
         (push (list :id (org-entry-get nil "ID")
                     :title (org-get-heading t t t t)
                     :type (org-entry-get nil "ANKI_IR_TYPE")
                     :priority (org-entry-get nil "ANKI_IR_PRIORITY")
                     :point (point))
               children))))
    (nreverse children)))

;;; Buffer flush

(defvar emacs-anki-ir-state--dirty-buffers nil
  "List of buffers with pending IR property writes.")

(defun emacs-anki-ir-state--mark-dirty (&optional buffer)
  "Mark BUFFER (default current) as having pending IR writes."
  (let ((buf (or buffer (current-buffer))))
    (cl-pushnew buf emacs-anki-ir-state--dirty-buffers)))

(defun emacs-anki-ir-state--flush ()
  "Save all dirty IR buffers."
  (dolist (buf emacs-anki-ir-state--dirty-buffers)
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (buffer-modified-p)
          (save-buffer)))))
  (setq emacs-anki-ir-state--dirty-buffers nil))

(provide 'emacs-anki-ir-state)
;;; emacs-anki-ir-state.el ends here
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `emacs --batch -l ert -l lisp/emacs-anki-ir-state.el -l test/emacs-anki-ir-state-test.el -f ert-run-tests-batch-and-exit`
Expected: All PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-state.el test/emacs-anki-ir-state-test.el
git commit -m "feat(ir): add Org State Manager with property CRUD, hierarchy, scheduling"
```

---

### Task 4: Org Backend Implementation

**Files:**
- Create: `lisp/emacs-anki-ir-backend-org.el`
- Modify: `test/emacs-anki-ir-backend-test.el`

- [ ] **Step 1: Write failing tests for org backend operations**

```elisp
;; Append to test/emacs-anki-ir-backend-test.el
(require 'emacs-anki-ir-backend-org)

(ert-deftest emacs-anki-ir-backend-org-test-get-region-text ()
  "Test getting selected text from org buffer."
  (with-temp-buffer
    (org-mode)
    (insert "Hello world this is a test")
    (set-mark 7)
    (goto-char 12)
    (should (equal (emacs-anki-ir-backend-get-region-text
                    'emacs-anki-ir-backend-org)
                   "world"))))

(ert-deftest emacs-anki-ir-backend-org-test-read-point ()
  "Test read-point set/get with anchor text strategy."
  (with-temp-buffer
    (org-mode)
    (insert "* Heading\nFirst line of content here.\nSecond line.\nThird line.\n")
    (goto-char 30)  ;; somewhere in "First line of content"
    (let ((pos (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-org)))
      (should (stringp pos))
      (should (string-match "|" pos)))))

(ert-deftest emacs-anki-ir-backend-org-test-highlight ()
  "Test highlight creates overlay."
  (with-temp-buffer
    (org-mode)
    (insert "Some text to highlight here")
    (emacs-anki-ir-backend-highlight-region 'emacs-anki-ir-backend-org 6 10)
    (let ((ovs (overlays-in 6 10)))
      (should ovs)
      (should (eq (overlay-get (car ovs) 'emacs-anki-ir) 'highlight)))))
```

- [ ] **Step 2: Run tests to verify they fail**

Expected: FAIL — `emacs-anki-ir-backend-org` not found

- [ ] **Step 3: Implement org backend**

```elisp
;; lisp/emacs-anki-ir-backend-org.el
;;; emacs-anki-ir-backend-org.el --- Org backend for IR -*- lexical-binding: t; -*-

(require 'emacs-anki-ir-backend)

;;; Faces

(defface emacs-anki-ir-highlight-face
  '((t :background "#ffffcc" :extend t))
  "Face for IR highlighted text."
  :group 'emacs-anki-ir)

(defface emacs-anki-ir-ignore-face
  '((t :foreground "#999999" :strike-through t))
  "Face for IR ignored text."
  :group 'emacs-anki-ir)

;;; Implementation

(cl-defmethod emacs-anki-ir-backend-open ((_backend (eql emacs-anki-ir-backend-org)) source position)
  "Open org SOURCE file and go to POSITION."
  (find-file source)
  (when position
    (let* ((parts (split-string position "|"))
           (anchor (car parts))
           (offset (when (cadr parts) (string-to-number (cadr parts)))))
      (goto-char (point-min))
      (or (search-forward anchor nil t)
          (when offset
            (goto-char (min offset (point-max))))))))

(cl-defmethod emacs-anki-ir-backend-get-region-text ((_backend (eql emacs-anki-ir-backend-org)))
  "Return selected text in org buffer."
  (when (use-region-p)
    (buffer-substring-no-properties (region-beginning) (region-end))))

(cl-defmethod emacs-anki-ir-backend-get-position ((_backend (eql emacs-anki-ir-backend-org)))
  "Return position as anchor-text|offset string."
  (let* ((pos (point))
         (anchor-len (min 40 (- (point-max) pos)))
         (anchor (buffer-substring-no-properties pos (+ pos anchor-len))))
    (format "%s|%d" anchor pos)))

(cl-defmethod emacs-anki-ir-backend-get-source-ref ((_backend (eql emacs-anki-ir-backend-org)))
  "Return source reference for current org buffer."
  (list :file (buffer-file-name)
        :heading (org-get-heading t t t t)
        :id (org-entry-get nil "ID")))

(cl-defmethod emacs-anki-ir-backend-highlight-region ((_backend (eql emacs-anki-ir-backend-org)) beg end)
  "Add highlight overlay from BEG to END."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-highlight-face)
    (overlay-put ov 'emacs-anki-ir 'highlight)
    ov))

(cl-defmethod emacs-anki-ir-backend-ignore-region ((_backend (eql emacs-anki-ir-backend-org)) beg end)
  "Add ignore overlay from BEG to END."
  (let ((ov (make-overlay beg end)))
    (overlay-put ov 'face 'emacs-anki-ir-ignore-face)
    (overlay-put ov 'emacs-anki-ir 'ignore)
    ov))

(cl-defmethod emacs-anki-ir-backend-set-read-point ((_backend (eql emacs-anki-ir-backend-org)) position)
  "Set read-point. POSITION is anchor|offset string or nil for current point."
  (let ((pos (or position (emacs-anki-ir-backend-get-position 'emacs-anki-ir-backend-org))))
    (org-entry-put nil "ANKI_IR_READ_POINT" pos)
    pos))

(cl-defmethod emacs-anki-ir-backend-get-read-point ((_backend (eql emacs-anki-ir-backend-org)))
  "Return stored read-point — delegates to org property."
  (org-entry-get nil "ANKI_IR_READ_POINT"))

(cl-defmethod emacs-anki-ir-backend-split-points ((_backend (eql emacs-anki-ir-backend-org)))
  "Return list of child heading positions as split points."
  (let (points)
    (save-excursion
      (when (org-goto-first-child)
        (push (point) points)
        (while (org-get-next-sibling)
          (push (point) points))))
    (nreverse points)))

(provide 'emacs-anki-ir-backend-org)
;;; emacs-anki-ir-backend-org.el ends here
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `emacs --batch -l ert -l lisp/emacs-anki-ir-backend.el -l lisp/emacs-anki-ir-backend-org.el -l test/emacs-anki-ir-backend-test.el -f ert-run-tests-batch-and-exit`
Expected: All PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-backend-org.el test/emacs-anki-ir-backend-test.el
git commit -m "feat(ir): add org-mode backend for IR reading"
```

---

### Task 5: IR Meta Note Type Provisioning

> **NOTE:** This task was originally Task 9 but must run before the core engine, which needs the meta model to create cards.

**Files:**
- Modify: `lisp/emacs-anki-ir.el`
- Modify: `test/emacs-anki-ir-test.el`

See the implementation below under "Task 9: IR Meta Note Type Provisioning" — execute that task here in the build order.

---

### Task 6: IR Core Engine — Session & Queue (formerly Task 5)

**Files:**
- Create: `lisp/emacs-anki-ir.el`
- Modify: `test/emacs-anki-ir-test.el`

- [ ] **Step 1: Write failing tests for queue building and session**

```elisp
;; Append to test/emacs-anki-ir-test.el
(require 'emacs-anki-ir)

(ert-deftest emacs-anki-ir-test-queue-sort ()
  "Test queue sorting by priority."
  (let ((cards
         (list (list (cons 'cardId 1) (cons 'orgId "a")
                     (cons 'irPriority 50) (cons 'irType "article"))
               (list (cons 'cardId 2) (cons 'orgId "b")
                     (cons 'irPriority 10) (cons 'irType "extract"))
               (list (cons 'cardId 3) (cons 'orgId "c")
                     (cons 'irPriority 30) (cons 'irType "article")))))
    (let ((sorted (emacs-anki-ir--sort-queue cards)))
      (should (= (alist-get 'cardId (nth 0 sorted)) 2))  ;; P:10
      (should (= (alist-get 'cardId (nth 1 sorted)) 3))  ;; P:30
      (should (= (alist-get 'cardId (nth 2 sorted)) 1)))));; P:50

(ert-deftest emacs-anki-ir-test-classify-card ()
  "Test card type classification: meta vs content."
  (should (eq (emacs-anki-ir--classify-card
               (list (cons 'modelName "IR Meta")))
              'meta))
  (should (eq (emacs-anki-ir--classify-card
               (list (cons 'modelName "Cloze")))
              'content))
  (should (eq (emacs-anki-ir--classify-card
               (list (cons 'modelName "Basic")))
              'content)))

(ert-deftest emacs-anki-ir-test-session-struct ()
  "Test session struct creation."
  (let ((session (make-emacs-anki-ir-session
                  :queue '(a b c)
                  :current-index 0
                  :started-at (current-time))))
    (should (= (length (emacs-anki-ir-session-queue session)) 3))
    (should (= (emacs-anki-ir-session-current-index session) 0))))
```

- [ ] **Step 2: Run tests to verify they fail**

Expected: FAIL — `emacs-anki-ir` not found

- [ ] **Step 3: Implement IR core engine**

Create `lisp/emacs-anki-ir.el` with:
- `emacs-anki-ir-session` struct definition
- `emacs-anki-ir--sort-queue` — sorts by `irPriority`, tiebreaker by `ANKI_IR_CREATED` then type
- `emacs-anki-ir--classify-card` — meta vs content by `modelName`
- `emacs-anki-ir--build-queue` — fetches due cards, resolves org-ids, reads priority from org, sorts
- `emacs-anki-ir--start-session` — builds queue, creates session struct, shows first card
- `emacs-anki-ir--advance` — moves to next card, dispatches to reading or study mode
- `emacs-anki-ir--end-session` — displays statistics, flushes dirty buffers, empties filtered deck
- `emacs-anki-ir-reading-mode` — minor mode with IR keymap
- Grading functions: `emacs-anki-ir-good`, `emacs-anki-ir-again`, `emacs-anki-ir-later-today`
- Lifecycle functions: `emacs-anki-ir-done`, `emacs-anki-ir-dismiss`, `emacs-anki-ir-postpone`
- `emacs-anki-ir-deck` customization variable
- `emacs-anki-ir-meta-note-type` constant ("IR Meta")
- IR Meta model provisioning (reusing `note_type_ensure` pattern)
- Header line format function

Full implementation — this is the largest file. Reference spec sections 5, 6, 3.8 for all action behavior. The key function signatures:

```elisp
(defun emacs-anki-ir-good () "Grade Good and advance." (interactive) ...)
(defun emacs-anki-ir-again () "Grade Again and advance." (interactive) ...)
(defun emacs-anki-ir-later-today () "Re-queue to later-queue." (interactive) ...)
(defun emacs-anki-ir-done () "Mark Done, suspend meta card." (interactive) ...)
(defun emacs-anki-ir-dismiss () "Dismiss, suspend meta card." (interactive) ...)
(defun emacs-anki-ir-postpone () "Postpone to future date." (interactive) ...)
(defun emacs-anki-ir-extract () "Extract selection as child." (interactive) ...)
(defun emacs-anki-ir-cloze () "Create cloze from selection." (interactive) ...)
(defun emacs-anki-ir-qa () "Create Q/A from selection." (interactive) ...)
(defun emacs-anki-ir-highlight () "Highlight selection." (interactive) ...)
(defun emacs-anki-ir-ignore () "Ignore selection." (interactive) ...)
(defun emacs-anki-ir-priority-up () "Increase priority." (interactive) ...)
(defun emacs-anki-ir-priority-down () "Decrease priority." (interactive) ...)
(defun emacs-anki-ir-read-point () "Set/jump read-point." (interactive) ...)
(defun emacs-anki-ir-read-point-clear () "Clear read-point." (interactive) ...)
(defun emacs-anki-ir-locate-children () "Show child tree." (interactive) ...)
(defun emacs-anki-ir-info () "Show metadata." (interactive) ...)
(defun emacs-anki-ir-open-source () "Open original file." (interactive) ...)
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `emacs --batch -l ert -l lisp/emacs-anki-ir-backend.el -l lisp/emacs-anki-ir-state.el -l lisp/emacs-anki-ir.el -l test/emacs-anki-ir-test.el -f ert-run-tests-batch-and-exit`
Expected: All PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir.el test/emacs-anki-ir-test.el
git commit -m "feat(ir): add IR core engine with session, queue, grading, and actions"
```

---

### Task 6: IR Actions — Extract, Cloze, QA

**Files:**
- Modify: `lisp/emacs-anki-ir.el` (action implementations)
- Modify: `lisp/emacs-anki-ir-state.el` (cloze/QA subtree creation)
- Modify: `test/emacs-anki-ir-test.el`

- [ ] **Step 1: Write failing tests for extract action**

```elisp
(ert-deftest emacs-anki-ir-test-extract-action ()
  "Test extract creates child subtree with correct properties."
  (with-temp-buffer
    (org-mode)
    (insert "* Article\n:PROPERTIES:\n:ID: art-1\n:ANKI_IR_TYPE: article\n:ANKI_IR_PRIORITY: 50\n:ANKI_IR_REF_TITLE: Source\n:END:\nSome text to extract from here.\n")
    (goto-char (point-min))
    ;; Mock the bridge call
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) '((noteId . 999) (cardIds . (888))))))
      (let ((emacs-anki-ir--session
             (make-emacs-anki-ir-session
              :current-backend 'emacs-anki-ir-backend-org)))
        ;; Simulate region selection on "text to extract"
        (goto-char (point-min))
        (search-forward "text to extract")
        (set-mark (match-beginning 0))
        (goto-char (match-end 0))
        (emacs-anki-ir-extract)
        ;; Verify child heading was created
        (goto-char (point-min))
        (org-goto-first-child)
        (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_TYPE") "extract"))
        (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_PARENT") "art-1"))
        (should (equal (emacs-anki-ir-state--get-prop "ANKI_IR_ID") "888"))))))
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement extract action in emacs-anki-ir.el**

The `emacs-anki-ir-extract` function:
1. Gets region text via backend
2. Gets source ref via backend
3. Calls `emacs-anki-ir-state--create-extract` to create org subtree
4. Creates Anki meta card via `note_create` bridge call
5. Writes back `ANKI_IR_ID` (card ID)
6. Sets due date via `cards_set_due_date`
7. Highlights extracted region in source
8. Updates read-point
9. Marks buffer dirty

- [ ] **Step 4: Write failing tests for cloze and QA actions**

Test that cloze action creates subtree with `ANKI_NOTE_TYPE: Cloze` and calls `emacs-anki-org-push-subtree` equivalent. Test QA creates subtree with `ANKI_NOTE_TYPE: Basic` and prompts for question.

- [ ] **Step 5: Implement cloze and QA actions**

- [ ] **Step 6: Run all tests to verify they pass**

- [ ] **Step 7: Commit**

```bash
git add lisp/emacs-anki-ir.el lisp/emacs-anki-ir-state.el test/emacs-anki-ir-test.el
git commit -m "feat(ir): implement Extract, Cloze, and QA actions"
```

---

### Task 7: Import Pipeline

**Files:**
- Modify: `lisp/emacs-anki-ir.el` (import commands)
- Create: `test/emacs-anki-ir-import-test.el`

- [ ] **Step 1: Write failing tests for file import**

```elisp
;; test/emacs-anki-ir-import-test.el
(require 'ert)
(require 'emacs-anki-ir)

(ert-deftest emacs-anki-ir-import-test-region ()
  "Test region import creates article in inbox."
  (let ((emacs-anki-ir-inbox-file (make-temp-file "ir-inbox" nil ".org"))
        (emacs-anki-ir-import-target 'inbox))
    (unwind-protect
        (cl-letf (((symbol-function 'emacs-anki--rpc)
                   (lambda (&rest _) '((noteId . 999) (cardIds . (888)))))
                  ((symbol-function 'read-string)
                   (lambda (prompt &rest _)
                     (cond ((string-match "Title" prompt) "Test Article")
                           ((string-match "Priority" prompt) "50")
                           (t "")))))
          (with-temp-buffer
            (insert "Interesting text to import as article")
            (set-mark (point-min))
            (goto-char (point-max))
            (emacs-anki-ir-import-region))
          ;; Verify article was created in inbox
          (with-current-buffer (find-file-noselect emacs-anki-ir-inbox-file)
            (goto-char (point-min))
            (should (search-forward "Test Article" nil t))
            (should (search-forward "ANKI_IR_TYPE" nil t))))
      (delete-file emacs-anki-ir-inbox-file))))
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement import commands**

Implement in `lisp/emacs-anki-ir.el`:
- `emacs-anki-ir-import-region` — takes selected text, creates article heading in inbox
- `emacs-anki-ir-import-buffer` — takes current buffer content, creates article
- `emacs-anki-ir-import-file` — detects file type, creates appropriate heading
- `emacs-anki-ir-import-url` — fetches URL content via `url-retrieve`
- `emacs-anki-ir-import-noter` — adds IR properties to existing org-noter heading
- Import target routing (inbox / classify / in-place)

- [ ] **Step 4: Write tests for URL and file import**

- [ ] **Step 5: Run all tests**

- [ ] **Step 6: Commit**

```bash
git add lisp/emacs-anki-ir.el test/emacs-anki-ir-import-test.el
git commit -m "feat(ir): implement article import pipeline"
```

---

### Task 8: Existing emacs-anki.el Integration

**Files:**
- Modify: `lisp/emacs-anki.el` (autoloads, study screen IR context, menu)

- [ ] **Step 1: Add autoload entries for IR commands**

In `lisp/emacs-anki.el`, add near the autoload section:

```elisp
;;;###autoload (autoload 'emacs-anki-ir-read "emacs-anki-ir" nil t)
;;;###autoload (autoload 'emacs-anki-ir-import-file "emacs-anki-ir" nil t)
;;;###autoload (autoload 'emacs-anki-ir-import-url "emacs-anki-ir" nil t)
;;;###autoload (autoload 'emacs-anki-ir-import-region "emacs-anki-ir" nil t)
;;;###autoload (autoload 'emacs-anki-ir-import-buffer "emacs-anki-ir" nil t)
```

- [ ] **Step 2: Add IR context to study screen**

In the study screen rendering, add conditional IR source display when the current card has an `ir` tag:

```elisp
;; In emacs-anki--study-overview or equivalent:
(when (and (bound-and-true-p emacs-anki-ir-session-active)
           (member "ir" (alist-get 'tags card)))
  (insert (propertize (format " | from: %s"
                              (or (alist-get 'ANKI_IR_FROM card-fields) "IR"))
                      'face 'font-lock-comment-face)))
```

Add `o` key binding in study mode to jump to IR source when in IR session.

- [ ] **Step 3: Add IR entry to home/deck menus**

Add "Incremental Reading" entry to the transient menu in deck view:

```elisp
;; In deck transient or menu:
["Incremental Reading"
 ("I r" "Read" emacs-anki-ir-read)
 ("I f" "Import file" emacs-anki-ir-import-file)
 ("I u" "Import URL" emacs-anki-ir-import-url)]
```

- [ ] **Step 4: Test manually that menus appear and IR launches**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki.el
git commit -m "feat(ir): integrate IR commands into existing emacs-anki UI"
```

---

### Task 9: IR Meta Note Type Provisioning

**Files:**
- Modify: `lisp/emacs-anki-ir.el`
- Modify: `test/emacs-anki-ir-test.el`

- [ ] **Step 1: Write failing test for model provisioning**

```elisp
(ert-deftest emacs-anki-ir-test-ensure-meta-model ()
  "Test IR Meta note type provisioning spec matches existing pattern."
  (let ((spec (emacs-anki-ir--meta-model-spec)))
    (should (equal (alist-get 'name spec) "IR Meta"))
    (should (equal (alist-get 'type spec) "basic"))
    (should (= (length (alist-get 'fields spec)) 9))
    (should (member "IRType" (alist-get 'fields spec)))
    (should (member "OrgID" (alist-get 'fields spec)))
    ;; Verify templates follow existing ovcloze pattern
    (let ((templates (alist-get 'templates spec)))
      (should (= (length templates) 1))
      (should (alist-get 'qfmt (car templates)))
      (should (alist-get 'afmt (car templates))))))
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement model spec and ensure function**

```elisp
(defconst emacs-anki-ir-meta-note-type "IR Meta")

(defun emacs-anki-ir--meta-model-spec ()
  "Return IR Meta model specification for provisioning.
Follows existing pattern from emacs-anki-ovcloze-note-type-spec."
  `((name . ,emacs-anki-ir-meta-note-type)
    (type . "basic")
    (fields . ("IRType" "Title" "OrgID" "SourcePath" "SourceHash"
               "ParentOrgID" "RefTitle" "RefAuthor" "RefSource"))
    (templates . (((name . "Card 1")
                   (qfmt . "<div class='ir-meta'>
                              <span class='ir-type'>{{IRType}}</span>
                              <h2>{{Title}}</h2>
                              <p class='ir-ref'>{{RefTitle}} — {{RefAuthor}}</p>
                              <a href='org-protocol://ir-open?id={{OrgID}}'>Open in Emacs</a>
                            </div>")
                   (afmt . "<div class='ir-meta-back'>
                              <p>OrgID: {{OrgID}}</p>
                              <p>Source: {{SourcePath}}</p>
                            </div>"))))
    (css . ".ir-meta { font-family: sans-serif; }
            .ir-type { color: #666; text-transform: uppercase; font-size: 0.8em; }
            .ir-ref { color: #999; font-size: 0.9em; }")))

(defun emacs-anki-ir--ensure-meta-model ()
  "Ensure IR Meta note type exists in Anki.
Uses note_type_ensure with spec wrapper, matching existing ovcloze pattern."
  (emacs-anki--rpc "note_type_ensure"
                   `((spec . ,(emacs-anki-ir--meta-model-spec)))
                   20))
```

- [ ] **Step 4: Run test to verify it passes**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir.el test/emacs-anki-ir-test.el
git commit -m "feat(ir): add IR Meta note type provisioning"
```

---

### Task 10: Additional Backends — PDF, EPUB, EWW

**Files:**
- Create: `lisp/emacs-anki-ir-backend-pdf.el`
- Create: `lisp/emacs-anki-ir-backend-epub.el`
- Create: `lisp/emacs-anki-ir-backend-eww.el`

- [ ] **Step 1: Implement PDF backend**

```elisp
;; lisp/emacs-anki-ir-backend-pdf.el
;; Requires pdf-tools (optional). Only loaded when pdf-view-mode is active.
;; Key methods:
;; - open: pdf-view-goto-page + scroll
;; - get-region-text: pdf-view-active-region-text
;; - highlight: pdf-annot-add-highlight-markup-annotation
;; - position: (page . y-ratio) format
;; - split-points: page ranges
```

- [ ] **Step 2: Implement EPUB backend**

```elisp
;; lisp/emacs-anki-ir-backend-epub.el
;; Requires nov.el (optional).
;; Key methods:
;; - open: nov-goto-document + goto-char
;; - get-region-text: buffer-substring-no-properties
;; - highlight: overlay
;; - position: (chapter . char-pos) format
```

- [ ] **Step 3: Implement EWW backend**

```elisp
;; lisp/emacs-anki-ir-backend-eww.el
;; Uses built-in eww.
;; Key methods:
;; - open: eww-browse-url
;; - get-region-text: buffer-substring-no-properties
;; - highlight: overlay (session-only)
;; - position: anchor-text|offset format
;; - source-ref: eww-current-url for URL
```

- [ ] **Step 4: Write basic tests for each backend**

Test that `cl-defmethod` dispatch works for each mode when the backend is loaded.

- [ ] **Step 5: Run all tests**

- [ ] **Step 6: Commit**

```bash
git add lisp/emacs-anki-ir-backend-pdf.el lisp/emacs-anki-ir-backend-epub.el lisp/emacs-anki-ir-backend-eww.el test/emacs-anki-ir-backend-test.el
git commit -m "feat(ir): add PDF, EPUB, and EWW backends"
```

---

### Task 11: Integrity Check & Repair

**Files:**
- Modify: `lisp/emacs-anki-ir.el` or `lisp/emacs-anki-ir-state.el`
- Modify: `test/emacs-anki-ir-test.el`

- [ ] **Step 1: Write failing test for integrity check**

Test that detects: heading with `ANKI_IR_ID` but no corresponding Anki card, and heading with IR properties but no `ANKI_IR_ID`.

- [ ] **Step 2: Implement `emacs-anki-ir-check-integrity`**

Scans all org files in `emacs-anki-ir-directory` + `emacs-anki-ir-inbox-file` for `ANKI_IR_*` properties. Cross-references with Anki via `browser_search`. Reports mismatches in a tabulated buffer.

- [ ] **Step 3: Implement `emacs-anki-ir-repair`**

Runs integrity check + offers batch fix: recreate missing meta cards, remove orphaned properties.

- [ ] **Step 4: Run tests**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-ir-state.el test/emacs-anki-ir-test.el
git commit -m "feat(ir): add integrity check and repair commands"
```

---

### Task 12: Final Integration Test & Polish

**Files:**
- All IR files
- Modify: `test/emacs-anki-ir-test.el`

- [ ] **Step 1: Write end-to-end session test**

Test the full flow with mocked bridge: import article → start session → extract → cloze → good → session end. Verify org properties, Anki calls, and session statistics.

- [ ] **Step 2: Add byte-compilation check**

Run: `emacs --batch -l lisp/emacs-anki-ir.el -l lisp/emacs-anki-ir-state.el -l lisp/emacs-anki-ir-backend.el -l lisp/emacs-anki-ir-backend-org.el --eval '(byte-compile-file "lisp/emacs-anki-ir.el")'`
Expected: No errors or warnings

- [ ] **Step 3: Run full test suite**

Run: `emacs --batch -l ert -l lisp/emacs-anki.el -l lisp/emacs-anki-ir-backend.el -l lisp/emacs-anki-ir-backend-org.el -l lisp/emacs-anki-ir-state.el -l lisp/emacs-anki-ir.el -l test/emacs-anki-ir-test.el -l test/emacs-anki-ir-state-test.el -l test/emacs-anki-ir-backend-test.el -l test/emacs-anki-ir-import-test.el -f ert-run-tests-batch-and-exit`
Expected: All PASS

- [ ] **Step 4: Verify Python bridge compiles**

Run: `python3 -m py_compile scripts/emacs_anki_bridge.py`
Expected: No errors

- [ ] **Step 5: Final commit**

```bash
git add -A
git commit -m "feat(ir): complete incremental reading implementation"
```
