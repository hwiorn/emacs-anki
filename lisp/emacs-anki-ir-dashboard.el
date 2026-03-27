;;; emacs-anki-ir-dashboard.el --- IR Dashboard data layer and ewoc renderer -*- lexical-binding: t; -*-

;;; Commentary:
;; Tasks 2 & 3: data structures, fetch/cache, tree assembly, view filters,
;; faces, icons and ewoc pretty-printer for the IR Dashboard.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'ewoc)
(require 'emacs-anki-ir)

;;; ─── Item Struct ───────────────────────────────────────────────────────────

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

;;; ─── Cache ─────────────────────────────────────────────────────────────────

(defvar emacs-anki-ir-dashboard--cache nil
  "Cached list of root items from the last fetch.")

(defvar emacs-anki-ir-dashboard--cache-time nil
  "Time of the last successful fetch (result of `current-time').")

(defconst emacs-anki-ir-dashboard--cache-ttl 60
  "Cache time-to-live in seconds.")

(defun emacs-anki-ir-dashboard--cache-valid-p ()
  "Return non-nil if the cache is still fresh."
  (and emacs-anki-ir-dashboard--cache
       emacs-anki-ir-dashboard--cache-time
       (< (float-time (time-since emacs-anki-ir-dashboard--cache-time))
          emacs-anki-ir-dashboard--cache-ttl)))

(defun emacs-anki-ir-dashboard--invalidate-cache ()
  "Clear the dashboard card cache."
  (setq emacs-anki-ir-dashboard--cache nil
        emacs-anki-ir-dashboard--cache-time nil))

;;; ─── Fetch ─────────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--fetch ()
  "Return cached or freshly-fetched list of root IR items.
Calls `ir_all_cards' via `emacs-anki-ir--rpc', builds the tree and
caches the result for `emacs-anki-ir-dashboard--cache-ttl' seconds."
  (if (emacs-anki-ir-dashboard--cache-valid-p)
      emacs-anki-ir-dashboard--cache
    (let* ((raw (emacs-anki-ir--rpc "ir_all_cards"
                                    `((deck . ,emacs-anki-ir-deck))
                                    30))
           (roots (emacs-anki-ir-dashboard--build-tree (or raw '()))))
      (setq emacs-anki-ir-dashboard--cache raw
            emacs-anki-ir-dashboard--cache-time (current-time))
      roots)))

