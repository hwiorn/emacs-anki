;;; emacs-anki-ir-state.el --- Org state manager for IR -*- lexical-binding: t; -*-

;;; Commentary:
;; Manages IR metadata as org properties.  Handles property CRUD,
;; article/extract creation, reference propagation, scheduling state,
;; hierarchy traversal, and buffer flush.

;;; Code:

(require 'org)
(require 'org-id)
(require 'cl-lib)

;;; Configuration

(defcustom emacs-anki-ir-default-priority 50
  "Default priority for new articles (0-100, lower = higher priority)."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-extract-priority-boost 5
  "Priority boost for extracts.
Extract priority = max(0, parent_priority - this value).
Lower number = higher importance."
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
  "Record Good grading: grow interval, increment review count.
Returns the new interval in days."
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
  "Record Again grading: no interval growth, increment review count.
Returns the again-interval."
  (let ((count (emacs-anki-ir-state--get-review-count)))
    (emacs-anki-ir-state--set-prop "ANKI_IR_REVIEW_COUNT"
                                   (number-to-string (1+ count)))
    emacs-anki-ir-again-interval))

;;; Internal helpers

(defun emacs-anki-ir-state--ensure-id ()
  "Ensure current heading has an ID, return it.
Uses `org-id-get-create' for file-visiting buffers; falls back to
`org-id-new' for temp/non-file buffers (e.g. in tests)."
  (or (org-entry-get nil "ID")
      (if (buffer-file-name)
          (org-id-get-create)
        (let ((id (org-id-new)))
          (org-entry-put nil "ID" id)
          id))))

;;; Article initialization

(defun emacs-anki-ir-state--init-article (title priority source-path refs)
  "Initialize current heading as IR article.
TITLE is display title (unused, heading already exists).
PRIORITY is 0-100. SOURCE-PATH is relative path or nil.
REFS is plist (:ref-title :ref-author :ref-source).
Returns org-id UUID."
  (let ((id (emacs-anki-ir-state--ensure-id)))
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
TEXT is the extracted text.  SOURCE-REF is optional position info.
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
        (unless (bolp) (insert "\n"))
        ;; Create heading at child level
        (insert (make-string level ?*) " "
                (truncate-string-to-width
                 (replace-regexp-in-string "\n" " " text) 60 nil nil "...")
                "\n")
        (forward-line -1)
        (setq child-id (emacs-anki-ir-state--ensure-id))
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
