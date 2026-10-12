;;; emacs-anki-ir-dashboard.el --- IR Dashboard data layer and ewoc renderer -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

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
      (setq emacs-anki-ir-dashboard--cache roots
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
      ;; Pass 3: recursively fix depth from roots (pass 2 order is unreliable)
      (cl-labels ((fix-depth (items d)
                    (dolist (item items)
                      (setf (emacs-anki-ir-dashboard-item-depth item) d)
                      (fix-depth (emacs-anki-ir-dashboard-item-children item) (1+ d)))))
        (fix-depth roots 0))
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

(defun emacs-anki-ir-dashboard--flatten-all (items)
  "Flatten ITEMS tree unconditionally, ignoring expanded-p."
  (let (result)
    (dolist (item items)
      (push item result)
      (when (emacs-anki-ir-dashboard-item-children item)
        (setq result (nconc (nreverse (emacs-anki-ir-dashboard--flatten-all
                                       (emacs-anki-ir-dashboard-item-children item)))
                            result))))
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
    (when priority
      (insert "  ")
      (insert (propertize (format "P:%d" priority) 'face 'emacs-anki-ir-dashboard-priority)))
    (when (and interval (> interval 0))
      (insert (format "  ↻%.1fd" interval)))
    (when (and rev-count (> rev-count 0))
      (insert (format "  ★%d" rev-count)))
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

;;; ─── ewoc Population ───────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--populate-ewoc (ewoc items)
  "Populate EWOC with ITEMS tree recursively."
  (dolist (item items)
    (ewoc-enter-last ewoc item)
    (when (and (emacs-anki-ir-dashboard-item-expanded-p item)
               (emacs-anki-ir-dashboard-item-children item))
      (emacs-anki-ir-dashboard--populate-ewoc
       ewoc (emacs-anki-ir-dashboard-item-children item)))))

;;; ─── View State (buffer-local) ─────────────────────────────────────────────

(defvar-local emacs-anki-ir-dashboard--ewoc nil
  "The ewoc instance for the current dashboard buffer.")

(defvar-local emacs-anki-ir-dashboard--view 'contents
  "Current view: one of `contents', `outstanding', `pending', `dismissed'.")

(defvar-local emacs-anki-ir-dashboard--roots nil
  "List of root items for the current dashboard buffer.")

(defvar-local emacs-anki-ir-dashboard--stats-visible nil
  "Non-nil when the statistics panel is visible.")

;;; ─── Header ────────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--header ()
  "Return header string for current view."
  (let* ((all (emacs-anki-ir-dashboard--flatten-all emacs-anki-ir-dashboard--roots))
         (n-articles (length (seq-filter
                              (lambda (i)
                                (equal (emacs-anki-ir-dashboard-item-ir-type i)
                                       "article"))
                              all)))
         (n-extracts (length (seq-filter
                              (lambda (i)
                                (not (equal (emacs-anki-ir-dashboard-item-ir-type i)
                                            "article")))
                              all)))
         (view-name (pcase emacs-anki-ir-dashboard--view
                      ('contents    "Contents")
                      ('outstanding "Outstanding")
                      ('pending     "Pending")
                      ('dismissed   "Dismissed")
                      (_            "Unknown"))))
    (format "── IR Dashboard: %s (%d articles, %d extracts) ──\n\n"
            view-name n-articles n-extracts)))

;;; ─── Statistics ─────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--register-stats (cards)
  "Return the \"Freshly registered\" stats line for the IR dashboard.

Joins the LEARN-TEXTS-1B register queue
(`emacs-anki-ir-register--queue') against the cached CARDS list
(the dashboard's own `ir_all_cards' result, no new RPC) and emits
a line of the form:

  \"│ Freshly registered: N  (latest: <title>)│\"

N is the queue length. The title is the `Title' field of the card
whose `noteId' matches `(car queue)' (newest first). If the
queue is empty, or the most-recent noteId is not in CARDS, or
the Title field is missing, the title is \"—\". Titles longer
than 40 characters are truncated to 40 chars + \"…\", matching
the dashboard pretty-printer's line-1 width.

The line is emitted unconditionally; the count is always shown."
  (let* ((queue      (emacs-anki-ir-register--queue))
         (count      (length queue))
         (latest-id  (car queue))
         (card       (and latest-id
                         (seq-find (lambda (c)
                                     (= (alist-get 'noteId c) latest-id))
                                   cards)))
         (fields     (and card (alist-get 'fields card)))
         (raw-title  (or (and fields (alist-get 'Title fields)) "—"))
         (title      (if (> (length raw-title) 40)
                         (concat (substring raw-title 0 40) "…")
                       raw-title)))
    (format "│ Freshly registered: %-3d  (latest: %-40s)│\n"
            count title)))

(defun emacs-anki-ir-dashboard--stats-string (roots cards)
  "Generate statistics string from ROOTS and the cached CARDS list.
CARDS is the raw `ir_all_cards' result, used by
`emacs-anki-ir-dashboard--register-stats' to join the LEARN-TEXTS-1B
register queue against the collection (no new RPC)."
  (let* ((all (emacs-anki-ir-dashboard--flatten-all roots))
         (articles (seq-filter
                    (lambda (i)
                      (equal (emacs-anki-ir-dashboard-item-ir-type i) "article"))
                    all))
         (extracts (seq-filter
                    (lambda (i)
                      (not (equal (emacs-anki-ir-dashboard-item-ir-type i) "article")))
                    all))
         (art-active    (length (seq-filter (lambda (i) (equal (emacs-anki-ir-dashboard-item-status i) "active"))    articles)))
         (art-done      (length (seq-filter (lambda (i) (equal (emacs-anki-ir-dashboard-item-status i) "done"))      articles)))
         (art-dismissed (length (seq-filter (lambda (i) (equal (emacs-anki-ir-dashboard-item-status i) "dismissed")) articles)))
         (ext-active    (length (seq-filter (lambda (i) (equal (emacs-anki-ir-dashboard-item-status i) "active"))    extracts)))
         (ext-done      (length (seq-filter (lambda (i) (equal (emacs-anki-ir-dashboard-item-status i) "done"))      extracts)))
         (today         (time-to-days (current-time)))
         (due-today     (length (seq-filter
                                 (lambda (i)
                                   (let ((d (emacs-anki-ir-dashboard-item-due i)))
                                     (and d (<= d today))))
                                 all)))
         (intervals     (seq-map #'emacs-anki-ir-dashboard-item-interval all))
         (avg-interval  (if intervals
                            (/ (apply #'+ intervals) (float (length intervals)))
                          0.0))
         (total-reviews (apply #'+ (seq-map #'emacs-anki-ir-dashboard-item-review-count all))))
    (concat
     "┌─────────────────────────────────┐\n"
     (format "│ Articles: %-22s│\n"
             (format "%d  (active:%d done:%d dismissed:%d)"
                     (length articles) art-active art-done art-dismissed))
     (format "│ Extracts: %-22s│\n"
             (format "%d  (active:%d done:%d)"
                     (length extracts) ext-active ext-done))
     (emacs-anki-ir-dashboard--register-stats cards)
     (format "│ Due today:    %-18d│\n" due-today)
     (format "│ Avg interval: %-18s│\n" (format "%.1fd" avg-interval))
     (format "│ Total reviews:%-18d│\n" total-reviews)
     "└─────────────────────────────────┘\n\n")))

;;; ─── Buffer Refresh ─────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--refresh ()
  "Refresh dashboard buffer with current view."
  (let ((inhibit-read-only t)
        (saved-point (point)))
    (erase-buffer)
    (when emacs-anki-ir-dashboard--stats-visible
      (insert (emacs-anki-ir-dashboard--stats-string
         emacs-anki-ir-dashboard--roots
         emacs-anki-ir-dashboard--cache)))
    (let* ((ewoc (ewoc-create #'emacs-anki-ir-dashboard--pp
                              (emacs-anki-ir-dashboard--header)
                              nil t))
           (items (pcase emacs-anki-ir-dashboard--view
                    ('contents    emacs-anki-ir-dashboard--roots)
                    ('outstanding (emacs-anki-ir-dashboard--filter-outstanding
                                   (emacs-anki-ir-dashboard--flatten-all
                                    emacs-anki-ir-dashboard--roots)))
                    ('pending     (emacs-anki-ir-dashboard--filter-pending
                                   (emacs-anki-ir-dashboard--flatten-all
                                    emacs-anki-ir-dashboard--roots)))
                    ('dismissed   (emacs-anki-ir-dashboard--filter-dismissed
                                   (emacs-anki-ir-dashboard--flatten-all
                                    emacs-anki-ir-dashboard--roots))))))
      (setq emacs-anki-ir-dashboard--ewoc ewoc)
      (emacs-anki-ir-dashboard--populate-ewoc ewoc items))
    (goto-char (min saved-point (point-max)))))

;;; ─── Interactive Commands ───────────────────────────────────────────────────

;; View switching

(defun emacs-anki-ir-dashboard--view-contents ()
  "Switch dashboard to the Contents view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'contents)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--view-outstanding ()
  "Switch dashboard to the Outstanding view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'outstanding)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--view-pending ()
  "Switch dashboard to the Pending view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'pending)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--view-dismissed ()
  "Switch dashboard to the Dismissed view."
  (interactive)
  (setq emacs-anki-ir-dashboard--view 'dismissed)
  (emacs-anki-ir-dashboard--refresh))

(defun emacs-anki-ir-dashboard--toggle-stats ()
  "Toggle the statistics panel."
  (interactive)
  (setq emacs-anki-ir-dashboard--stats-visible
        (not emacs-anki-ir-dashboard--stats-visible))
  (emacs-anki-ir-dashboard--refresh))

;; Data refresh

(defun emacs-anki-ir-dashboard--refresh-data ()
  "Invalidate cache, re-fetch data, and refresh the dashboard."
  (interactive)
  (emacs-anki-ir-dashboard--invalidate-cache)
  (setq emacs-anki-ir-dashboard--roots (emacs-anki-ir-dashboard--fetch))
  (emacs-anki-ir-dashboard--refresh))

;; Navigation helpers

(defun emacs-anki-ir-dashboard--next ()
  "Move point to the next ewoc node."
  (interactive)
  (ewoc-goto-next emacs-anki-ir-dashboard--ewoc 1))

(defun emacs-anki-ir-dashboard--prev ()
  "Move point to the previous ewoc node."
  (interactive)
  (ewoc-goto-prev emacs-anki-ir-dashboard--ewoc 1))

;; Item at point

(defun emacs-anki-ir-dashboard--item-at-point ()
  "Return the dashboard item at point, or nil."
  (when emacs-anki-ir-dashboard--ewoc
    (let ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
      (when node
        (ewoc-data node)))))

;; Fold

(defun emacs-anki-ir-dashboard--toggle-fold ()
  "Toggle the fold state of the item at point.
On first expand, lazy-loads Cloze/QA children from org files."
  (interactive)
  (let ((item (emacs-anki-ir-dashboard--item-at-point)))
    (when item
      (let ((expanding (not (emacs-anki-ir-dashboard-item-expanded-p item))))
        ;; Lazy-load org children (Cloze/QA) on first expand
        (when (and expanding
                   (emacs-anki-ir-dashboard-item-org-id item)
                   (not (cl-find-if
                         (lambda (c) (member (emacs-anki-ir-dashboard-item-ir-type c)
                                             '("cloze" "qa")))
                         (emacs-anki-ir-dashboard-item-children item))))
          (condition-case nil
              (let ((org-children (emacs-anki-ir-dashboard--collect-org-children
                                   (emacs-anki-ir-dashboard-item-org-id item)
                                   (emacs-anki-ir-dashboard-item-depth item))))
                (when org-children
                  (setf (emacs-anki-ir-dashboard-item-children item)
                        (append (emacs-anki-ir-dashboard-item-children item)
                                org-children))))
            (error nil)))
        (setf (emacs-anki-ir-dashboard-item-expanded-p item) expanding)
        (emacs-anki-ir-dashboard--refresh)))))

(defun emacs-anki-ir-dashboard--toggle-fold-all ()
  "Collapse all items if any are expanded; otherwise expand all."
  (interactive)
  (let* ((all (emacs-anki-ir-dashboard--flatten emacs-anki-ir-dashboard--roots))
         (any-expanded (seq-some #'emacs-anki-ir-dashboard-item-expanded-p all)))
    (dolist (item all)
      (setf (emacs-anki-ir-dashboard-item-expanded-p item) (not any-expanded)))
    (emacs-anki-ir-dashboard--refresh)))

;; Navigation to org

(defun emacs-anki-ir-dashboard--goto-org ()
  "Jump to the org heading for the item at point.
If the org file declares a #+SOURCE: pointing to a PDF, open it
alongside the notes in a split window (preserving any side windows)."
  (interactive)
  (let* ((item (emacs-anki-ir-dashboard--item-at-point))
         (org-id (and item (emacs-anki-ir-dashboard-item-org-id item))))
    (if (not org-id)
        (user-error "No item at point")
      (let ((location (org-id-find org-id)))
        (if (not location)
            (user-error "Org heading not found for ID: %s" org-id)
          (pop-to-buffer (find-file-noselect (car location)))
          (goto-char (cdr location))
          (org-show-subtree)
          ;; Check for a #+SOURCE: PDF keyword in the file and open it
          ;; alongside the org notes without disturbing any side windows.
          (save-excursion
            (goto-char (point-min))
            (when (re-search-forward "^#\\+SOURCE:\\s-*\\(.+\\)" nil t)
              (let ((source (string-trim (match-string 1))))
                (when (and (equal (file-name-extension source) "pdf")
                           (file-exists-p source))
                  (let ((pdf-win (split-window-left)))
                    (set-window-buffer pdf-win
                                       (find-file-noselect source))))))))))))

;; Action dispatch

(defun emacs-anki-ir-dashboard--start-session ()
  "Start an IR reading session."
  (interactive)
  (emacs-anki-ir-read))

(defun emacs-anki-ir-dashboard--action ()
  "Perform the default action: start session in outstanding view, else goto org."
  (interactive)
  (if (eq emacs-anki-ir-dashboard--view 'outstanding)
      (emacs-anki-ir-dashboard--start-session)
    (emacs-anki-ir-dashboard--goto-org)))

;; Priority

(defun emacs-anki-ir-dashboard--priority-up ()
  "Increase priority of item at point (decrease numeric value, min 1)."
  (interactive)
  (let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (unless item (user-error "No item at point"))
    (let* ((current  (emacs-anki-ir-dashboard-item-priority item))
           (new-val  (max 1 (- current emacs-anki-ir-priority-step)))
           (note-id  (emacs-anki-ir-dashboard-item-note-id item)))
      (setf (emacs-anki-ir-dashboard-item-priority item) new-val)
      (when note-id
        (emacs-anki-ir--rpc "note_update"
                            `((noteId . ,note-id)
                              (fields . ((IRPriority . ,(number-to-string new-val)))))
                            10))
      (let ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
        (when node
          (ewoc-invalidate emacs-anki-ir-dashboard--ewoc node))))))

(defun emacs-anki-ir-dashboard--priority-down ()
  "Decrease priority of item at point (increase numeric value, max 100)."
  (interactive)
  (let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (unless item (user-error "No item at point"))
    (let* ((current  (emacs-anki-ir-dashboard-item-priority item))
           (new-val  (min 100 (+ current emacs-anki-ir-priority-step)))
           (note-id  (emacs-anki-ir-dashboard-item-note-id item)))
      (setf (emacs-anki-ir-dashboard-item-priority item) new-val)
      (when note-id
        (emacs-anki-ir--rpc "note_update"
                            `((noteId . ,note-id)
                              (fields . ((IRPriority . ,(number-to-string new-val)))))
                            10))
      (let ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
        (when node
          (ewoc-invalidate emacs-anki-ir-dashboard--ewoc node))))))

;; Lifecycle

(defun emacs-anki-ir-dashboard--mark-done ()
  "Mark the item at point as done."
  (interactive)
  (let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (unless item (user-error "No item at point"))
    (let ((card-id (emacs-anki-ir-dashboard-item-card-id item))
          (note-id (emacs-anki-ir-dashboard-item-note-id item)))
      (setf (emacs-anki-ir-dashboard-item-status item) "done")
      (when card-id
        (emacs-anki-ir--rpc "cards_suspend" `((cardIds . (,card-id))) 10))
      (when note-id
        (emacs-anki-ir--rpc "note_update"
                            `((noteId . ,note-id)
                              (fields . ((IRStatus . "done"))))
                            10))
      (let ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
        (when node
          (ewoc-invalidate emacs-anki-ir-dashboard--ewoc node))))))

(defun emacs-anki-ir-dashboard--dismiss ()
  "Dismiss the item at point."
  (interactive)
  (let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (unless item (user-error "No item at point"))
    (let ((card-id (emacs-anki-ir-dashboard-item-card-id item))
          (note-id (emacs-anki-ir-dashboard-item-note-id item)))
      (setf (emacs-anki-ir-dashboard-item-status item) "dismissed")
      (when card-id
        (emacs-anki-ir--rpc "cards_suspend" `((cardIds . (,card-id))) 10))
      (when note-id
        (emacs-anki-ir--rpc "note_update"
                            `((noteId . ,note-id)
                              (fields . ((IRStatus . "dismissed"))))
                            10))
      (let ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
        (when node
          (ewoc-invalidate emacs-anki-ir-dashboard--ewoc node))))))

(defun emacs-anki-ir-dashboard--reactivate ()
  "Reactivate the item at point (set status back to active)."
  (interactive)
  (let* ((item (emacs-anki-ir-dashboard--item-at-point)))
    (unless item (user-error "No item at point"))
    (let ((card-id (emacs-anki-ir-dashboard-item-card-id item))
          (note-id (emacs-anki-ir-dashboard-item-note-id item)))
      (setf (emacs-anki-ir-dashboard-item-status item) "active")
      (when card-id
        (emacs-anki-ir--rpc "cards_unsuspend" `((cardIds . (,card-id))) 10))
      (when note-id
        (emacs-anki-ir--rpc "note_update"
                            `((noteId . ,note-id)
                              (fields . ((IRStatus . "active"))))
                            10))
      (let ((node (ewoc-locate emacs-anki-ir-dashboard--ewoc)))
        (when node
          (ewoc-invalidate emacs-anki-ir-dashboard--ewoc node))))))

;;; ─── Help ───────────────────────────────────────────────────────────────────

(defun emacs-anki-ir-dashboard--help ()
  "Display keybinding reference for the IR Dashboard."
  (interactive)
  (let ((buf (get-buffer-create "*IR Dashboard Help*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "IR Dashboard — Keybinding Reference\n")
        (insert "════════════════════════════════════\n\n")
        (insert "Navigation\n")
        (insert "  n          Next item\n")
        (insert "  p          Previous item\n")
        (insert "  TAB        Toggle fold (expand/collapse children)\n")
        (insert "  <backtab>  Toggle fold all items\n")
        (insert "  RET        Default action (session or goto org)\n\n")
        (insert "Views\n")
        (insert "  1          Contents view (tree)\n")
        (insert "  2          Outstanding view (unsuspended cards)\n")
        (insert "  3          Pending view (new, unreviewed)\n")
        (insert "  4          Dismissed view (done/dismissed)\n")
        (insert "  s          Toggle statistics panel\n")
        (insert "  g          Refresh data from Anki\n\n")
        (insert "Actions\n")
        (insert "  o          Go to org heading\n")
        (insert "  L          Start reading session\n")
        (insert "  +          Increase priority (lower number)\n")
        (insert "  -          Decrease priority (higher number)\n")
        (insert "  D          Mark item as done\n")
        (insert "  d          Dismiss item\n")
        (insert "  R          Reactivate item\n\n")
        (insert "Other\n")
        (insert "  q          Quit window\n")
        (insert "  ?          Show this help\n"))
      (special-mode)
      (goto-char (point-min)))
    (pop-to-buffer buf)))

;;; ─── Keymap ─────────────────────────────────────────────────────────────────

(defvar emacs-anki-ir-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    ;; Navigation
    (define-key map "n" #'emacs-anki-ir-dashboard--next)
    (define-key map "p" #'emacs-anki-ir-dashboard--prev)
    (define-key map (kbd "TAB") #'emacs-anki-ir-dashboard--toggle-fold)
    (define-key map (kbd "<backtab>") #'emacs-anki-ir-dashboard--toggle-fold-all)
    (define-key map (kbd "RET") #'emacs-anki-ir-dashboard--action)
    ;; Views
    (define-key map "1" #'emacs-anki-ir-dashboard--view-contents)
    (define-key map "2" #'emacs-anki-ir-dashboard--view-outstanding)
    (define-key map "3" #'emacs-anki-ir-dashboard--view-pending)
    (define-key map "4" #'emacs-anki-ir-dashboard--view-dismissed)
    (define-key map "s" #'emacs-anki-ir-dashboard--toggle-stats)
    (define-key map "g" #'emacs-anki-ir-dashboard--refresh-data)
    ;; Actions
    (define-key map "o" #'emacs-anki-ir-dashboard--goto-org)
    (define-key map "L" #'emacs-anki-ir-dashboard--start-session)
    (define-key map "+" #'emacs-anki-ir-dashboard--priority-up)
    (define-key map "-" #'emacs-anki-ir-dashboard--priority-down)
    (define-key map "D" #'emacs-anki-ir-dashboard--mark-done)
    (define-key map "d" #'emacs-anki-ir-dashboard--dismiss)
    (define-key map "R" #'emacs-anki-ir-dashboard--reactivate)
    (define-key map "q" #'quit-window)
    (define-key map "?" #'emacs-anki-ir-dashboard--help)
    map)
  "Keymap for `emacs-anki-ir-dashboard-mode'.")

;;; ─── Major Mode ─────────────────────────────────────────────────────────────

(define-derived-mode emacs-anki-ir-dashboard-mode special-mode "IR-Dashboard"
  "Major mode for the IR Dashboard buffer.
\\{emacs-anki-ir-dashboard-mode-map}"
  :group 'emacs-anki-ir
  (setq truncate-lines t
        buffer-read-only t))

;;; ─── Entry Point ─────────────────────────────────────────────────────────────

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

;;; ─── Sidebar ─────────────────────────────────────────────────────────────────

(defvar emacs-anki-ir-dashboard-sidebar-width 30
  "Width of the IR sidebar window.")

(defun emacs-anki-ir-dashboard-sidebar--pp (item)
  "Insert a compact single-line representation of ITEM for the sidebar."
  (let* ((depth     (emacs-anki-ir-dashboard-item-depth item))
         (indent    (make-string (* depth 2) ?\s))
         (icon      (emacs-anki-ir-dashboard--type-icon item))
         (status    (emacs-anki-ir-dashboard-item-status item))
         (donep     (member status '("done" "dismissed")))
         (raw-title (or (emacs-anki-ir-dashboard-item-title item) ""))
         (max-title (max 1 (- emacs-anki-ir-dashboard-sidebar-width
                              (* depth 2) 3)))  ;; 3 = icon + spaces
         (title     (if (> (length raw-title) max-title)
                        (concat (substring raw-title 0 max-title) "…")
                      raw-title))
         (face      (if donep 'emacs-anki-ir-dashboard-done
                      'emacs-anki-ir-dashboard-title)))
    (insert indent icon " " (propertize title 'face face) "\n")))

(defun emacs-anki-ir-dashboard--collect-org-children (parent-org-id &optional parent-depth)
  "Return a list of `emacs-anki-ir-dashboard-item' for direct child headings of PARENT-ORG-ID.
Uses org heading hierarchy (v2): direct child headings that have ANKI_NOTE_TYPE
\(Cloze or Basic\) are collected.  PARENT-DEPTH is the depth of the parent in the dashboard tree."
  (let ((marker (org-id-find parent-org-id 'marker))
        (child-depth (1+ (or parent-depth 0)))
        results)
    (when marker
      (with-current-buffer (marker-buffer marker)
        (save-excursion
          (goto-char marker)
          (let ((parent-level (org-outline-level)))
            ;; Walk direct children only (one level deeper)
            (org-map-entries
             (lambda ()
               (when (= (org-outline-level) (1+ parent-level))
                 (let ((note-type (org-entry-get nil "ANKI_NOTE_TYPE"))
                       (heading-id (org-entry-get nil "ID"))
                       (title (org-get-heading t t t t)))
                   ;; Only include headings with ANKI_NOTE_TYPE (Cloze/Basic)
                   ;; that are NOT already in the IR Meta tree (no IR extract items)
                   (when (and note-type
                              (not (org-entry-get nil "ANKI_IR_TYPE"))
                              (member note-type '("Cloze" "Basic")))
                     (push (make-emacs-anki-ir-dashboard-item
                            :ir-type (if (equal note-type "Cloze") "cloze" "qa")
                            :title title
                            :org-id heading-id
                            :depth child-depth)
                           results)))))
             nil 'tree)))))
    (nreverse results)))

(defun emacs-anki-ir-dashboard-sidebar-open ()
  "Open or refresh the *IR Sidebar* buffer showing current session state.
Requires `emacs-anki-ir--session' to be active."
  (when emacs-anki-ir--session
    (let* ((session emacs-anki-ir--session)
           (queue   (emacs-anki-ir-session-queue session))
           (idx     (emacs-anki-ir-session-current-index session))
           (card    (emacs-anki-ir-session-current-card session))
           (buf     (get-buffer-create "*IR Sidebar*")))
      (with-current-buffer buf
        (let ((inhibit-read-only t))
          (erase-buffer)
          ;; Header
          (insert (propertize "IR Sidebar" 'face 'bold) "\n")
          (insert (make-string emacs-anki-ir-dashboard-sidebar-width ?─) "\n")
          ;; Queue section
          (insert (propertize
                   (format "Queue (%d/%d)\n"
                           (if (>= idx 0) (1+ idx) 0)
                           (length queue))
                   'face 'bold))
          (let ((qi 0))
            (dolist (qcard queue)
              (let* ((fields      (alist-get 'fields qcard))
                     (ir-type     (or (alist-get 'IRType fields)
                                      (alist-get 'irType qcard) ""))
                     (title       (or (alist-get 'Title fields)
                                      (alist-get 'irType qcard) ""))
                     (source-path (alist-get 'SourcePath fields))
                     (pdf-p       (and source-path
                                       (not (string-empty-p source-path))
                                       (equal (file-name-extension source-path) "pdf")))
                     (icon        (pcase ir-type
                                    ("article" "●")
                                    ("extract" "◐")
                                    (_         "◻")))
                     (currentp    (= qi idx))
                     ;; Reserve space for "[PDF]" suffix when present
                     (suffix      (if pdf-p "[PDF]" ""))
                     (max-t       (max 1 (- emacs-anki-ir-dashboard-sidebar-width
                                            4 (length suffix))))
                     (trunc       (if (> (length title) max-t)
                                      (concat (substring title 0 max-t) "…")
                                    title)))
                (insert (if currentp "→ " "  "))
                (insert icon " ")
                (insert (propertize trunc
                                    'face (if currentp 'emacs-anki-ir-dashboard-title
                                            'default)))
                (when pdf-p
                  (insert (propertize suffix 'face 'shadow)))
                (insert "\n"))
              (cl-incf qi)))
          ;; Current tree section
          (insert "\n")
          (insert (propertize "Current Tree\n" 'face 'bold))
          (let ((parent-org-id
                 (when card
                   (alist-get 'OrgID (alist-get 'fields card)))))
            (if (not parent-org-id)
                (insert "(no card)\n")
              (condition-case _
                  (let ((children
                         (emacs-anki-ir-dashboard--collect-org-children
                          parent-org-id)))
                    (if children
                        (dolist (child children)
                          (emacs-anki-ir-dashboard-sidebar--pp child))
                      (insert "(no children)\n")))
                (error (insert "(org lookup failed)\n")))))
          ;; Stats line
          (when card
            (let* ((fields   (alist-get 'fields card))
                   (priority (or (alist-get 'IRPriority fields)
                                 (alist-get 'irPriority card) "?"))
                   (interval (or (alist-get 'IRInterval fields)
                                 "?")))
              (insert (make-string emacs-anki-ir-dashboard-sidebar-width ?─) "\n")
              (insert (format "P:%s  ↻%s\n" priority interval)))))
        (special-mode))
      ;; Display in side window only if not already showing
      (unless (get-buffer-window buf)
        (display-buffer-in-side-window
         buf
         `((side . left)
           (window-width . ,emacs-anki-ir-dashboard-sidebar-width)
           (slot . 0)))))))

(defun emacs-anki-ir-dashboard-sidebar-close ()
  "Close the *IR Sidebar* window and kill its buffer."
  (when-let* ((buf (get-buffer "*IR Sidebar*")))
    (when-let* ((win (get-buffer-window buf)))
      (delete-window win))
    (kill-buffer buf)))

(defun emacs-anki-ir-dashboard-sidebar-refresh ()
  "Refresh the *IR Sidebar* buffer if it exists."
  (when (get-buffer "*IR Sidebar*")
    (emacs-anki-ir-dashboard-sidebar-open)))

(provide 'emacs-anki-ir-dashboard)
;;; emacs-anki-ir-dashboard.el ends here