;;; ─── Tree Assembly ─────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--card-to-item (card)
  "Convert a raw Anki card alist CARD to an `emacs-anki-ir-dashboard-item'."
  (let* ((fields      (alist-get 'fields card))
         (ir-type     (alist-get 'IRType        fields))
         (title       (alist-get 'Title         fields))
         (org-id      (alist-get 'OrgID         fields))
         (parent-id   (let ((p (alist-get 'ParentOrgID fields)))
                        (and p (not (string= p "")) p)))
         (priority    (string-to-number (or (alist-get 'IRPriority   fields) "50")))
         (status      (or (alist-get 'IRStatus     fields) "active"))
         (interval    (string-to-number (or (alist-get 'IRInterval   fields) "1.0")))
         (a-factor    (string-to-number (or (alist-get 'IRAFactor    fields) "2.0")))
         (rev-count   (string-to-number (or (alist-get 'IRReviewCount fields) "0")))
         (created     (alist-get 'IRCreated     fields))
         (ref-title   (alist-get 'RefTitle      fields))
         (ref-author  (alist-get 'RefAuthor     fields))
         (ref-source  (alist-get 'RefSource     fields))
         (due         (alist-get 'due  card))
         (queue       (alist-get 'queue card))
         (tags        (alist-get 'tags  card)))
    (make-emacs-anki-ir-dashboard-item
     :card-id      (alist-get 'cardId card)
     :note-id      (alist-get 'noteId card)
     :ir-type      ir-type
     :title        title
     :org-id       org-id
     :parent-org-id parent-id
     :priority     priority
     :status       status
     :interval     interval
     :a-factor     a-factor
     :review-count rev-count
     :created      created
     :ref-title    ref-title
     :ref-author   ref-author
     :ref-source   ref-source
     :due          due
     :queue        queue
     :tags         (if (listp tags) tags (list tags))
     :children     nil
     :expanded-p   t
     :depth        0)))

(defun emacs-anki-ir-dashboard--build-tree (cards)
  "Build a tree of `emacs-anki-ir-dashboard-item' structs from flat CARDS list.
Pass 1: convert each card and index by org-id.
Pass 2: link children via ParentOrgID, set depth.
Returns sorted list of root items (those with no parent)."
  (let ((index (make-hash-table :test #'equal))
        (items '()))
    ;; Pass 1: convert and index
    (dolist (card cards)
      (let ((item (emacs-anki-ir-dashboard--card-to-item card)))
        (when (emacs-anki-ir-dashboard-item-org-id item)
          (puthash (emacs-anki-ir-dashboard-item-org-id item) item index))
        (push item items)))
    ;; Pass 2: link children, set depth
    (let (roots)
      (dolist (item items)
        (let ((parent-id (emacs-anki-ir-dashboard-item-parent-org-id item)))
          (if (and parent-id (gethash parent-id index))
              (let ((parent (gethash parent-id index)))
                ;; depth = parent depth + 1
                (setf (emacs-anki-ir-dashboard-item-depth item)
                      (1+ (emacs-anki-ir-dashboard-item-depth parent)))
                (setf (emacs-anki-ir-dashboard-item-children parent)
                      (cons item (emacs-anki-ir-dashboard-item-children parent))))
            (push item roots))))
      ;; Sort roots and children by priority ascending
      (let ((sort-fn (lambda (a b)
                       (< (emacs-anki-ir-dashboard-item-priority a)
                          (emacs-anki-ir-dashboard-item-priority b)))))
        (setq roots (sort roots sort-fn))
        (maphash (lambda (_k item)
                   (when (emacs-anki-ir-dashboard-item-children item)
                     (setf (emacs-anki-ir-dashboard-item-children item)
                           (sort (emacs-anki-ir-dashboard-item-children item)
                                 sort-fn))))
                 index))
      roots)))

;;; ─── View Filters ──────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--flatten (items)
  "Recursively flatten ITEMS tree into a single list, respecting expanded-p."
  (let (result)
    (dolist (item items)
      (push item result)
      (when (and (emacs-anki-ir-dashboard-item-expanded-p item)
                 (emacs-anki-ir-dashboard-item-children item))
        (setq result
              (nconc result
                     (emacs-anki-ir-dashboard--flatten
                      (emacs-anki-ir-dashboard-item-children item))))))
    (nreverse result)))

(defun emacs-anki-ir-dashboard--filter-outstanding (items)
  "Keep items whose queue >= 0 (not suspended/buried)."
  (seq-filter (lambda (item)
                (let ((q (emacs-anki-ir-dashboard-item-queue item)))
                  (and q (>= q 0))))
              items))

(defun emacs-anki-ir-dashboard--filter-pending (items)
  "Keep items with status=\"active\" and review-count=0."
  (seq-filter (lambda (item)
                (and (equal (emacs-anki-ir-dashboard-item-status item) "active")
                     (= (emacs-anki-ir-dashboard-item-review-count item) 0)))
              items))

(defun emacs-anki-ir-dashboard--filter-dismissed (items)
  "Keep items with status in (\"done\" \"dismissed\")."
  (seq-filter (lambda (item)
                (member (emacs-anki-ir-dashboard-item-status item)
                        '("done" "dismissed")))
              items))

;;; ─── Faces ─────────────────────────────────────────────────────────────────

(defface emacs-anki-ir-dashboard-title
  '((t :weight bold))
  "Face for item titles in the IR dashboard."
  :group 'emacs-anki-ir-dashboard)

(defface emacs-anki-ir-dashboard-meta
  '((t :foreground "gray50"))
  "Face for author/ref metadata in the IR dashboard."
  :group 'emacs-anki-ir-dashboard)

(defface emacs-anki-ir-dashboard-tag
  '((t :foreground "SteelBlue"))
  "Face for tags in the IR dashboard."
  :group 'emacs-anki-ir-dashboard)

(defface emacs-anki-ir-dashboard-priority
  '((t :foreground "orange"))
  "Face for priority values in the IR dashboard."
  :group 'emacs-anki-ir-dashboard)

(defface emacs-anki-ir-dashboard-due
  '((t :foreground "red" :weight bold))
  "Face for overdue indicators in the IR dashboard."
  :group 'emacs-anki-ir-dashboard)

(defface emacs-anki-ir-dashboard-done
  '((t :foreground "gray60" :strike-through t))
  "Face for done/dismissed items in the IR dashboard."
  :group 'emacs-anki-ir-dashboard)

;;; ─── Icons ─────────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--type-icon (item)
  "Return the type icon character for ITEM."
  (pcase (emacs-anki-ir-dashboard-item-ir-type item)
    ("article" "●")
    ("extract" "◐")
    (_         "◻")))  ;; cloze / qa

(defun emacs-anki-ir-dashboard--fold-icon (item)
  "Return the fold icon for ITEM, or a space if ITEM has no children."
  (if (emacs-anki-ir-dashboard-item-children item)
      (if (emacs-anki-ir-dashboard-item-expanded-p item)
          "▼"
        "▶")
    " "))

(defun emacs-anki-ir-dashboard--status-icon (item)
  "Return the status icon for ITEM.
Returns \"✓\" for done, \"✗\" for dismissed, nil otherwise."
  (pcase (emacs-anki-ir-dashboard-item-status item)
    ("done"      "✓")
    ("dismissed" "✗")
    (_           nil)))

;;; ─── Pretty-Printer ────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--pp (item)
  "Insert a multi-line pretty-printed representation of ITEM.
Called by ewoc for each node."
  (let* ((depth      (emacs-anki-ir-dashboard-item-depth item))
         (indent     (make-string (* depth 2) ?\s))
         (fold-icon  (emacs-anki-ir-dashboard--fold-icon item))
         (status     (emacs-anki-ir-dashboard-item-status item))
         (donep      (member status '("done" "dismissed")))
         (status-icon (emacs-anki-ir-dashboard--status-icon item))
         (type-icon  (emacs-anki-ir-dashboard--type-icon item))
         (icon       (or status-icon type-icon))
         (raw-title  (or (emacs-anki-ir-dashboard-item-title item) ""))
         (title      (if (> (length raw-title) 40)
                         (concat (substring raw-title 0 40) "…")
                       raw-title))
         (title-face (if donep 'emacs-anki-ir-dashboard-done
                       'emacs-anki-ir-dashboard-title))
         (priority   (emacs-anki-ir-dashboard-item-priority item))
         (interval   (emacs-anki-ir-dashboard-item-interval item))
         (rev-count  (emacs-anki-ir-dashboard-item-review-count item))
         (ref-author (emacs-anki-ir-dashboard-item-ref-author item))
         (ref-title  (emacs-anki-ir-dashboard-item-ref-title item))
         (tags       (emacs-anki-ir-dashboard-item-tags item)))
    ;; Line 1: {indent}{fold} {icon} {title}  P:{priority}  ↻{interval}d  ★{reviews}
    (insert indent)
    (insert (propertize (concat fold-icon " " icon " ") 'face 'default))
    (insert (propertize title 'face title-face))
    (insert "  ")
    (insert (propertize (format "P:%d" priority) 'face 'emacs-anki-ir-dashboard-priority))
    (insert (format "  ↻%.1fd  ★%d" interval rev-count))
    (insert "\n")
    ;; Line 2: author · ref-title (articles with ref-author)
    (when (and (equal (emacs-anki-ir-dashboard-item-ir-type item) "article")
               ref-author
               (not (string= ref-author "")))
      (insert (propertize
               (concat indent "    "
                       ref-author
                       (if (and ref-title (not (string= ref-title "")))
                           (concat " · " ref-title)
                         "")
                       "\n")
               'face 'emacs-anki-ir-dashboard-meta)))
    ;; Line 3: tags
    (when tags
      (insert (propertize
               (concat indent "    "
                       (mapconcat (lambda (tag) (concat "#" tag)) tags " ")
                       "\n")
               'face 'emacs-anki-ir-dashboard-tag)))))

(provide 'emacs-anki-ir-dashboard)
;;; emacs-anki-ir-dashboard.el ends here
