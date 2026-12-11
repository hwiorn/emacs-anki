;;; emacs-anki-ir.el --- Incremental reading for emacs-anki -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; SuperMemo-grade incremental reading with a 2-layer architecture:
;; - Content layer: Org headings synced to Anki via existing emacs-anki push/pull
;; - Scheduling layer: Anki IR Meta cards (invisible to user, SRS + tree only)
;;
;; v2: Zero ANKI_IR_* org properties.  Extracts/clozes use only standard
;; emacs-anki properties: ID, ANKI_NOTE_ID, ANKI_DECK, ANKI_NOTE_TYPE, ANKI_TAGS.
;; SRS state lives ONLY in Anki IR Meta cards.  Grading updates Anki via RPC,
;; never writes org properties.  Per-article file organization.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-id)
(require 'seq)
(require 'shr)
(require 'emacs-anki-ir-state)
(require 'emacs-anki-ir-backend)
(require 'emacs-anki-ir-backend-org)
(require 'emacs-anki-ir-register)
(require 'emacs-anki-backend)

(declare-function emacs-anki-ir-dashboard-sidebar-open "emacs-anki-ir-dashboard" ())
(declare-function emacs-anki-ir-dashboard-sidebar-refresh "emacs-anki-ir-dashboard" ())
(declare-function emacs-anki-ir-dashboard-sidebar-close "emacs-anki-ir-dashboard" ())
(declare-function emacs-anki-ir-dashboard--refresh-data "emacs-anki-ir-dashboard" ())

;;; RPC wrapper

(defconst emacs-anki-ir--session-apis
  '("ir_due_cards" "note_update" "cards_set_due_date" "cards_suspend")
  "What starting a reading session and grading its cards ask of the backend.")

(defconst emacs-anki-ir--import-apis
  '("note_type_ensure" "note_create" "cards_set_due_date")
  "What importing an article asks of the backend.")

(defun emacs-anki-ir--require-frontend (apis)
  "Load `emacs-anki', then refuse unless the backend serves all of APIS.

Called at run time by each autoloaded command rather than required at the
top of this file: `emacs-anki' requires this module, and an autoload of this
module alone would otherwise reach the bridge through functions that are
not loaded.

The refusal names the backend and what it lacks.  Without it the first sign
is a request failing part way through, which this module reports as the
bridge being down -- wrong on a backend that has no bridge."
  (require 'emacs-anki)
  (when-let* ((missing (seq-remove #'emacs-anki-backend-supports-p apis)))
    (user-error "[IR] The `%s' backend does not serve %s, which this command needs"
                emacs-anki-backend (string-join missing ", "))))

(defun emacs-anki-ir--rpc (api args &optional timeout)
  "Call backend API with error handling.
Returns result on success, nil on error (with user message naming the
backend: the pure Elisp one has no bridge to blame)."
  (condition-case err
      (emacs-anki--rpc api args (or timeout 10))
    (error
     (message "[IR] The `%s' backend failed on %s: %s"
              emacs-anki-backend api (error-message-string err))
     nil)))

;;; Configuration

(defcustom emacs-anki-ir-deck "IR"
  "Anki deck name for incremental reading."
  :type 'string :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-priority-step 10
  "Amount to change priority with +/- keys."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-directory "~/org/ir/"
  "IR files base directory.
Each imported article creates a separate .org file here."
  :type 'directory :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-base-directories '("~/org/" "~/papers/" "~/books/")
  "Directories to search for source files."
  :type '(repeat directory) :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-session-max-items nil
  "Maximum number of items per IR session, or nil for unlimited."
  :type '(choice (const :tag "Unlimited" nil) integer)
  :group 'emacs-anki-ir)

;;; IR Meta Note Type

(defconst emacs-anki-ir-meta-note-type "IR Meta"
  "Name of the Anki note type for IR meta cards.")

(defvar emacs-anki-ir--meta-model-ensured nil
  "Non-nil if IR Meta model has been verified this session.")

(defun emacs-anki-ir--meta-model-spec ()
  "Return IR Meta model specification for provisioning.
Follows existing pattern from `emacs-anki-ovcloze-note-type-spec'.
`fields' and `templates' are vectors, the shape a JSON array has once decoded."
  `((name . ,emacs-anki-ir-meta-note-type)
    (type . "basic")
    (fields . ,(vconcat '("IRType" "Title" "OrgID" "SourcePath" "SourceHash"
                          "ParentOrgID" "RefTitle" "RefAuthor" "RefSource"
                          "Content" "IRPriority" "IRInterval" "IRAFactor"
                          "IRReviewCount" "IRStatus" "IRReadPoint" "IRCreated")))
    (templates . ,(vector
                   '((name . "Card 1")
                     (qfmt . "<div class='ir-meta'>
<span class='ir-type'>{{IRType}}</span>
<h2>{{Title}}</h2>
<p class='ir-ref'>{{RefTitle}} &mdash; {{RefAuthor}}</p>
<a href='org-protocol://ir-open?id={{OrgID}}'>Open in Emacs</a>
</div>")
                     (afmt . "<div class='ir-meta-back'>
<p>OrgID: {{OrgID}}</p>
<p>Source: {{SourcePath}}</p>
</div>"))))
    (css . ".ir-meta { font-family: sans-serif; padding: 1em; }
.ir-type { color: #666; text-transform: uppercase; font-size: 0.8em; letter-spacing: 0.05em; }
.ir-ref { color: #999; font-size: 0.9em; margin-top: 0.5em; }
.ir-meta a { display: inline-block; margin-top: 1em; padding: 0.5em 1em; background: #4a90d9; color: white; text-decoration: none; border-radius: 4px; }
.ir-meta a:hover { background: #357abd; }
.ir-meta-back { font-family: monospace; font-size: 0.85em; color: #666; }")))

(defun emacs-anki-ir--ensure-meta-model ()
  "Ensure IR Meta note type exists in Anki.
Caches result to avoid redundant RPC calls within a session.  A backend
failure signals and is not cached: `emacs-anki-ir--rpc' would turn it into
nil, and the note type would then be taken for provisioned."
  (unless emacs-anki-ir--meta-model-ensured
    (emacs-anki--rpc "note_type_ensure"
                     `((spec . ,(emacs-anki-ir--meta-model-spec)))
                     20)
    (setq emacs-anki-ir--meta-model-ensured t))
  t)

;;; Slug helper (Task 1)

(defun emacs-anki-ir--title-to-slug (title)
  "Convert TITLE to a filesystem-safe slug.
Downcases, replaces non-alphanumeric runs with hyphens, trims, truncates to 60."
  (let ((slug (downcase title)))
    (setq slug (replace-regexp-in-string "[^a-z0-9]+" "-" slug))
    (setq slug (replace-regexp-in-string "^-+\\|-+$" "" slug))
    (truncate-string-to-width slug 60 nil nil "")))

;;; Meta card creation helper

(defun emacs-anki-ir--create-meta-card (org-id ir-type title &optional fields-extra)
  "Create an IR meta card in Anki and return the card ID.
Stores all scheduling state in Anki fields.
ORG-ID is the org-id UUID.  IR-TYPE is \"article\" or \"extract\".
TITLE is the display title.  FIELDS-EXTRA is an optional alist of extra fields.
Signals a `user-error' when ORG-ID is nil or empty: a meta card without it
is skipped by every queue build, so it would only look like a created item."
  (when (or (null org-id) (string-empty-p org-id))
    (user-error "[IR] Cannot create a meta card for \"%s\": no org-id" title))
  (emacs-anki-ir--ensure-meta-model)
  (let* ((fields `((IRType . ,ir-type)
                   (Title . ,title)
                   (OrgID . ,org-id)
                   (IRPriority . ,(number-to-string emacs-anki-ir-default-priority))
                   (IRInterval . ,(number-to-string emacs-anki-ir-initial-interval))
                   (IRAFactor . ,(number-to-string emacs-anki-ir-default-a-factor))
                   (IRReviewCount . "0")
                   (IRStatus . "active")
                   (IRCreated . ,(format-time-string "%Y-%m-%d"))))
         (fields (append (cl-remove-if (lambda (field) (assq (car field) fields-extra))
                                       fields)
                         fields-extra))
         (result (emacs-anki-ir--rpc "note_create"
                                  `((deck . ,emacs-anki-ir-deck)
                                    (notetype . ,emacs-anki-ir-meta-note-type)
                                    (fields . ,fields)
                                    (tags . ("ir")))
                                  20)))
    ;; Extract card ID from result (note_create returns noteId + cardIds)
    (let ((card-ids (alist-get 'cardIds result)))
      (when card-ids (car card-ids)))))

;;; Meta card lookup

(defun emacs-anki-ir--meta-cards-for-org-id (org-id)
  "Return the `browser_search' rows of the IR Meta cards for ORG-ID.
Calls the backend directly rather than through `emacs-anki-ir--rpc': that
wrapper turns a failure into nil, and a caller that creates or reports on
cards would read an outage as \"no card\".  Rows carry card and note ids but
no note fields; read those with `emacs-anki-ir--meta-status' and the like."
  (alist-get 'rows
             (emacs-anki--rpc "browser_search"
                              `((query . ,(format "\"deck:%s\" \"OrgID:%s\""
                                                  emacs-anki-ir-deck org-id)))
                              10)))

(defun emacs-anki-ir--meta-status (note-id)
  "Return the IRStatus string of the IR Meta note NOTE-ID, or nil.
`notes_info' answers each field as a `value'/`order' object."
  (let ((row (car (emacs-anki--rpc "notes_info" `((notes . (,note-id))) 10))))
    (alist-get 'value (alist-get 'IRStatus (alist-get 'fields row)))))

;;; Card field helpers (v2: read scheduling state from card alist)

(defun emacs-anki-ir--card-field (card field-name)
  "Get FIELD-NAME string value from CARD's fields alist."
  (let ((fields (alist-get 'fields card)))
    (alist-get (intern field-name) fields)))

(defun emacs-anki-ir--card-interval (card)
  "Get current interval from CARD as float."
  (let ((val (emacs-anki-ir--card-field card "IRInterval")))
    (if (and val (not (string-empty-p val)))
        (string-to-number val)
      emacs-anki-ir-initial-interval)))

(defun emacs-anki-ir--priority-to-a-factor (priority)
  "Map PRIORITY to an interval growth multiplier.
Priority runs 0-100 with lower meaning more important, so an important item
gets the smaller multiplier and comes back sooner.  PRIORITY outside that
range is clamped rather than extrapolated."
  (let* ((p (max 0 (min 100 (or priority emacs-anki-ir-default-priority))))
         (span (- emacs-anki-ir-a-factor-max emacs-anki-ir-a-factor-min)))
    (+ emacs-anki-ir-a-factor-min (* span (/ p 100.0)))))

(defun emacs-anki-ir--card-priority (card)
  "Get priority from CARD, falling back to the configured default."
  (let ((val (emacs-anki-ir--card-field card "IRPriority")))
    (if (and val (not (string-empty-p val)))
        (string-to-number val)
      (or (alist-get 'irPriority card) emacs-anki-ir-default-priority))))

(defun emacs-anki-ir--card-review-count (card)
  "Get review count from CARD as integer."
  (let ((val (emacs-anki-ir--card-field card "IRReviewCount")))
    (if (and val (not (string-empty-p val)))
        (string-to-number val)
      0)))

(defun emacs-anki-ir--card-note-id (card)
  "Get noteId from CARD."
  (alist-get 'noteId card))

(defun emacs-anki-ir--card-org-id (card)
  "Get OrgID from CARD's fields."
  (emacs-anki-ir--card-field card "OrgID"))

;;; Session

(cl-defstruct emacs-anki-ir-session
  queue              ;; sorted list of card alists (enriched with org data)
  current-index      ;; integer position in queue
  current-card       ;; current card alist
  current-backend    ;; active backend symbol
  current-buffer     ;; source buffer
  started-at         ;; time
  stats              ;; plist (:articles-read :extracts-made :clozes-made ...)
  later-queue        ;; cards deferred with "later today"
  window-config)     ;; saved window configuration

(defvar emacs-anki-ir--session nil "Current IR session.")

;;; Queue

(defun emacs-anki-ir--fetch-due-cards ()
  "Fetch all due cards from the IR deck through the configured backend."
  (emacs-anki--rpc "ir_due_cards" `((deck . ,emacs-anki-ir-deck)) 30))

(defun emacs-anki-ir--classify-card (card)
  "Return `meta' if CARD's modelName is \"IR Meta\", else `content'."
  (if (equal (alist-get 'modelName card) emacs-anki-ir-meta-note-type)
      'meta
    'content))

(defun emacs-anki-ir--sort-queue (cards)
  "Sort CARDS by priority (ascending), then created date, then type."
  (sort (copy-sequence cards)
        (lambda (a b)
          (let ((pa (or (alist-get 'irPriority a) 100))
                (pb (or (alist-get 'irPriority b) 100)))
            (cond
             ((/= pa pb) (< pa pb))
             (t (let ((ca (or (alist-get 'irCreated a) ""))
                      (cb (or (alist-get 'irCreated b) "")))
                  (cond
                   ((not (string= ca cb)) (string< ca cb))
                   (t (let ((ta (or (alist-get 'irType a) ""))
                            (tb (or (alist-get 'irType b) "")))
                        (string< ta tb)))))))))))

(defun emacs-anki-ir--build-queue ()
  "Fetch due cards, enrich meta cards from Anki fields, sort, return queue.
Reads priority and metadata from Anki card fields directly -- no org-id-find
needed.  Org headings are opened later in `--present-card'."
  (let ((raw-cards (emacs-anki-ir--fetch-due-cards))
        enriched)
    (dolist (card raw-cards)
      (if (eq (emacs-anki-ir--classify-card card) 'content)
          (push card enriched)
        ;; Meta card: enrich from Anki fields directly
        (let* ((fields (alist-get 'fields card))
               (org-id (alist-get 'OrgID fields)))
          (if (not org-id)
              (message "[IR] Skipping card %s: no OrgID" (alist-get 'cardId card))
            (let* ((ir-priority (string-to-number (or (alist-get 'IRPriority fields) "50")))
                   (ir-type (or (alist-get 'IRType fields) "article"))
                   (ir-created (or (alist-get 'IRCreated fields) ""))
                   (ir-review-count (string-to-number (or (alist-get 'IRReviewCount fields) "0")))
                   (enriched-card (copy-alist card)))
              (push (cons 'irPriority ir-priority) enriched-card)
              (push (cons 'irType ir-type) enriched-card)
              (push (cons 'irCreated ir-created) enriched-card)
              (push (cons 'irReviewCount ir-review-count) enriched-card)
              (push enriched-card enriched))))))
    (emacs-anki-ir--sort-queue (nreverse enriched))))

;;; Session lifecycle

;;;###autoload
(defun emacs-anki-ir-read (&optional type-filter)
  "Start an incremental reading session.
Optional TYPE-FILTER limits to \"article\" or \"extract\" only."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--session-apis)
  (when emacs-anki-ir--session
    (user-error "IR session already active. Use Q to quit first"))
  (setq emacs-anki-ir--meta-model-ensured nil)
  (message "[IR] Building queue...")
  (let ((queue (condition-case err
                   (emacs-anki-ir--build-queue)
                 (error
                  (user-error "[IR] Cannot reach Anki: %s%s"
                              (error-message-string err)
                              ;; Only the Python bridge is started by hand.
                              (if (eq emacs-anki-backend 'anki-native)
                                  ". Start bridge with M-x emacs-anki-start"
                                ""))))))
    ;; Apply type filter if requested
    (when type-filter
      (setq queue (cl-remove-if-not
                   (lambda (card) (equal (alist-get 'irType card) type-filter))
                   queue)))
    ;; Apply session max items cap
    (when emacs-anki-ir-session-max-items
      (setq queue (seq-take queue emacs-anki-ir-session-max-items)))
    (if (null queue)
        (message "[IR] No due cards found. Import articles with M-x emacs-anki-ir-import-file")
      ;; Show queue preview and confirm
      (let ((article-count (cl-count "article" queue :key (lambda (c) (alist-get 'irType c)) :test #'equal))
            (extract-count (cl-count "extract" queue :key (lambda (c) (alist-get 'irType c)) :test #'equal))
            (total (length queue)))
        (unless (y-or-n-p (format "[IR] %d items due (%d articles, %d extracts). Start session? "
                                  total article-count extract-count))
          (user-error "Session cancelled")))
      (setq emacs-anki-ir--session
            (make-emacs-anki-ir-session
             :queue queue
             :current-index -1
             :started-at (current-time)
             :stats (list :articles-read 0 :extracts-read 0 :extracts-made 0 :clozes-made 0 :qas-made 0)
             :later-queue nil
             :window-config (current-window-configuration)))
      (message "[IR] Session started: %d cards" (length queue))
      (when (require 'emacs-anki-ir-dashboard nil t)
        (emacs-anki-ir-dashboard-sidebar-open))
      ;; A start that signals must not leave the session set: it would make
      ;; every later `emacs-anki-ir-read' refuse to start.
      (let (started)
        (unwind-protect
            (progn (emacs-anki-ir--advance)
                   (setq started t))
          (unless started
            (setq emacs-anki-ir--session nil)))))))

;;;###autoload
(defun emacs-anki-ir-read-articles ()
  "Start IR session with articles only."
  (interactive)
  (emacs-anki-ir-read "article"))

;;;###autoload
(defun emacs-anki-ir-read-extracts ()
  "Start IR session with extracts only."
  (interactive)
  (emacs-anki-ir-read "extract"))

(defun emacs-anki-ir--advance ()
  "Advance to the next card in the queue that can be presented.
Content cards, and cards whose heading is gone, are passed over.  This loops
rather than recurses: a queue of many such cards would otherwise overflow the
Lisp stack and leave the session half started."
  (let (presented)
    (while (and emacs-anki-ir--session (not presented))
      (let* ((session emacs-anki-ir--session)
             (idx (1+ (emacs-anki-ir-session-current-index session)))
             (queue (emacs-anki-ir-session-queue session)))
        ;; Skip content cards iteratively
        (while (and (< idx (length queue))
                    (eq (emacs-anki-ir--classify-card (nth idx queue)) 'content))
          (message "[IR] Skipping content card %d/%d -- review via M-x emacs-anki-study"
                   (1+ idx) (length queue))
          (cl-incf idx))
        (cond
         ((< idx (length queue))
          (setf (emacs-anki-ir-session-current-index session) idx)
          (setq presented (emacs-anki-ir--present-card (nth idx queue))))
         ;; Queue exhausted -- check later-queue
         ((emacs-anki-ir-session-later-queue session)
          (setf (emacs-anki-ir-session-queue session)
                (nreverse (emacs-anki-ir-session-later-queue session))
                (emacs-anki-ir-session-later-queue session) nil
                (emacs-anki-ir-session-current-index session) -1)
          (message "[IR] Processing %d deferred cards"
                   (length (emacs-anki-ir-session-queue session))))
         (t (emacs-anki-ir--end-session)))))
    (when (and presented (require 'emacs-anki-ir-dashboard nil t))
      (emacs-anki-ir-dashboard-sidebar-refresh))))

;;; PDF source helpers

(defun emacs-anki-ir--source-path-from-card (card)
  "Return SourcePath from CARD's fields, or nil."
  (let ((path (alist-get 'SourcePath (alist-get 'fields card))))
    (when (and path (not (string-empty-p path)) (file-exists-p path))
      path)))

(defun emacs-anki-ir--pdf-source-p (path)
  "Return non-nil if PATH is a PDF file."
  (and path (equal (file-name-extension path) "pdf")))

(defun emacs-anki-ir--epub-source-p (path)
  "Return non-nil if PATH is an EPUB file."
  (and path (equal (file-name-extension path) "epub")))

(defun emacs-anki-ir--non-org-source-p (path)
  "Return non-nil if PATH is a non-org source file (PDF, EPUB, etc.)."
  (and path (member (file-name-extension path) '("pdf" "epub"))))

(defun emacs-anki-ir--notes-buffer ()
  "Return the org notes buffer for the current IR session card.
For PDF sources, this is the per-article org file.  For org sources, it is the
source itself."
  (when emacs-anki-ir--session
    (let* ((card (emacs-anki-ir-session-current-card emacs-anki-ir--session))
           (org-id (alist-get 'OrgID (alist-get 'fields card))))
      (when org-id
        (when-let* ((marker (org-id-find org-id 'marker)))
          (marker-buffer marker))))))

(defun emacs-anki-ir--open-source-side-by-side (source-path card)
  "Open SOURCE-PATH (PDF, EPUB, etc.) alongside the org notes buffer.
Splits the main editing area (preserving side windows like the sidebar)
to produce a 3-pane layout: sidebar | source | org notes."
  (let ((org-buf (current-buffer))
        (read-point (alist-get 'IRReadPoint (alist-get 'fields card))))
    ;; Use the current window (showing org notes) for source, then split right
    ;; for org notes.  Do NOT call delete-other-windows — that would destroy
    ;; the sidebar side-window.
    (find-file source-path)
    (let ((source-buf (current-buffer)))
      ;; Navigate to read-point page (PDF only)
      (when (and read-point (not (string-empty-p read-point))
                 (fboundp 'pdf-view-goto-page))
        (let ((page (string-to-number (car (split-string read-point "|")))))
          (when (> page 0) (pdf-view-goto-page page))))
      ;; Split right for org notes (stays within the main area, side windows
      ;; such as the IR sidebar are untouched)
      (let ((org-win (split-window-right)))
        (set-window-buffer org-win org-buf)
        ;; Keep focus on source for reading
        (select-window (get-buffer-window source-buf))))))

(defun emacs-anki-ir--open-pdf-side-by-side (pdf-path card)
  "Open PDF-PATH alongside the org notes buffer.
Alias for `emacs-anki-ir--open-source-side-by-side' for backward compatibility."
  (emacs-anki-ir--open-source-side-by-side pdf-path card))

;;; Present card (Task 4: simplified -- just open org heading, no property pulls)

(defun emacs-anki-ir--present-card (card)
  "Present CARD: find org heading via OrgID and open it.
All scheduling state is read from the card alist, not org properties.
Return non-nil when the card was presented, nil when its heading is gone;
moving on to another card is left to `emacs-anki-ir--advance'."
  (let ((session emacs-anki-ir--session))
    (setf (emacs-anki-ir-session-current-card session) card)
    ;; Disable reading-mode in previous buffer before switching
    (when-let* ((prev-buf (emacs-anki-ir-session-current-buffer session)))
      (when (buffer-live-p prev-buf)
        (with-current-buffer prev-buf
          (when emacs-anki-ir-reading-mode
            (emacs-anki-ir-reading-mode -1)))))
    ;; Find org heading by OrgID from card fields
    (let* ((org-id (emacs-anki-ir--card-org-id card))
           (marker (when org-id (org-id-find org-id 'marker))))
      (if marker
          (let ((buf (marker-buffer marker)))
            (setf (emacs-anki-ir-session-current-buffer session) buf)
            (switch-to-buffer buf)
            (goto-char marker)
            (if (fboundp 'org-fold-show-subtree)
                (org-fold-show-subtree)
              (with-no-warnings (org-show-subtree)))
            (recenter 0)
            (setf (emacs-anki-ir-session-current-backend session)
                  (emacs-anki-ir-backend--current))
            ;; Restore read-point if one exists
            (when-let* ((read-point (emacs-anki-ir-backend-get-read-point
                                     (emacs-anki-ir-session-current-backend session))))
              (emacs-anki-ir-backend-open
               (emacs-anki-ir-session-current-backend session)
               (buffer-file-name) read-point))
            ;; Restore highlight/ignore overlays
            (emacs-anki-ir-backend-org-restore-overlays)
            ;; Open source file (PDF, EPUB, etc.) in side window if applicable
            (let ((source (emacs-anki-ir--source-path-from-card card)))
              (when (emacs-anki-ir--non-org-source-p source)
                (emacs-anki-ir--open-source-side-by-side source card)))
            (emacs-anki-ir-reading-mode 1)
            (setq header-line-format
                  '(:eval (emacs-anki-ir--header-line)))
            t)
        (message "[IR] Org heading not found for OrgID %s, skipping" (or org-id "nil"))
        nil))))

(defun emacs-anki-ir--end-session ()
  "Display statistics buffer, restore window config, clear session."
  (when emacs-anki-ir--session
    ;; Disable reading mode in current buffer tracked by session
    (when-let* ((buf (emacs-anki-ir-session-current-buffer emacs-anki-ir--session)))
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when emacs-anki-ir-reading-mode
            (emacs-anki-ir-reading-mode -1)))))
    (let* ((session emacs-anki-ir--session)
           (started (emacs-anki-ir-session-started-at session))
           (stats (emacs-anki-ir-session-stats session))
           (elapsed (float-time (time-subtract (current-time) started)))
           (mins (floor (/ elapsed 60)))
           (secs (floor (mod elapsed 60))))
      ;; Restore window configuration
      (when-let* ((wc (emacs-anki-ir-session-window-config session)))
        (set-window-configuration wc))
      ;; Show statistics buffer
      (let ((buf (get-buffer-create "*IR Session*")))
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert (format "IR Session Complete\n%s\n\n" (make-string 40 ?─)))
            (insert (format "Duration:        %d:%02d\n" mins secs))
            (insert (format "Articles read:   %d\n" (or (plist-get stats :articles-read) 0)))
            (insert (format "Extracts read:   %d\n" (or (plist-get stats :extracts-read) 0)))
            (insert (format "Extracts made:   %d\n" (or (plist-get stats :extracts-made) 0)))
            (insert (format "Clozes made:     %d\n" (or (plist-get stats :clozes-made) 0)))
            (insert (format "QAs made:        %d\n" (or (plist-get stats :qas-made) 0)))
            (insert (format "\n%s\n" (make-string 40 ?─)))
            (insert "\nNext: M-x emacs-anki-ir-read to continue\n")
            (goto-char (point-min))
            (special-mode)))
        (pop-to-buffer buf)))
    ;; Kill IR utility buffers
    (dolist (buf-name '("*IR Tree*" "*IR Help*" "*IR Info*"))
      (when-let* ((buf (get-buffer buf-name)))
        (kill-buffer buf)))
    (when (require 'emacs-anki-ir-dashboard nil t)
      (emacs-anki-ir-dashboard-sidebar-close)
      (when-let* ((buf (get-buffer "*IR Dashboard*")))
        (with-current-buffer buf
          (when (derived-mode-p 'emacs-anki-ir-dashboard-mode)
            (emacs-anki-ir-dashboard--refresh-data)))))
    (setq emacs-anki-ir--session nil)))

;;; Header line

(defun emacs-anki-ir--header-line ()
  "Return header line format for IR reading mode.
Reads all state from the card alist, not org properties."
  (when emacs-anki-ir--session
    (let* ((session emacs-anki-ir--session)
           (card (emacs-anki-ir-session-current-card session))
           (idx (1+ (emacs-anki-ir-session-current-index session)))
           (total (length (emacs-anki-ir-session-queue session)))
           (ir-type (or (alist-get 'irType card) "?"))
           (priority (or (alist-get 'irPriority card) "?"))
           (count (or (alist-get 'irReviewCount card) 0))
           (ref-title (or (emacs-anki-ir--card-field card "RefTitle") "")))
      (format " [IR] %s %d/%d | Pri:%s | Rev:%s%s "
              (capitalize ir-type) idx total priority count
              (if (string-empty-p ref-title) ""
                (format " | %s" (truncate-string-to-width ref-title 40 nil nil "...")))))))

;;; Reading minor mode

(defvar emacs-anki-ir-reading-mode-map
  (let ((map (make-sparse-keymap)))
    ;; Primary actions via C-c i prefix
    (define-key map (kbd "C-c i e") #'emacs-anki-ir-extract)
    (define-key map (kbd "C-c i E") #'emacs-anki-ir-extract-scheduled)
    (define-key map (kbd "C-c i c") #'emacs-anki-ir-cloze)
    (define-key map (kbd "C-c i q") #'emacs-anki-ir-qa)
    (define-key map (kbd "C-c i h") #'emacs-anki-ir-highlight)
    (define-key map (kbd "C-c i x") #'emacs-anki-ir-ignore)
    ;; Grading -- frequent, use C-c + single key
    (define-key map (kbd "C-c g") #'emacs-anki-ir-good)
    (define-key map (kbd "C-c a") #'emacs-anki-ir-again)
    (define-key map (kbd "C-c l") #'emacs-anki-ir-later-today)
    ;; Lifecycle
    (define-key map (kbd "C-c i D") #'emacs-anki-ir-done)
    (define-key map (kbd "C-c i d") #'emacs-anki-ir-dismiss)
    (define-key map (kbd "C-c i p") #'emacs-anki-ir-postpone)
    (define-key map (kbd "C-c i s") #'emacs-anki-ir-split)
    ;; Priority
    (define-key map (kbd "C-c i +") #'emacs-anki-ir-priority-up)
    (define-key map (kbd "C-c i -") #'emacs-anki-ir-priority-down)
    ;; Navigation
    (define-key map (kbd "C-c i r") #'emacs-anki-ir-read-point)
    (define-key map (kbd "C-c i R") #'emacs-anki-ir-read-point-clear)
    (define-key map (kbd "C-c i o") #'emacs-anki-ir-open-source)
    (define-key map (kbd "C-c i P") #'emacs-anki-ir-goto-parent)
    (define-key map (kbd "C-c i t") #'emacs-anki-ir-locate-children)
    (define-key map (kbd "C-c i i") #'emacs-anki-ir-info)
    (define-key map (kbd "C-c i l") #'emacs-anki-ir-lookup)
    (define-key map (kbd "C-c n") #'emacs-anki-ir-next)
    (define-key map (kbd "C-c N") #'emacs-anki-ir-previous)
    ;; Quick access
    (define-key map (kbd "`") #'emacs-anki-ir-menu)
    (define-key map (kbd "C-c i ?") #'emacs-anki-ir-help)
    (define-key map (kbd "C-c Q") #'emacs-anki-ir-quit)
    map))

(define-minor-mode emacs-anki-ir-reading-mode
  "Minor mode for IR reading session."
  :lighter " IR"
  :keymap emacs-anki-ir-reading-mode-map
  (if emacs-anki-ir-reading-mode
      (setq header-line-format '(:eval (emacs-anki-ir--header-line)))
    (setq header-line-format nil)))

;;; Grading (Task 3: Anki RPC only, no org property writes)

(defun emacs-anki-ir--update-meta-card-fields (card fields-alist)
  "Update Anki IR Meta card for CARD with FIELDS-ALIST via RPC."
  (when-let* ((note-id (emacs-anki-ir--card-note-id card)))
    (emacs-anki-ir--rpc "note_update"
                     `((noteId . ,note-id)
                       (fields . ,fields-alist))
                     10)))

(defun emacs-anki-ir-good ()
  "Grade Good: grow interval, advance to next card.
Calculates new interval from card alist fields.  Updates Anki via RPC only."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    ;; Calculate new scheduling values from card fields
    (let* ((interval (emacs-anki-ir--card-interval card))
           ;; Derive the multiplier from the card's current priority so that
           ;; changing priority actually changes how often the item returns.
           ;; Storing it keeps the field meaningful for the dashboard and for
           ;; anything that reads scheduling state without recomputing it.
           (a-factor (emacs-anki-ir--priority-to-a-factor
                      (emacs-anki-ir--card-priority card)))
           (review-count (emacs-anki-ir--card-review-count card))
           (new-interval (* interval a-factor))
           (new-count (1+ review-count)))
      ;; Update IR Meta card fields in Anki
      (emacs-anki-ir--update-meta-card-fields
       card
       `((IRInterval . ,(number-to-string new-interval))
         (IRAFactor . ,(number-to-string a-factor))
         (IRReviewCount . ,(number-to-string new-count))))
      ;; Set due date in Anki
      (emacs-anki-ir--rpc "cards_set_due_date"
                       `((cardIds . (,(alist-get 'cardId card)))
                         (days . ,(number-to-string (ceiling new-interval))))
                       10))
    ;; Increment session stats
    (let ((stats (emacs-anki-ir-session-stats session))
          (type (alist-get 'irType card)))
      (cond
       ((equal type "article")
        (plist-put stats :articles-read (1+ (or (plist-get stats :articles-read) 0))))
       ((equal type "extract")
        (plist-put stats :extracts-read (1+ (or (plist-get stats :extracts-read) 0))))))
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-again ()
  "Grade Again: short interval, advance.
Updates Anki via RPC only."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (let ((review-count (emacs-anki-ir--card-review-count card)))
      ;; Update IR Meta card fields in Anki
      (emacs-anki-ir--update-meta-card-fields
       card
       `((IRReviewCount . ,(number-to-string (1+ review-count)))))
      ;; Set due date to again-interval
      (emacs-anki-ir--rpc "cards_set_due_date"
                       `((cardIds . (,(alist-get 'cardId card)))
                         (days . ,(number-to-string emacs-anki-ir-again-interval)))
                       10))
    ;; Increment session stats
    (let ((stats (emacs-anki-ir-session-stats session))
          (type (alist-get 'irType card)))
      (cond
       ((equal type "article")
        (plist-put stats :articles-read (1+ (or (plist-get stats :articles-read) 0))))
       ((equal type "extract")
        (plist-put stats :extracts-read (1+ (or (plist-get stats :extracts-read) 0))))))
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-later-today ()
  "Defer card to end of current session."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (push card (emacs-anki-ir-session-later-queue session))
    (emacs-anki-ir--advance)))

;;; Lifecycle actions (Task 3: RPC only)

(defun emacs-anki-ir-done ()
  "Mark article Done: suspend meta card, preserve children.
Updates Anki via RPC only."
  (interactive)
  (when (y-or-n-p "Mark as Done (suspend card, keep children)? ")
    (when-let* ((session emacs-anki-ir--session)
                (card (emacs-anki-ir-session-current-card session)))
      (emacs-anki-ir--update-meta-card-fields card '((IRStatus . "done")))
      (emacs-anki-ir--rpc "cards_suspend" `((cardIds . (,(alist-get 'cardId card)))) 10)
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir-dismiss ()
  "Dismiss: suspend meta card, no further value.
Updates Anki via RPC only."
  (interactive)
  (when (y-or-n-p "Dismiss (suspend card, no further value)? ")
    (when-let* ((session emacs-anki-ir--session)
                (card (emacs-anki-ir-session-current-card session)))
      (emacs-anki-ir--update-meta-card-fields card '((IRStatus . "dismissed")))
      (emacs-anki-ir--rpc "cards_suspend" `((cardIds . (,(alist-get 'cardId card)))) 10)
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir-postpone ()
  "Postpone to future date.
Updates Anki via RPC only."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session))
              (days (read-number "Postpone days: " 30)))
    (emacs-anki-ir--rpc "cards_set_due_date"
                     `((cardIds . (,(alist-get 'cardId card)))
                       (days . ,(number-to-string days)))
                     10)
    (emacs-anki-ir--advance)))

;;;###autoload
(defun emacs-anki-ir-reactivate ()
  "Reactivate a done or dismissed IR article/extract.
Unsuspends the Anki meta card and sets status back to active.
Looks up the meta card by OrgID of the current heading.  A backend failure
signals instead of reading as a missing card."
  (interactive)
  (emacs-anki-ir--require-frontend
   '("browser_search" "notes_info" "cards_unsuspend" "cards_set_due_date"
     "note_update"))
  (let* ((org-id (org-entry-get nil "ID"))
         (card (car (when org-id (emacs-anki-ir--meta-cards-for-org-id org-id)))))
    (unless card
      (user-error "No IR Meta card found for this heading"))
    (let ((status (emacs-anki-ir--meta-status (alist-get 'noteId card))))
      (unless (member status '("done" "dismissed"))
        (user-error "Status is '%s', not done or dismissed" status))
      (let ((card-id (alist-get 'cardId card)))
        (emacs-anki-ir--rpc "cards_unsuspend" `((cardIds . (,card-id))) 10)
        (emacs-anki-ir--rpc "cards_set_due_date" `((cardIds . (,card-id)) (days . "0")) 10)
        (emacs-anki-ir--update-meta-card-fields card '((IRStatus . "active")))
        (message "Reactivated: %s" (org-get-heading t t t t))))))

;;; Extract recognition

(defconst emacs-anki-ir-extract-tag "ir-extract"
  "Note tag that marks a content heading as an IR extract.
QA headings are Basic notes tagged `ir', exactly as extracts used to be, so
the tag is what tells the two apart.")

(defconst emacs-anki-ir--extract-tags (concat "ir " emacs-anki-ir-extract-tag)
  "The ANKI_TAGS value written on a new extract heading.")

(defun emacs-anki-ir--extract-heading-p ()
  "Return non-nil when the org heading at point is an IR extract.
An extract is a Basic note tagged `emacs-anki-ir-extract-tag'.  Extracts made
before that tag existed carry only `ir', which a QA heading carries too; they
are recognised by shape instead, as a Basic note tagged only `ir' whose body
opens with the quote block `emacs-anki-ir-extract' writes.  A QA heading has
no body of its own, only Front and Back headings."
  (and (equal (org-entry-get nil "ANKI_NOTE_TYPE") "Basic")
       (let ((tags (split-string (or (org-entry-get nil "ANKI_TAGS") "")
                                 "[, \t\n]+" t)))
         (or (member emacs-anki-ir-extract-tag tags)
             (and (equal tags '("ir"))
                  (save-excursion
                    (org-end-of-meta-data t)
                    (looking-at-p "[ \t]*#\\+BEGIN_QUOTE")))))))

;;; Actions -- extract, cloze, QA (Task 2: standard emacs-anki notes)

(defun emacs-anki-ir--session-backend ()
  "Return the backend serving the current buffer during a session, or nil.
The session records the backend of the org buffer it presented.  The PDF or
EPUB it then opens beside it is served by another, so the current buffer's
backend comes first and the session's is the fallback for buffers with none."
  (when emacs-anki-ir--session
    (or (emacs-anki-ir-backend--current)
        (emacs-anki-ir-session-current-backend emacs-anki-ir--session))))

(defun emacs-anki-ir--notes-target ()
  "Return the org buffer a new child heading is written to, or nil.
That is the current buffer when it is an org buffer, and otherwise (a PDF
during a session) the notes buffer of the session's current card."
  (if (derived-mode-p 'org-mode)
      (current-buffer)
    (when emacs-anki-ir--session (emacs-anki-ir--notes-buffer))))

(defun emacs-anki-ir--region-bounds (backend)
  "Return the active region as (BEG . END), or nil when BACKEND reads it.
Only the PDF backend has a selection that is not an Emacs region -- pdf-tools
keeps its own -- so only there is the lack of a region left to the backend.
Everywhere else an active region is required."
  (cond ((use-region-p) (cons (region-beginning) (region-end)))
        ((and (eq backend 'emacs-anki-ir-backend-pdf)
              (not (derived-mode-p 'org-mode)))
         nil)
        (t (user-error "No region selected"))))

(defun emacs-anki-ir--selected-text (backend bounds)
  "Return the selected text, as BACKEND reads it or else from BOUNDS."
  (or (if backend
          (emacs-anki-ir-backend-get-region-text backend)
        (buffer-substring-no-properties (car bounds) (cdr bounds)))
      (user-error "No text in selection")))

(defun emacs-anki-ir--create-extract (&optional priority interval)
  "Create a child extract of the selection and return its text.
The child heading carries the standard emacs-anki properties \(ID, ANKI_DECK,
ANKI_NOTE_TYPE, ANKI_TAGS) and has an IR Meta card.  PRIORITY and INTERVAL,
when given, are that card's; otherwise its priority is the parent's less
`emacs-anki-ir-extract-priority-boost' and its interval is
`emacs-anki-ir-extract-initial-interval'.
Return nil when there was no org notes buffer to write the extract to."
  (let* ((session emacs-anki-ir--session)
         (backend (emacs-anki-ir--session-backend))
         (bounds (emacs-anki-ir--region-bounds backend))
         (card (when session (emacs-anki-ir-session-current-card session)))
         (text (emacs-anki-ir--selected-text backend bounds)))
    ;; Use notes buffer when current buffer is not org (e.g. PDF)
    (let* ((notes-buf (emacs-anki-ir--notes-target))
           (parent-org-id (when notes-buf
                            (with-current-buffer notes-buf
                              (org-entry-get nil "ID"))))
           (parent-priority (or (and card (alist-get 'irPriority card))
                                emacs-anki-ir-default-priority))
           (child-priority (or priority
                               (max 0 (- parent-priority emacs-anki-ir-extract-priority-boost))))
           (child-interval (or interval emacs-anki-ir-extract-initial-interval))
           (title (truncate-string-to-width
                   (replace-regexp-in-string "\n" " " text) 60 nil nil "..."))
           child-id)
      ;; Create child heading with standard emacs-anki properties
      (when notes-buf
        (with-current-buffer notes-buf
          (save-excursion
            (let ((level (1+ (org-outline-level))))
              (org-end-of-subtree t t)
              (unless (bolp) (insert "\n"))
              (insert (make-string level ?*) " " title "\n")
              (forward-line -1)
              (setq child-id (emacs-anki-ir-state--ensure-id))
              (org-entry-put nil "ANKI_DECK" emacs-anki-ir-deck)
              (org-entry-put nil "ANKI_NOTE_TYPE" "Basic")
              (org-entry-put nil "ANKI_TAGS" emacs-anki-ir--extract-tags)
              ;; Insert body
              (org-end-of-meta-data t)
              (insert "#+BEGIN_QUOTE\n" text "\n#+END_QUOTE\n")))))
      (when child-id
        ;; Create IR Meta card with scheduling state
        (let* ((ref-title (or (emacs-anki-ir--card-field card "RefTitle") ""))
               (ref-author (or (emacs-anki-ir--card-field card "RefAuthor") ""))
               (ref-source (or (emacs-anki-ir--card-field card "RefSource") ""))
               (meta-card-id (emacs-anki-ir--create-meta-card
                              child-id "extract" title
                              `((ParentOrgID . ,(or parent-org-id ""))
                                (Content . ,text)
                                (IRPriority . ,(number-to-string child-priority))
                                (IRInterval . ,(number-to-string child-interval))
                                (RefTitle . ,ref-title)
                                (RefAuthor . ,ref-author)
                                (RefSource . ,ref-source)))))
          (when meta-card-id
            ;; Set initial due date for the meta card
            (emacs-anki-ir--rpc "cards_set_due_date"
                             `((cardIds . (,meta-card-id))
                               (days . ,(number-to-string (ceiling child-interval))))
                             10)))
        ;; Highlight extracted region in source (session only)
        (when backend
          (emacs-anki-ir-backend-highlight-region backend (car bounds) (cdr bounds))
          (emacs-anki-ir-backend-set-read-point backend nil))
        ;; Save the notes buffer (may differ from current buffer when reading a PDF)
        (when notes-buf
          (with-current-buffer notes-buf
            (when (buffer-file-name) (save-buffer))))
        ;; Increment session stats
        (when-let* ((stats (and emacs-anki-ir--session (emacs-anki-ir-session-stats emacs-anki-ir--session))))
          (plist-put stats :extracts-made (1+ (or (plist-get stats :extracts-made) 0))))
        (deactivate-mark)
        (when (require 'emacs-anki-ir-dashboard nil t)
          (emacs-anki-ir-dashboard-sidebar-refresh))
        text))))

(defun emacs-anki-ir-extract ()
  "Extract selected region as child extract.
Creates a child org heading with standard emacs-anki properties
\(ID, ANKI_DECK, ANKI_NOTE_TYPE, ANKI_TAGS\) and an IR Meta card.
No ANKI_IR_* properties are written.
Works both during IR sessions and standalone in org buffers.
In a session the selection is the backend's to read: pdf-tools keeps its
own, which is not an Emacs region.
Return non-nil when an extract was created, nil when there was no org notes
buffer to write it to."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (when-let* ((text (emacs-anki-ir--create-extract)))
    (message "Extract created: %s" (truncate-string-to-width text 40 nil nil "..."))
    t))

(defun emacs-anki-ir-extract-scheduled ()
  "Extract with explicit priority and interval.
Works both during IR sessions and standalone in org buffers, and from the
PDF a session opened beside its notes."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (emacs-anki-ir--region-bounds (emacs-anki-ir--session-backend))
  (let* ((priority (emacs-anki-ir--read-priority))
         (interval (read-number "Interval (days): " emacs-anki-ir-extract-initial-interval)))
    (when-let* ((text (emacs-anki-ir--create-extract priority interval)))
      (message "Scheduled extract created (P:%d I:%.1f): %s"
               priority interval
               (truncate-string-to-width text 40 nil nil "...")))))

(defun emacs-anki-ir--require-notes-target ()
  "Return the org buffer a new child heading is written to, or refuse."
  (or (emacs-anki-ir--notes-target)
      (user-error "No org notes buffer to write to for this source")))

(defun emacs-anki-ir-cloze ()
  "Create cloze card from selected region.
Creates child heading with ANKI_NOTE_TYPE=Cloze.  NO IR Meta card.
Works both during IR sessions and standalone in org buffers, and from the
PDF a session opened beside its notes."
  (interactive)
  (let* ((backend (emacs-anki-ir--session-backend))
         (bounds (emacs-anki-ir--region-bounds backend))
         (text (emacs-anki-ir--selected-text backend bounds))
         (notes-buf (emacs-anki-ir--require-notes-target)))
    ;; Prompt for cloze keyword(s) within the text
    (let* ((keyword (read-string "Cloze keyword (within text): "))
           (cloze-text (replace-regexp-in-string
                        (regexp-quote keyword)
                        (format "{{c1::%s}}" keyword)
                        text t t)))
      ;; Create cloze subtree under current heading
      (with-current-buffer notes-buf
        (save-excursion
          (let ((level (1+ (org-outline-level))))
            (org-end-of-subtree t t)
            (unless (bolp) (insert "\n"))
            (insert (make-string level ?*) " Cloze: "
                    (truncate-string-to-width keyword 50 nil nil "...") "\n")
            (forward-line -1)
            (emacs-anki-ir-state--ensure-id)
            (org-entry-put nil "ANKI_DECK" emacs-anki-ir-deck)
            (org-entry-put nil "ANKI_NOTE_TYPE" "Cloze")
            (org-entry-put nil "ANKI_TAGS" "ir")
            (org-end-of-meta-data t)
            (insert cloze-text "\n")))
        (when (buffer-file-name) (save-buffer)))
      (when backend (emacs-anki-ir-backend-set-read-point backend nil))
      ;; Increment session stats
      (when-let* ((stats (and emacs-anki-ir--session (emacs-anki-ir-session-stats emacs-anki-ir--session))))
        (plist-put stats :clozes-made (1+ (or (plist-get stats :clozes-made) 0))))
      (deactivate-mark)
      (when (require 'emacs-anki-ir-dashboard nil t)
        (emacs-anki-ir-dashboard-sidebar-refresh))
      (message "Cloze created for: %s" keyword))))

(defun emacs-anki-ir-qa ()
  "Create Q/A card from selected region.
Creates child heading with ANKI_NOTE_TYPE=Basic, Front/Back subheadings.
NO IR Meta card.  Works both during IR sessions and standalone in org
buffers, and from the PDF a session opened beside its notes."
  (interactive)
  (let* ((backend (emacs-anki-ir--session-backend))
         (bounds (emacs-anki-ir--region-bounds backend))
         (answer-text (emacs-anki-ir--selected-text backend bounds))
         (notes-buf (emacs-anki-ir--require-notes-target)))
    (let* ((question (read-string "Question: ")))
      (with-current-buffer notes-buf
        (save-excursion
          (let ((level (1+ (org-outline-level))))
            (org-end-of-subtree t t)
            (unless (bolp) (insert "\n"))
            (insert (make-string level ?*) " QA: "
                    (truncate-string-to-width question 50 nil nil "...") "\n")
            (forward-line -1)
            (emacs-anki-ir-state--ensure-id)
            (org-entry-put nil "ANKI_DECK" emacs-anki-ir-deck)
            (org-entry-put nil "ANKI_NOTE_TYPE" "Basic")
            (org-entry-put nil "ANKI_TAGS" "ir")
            (org-end-of-meta-data t)
            (insert "** Front\n" question "\n** Back\n" answer-text "\n")))
        (when (buffer-file-name) (save-buffer)))
      ;; Increment session stats
      (when-let* ((stats (and emacs-anki-ir--session (emacs-anki-ir-session-stats emacs-anki-ir--session))))
        (plist-put stats :qas-made (1+ (or (plist-get stats :qas-made) 0))))
      (deactivate-mark)
      (when (require 'emacs-anki-ir-dashboard nil t)
        (emacs-anki-ir-dashboard-sidebar-refresh))
      (message "QA created: %s" (truncate-string-to-width question 40 nil nil "...")))))

(defun emacs-anki-ir--save-org-overlays ()
  "Save the overlays of the org buffer at point, and the buffer itself.
A PDF's highlights are annotations pdf-tools keeps, and saving the PDF
buffer would rewrite the user's file, so nothing is saved there."
  (when (derived-mode-p 'org-mode)
    (emacs-anki-ir-backend-org-save-overlays)
    (when (buffer-file-name) (save-buffer))))

(defun emacs-anki-ir-highlight ()
  "Highlight selected region, in the PDF too when a session opened one."
  (interactive)
  (let* ((backend (emacs-anki-ir--session-backend))
         (bounds (emacs-anki-ir--region-bounds backend)))
    (when backend
      (emacs-anki-ir-backend-highlight-region backend (car bounds) (cdr bounds))
      (emacs-anki-ir-backend-set-read-point backend nil)
      (emacs-anki-ir--save-org-overlays)
      (deactivate-mark)
      (message "Highlighted"))))

(defun emacs-anki-ir-ignore ()
  "Mark selected region as ignored, in the PDF too when a session opened one."
  (interactive)
  (let* ((backend (emacs-anki-ir--session-backend))
         (bounds (emacs-anki-ir--region-bounds backend)))
    (when backend
      (emacs-anki-ir-backend-ignore-region backend (car bounds) (cdr bounds))
      (emacs-anki-ir--save-org-overlays)
      (deactivate-mark)
      (message "Ignored"))))

(defun emacs-anki-ir--split-regions (points limit)
  "Turn split POINTS into consecutive regions ending at LIMIT.
Each region runs from one point to the next, and the last runs to LIMIT.
Regions that would be empty are dropped, so coincident points and a point
sitting on LIMIT do not produce extracts with no text."
  (let (regions)
    (while points
      (let ((beg (car points))
            (end (or (cadr points) limit)))
        (when (< beg end)
          (push (cons beg end) regions)))
      (setq points (cdr points)))
    (nreverse regions)))

(defconst emacs-anki-ir--split-unsupported-backends
  '(emacs-anki-ir-backend-pdf emacs-anki-ir-backend-epub)
  "Backends whose split points are page numbers or chapter indices.
`emacs-anki-ir-split' treats split points as buffer positions, which these are
not, so it refuses them until extraction goes through the backend.")

(defun emacs-anki-ir-split ()
  "Split the current source into one extract per split point.
The active backend decides where the split points are; for an org buffer
they are the child headings, and for an EWW buffer the horizontal rules.
PDF and EPUB sources are refused: their split points are pages and chapters,
not buffer positions."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (let ((backend (emacs-anki-ir-backend--current)))
    (unless backend
      (user-error "No IR backend for this buffer; splitting needs a backend"))
    (when (memq backend emacs-anki-ir--split-unsupported-backends)
      (user-error "Splitting is not supported for page or chapter sources yet"))
    (let* ((points (condition-case nil
                       (emacs-anki-ir-backend-split-points backend)
                     (cl-no-applicable-method
                      (user-error "Backend %s does not support splitting" backend))))
           (regions (emacs-anki-ir--split-regions points (point-max))))
      (unless regions
        (user-error "No split point found in this source"))
      ;; Work back to front so that creating an extract cannot shift the
      ;; positions of the segments still to be processed.  `transient-mark-mode'
      ;; is bound because `emacs-anki-ir-extract' gates on `use-region-p': with
      ;; the mode off it would reject the region this command just set, and tell
      ;; the user they had selected nothing.
      (let ((transient-mark-mode t)
            (made 0))
        (dolist (region (reverse regions))
          (goto-char (car region))
          ;; The Org backend reports the start of each child heading, so the
          ;; segment begins on the heading line itself.  Extracting that line
          ;; too would put its stars and its title inside the extract, and the
          ;; extract already becomes a child of that heading.  Take the body.
          (when (and (derived-mode-p 'org-mode) (org-at-heading-p))
            (forward-line 1))
          ;; A heading with nothing under it leaves an empty segment.  Skip it,
          ;; and count only what `emacs-anki-ir-extract' says it made:
          ;; reporting the candidates would claim extracts that do not exist.
          (when (< (point) (cdr region))
            (push-mark (cdr region) t t)
            (when (emacs-anki-ir-extract)
              (cl-incf made))))
        (when (zerop made)
          (user-error "No extract was created from the split segments"))
        (message "Split created %d extract%s" made (if (= made 1) "" "s"))))))

(defun emacs-anki-ir-read-point (force)
  "Set read-point at cursor, or jump to existing read-point.
With prefix arg FORCE, always set (update) the read-point."
  (interactive "P")
  (when-let* ((backend (emacs-anki-ir--session-backend)))
    (if (and (not force)
             (emacs-anki-ir-backend-get-read-point backend))
        ;; Jump to existing read-point
        (emacs-anki-ir-backend-open backend (buffer-file-name)
                                    (emacs-anki-ir-backend-get-read-point backend))
      ;; Set new/update read-point
      (emacs-anki-ir-backend-set-read-point backend nil)
      (when (and (derived-mode-p 'org-mode) (buffer-file-name)) (save-buffer))
      (message "Read-point %s" (if force "updated" "set")))))

(defun emacs-anki-ir-read-point-clear ()
  "Clear read-point."
  (interactive)
  (org-entry-delete nil "ANKI_IR_READ_POINT")
  (when (buffer-file-name) (save-buffer))
  (message "Read-point cleared"))

(defun emacs-anki-ir-open-source ()
  "Open the original source file.
Looks for #+SOURCE: file keyword in the buffer."
  (interactive)
  (let ((source (save-excursion
                  (goto-char (point-min))
                  (when (re-search-forward "^#\\+SOURCE:[ \t]+\\(.+\\)" nil t)
                    (string-trim (match-string 1))))))
    (if source
        (find-file (expand-file-name source))
      (message "No source file linked"))))

(defun emacs-anki-ir-locate-children ()
  "Display tree of child extracts/clozes in a dedicated buffer.
Uses org heading hierarchy (children are subheadings)."
  (interactive)
  (let* ((title (org-get-heading t t t t))
         (children nil))
    ;; Collect direct child headings
    (save-excursion
      (let ((parent-level (org-outline-level)))
        (org-end-of-meta-data t)
        (while (and (outline-next-heading)
                    (> (org-outline-level) parent-level))
          (when (= (org-outline-level) (1+ parent-level))
            (push (list :id (org-entry-get nil "ID")
                        :title (org-get-heading t t t t)
                        :type (org-entry-get nil "ANKI_NOTE_TYPE")
                        :point (point))
                  children)))))
    (setq children (nreverse children))
    (if (not children)
        (message "No children found")
      (let ((buf (get-buffer-create "*IR Tree*")))
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (erase-buffer)
            (org-mode)
            (insert (format "* Children of: %s\n\n" title))
            (dolist (child children)
              (insert (format "** [%s] %s\n"
                              (or (plist-get child :type) "?")
                              (plist-get child :title)))
              (insert (format "   :PROPERTIES:\n   :ID: %s\n   :END:\n"
                              (or (plist-get child :id) ""))))
            (goto-char (point-min))
            (local-set-key (kbd "q") #'quit-window)))
        (pop-to-buffer buf)))))

(defun emacs-anki-ir-info ()
  "Display metadata for current article/extract.
Shows org heading properties and card fields from session."
  (interactive)
  (let* ((heading (org-get-heading t t t t))
         (card (when emacs-anki-ir--session
                 (emacs-anki-ir-session-current-card emacs-anki-ir--session)))
         (fields (when card (alist-get 'fields card)))
         (org-props '("ID" "ANKI_NOTE_ID" "ANKI_DECK" "ANKI_NOTE_TYPE" "ANKI_TAGS"))
         (meta-fields '("IRType" "Title" "OrgID" "ParentOrgID"
                        "IRPriority" "IRInterval" "IRAFactor"
                        "IRReviewCount" "IRStatus" "IRReadPoint" "IRCreated"
                        "RefTitle" "RefAuthor" "RefSource" "SourcePath"))
         (buf (get-buffer-create "*IR Info*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "IR Metadata: %s\n%s\n\n" heading (make-string 40 ?─)))
        ;; Org properties
        (insert "Org Properties:\n")
        (dolist (p org-props)
          (let ((v (org-entry-get nil p)))
            (when v
              (insert (format "  %-20s %s\n" (concat p ":") v)))))
        ;; Anki IR Meta card fields
        (when fields
          (insert (format "\nAnki IR Meta Card (noteId: %s):\n"
                          (or (alist-get 'noteId card) "?")))
          (dolist (f meta-fields)
            (let ((v (alist-get (intern f) fields)))
              (when (and v (not (string-empty-p v)))
                (insert (format "  %-20s %s\n" (concat f ":") v))))))
        (insert (format "\n%s\n" (make-string 40 ?─)))
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buf)))

;;; Lookup -- what the collection already holds about a term

(defcustom emacs-anki-ir-lookup-limit 20
  "How many notes a single lookup reports.
A reader glancing aside from a page wants to know whether the term is
already theirs, not to page through every card that mentions it."
  :type 'integer :group 'emacs-anki-ir)

(defconst emacs-anki-ir--lookup-buffer "*IR Lookup*"
  "Buffer the answer to a lookup is shown in.")

(defun emacs-anki-ir--lookup-query (term)
  "Return the collection search query that finds notes holding TERM.

TERM is quoted so its spaces stay inside one term: unquoted, a selected
phrase becomes several independent terms joined with AND, which matches
notes holding those words anywhere rather than the phrase.  A quote or
backslash inside TERM is dropped, because either would close the quoting
early and leave the query asking a question nobody typed."
  (format "\"%s\"" (replace-regexp-in-string "[\"\\]" "" term)))

(defun emacs-anki-ir--lookup-rows (term)
  "Return the collection rows whose note text holds TERM.

Goes to `emacs-anki--rpc' rather than `emacs-anki-ir--rpc': that wrapper
turns a refused call into nil, and nil here already means the collection
holds no such note.  Those are opposite answers, so a refusal is left to
signal and reach the reader."
  (let ((response (emacs-anki--rpc
                   "browser_search"
                   `((query . ,(emacs-anki-ir--lookup-query term))
                     (offset . 0)
                     (limit . ,emacs-anki-ir-lookup-limit))
                   20)))
    (alist-get 'rows response)))

(defun emacs-anki-ir--lookup-report (term rows)
  "Return the sentence the collection has to say about TERM given ROWS.
An empty ROWS is an answer rather than a failure: learning that a term is
new is what tells a reader to make a note of it."
  (if (null rows)
      (format "[IR] Not in the collection: \"%s\"" term)
    ;; ROWS are cards, and a note with two cards is still one note holding
    ;; the term.  A page as long as the limit may not be the whole answer.
    (let ((notes (length (delete-dups (mapcar (lambda (row) (alist-get 'noteId row))
                                              rows)))))
      (format "[IR] %s%d %s \"%s\""
              (if (>= (length rows) emacs-anki-ir-lookup-limit) "at least " "")
              notes
              (if (= notes 1) "note holds" "notes hold")
              term))))

(defun emacs-anki-ir--lookup-render (term rows)
  "Show ROWS as the collection's answer about TERM, and return the buffer.

Displayed rather than popped to: a lookup that took the window would cost
the reader the place they looked up from, which is the whole point of
asking from inside the page."
  (let ((buffer (get-buffer-create emacs-anki-ir--lookup-buffer)))
    (with-current-buffer buffer
      (special-mode)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (emacs-anki-ir--lookup-report term rows) "\n")
        (insert (make-string 40 ?─) "\n\n")
        (dolist (row rows)
          (let ((front (format "%s" (or (alist-get 'front row) ""))))
            (insert (format "  %s\n      %s\n"
                            (replace-regexp-in-string "[ \t\n]+" " " front)
                            (or (alist-get 'deck row) "")))))
        (goto-char (point-min))))
    (display-buffer buffer '(nil (inhibit-same-window . t)))
    buffer))

;;;###autoload
(defun emacs-anki-ir-lookup (&optional term)
  "Look up TERM in the collection without leaving the reading buffer.

TERM defaults to the active region, or to the word at point, read through
whichever IR backend serves this buffer.  Notes holding it are listed in
another window; a term no note holds is reported outright, because that
absence is the answer a reader came for.

Returns the matching rows, or nil when the collection holds none."
  (interactive)
  (emacs-anki-ir--require-frontend '("browser_search"))
  (let* ((backend (or (emacs-anki-ir-backend--current)
                      (user-error "No IR backend for %s" major-mode)))
         (term (or term (emacs-anki-ir-backend-term-at-point backend))))
    (unless term
      (user-error "Nothing at point to look up"))
    (let ((rows (emacs-anki-ir--lookup-rows term)))
      (when rows
        (emacs-anki-ir--lookup-render term rows))
      (message "%s" (emacs-anki-ir--lookup-report term rows))
      rows)))

(defun emacs-anki-ir-next ()
  "Skip to next card without grading.
The current card remains at its Anki due date (will reappear tomorrow)."
  (interactive)
  (message "[IR] Skipped -- card stays due, will reappear next session")
  (emacs-anki-ir--advance))

(defun emacs-anki-ir-previous ()
  "Go back to previous card."
  (interactive)
  (when-let* ((session emacs-anki-ir--session))
    (when (> (emacs-anki-ir-session-current-index session) 0)
      (setf (emacs-anki-ir-session-current-index session)
            (max -1 (- (emacs-anki-ir-session-current-index session) 2)))  ;; -2 because advance will +1, clamped
      (message "[IR] Going back -- note: previous cards may already be graded")
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir-goto-parent ()
  "Navigate to parent article/extract.
Uses org heading hierarchy (parent = enclosing heading)."
  (interactive)
  (condition-case nil
      (progn
        (org-up-heading-safe)
        (if (fboundp 'org-fold-show-subtree)
            (org-fold-show-subtree)
          (with-no-warnings (org-show-subtree)))
        (recenter))
    (error (user-error "No parent -- this is a top-level heading"))))

(defun emacs-anki-ir-menu ()
  "Show IR action menu with all available commands."
  (interactive)
  (let ((key (read-char-choice
              (concat
               "[IR] e:Extract c:Cloze q:QA h:Highlight x:Ignore\n"
               "     g:Good a:Again l:Later n:Next N:Prev\n"
               "     D:Done d:Dismiss p:Postpone +/-:Pri\n"
               "     r:ReadPt R:ClearPt o:Source P:Parent t:Tree i:Info\n"
               "     L:Lookup Q:Quit\n"
               ">> ")
              '(?e ?E ?c ?q ?h ?x ?g ?a ?l ?L ?D ?d ?p ?+ ?- ?r ?R ?o ?P ?t ?i
                ?n ?N ?Q))))
    (pcase key
      (?e (call-interactively #'emacs-anki-ir-extract))
      (?E (call-interactively #'emacs-anki-ir-extract-scheduled))
      (?c (call-interactively #'emacs-anki-ir-cloze))
      (?q (call-interactively #'emacs-anki-ir-qa))
      (?h (call-interactively #'emacs-anki-ir-highlight))
      (?x (call-interactively #'emacs-anki-ir-ignore))
      (?g (call-interactively #'emacs-anki-ir-good))
      (?a (call-interactively #'emacs-anki-ir-again))
      (?l (call-interactively #'emacs-anki-ir-later-today))
      ;; `l' is already Later, so the menu spells lookup with a capital.
      (?L (call-interactively #'emacs-anki-ir-lookup))
      (?D (call-interactively #'emacs-anki-ir-done))
      (?d (call-interactively #'emacs-anki-ir-dismiss))
      (?p (call-interactively #'emacs-anki-ir-postpone))
      (?+ (call-interactively #'emacs-anki-ir-priority-up))
      (?- (call-interactively #'emacs-anki-ir-priority-down))
      (?r (call-interactively #'emacs-anki-ir-read-point))
      (?R (call-interactively #'emacs-anki-ir-read-point-clear))
      (?o (call-interactively #'emacs-anki-ir-open-source))
      (?P (call-interactively #'emacs-anki-ir-goto-parent))
      (?t (call-interactively #'emacs-anki-ir-locate-children))
      (?i (call-interactively #'emacs-anki-ir-info))
      (?n (call-interactively #'emacs-anki-ir-next))
      (?N (call-interactively #'emacs-anki-ir-previous))
      (?Q (call-interactively #'emacs-anki-ir-quit)))))

(defun emacs-anki-ir-help ()
  "Show IR keybinding help in a buffer."
  (interactive)
  (let ((buf (get-buffer-create "*IR Help*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Incremental Reading -- Key Bindings\n")
        (insert (make-string 40 ?─) "\n\n")
        (insert "Quick menu:    `         (shows all actions)\n\n")
        (insert "READING:\n")
        (insert "  C-c i e    Extract region\n")
        (insert "  C-c i E    Extract (with priority/interval)\n")
        (insert "  C-c i c    Cloze from region\n")
        (insert "  C-c i q    Q/A from region\n")
        (insert "  C-c i h    Highlight region\n")
        (insert "  C-c i x    Ignore region\n\n")
        (insert "GRADING:\n")
        (insert "  C-c g      Good (next card)\n")
        (insert "  C-c a      Again (soon)\n")
        (insert "  C-c l      Later today\n\n")
        (insert "LIFECYCLE:\n")
        (insert "  C-c i D    Done (keep children)\n")
        (insert "  C-c i d    Dismiss\n")
        (insert "  C-c i p    Postpone\n")
        (insert "  C-c i +/-  Priority up/down\n\n")
        (insert "NAVIGATION:\n")
        (insert "  C-c i r    Set/jump read-point\n")
        (insert "  C-c i R    Clear read-point\n")
        (insert "  C-c i P    Go to parent\n")
        (insert "  C-c i t    Show children tree\n")
        (insert "  C-c i o    Open source file\n")
        (insert "  C-c i i    Show metadata\n")
        (insert "  C-c i l    Look up term at point in the collection\n")
        (insert "  C-c n/N    Next/Previous card\n")
        (insert "  C-c Q      Quit session\n")
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buf)))

(defun emacs-anki-ir-quit ()
  "Quit IR session."
  (interactive)
  (when (y-or-n-p "Quit IR session? ")
    (emacs-anki-ir--end-session)))

;;; Priority (Task 3: RPC only)

(defun emacs-anki-ir--set-card-priority (card priority)
  "Record PRIORITY on the in-memory CARD, in `irPriority' and in its fields.
`emacs-anki-ir--card-priority' reads the fields first, so leaving the
`IRPriority' entry at its old value would make the next grade ignore the
change.  The fields alist is replaced rather than edited, because it may be
shared with the card the queue was built from."
  (setf (alist-get 'irPriority card) priority)
  (when-let* ((fields (alist-get 'fields card)))
    (setf (alist-get 'fields card)
          (cons (cons 'IRPriority (number-to-string priority))
                (assq-delete-all 'IRPriority (copy-sequence fields))))))

(defun emacs-anki-ir-priority-up ()
  "Increase priority (lower number).
Updates Anki IR Meta card via RPC only."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (let* ((current (or (alist-get 'irPriority card) 50))
           (new-val (max 0 (- current emacs-anki-ir-priority-step))))
      ;; Update Anki
      (emacs-anki-ir--update-meta-card-fields
       card `((IRPriority . ,(number-to-string new-val))))
      ;; Update in-memory card alist
      (emacs-anki-ir--set-card-priority card new-val)
      (force-mode-line-update)
      (message "Priority: %d -> %d" current new-val))))

(defun emacs-anki-ir-priority-down ()
  "Decrease priority (higher number).
Updates Anki IR Meta card via RPC only."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (let* ((current (or (alist-get 'irPriority card) 50))
           (new-val (min 100 (+ current emacs-anki-ir-priority-step))))
      ;; Update Anki
      (emacs-anki-ir--update-meta-card-fields
       card `((IRPriority . ,(number-to-string new-val))))
      ;; Update in-memory card alist
      (emacs-anki-ir--set-card-priority card new-val)
      (force-mode-line-update)
      (message "Priority: %d -> %d" current new-val))))

;;; Priority helper

(defun emacs-anki-ir--read-priority ()
  "Read priority from user with scale explanation."
  (read-number "Priority (0=highest, 50=medium, 100=lowest): "
               emacs-anki-ir-default-priority))

;;; Source integrity

(defun emacs-anki-ir--file-hash (file)
  "Compute SHA-256 hash of FILE for content verification."
  (when (and file (file-exists-p file))
    (with-temp-buffer
      (insert-file-contents-literally file)
      (secure-hash 'sha256 (current-buffer)))))

;;; Import pipeline (Task 1: per-article file, no inbox.org append)

(defun emacs-anki-ir--create-article-file (title &optional source-path)
  "Create a per-article org file in `emacs-anki-ir-directory'.
TITLE is used for the slug and #+TITLE keyword.
SOURCE-PATH is an optional path to the source document.
Returns the new file path."
  (let* ((slug (emacs-anki-ir--title-to-slug title))
         (dir (file-name-as-directory (expand-file-name emacs-anki-ir-directory)))
         (file-path (expand-file-name (concat slug ".org") dir)))
    ;; Ensure directory exists
    (unless (file-directory-p dir)
      (make-directory dir t))
    ;; Handle filename collision
    (let ((counter 1))
      (while (file-exists-p file-path)
        (setq file-path (expand-file-name
                         (format "%s-%d.org" slug counter) dir))
        (cl-incf counter)))
    ;; Create the file with keywords
    (with-current-buffer (find-file-noselect file-path)
      (insert "#+TITLE: " title "\n")
      (when source-path
        (insert "#+SOURCE: " source-path "\n"))
      (insert "\n")
      (save-buffer))
    file-path))

(defun emacs-anki-ir--import-create-article (title priority text
                                             &optional source-path refs)
  "Common import helper: create article file, IR Meta card, return file path.
TITLE is the article title.  PRIORITY is 0-100.
TEXT is the content body (may be nil for PDF/EPUB).
SOURCE-PATH is optional path to source document.
REFS is optional plist (:ref-title :ref-author :ref-source)."
  (let* ((file-path (emacs-anki-ir--create-article-file title source-path))
         (buf (find-file-noselect file-path))
         org-id)
    (with-current-buffer buf
      (goto-char (point-max))
      ;; Create article heading
      (insert "* " title "\n")
      (forward-line -1)
      ;; Set standard org-id
      (setq org-id (emacs-anki-ir-state--ensure-id))
      ;; Insert body if present
      (when text
        (org-end-of-meta-data t)
        (insert text "\n"))
      (save-buffer))
    ;; Create IR Meta card in Anki
    (let* ((extra-fields
            `((IRPriority . ,(number-to-string (or priority emacs-anki-ir-default-priority)))
              (IRInterval . ,(number-to-string emacs-anki-ir-initial-interval))
              ,@(when source-path `((SourcePath . ,source-path)))
              ,@(when text `((Content . ,(truncate-string-to-width text 5000 nil nil "..."))))
              ,@(when (plist-get refs :ref-title) `((RefTitle . ,(plist-get refs :ref-title))))
              ,@(when (plist-get refs :ref-author) `((RefAuthor . ,(plist-get refs :ref-author))))
              ,@(when (plist-get refs :ref-source) `((RefSource . ,(plist-get refs :ref-source))))))
           (card-id (emacs-anki-ir--create-meta-card org-id "article" title extra-fields)))
      (when card-id
        (emacs-anki-ir--rpc "cards_set_due_date"
                         `((cardIds . (,card-id))
                           (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                         10)))
    file-path))

;;;###autoload
(defun emacs-anki-ir-import-region ()
  "Import selected region as a new IR article.
Creates a per-article file in `emacs-anki-ir-directory'."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (unless (use-region-p) (user-error "No region selected"))
  (let* ((text (buffer-substring-no-properties (region-beginning) (region-end)))
         (source-file (buffer-file-name))
         (title (read-string "Article title: "
                             (truncate-string-to-width
                              (replace-regexp-in-string "\n" " " text) 60 nil nil "...")))
         (priority (emacs-anki-ir--read-priority))
         (rel-source (when source-file
                       (file-relative-name source-file emacs-anki-ir-directory)))
         (file-path (emacs-anki-ir--import-create-article
                     title priority text rel-source nil)))
    (find-file file-path)
    (message "Imported article: %s -> %s" title (file-name-nondirectory file-path))))

;;;###autoload
(defun emacs-anki-ir-import-buffer ()
  "Import current buffer as an IR article.
For org files: adds #+IR_ARTICLE_ID in-place, creates IR Meta card.
For other files: creates per-article org file."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (let* ((source-file (buffer-file-name))
         (ext (when source-file (file-name-extension source-file)))
         (title (read-string "Article title: " (buffer-name)))
         (priority (emacs-anki-ir--read-priority)))
    (if (equal ext "org")
        ;; In-place import: add IR_ARTICLE_ID keyword, create IR Meta card
        (let ((org-id (save-excursion
                        (goto-char (point-min))
                        (unless (org-at-heading-p) (outline-next-heading))
                        (emacs-anki-ir-state--ensure-id))))
          ;; Add #+IR_ARTICLE_ID keyword at top
          (save-excursion
            (goto-char (point-min))
            (unless (re-search-forward "^#\\+IR_ARTICLE_ID:" nil t)
              (goto-char (point-min))
              ;; Insert after any existing keywords
              (while (looking-at "^#\\+")
                (forward-line 1))
              (insert "#+IR_ARTICLE_ID: " org-id "\n")))
          ;; Create IR Meta card
          (let* ((extra-fields
                  `((IRPriority . ,(number-to-string (or priority emacs-anki-ir-default-priority)))
                    (IRInterval . ,(number-to-string emacs-anki-ir-initial-interval))
                    (SourcePath . ,(or source-file ""))))
                 (card-id (emacs-anki-ir--create-meta-card org-id "article" title extra-fields)))
            (when card-id
              (emacs-anki-ir--rpc "cards_set_due_date"
                               `((cardIds . (,card-id))
                                 (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                               10)))
          (save-buffer)
          (message "Imported org article in-place: %s" title))
      ;; Non-org buffer: create per-article file
      (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
             (rel-source (when source-file
                           (file-relative-name source-file emacs-anki-ir-directory)))
             (file-path (emacs-anki-ir--import-create-article
                         title priority text rel-source nil)))
        (find-file file-path)
        (message "Imported buffer: %s -> %s" title (file-name-nondirectory file-path))))))

;;;###autoload
(defun emacs-anki-ir-import-file (file)
  "Import FILE as an IR article.
Creates a per-article org file in `emacs-anki-ir-directory'."
  (interactive "fImport file: ")
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (let* ((ext (file-name-extension file))
         (title (read-string "Article title: "
                             (file-name-sans-extension (file-name-nondirectory file))))
         (priority (emacs-anki-ir--read-priority)))
    (cond
     ;; Org file: in-place import
     ((equal ext "org")
      (with-current-buffer (find-file-noselect file)
        (let ((org-id (save-excursion
                        (goto-char (point-min))
                        (unless (org-at-heading-p) (outline-next-heading))
                        (emacs-anki-ir-state--ensure-id))))
          ;; Add #+IR_ARTICLE_ID keyword
          (save-excursion
            (goto-char (point-min))
            (unless (re-search-forward "^#\\+IR_ARTICLE_ID:" nil t)
              (goto-char (point-min))
              (while (looking-at "^#\\+")
                (forward-line 1))
              (insert "#+IR_ARTICLE_ID: " org-id "\n")))
          (let* ((extra-fields
                  `((IRPriority . ,(number-to-string (or priority emacs-anki-ir-default-priority)))
                    (IRInterval . ,(number-to-string emacs-anki-ir-initial-interval))
                    (SourcePath . ,file)))
                 (card-id (emacs-anki-ir--create-meta-card org-id "article" title extra-fields)))
            (when card-id
              (emacs-anki-ir--rpc "cards_set_due_date"
                               `((cardIds . (,card-id))
                                 (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                               10)))
          (save-buffer)
          (message "Imported org article: %s" title))))
     ;; PDF/EPUB: create per-article org file with #+SOURCE
     ((member ext '("pdf" "epub"))
      (let* ((expanded-file (expand-file-name file))
             (hash (emacs-anki-ir--file-hash expanded-file))
             (file-path (emacs-anki-ir--create-article-file title expanded-file))
             org-id)
        ;; The article file holds keywords only, so the heading that carries
        ;; the id and NOTER_DOCUMENT (for pdf-tools/nov.el) is written here.
        (with-current-buffer (find-file-noselect file-path)
          (goto-char (point-max))
          (insert "* " title "\n")
          (forward-line -1)
          (setq org-id (emacs-anki-ir-state--ensure-id))
          (org-entry-put nil "NOTER_DOCUMENT" expanded-file)
          (save-buffer))
        ;; Create IR Meta card
        (let* ((extra-fields
                `((IRPriority . ,(number-to-string (or priority emacs-anki-ir-default-priority)))
                  (IRInterval . ,(number-to-string emacs-anki-ir-initial-interval))
                  (SourcePath . ,expanded-file)
                  (SourceHash . ,(or hash ""))))
               (card-id (emacs-anki-ir--create-meta-card org-id "article" title extra-fields)))
          (when card-id
            (emacs-anki-ir--rpc "cards_set_due_date"
                             `((cardIds . (,card-id))
                               (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                             10)))
        (find-file file-path)
        (message "Imported %s article: %s" ext title)))
     ;; Other: read as plain text, create per-article file
     (t
      (let* ((text (with-temp-buffer (insert-file-contents file) (buffer-string)))
             (file-path (emacs-anki-ir--import-create-article
                         title priority text
                         (expand-file-name file) nil)))
        (find-file file-path)
        (message "Imported file: %s" title))))))

;;;###autoload
(defun emacs-anki-ir-import-url (url)
  "Import URL as an IR article.
Creates a per-article org file with the fetched and rendered content."
  (interactive "sURL: ")
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (require 'url)
  (message "[IR] Fetching %s..." url)
  (let* ((response-buf (url-retrieve-synchronously url t))
         (html (prog1
                   (with-current-buffer response-buf
                     (goto-char (point-min))
                     (search-forward "\n\n" nil t)
                     (buffer-substring-no-properties (point) (point-max)))
                 (message "[IR] Fetching %s...done" url)))
         (title (if (string-match "<title>\\([^<]*\\)</title>" html)
                    (match-string 1 html)
                  (read-string "Article title: ")))
         (priority (emacs-anki-ir--read-priority))
         ;; Convert HTML to readable text via shr
         (text (with-temp-buffer
                 (insert html)
                 (condition-case nil
                     (progn
                       (shr-render-region (point-min) (point-max))
                       (buffer-substring-no-properties (point-min) (point-max)))
                   (error html))))
         (file-path (emacs-anki-ir--import-create-article
                     title priority text nil
                     (list :ref-source url))))
    (find-file file-path)
    (message "Imported URL: %s -> %s" title (file-name-nondirectory file-path))))

;;;###autoload
(defun emacs-anki-ir-import-noter ()
  "Register current org-noter heading as IR article.
Creates an IR Meta card for the heading in-place."
  (interactive)
  (emacs-anki-ir--require-frontend emacs-anki-ir--import-apis)
  (unless (org-entry-get nil "NOTER_DOCUMENT")
    (user-error "Not an org-noter heading"))
  (let* ((title (org-get-heading t t t t))
         (priority (emacs-anki-ir--read-priority))
         (doc (org-entry-get nil "NOTER_DOCUMENT"))
         (org-id (emacs-anki-ir-state--ensure-id)))
    (let* ((extra-fields
            `((IRPriority . ,(number-to-string (or priority emacs-anki-ir-default-priority)))
              (IRInterval . ,(number-to-string emacs-anki-ir-initial-interval))
              (SourcePath . ,doc)))
           (card-id (emacs-anki-ir--create-meta-card org-id "article" title extra-fields)))
      (when card-id
        (emacs-anki-ir--rpc "cards_set_due_date"
                         `((cardIds . (,card-id))
                           (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                         10)))
    (when (buffer-file-name) (save-buffer))
    (message "Registered org-noter article: %s" title)))

;;; Integrity check and repair

(defun emacs-anki-ir--collect-ir-files ()
  "Return list of org files that may contain IR headings."
  (let ((files nil))
    (when (and emacs-anki-ir-directory
               (file-directory-p emacs-anki-ir-directory))
      (dolist (f (directory-files emacs-anki-ir-directory t "\\.org$"))
        (cl-pushnew f files :test #'string=)))
    files))

(defun emacs-anki-ir--file-article-id ()
  "Return the OrgID of the article the current org buffer holds, or nil.
An article imported in place names its heading with `#+IR_ARTICLE_ID:'; a
per-article file holds the article as its first heading."
  (save-excursion
    (goto-char (point-min))
    (if (re-search-forward "^#\\+IR_ARTICLE_ID:[ \t]*\\(.+?\\)[ \t]*$" nil t)
        (match-string-no-properties 1)
      (unless (org-at-heading-p) (outline-next-heading))
      (org-entry-get nil "ID"))))

(defun emacs-anki-ir-check-integrity ()
  "Check integrity of IR data between org files and Anki.
Scans IR directory for org files and cross-references the articles and
extracts in them with the IR Meta cards.  QA and cloze headings have no meta
card by design and are not checked.  A backend failure signals an error
instead of being reported as every card missing."
  (interactive)
  (emacs-anki-ir--require-frontend '("ir_all_cards"))
  (let ((files (emacs-anki-ir--collect-ir-files))
        (org-items nil)
        (issues nil))
    ;; Phase 1: Collect the org-side articles and extracts
    (dolist (file files)
      (when (file-exists-p file)
        (with-current-buffer (find-file-noselect file)
          (let ((article-id (emacs-anki-ir--file-article-id)))
            (org-map-entries
             (lambda ()
               (when-let* ((id (org-entry-get nil "ID"))
                           (kind (cond ((equal id article-id) "article")
                                       ((emacs-anki-ir--extract-heading-p) "extract"))))
                 (push (list :file file
                             :heading (org-get-heading t t t t)
                             :org-id id
                             :kind kind)
                       org-items))))))))
    ;; Phase 2: Fetch the OrgIDs of the Anki-side IR meta cards
    (let ((anki-org-id-set (make-hash-table :test 'equal)))
      (dolist (card (emacs-anki--rpc "ir_all_cards" `((deck . ,emacs-anki-ir-deck)) 30))
        (when-let* ((org-id (alist-get 'OrgID (alist-get 'fields card)))
                    ((not (string-empty-p org-id))))
          (puthash org-id t anki-org-id-set)))
      ;; Phase 3: Check each org item has a corresponding meta card
      (dolist (item org-items)
        (unless (gethash (plist-get item :org-id) anki-org-id-set)
          (push (format "NO META CARD for %s: %s in %s (org-id: %s)"
                        (plist-get item :kind)
                        (plist-get item :heading)
                        (file-name-nondirectory (plist-get item :file))
                        (plist-get item :org-id))
                issues))))
    ;; Report
    (if issues
        (progn
          (message "IR Integrity Check: %d issue(s) found" (length issues))
          (with-output-to-temp-buffer "*IR Integrity*"
            (princ (format "IR Integrity Check -- %d issue(s)\n\n" (length issues)))
            (dolist (issue (nreverse issues))
              (princ (format "  * %s\n" issue)))))
      (message "IR Integrity Check: all OK (%d items verified)" (length org-items)))))

(defun emacs-anki-ir-repair ()
  "Repair IR integrity issues.
Recreates, and schedules, the meta card of every extract heading that has
none, as `emacs-anki-ir-extract' makes one: its IRInterval is
`emacs-anki-ir-extract-initial-interval' and the card is due that many days
out, rounded up.  Only extracts are recreated: QA and cloze headings have no
meta card by design.  Extracts made before the extract tag existed are
recognised by shape (see `emacs-anki-ir--extract-heading-p').  A backend
failure aborts the repair rather than reading as a missing card."
  (interactive)
  (emacs-anki-ir--require-frontend
   (cons "browser_search" emacs-anki-ir--import-apis))
  (let ((files (emacs-anki-ir--collect-ir-files))
        (fixed 0))
    (dolist (file files)
      (when (file-exists-p file)
        (with-current-buffer (find-file-noselect file)
          (org-map-entries
           (lambda ()
             (when-let* ((org-id (org-entry-get nil "ID"))
                         ((emacs-anki-ir--extract-heading-p))
                         ((null (emacs-anki-ir--meta-cards-for-org-id org-id))))
               (let ((card-id (emacs-anki-ir--create-meta-card
                               org-id "extract" (org-get-heading t t t t)
                               `((IRInterval
                                  . ,(number-to-string
                                      emacs-anki-ir-extract-initial-interval))))))
                 (when card-id
                   (emacs-anki-ir--rpc
                    "cards_set_due_date"
                    `((cardIds . (,card-id))
                      (days . ,(number-to-string
                                (ceiling emacs-anki-ir-extract-initial-interval))))
                    10)
                   (cl-incf fixed)))))))))
    (if (> fixed 0)
        (message "IR Repair: fixed %d item(s)" fixed)
      (message "IR Repair: nothing to fix"))))

(provide 'emacs-anki-ir)
;;; emacs-anki-ir.el ends here
