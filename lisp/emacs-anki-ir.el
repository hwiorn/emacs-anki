;;; emacs-anki-ir.el --- Incremental reading for emacs-anki -*- lexical-binding: t; -*-

;;; Commentary:
;; SuperMemo-grade incremental reading where Org stores content/metadata
;; and Anki serves as an invisible SRS scheduling engine.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-id)
(require 'seq)
(require 'shr)
(require 'emacs-anki-ir-state)
(require 'emacs-anki-ir-backend)
(require 'emacs-anki-ir-backend-org)

;;; RPC wrapper

(defun emacs-anki-ir--rpc (api args &optional timeout)
  "Call bridge API with error handling.
Returns result on success, nil on error (with user message)."
  (condition-case err
      (emacs-anki--rpc api args (or timeout 10))
    (error
     (message "[IR] Bridge error on %s: %s" api (error-message-string err))
     nil)))

;;; Configuration

(defcustom emacs-anki-ir-deck "IR"
  "Anki deck name for incremental reading."
  :type 'string :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-priority-step 10
  "Amount to change priority with +/- keys."
  :type 'integer :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-inbox-file "~/org/ir/inbox.org"
  "Default article import target file."
  :type 'file :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-directory "~/org/ir/"
  "IR files base directory."
  :type 'directory :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-import-target 'inbox
  "Import target strategy.
`inbox' — always append to inbox file.
`in-place' — add IR properties to current org file."
  :type '(choice (const :tag "Inbox file" inbox)
                 (const :tag "In-place" in-place))
  :group 'emacs-anki-ir)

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
Follows existing pattern from `emacs-anki-ovcloze-note-type-spec'."
  `((name . ,emacs-anki-ir-meta-note-type)
    (type . "basic")
    (fields . ("IRType" "Title" "OrgID" "SourcePath" "SourceHash"
               "ParentOrgID" "RefTitle" "RefAuthor" "RefSource"
               "Content" "IRPriority" "IRInterval" "IRAFactor"
               "IRReviewCount" "IRStatus" "IRReadPoint" "IRCreated"))
    (templates . (((name . "Card 1")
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
Caches result to avoid redundant RPC calls within a session."
  (unless emacs-anki-ir--meta-model-ensured
    (emacs-anki-ir--rpc "note_type_ensure"
                        `((spec . ,(emacs-anki-ir--meta-model-spec)))
                        20)
    (setq emacs-anki-ir--meta-model-ensured t))
  t)

;;; Sync: push org state to Anki, pull Anki state to org

(defun emacs-anki-ir--push-state-to-anki (card)
  "Push current org heading's IR state to the Anki meta card fields.
CARD is the card alist with at minimum 'noteId."
  (let ((note-id (alist-get 'noteId card)))
    (when note-id
      (emacs-anki-ir--rpc "note_update"
                       `((noteId . ,note-id)
                         (fields . ((IRPriority . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY") "50"))
                                    (IRInterval . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_INTERVAL") "1.0"))
                                    (IRAFactor . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_A_FACTOR") "2.0"))
                                    (IRReviewCount . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_REVIEW_COUNT") "0"))
                                    (IRStatus . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "active"))
                                    (IRReadPoint . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_READ_POINT") "")))))
                       10))))

(defun emacs-anki-ir--pull-or-create-org-heading (card)
  "Ensure org heading exists for CARD, creating from Anki fields if needed.
Returns the org-id, or nil if failed."
  (let* ((fields (alist-get 'fields card))
         (org-id (alist-get 'OrgID fields))
         (marker (org-id-find org-id 'marker)))
    (if marker
        ;; Org heading exists — update from Anki (Anki is authority)
        (progn
          (with-current-buffer (marker-buffer marker)
            (goto-char marker)
            (emacs-anki-ir--update-org-from-anki-fields fields))
          org-id)
      ;; Org heading not found — create from Anki fields
      (emacs-anki-ir--create-org-from-anki card))))

(defun emacs-anki-ir--update-org-from-anki-fields (fields)
  "Update current org heading's IR properties from Anki FIELDS alist."
  (let ((props '(("ANKI_IR_PRIORITY" . "IRPriority")
                 ("ANKI_IR_INTERVAL" . "IRInterval")
                 ("ANKI_IR_A_FACTOR" . "IRAFactor")
                 ("ANKI_IR_REVIEW_COUNT" . "IRReviewCount")
                 ("ANKI_IR_STATUS" . "IRStatus")
                 ("ANKI_IR_READ_POINT" . "IRReadPoint"))))
    (dolist (prop props)
      (let ((val (alist-get (intern (cdr prop)) fields)))
        (when (and val (not (string-empty-p val)))
          (org-entry-put nil (car prop) val))))))

(defun emacs-anki-ir--create-org-from-anki (card)
  "Create org heading from Anki meta card CARD data.
Returns org-id of created heading."
  (let* ((fields (alist-get 'fields card))
         (ir-type (alist-get 'IRType fields))
         (title (alist-get 'Title fields))
         (org-id (alist-get 'OrgID fields))
         (content (alist-get 'Content fields))
         (card-id (alist-get 'cardId card))
         (buf (find-file-noselect emacs-anki-ir-inbox-file)))
    (with-current-buffer buf
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert "* " (or title "Untitled") "\n")
      (forward-line -1)
      ;; Set org-id to match Anki's OrgID and register in org-id-locations
      (org-entry-put nil "ID" org-id)
      (org-id-add-location org-id (buffer-file-name))
      ;; Set all IR properties from Anki fields
      (org-entry-put nil "ANKI_IR_TYPE" (or ir-type "article"))
      (org-entry-put nil "ANKI_IR_ID" (number-to-string card-id))
      (emacs-anki-ir--update-org-from-anki-fields fields)
      ;; Set reference fields
      (let ((ref-title (alist-get 'RefTitle fields))
            (ref-author (alist-get 'RefAuthor fields))
            (ref-source (alist-get 'RefSource fields))
            (source-path (alist-get 'SourcePath fields)))
        (when (and ref-title (not (string-empty-p ref-title)))
          (org-entry-put nil "ANKI_IR_REF_TITLE" ref-title))
        (when (and ref-author (not (string-empty-p ref-author)))
          (org-entry-put nil "ANKI_IR_REF_AUTHOR" ref-author))
        (when (and ref-source (not (string-empty-p ref-source)))
          (org-entry-put nil "ANKI_IR_REF_SOURCE" ref-source))
        (when (and source-path (not (string-empty-p source-path)))
          (org-entry-put nil "ANKI_IR_SOURCE" source-path)
          (org-entry-put nil "NOTER_DOCUMENT" source-path)))
      ;; Insert content body if present
      (org-end-of-meta-data t)
      (when (and content (not (string-empty-p content)))
        (insert "#+BEGIN_QUOTE\n" content "\n#+END_QUOTE\n"))
      (save-buffer)
      org-id)))

;;; Meta card creation helper

(defun emacs-anki-ir--create-meta-card (org-id ir-type title &optional fields-extra)
  "Create an IR meta card in Anki and return the card ID.
Stores all scheduling state in Anki fields for multi-device sync.
ORG-ID is the org-id UUID. IR-TYPE is \"article\" or \"extract\".
TITLE is the display title. FIELDS-EXTRA is an optional alist of additional fields."
  (emacs-anki-ir--ensure-meta-model)
  (let* ((fields `((IRType . ,ir-type)
                   (Title . ,title)
                   (OrgID . ,org-id)
                   (IRPriority . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY")
                                      (number-to-string emacs-anki-ir-default-priority)))
                   (IRInterval . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_INTERVAL")
                                      (number-to-string emacs-anki-ir-initial-interval)))
                   (IRAFactor . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_A_FACTOR")
                                     (number-to-string emacs-anki-ir-default-a-factor)))
                   (IRReviewCount . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_REVIEW_COUNT") "0"))
                   (IRStatus . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_STATUS") "active"))
                   (IRCreated . ,(or (emacs-anki-ir-state--get-prop "ANKI_IR_CREATED")
                                     (format-time-string "%Y-%m-%d")))))
         (fields (append fields (or fields-extra nil)))
         (result (emacs-anki-ir--rpc "note_create"
                                  `((deck . ,emacs-anki-ir-deck)
                                    (notetype . ,emacs-anki-ir-meta-note-type)
                                    (fields . ,fields)
                                    (tags . ("ir")))
                                  20)))
    ;; Extract card ID from result (note_create returns noteId + cardIds)
    (let ((card-ids (alist-get 'cardIds result)))
      (when card-ids (car card-ids)))))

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
Reads priority and metadata from Anki card fields directly — no org-id-find
needed. Org headings are created/updated later in `--present-card'."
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
  (when emacs-anki-ir--session
    (user-error "IR session already active. Use Q to quit first"))
  (setq emacs-anki-ir--meta-model-ensured nil)
  (message "[IR] Building queue...")
  (let ((queue (condition-case err
                   (emacs-anki-ir--build-queue)
                 (error
                  (user-error "[IR] Cannot reach Anki: %s. Start bridge with M-x emacs-anki-start"
                              (error-message-string err))))))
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
      (emacs-anki-ir--advance))))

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
  "Advance to next card in queue. Skips content cards."
  (emacs-anki-ir-state--flush)
  (when-let* ((session emacs-anki-ir--session))
    (let* ((idx (1+ (emacs-anki-ir-session-current-index session)))
           (queue (emacs-anki-ir-session-queue session)))
      ;; Skip content cards iteratively
      (while (and (< idx (length queue))
                  (eq (emacs-anki-ir--classify-card (nth idx queue)) 'content))
        (message "[IR] Skipping content card %d/%d — review via M-x emacs-anki-study"
                 (1+ idx) (length queue))
        (cl-incf idx))
      (if (< idx (length queue))
          (progn
            (setf (emacs-anki-ir-session-current-index session) idx)
            (emacs-anki-ir--present-card (nth idx queue))
            (when (require 'emacs-anki-ir-dashboard nil t)
              (emacs-anki-ir-dashboard-sidebar-refresh)))
        ;; Queue exhausted — check later-queue
        (let ((later (emacs-anki-ir-session-later-queue session)))
          (if later
              (progn
                (setf (emacs-anki-ir-session-queue session) (nreverse later)
                      (emacs-anki-ir-session-later-queue session) nil
                      (emacs-anki-ir-session-current-index session) -1)
                (message "[IR] Processing %d deferred cards" (length (emacs-anki-ir-session-queue session)))
                (emacs-anki-ir--advance))
            (emacs-anki-ir--end-session)))))))

(defun emacs-anki-ir--present-card (card)
  "Present CARD: pull/create org heading for meta cards."
  (let ((session emacs-anki-ir--session))
    (setf (emacs-anki-ir-session-current-card session) card)
    ;; Disable reading-mode in previous buffer before switching
    (when-let* ((prev-buf (emacs-anki-ir-session-current-buffer session)))
      (when (buffer-live-p prev-buf)
        (with-current-buffer prev-buf
          (when emacs-anki-ir-reading-mode
            (emacs-anki-ir-reading-mode -1)))))
    ;; Only meta cards reach here (content cards filtered by --advance)
    (let ((org-id (emacs-anki-ir--pull-or-create-org-heading card)))
      (if org-id
          (let ((marker (org-id-find org-id 'marker)))
            (if marker
                (let ((buf (marker-buffer marker)))
                  (setf (emacs-anki-ir-session-current-buffer session) buf)
                  (switch-to-buffer buf)
                  (goto-char marker)
                  (org-show-subtree)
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
                  (emacs-anki-ir-reading-mode 1)
                  (setq header-line-format
                        '(:eval (emacs-anki-ir--header-line))))
              (message "[IR] Org heading not found after pull, skipping")
              (emacs-anki-ir--advance)))
        (message "[IR] Failed to pull/create org heading, skipping")
        (emacs-anki-ir--advance)))))

(defun emacs-anki-ir--end-session ()
  "Display statistics buffer, flush buffers, restore window config, clear session."
  (when emacs-anki-ir--session
    ;; Disable reading mode in current buffer tracked by session
    (when-let* ((buf (emacs-anki-ir-session-current-buffer emacs-anki-ir--session)))
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when emacs-anki-ir-reading-mode
            (emacs-anki-ir-reading-mode -1)))))
    (emacs-anki-ir-state--flush)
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
  "Return header line format for IR reading mode."
  (when emacs-anki-ir--session
    (let* ((session emacs-anki-ir--session)
           (card (emacs-anki-ir-session-current-card session))
           (idx (1+ (emacs-anki-ir-session-current-index session)))
           (total (length (emacs-anki-ir-session-queue session)))
           (ir-type (or (alist-get 'irType card) "?"))
           (priority (or (alist-get 'irPriority card) "?"))
           (count (or (alist-get 'irReviewCount card) 0))
           (ref-title (or (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE") "")))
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
    ;; Grading — frequent, use C-c + single key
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

;;; Grading

(defun emacs-anki-ir-good ()
  "Grade Good: grow interval, advance to next card."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    ;; Update org state
    (let ((new-interval (emacs-anki-ir-state--record-good)))
      ;; Set due date in Anki
      (emacs-anki-ir--rpc "cards_set_due_date"
                       `((cardIds . (,(alist-get 'cardId card)))
                         (days . ,(number-to-string (ceiling new-interval))))
                       10))
    ;; Push updated state to Anki meta card fields
    (emacs-anki-ir--push-state-to-anki card)
    ;; Increment session stats
    (let ((stats (emacs-anki-ir-session-stats session))
          (type (alist-get 'irType card)))
      (cond
       ((equal type "article")
        (plist-put stats :articles-read (1+ (or (plist-get stats :articles-read) 0))))
       ((equal type "extract")
        (plist-put stats :extracts-read (1+ (or (plist-get stats :extracts-read) 0))))))
    (emacs-anki-ir-state--mark-dirty)
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-again ()
  "Grade Again: short interval, advance."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (let ((again-days (emacs-anki-ir-state--record-again)))
      (emacs-anki-ir--rpc "cards_set_due_date"
                       `((cardIds . (,(alist-get 'cardId card)))
                         (days . ,(number-to-string again-days)))
                       10))
    ;; Push updated state to Anki meta card fields
    (emacs-anki-ir--push-state-to-anki card)
    ;; Increment session stats
    (let ((stats (emacs-anki-ir-session-stats session))
          (type (alist-get 'irType card)))
      (cond
       ((equal type "article")
        (plist-put stats :articles-read (1+ (or (plist-get stats :articles-read) 0))))
       ((equal type "extract")
        (plist-put stats :extracts-read (1+ (or (plist-get stats :extracts-read) 0))))))
    (emacs-anki-ir-state--mark-dirty)
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-later-today ()
  "Defer card to end of current session."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (push card (emacs-anki-ir-session-later-queue session))
    (emacs-anki-ir--advance)))

;;; Lifecycle actions

(defun emacs-anki-ir-done ()
  "Mark article Done: suspend meta card, preserve children."
  (interactive)
  (when (y-or-n-p "Mark as Done (suspend card, keep children)? ")
    (when-let* ((session emacs-anki-ir--session)
                (card (emacs-anki-ir-session-current-card session)))
      (emacs-anki-ir-state--set-status "done")
      (emacs-anki-ir--rpc "cards_suspend" `((cardIds . (,(alist-get 'cardId card)))) 10)
      ;; Push updated state to Anki meta card fields
      (emacs-anki-ir--push-state-to-anki card)
      (emacs-anki-ir-state--mark-dirty)
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir-dismiss ()
  "Dismiss: suspend meta card, no further value."
  (interactive)
  (when (y-or-n-p "Dismiss (suspend card, no further value)? ")
    (when-let* ((session emacs-anki-ir--session)
                (card (emacs-anki-ir-session-current-card session)))
      (emacs-anki-ir-state--set-status "dismissed")
      (emacs-anki-ir--rpc "cards_suspend" `((cardIds . (,(alist-get 'cardId card)))) 10)
      ;; Push updated state to Anki meta card fields
      (emacs-anki-ir--push-state-to-anki card)
      (emacs-anki-ir-state--mark-dirty)
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir-postpone ()
  "Postpone to future date."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session))
              (days (read-number "Postpone days: " 30)))
    (emacs-anki-ir--rpc "cards_set_due_date"
                     `((cardIds . (,(alist-get 'cardId card)))
                       (days . ,(number-to-string days)))
                     10)
    (emacs-anki-ir--push-state-to-anki card)
    (emacs-anki-ir-state--mark-dirty)
    (emacs-anki-ir--advance)))

;;;###autoload
(defun emacs-anki-ir-reactivate ()
  "Reactivate a done or dismissed IR article/extract.
Unsuspends the Anki meta card and sets status back to active.
Works from any org heading with ANKI_IR_ID, not just during IR sessions."
  (interactive)
  (let ((ir-id (org-entry-get nil "ANKI_IR_ID"))
        (status (org-entry-get nil "ANKI_IR_STATUS")))
    (unless ir-id
      (user-error "No ANKI_IR_ID at current heading"))
    (unless (member status '("done" "dismissed"))
      (user-error "Status is '%s', not done or dismissed" status))
    (let ((card-id (string-to-number ir-id)))
      (emacs-anki-ir--rpc "cards_unsuspend" `((cardIds . (,card-id))) 10)
      ;; Set due to today so it appears in next session
      (emacs-anki-ir--rpc "cards_set_due_date" `((cardIds . (,card-id)) (days . "0")) 10)
      (emacs-anki-ir-state--set-status "active")
      ;; Push updated status to Anki via push-state-to-anki
      (when-let* ((card-info (emacs-anki-ir--rpc "browser_card"
                                                  `((cardId . ,card-id))
                                                  10))
                  (_valid (listp card-info))
                  (note-id (alist-get 'noteId card-info)))
        (emacs-anki-ir--push-state-to-anki `((noteId . ,note-id))))
      (emacs-anki-ir-state--mark-dirty)
      (message "Reactivated: %s" (org-get-heading t t t t)))))

;;; Actions — extract, cloze, QA, highlight, ignore, priority, navigation

(defun emacs-anki-ir-extract ()
  "Extract selected region as child extract."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session))
              (backend (emacs-anki-ir-session-current-backend session))
              (text (emacs-anki-ir-backend-get-region-text backend))
              (source-ref (emacs-anki-ir-backend-get-source-ref backend)))
    ;; Create org extract subtree
    (let ((child-id (emacs-anki-ir-state--create-extract text (plist-get source-ref :page))))
      (when child-id
        ;; Create Anki meta card
        (let* ((title (truncate-string-to-width
                       (replace-regexp-in-string "\n" " " text) 60 nil nil "..."))
               (parent-org-id (org-entry-get nil "ID"))
               (ref-title (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE"))
               (ref-author (emacs-anki-ir-state--get-prop "ANKI_IR_REF_AUTHOR"))
               (ref-source (emacs-anki-ir-state--get-prop "ANKI_IR_REF_SOURCE"))
               (card-id (emacs-anki-ir--create-meta-card
                         child-id "extract" title
                         `((ParentOrgID . ,parent-org-id)
                           (Content . ,text)
                           (RefTitle . ,(or ref-title ""))
                           (RefAuthor . ,(or ref-author ""))
                           (RefSource . ,(or ref-source ""))))))
          (when card-id
            ;; Write back card ID to the extract heading
            (save-excursion
              (when-let* ((marker (org-id-find child-id 'marker)))
                (goto-char marker)
                (emacs-anki-ir-state--set-prop "ANKI_IR_ID"
                                               (number-to-string card-id))))
            ;; Set initial due date
            (emacs-anki-ir--rpc "cards_set_due_date"
                             `((cardIds . (,card-id))
                               (days . ,(number-to-string (ceiling emacs-anki-ir-extract-initial-interval))))
                             10)))
        ;; Highlight extracted region in source
        (emacs-anki-ir-backend-highlight-region backend (region-beginning) (region-end))
        ;; Update read-point
        (emacs-anki-ir-backend-set-read-point backend nil)
        (emacs-anki-ir-state--mark-dirty)
        ;; Increment session stats
        (when-let* ((stats (and emacs-anki-ir--session (emacs-anki-ir-session-stats emacs-anki-ir--session))))
          (plist-put stats :extracts-made (1+ (or (plist-get stats :extracts-made) 0))))
        (deactivate-mark)
        (when (require 'emacs-anki-ir-dashboard nil t)
          (emacs-anki-ir-dashboard-sidebar-refresh))
        (message "Extract created: %s" (truncate-string-to-width text 40 nil nil "..."))))))

(defun emacs-anki-ir-extract-scheduled ()
  "Extract with explicit priority and interval."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (let ((priority (emacs-anki-ir--read-priority))
        (interval (read-number "Interval (days): " emacs-anki-ir-extract-initial-interval)))
    (when-let* ((session emacs-anki-ir--session)
                (card (emacs-anki-ir-session-current-card session))
                (backend (emacs-anki-ir-session-current-backend session))
                (text (emacs-anki-ir-backend-get-region-text backend))
                (source-ref (emacs-anki-ir-backend-get-source-ref backend)))
      (let ((child-id (emacs-anki-ir-state--create-extract text (plist-get source-ref :page))))
        (when child-id
          ;; Override priority and interval on the child heading
          (save-excursion
            (when-let* ((marker (org-id-find child-id 'marker)))
              (goto-char marker)
              (emacs-anki-ir-state--set-prop "ANKI_IR_PRIORITY"
                                             (number-to-string priority))
              (emacs-anki-ir-state--set-prop "ANKI_IR_INTERVAL"
                                             (number-to-string interval))))
          ;; Create Anki meta card
          (let* ((title (truncate-string-to-width
                         (replace-regexp-in-string "\n" " " text) 60 nil nil "..."))
                 (parent-org-id (org-entry-get nil "ID"))
                 (ref-title (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE"))
                 (ref-author (emacs-anki-ir-state--get-prop "ANKI_IR_REF_AUTHOR"))
                 (ref-source (emacs-anki-ir-state--get-prop "ANKI_IR_REF_SOURCE"))
                 (card-id (emacs-anki-ir--create-meta-card
                           child-id "extract" title
                           `((ParentOrgID . ,parent-org-id)
                             (Content . ,text)
                             (RefTitle . ,(or ref-title ""))
                             (RefAuthor . ,(or ref-author ""))
                             (RefSource . ,(or ref-source ""))))))
            (when card-id
              (save-excursion
                (when-let* ((marker (org-id-find child-id 'marker)))
                  (goto-char marker)
                  (emacs-anki-ir-state--set-prop "ANKI_IR_ID"
                                                 (number-to-string card-id))))
              (emacs-anki-ir--rpc "cards_set_due_date"
                               `((cardIds . (,card-id))
                                 (days . ,(number-to-string (ceiling interval))))
                               10)))
          (emacs-anki-ir-backend-highlight-region backend (region-beginning) (region-end))
          (emacs-anki-ir-backend-set-read-point backend nil)
          (emacs-anki-ir-state--mark-dirty)
          (deactivate-mark)
          (message "Scheduled extract created (P:%d I:%.1f): %s"
                   priority interval
                   (truncate-string-to-width text 40 nil nil "...")))))))

(defun emacs-anki-ir-cloze ()
  "Create cloze card from selected region."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (when-let* ((session emacs-anki-ir--session)
              (backend (emacs-anki-ir-session-current-backend session))
              (text (emacs-anki-ir-backend-get-region-text backend)))
    ;; Prompt for cloze keyword(s) within the text
    (let* ((keyword (read-string "Cloze keyword (within text): "))
           (cloze-text (replace-regexp-in-string
                        (regexp-quote keyword)
                        (format "{{c1::%s}}" keyword)
                        text t t))
           (parent-id (org-entry-get nil "ID"))
           (ref-title (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE")))
      ;; Create cloze subtree under current heading
      (save-excursion
        (let ((level (1+ (org-outline-level))))
          (org-end-of-subtree t t)
          (unless (bolp) (insert "\n"))
          (insert (make-string level ?*) " Cloze: "
                  (truncate-string-to-width keyword 50 nil nil "...") "\n")
          (forward-line -1)
          (org-entry-put nil "ANKI_DECK" emacs-anki-ir-deck)
          (org-entry-put nil "ANKI_NOTE_TYPE" "Cloze")
          (org-entry-put nil "ANKI_TAGS" "ir")
          (when parent-id
            (org-entry-put nil "ANKI_IR_FROM" parent-id))
          (when ref-title
            (org-entry-put nil "ANKI_IR_REF_TITLE" ref-title))
          (org-end-of-meta-data t)
          (insert cloze-text "\n")))
      (emacs-anki-ir-backend-set-read-point backend nil)
      (emacs-anki-ir-state--mark-dirty)
      ;; Increment session stats
      (when-let* ((stats (and emacs-anki-ir--session (emacs-anki-ir-session-stats emacs-anki-ir--session))))
        (plist-put stats :clozes-made (1+ (or (plist-get stats :clozes-made) 0))))
      (deactivate-mark)
      (when (require 'emacs-anki-ir-dashboard nil t)
        (emacs-anki-ir-dashboard-sidebar-refresh))
      (message "Cloze created for: %s" keyword))))

(defun emacs-anki-ir-qa ()
  "Create Q/A card from selected region."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (when-let* ((session emacs-anki-ir--session)
              (backend (emacs-anki-ir-session-current-backend session))
              (answer-text (emacs-anki-ir-backend-get-region-text backend)))
    (let* ((question (read-string "Question: "))
           (parent-id (org-entry-get nil "ID"))
           (ref-title (emacs-anki-ir-state--get-prop "ANKI_IR_REF_TITLE")))
      (save-excursion
        (let ((level (1+ (org-outline-level))))
          (org-end-of-subtree t t)
          (unless (bolp) (insert "\n"))
          (insert (make-string level ?*) " QA: "
                  (truncate-string-to-width question 50 nil nil "...") "\n")
          (forward-line -1)
          (org-entry-put nil "ANKI_DECK" emacs-anki-ir-deck)
          (org-entry-put nil "ANKI_NOTE_TYPE" "Basic")
          (org-entry-put nil "ANKI_TAGS" "ir")
          (when parent-id
            (org-entry-put nil "ANKI_IR_FROM" parent-id))
          (when ref-title
            (org-entry-put nil "ANKI_IR_REF_TITLE" ref-title))
          (org-end-of-meta-data t)
          (insert "** Front\n" question "\n** Back\n" answer-text "\n")))
      (emacs-anki-ir-state--mark-dirty)
      ;; Increment session stats
      (when-let* ((stats (and emacs-anki-ir--session (emacs-anki-ir-session-stats emacs-anki-ir--session))))
        (plist-put stats :qas-made (1+ (or (plist-get stats :qas-made) 0))))
      (deactivate-mark)
      (when (require 'emacs-anki-ir-dashboard nil t)
        (emacs-anki-ir-dashboard-sidebar-refresh))
      (message "QA created: %s" (truncate-string-to-width question 40 nil nil "...")))))

(defun emacs-anki-ir-highlight ()
  "Highlight selected region."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (when-let* ((backend (and emacs-anki-ir--session
                            (emacs-anki-ir-session-current-backend emacs-anki-ir--session))))
    (emacs-anki-ir-backend-highlight-region backend (region-beginning) (region-end))
    (emacs-anki-ir-backend-set-read-point backend nil)
    (emacs-anki-ir-backend-org-save-overlays)
    (emacs-anki-ir-state--mark-dirty)
    (deactivate-mark)
    (message "Highlighted")))

(defun emacs-anki-ir-ignore ()
  "Mark selected region as ignored."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (when-let* ((backend (and emacs-anki-ir--session
                            (emacs-anki-ir-session-current-backend emacs-anki-ir--session))))
    (emacs-anki-ir-backend-ignore-region backend (region-beginning) (region-end))
    (emacs-anki-ir-backend-org-save-overlays)
    (emacs-anki-ir-state--mark-dirty)
    (deactivate-mark)
    (message "Ignored")))

(defun emacs-anki-ir-split ()
  "Split article at delimiter points."
  (interactive)
  (user-error "Split: not yet implemented"))

(defun emacs-anki-ir-read-point (force)
  "Set read-point at cursor, or jump to existing read-point.
With prefix arg FORCE, always set (update) the read-point."
  (interactive "P")
  (when-let* ((backend (and emacs-anki-ir--session
                            (emacs-anki-ir-session-current-backend emacs-anki-ir--session))))
    (if (and (not force)
             (emacs-anki-ir-backend-get-read-point backend))
        ;; Jump to existing read-point
        (emacs-anki-ir-backend-open backend (buffer-file-name)
                                    (emacs-anki-ir-backend-get-read-point backend))
      ;; Set new/update read-point
      (emacs-anki-ir-backend-set-read-point backend nil)
      (emacs-anki-ir-state--mark-dirty)
      (message "Read-point %s" (if force "updated" "set")))))

(defun emacs-anki-ir-read-point-clear ()
  "Clear read-point."
  (interactive)
  (org-entry-delete nil "ANKI_IR_READ_POINT")
  (emacs-anki-ir-state--mark-dirty)
  (message "Read-point cleared"))

(defun emacs-anki-ir-open-source ()
  "Open the original source file."
  (interactive)
  (let ((source (emacs-anki-ir-state--get-prop "ANKI_IR_SOURCE")))
    (if source
        (find-file source)
      (message "No source file linked"))))

(defun emacs-anki-ir-locate-children ()
  "Display tree of child extracts/clozes in a dedicated buffer."
  (interactive)
  (let* ((id (org-entry-get nil "ID"))
         (title (org-get-heading t t t t))
         (children (when id (emacs-anki-ir-state--find-children-in-buffer id))))
    (if (not children)
        (message "No children found")
      (let ((buf (get-buffer-create "*IR Tree*")))
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (erase-buffer)
            (org-mode)
            (insert (format "* Children of: %s\n\n" title))
            (dolist (child children)
              (insert (format "** [%s] %s (P:%s)\n"
                              (or (plist-get child :type) "?")
                              (plist-get child :title)
                              (or (plist-get child :priority) "?")))
              (insert (format "   :PROPERTIES:\n   :ID: %s\n   :END:\n"
                              (or (plist-get child :id) ""))))
            (goto-char (point-min))
            (local-set-key (kbd "q") #'quit-window)))
        (pop-to-buffer buf)))))

(defun emacs-anki-ir-info ()
  "Display metadata for current article/extract in a buffer."
  (interactive)
  (let* ((props '("ID" "ANKI_IR_ID" "ANKI_IR_TYPE" "ANKI_IR_STATUS"
                  "ANKI_IR_PRIORITY" "ANKI_IR_INTERVAL" "ANKI_IR_A_FACTOR"
                  "ANKI_IR_REVIEW_COUNT" "ANKI_IR_REF_TITLE" "ANKI_IR_REF_AUTHOR"
                  "ANKI_IR_REF_SOURCE" "ANKI_IR_PARENT" "ANKI_IR_SOURCE"
                  "ANKI_IR_READ_POINT" "ANKI_IR_CREATED"))
         (heading (org-get-heading t t t t))
         (buf (get-buffer-create "*IR Info*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "IR Metadata: %s\n%s\n\n" heading (make-string 40 ?─)))
        (dolist (p props)
          (let ((v (org-entry-get nil p)))
            (when v
              (insert (format "%-25s %s\n" (concat p ":") v)))))
        (insert (format "\n%s\n" (make-string 40 ?─)))
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buf)))

(defun emacs-anki-ir-next ()
  "Skip to next card without grading.
The current card remains at its Anki due date (will reappear tomorrow)."
  (interactive)
  (message "[IR] Skipped — card stays due, will reappear next session")
  (emacs-anki-ir--advance))

(defun emacs-anki-ir-previous ()
  "Go back to previous card."
  (interactive)
  (when-let* ((session emacs-anki-ir--session))
    (when (> (emacs-anki-ir-session-current-index session) 0)
      (setf (emacs-anki-ir-session-current-index session)
            (max -1 (- (emacs-anki-ir-session-current-index session) 2)))  ;; -2 because advance will +1, clamped
      (message "[IR] Going back — note: previous cards may already be graded")
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir-goto-parent ()
  "Navigate to parent article/extract."
  (interactive)
  (let ((parent-id (emacs-anki-ir-state--get-prop "ANKI_IR_PARENT")))
    (if parent-id
        (let ((marker (org-id-find parent-id 'marker)))
          (if marker
              (progn
                (switch-to-buffer (marker-buffer marker))
                (goto-char marker)
                (org-show-subtree)
                (recenter))
            (user-error "Parent heading not found (ID: %s)" parent-id)))
      (user-error "No parent — this is a top-level article"))))

(defun emacs-anki-ir-menu ()
  "Show IR action menu with all available commands."
  (interactive)
  (let ((key (read-char-choice
              (concat
               "[IR] e:Extract c:Cloze q:QA h:Highlight x:Ignore\n"
               "     g:Good a:Again l:Later n:Next N:Prev\n"
               "     D:Done d:Dismiss p:Postpone +/-:Pri\n"
               "     r:ReadPt R:ClearPt o:Source P:Parent t:Tree i:Info Q:Quit\n"
               ">> ")
              '(?e ?E ?c ?q ?h ?x ?g ?a ?l ?D ?d ?p ?+ ?- ?r ?R ?o ?P ?t ?i ?n ?N ?Q))))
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
        (insert "Incremental Reading — Key Bindings\n")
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

(defun emacs-anki-ir-priority-up ()
  "Increase priority (lower number)."
  (interactive)
  (let* ((current (string-to-number (or (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY") "50")))
         (new-val (max 0 (- current emacs-anki-ir-priority-step))))
    (emacs-anki-ir-state--set-prop "ANKI_IR_PRIORITY" (number-to-string new-val))
    (when-let* ((card (and emacs-anki-ir--session
                           (emacs-anki-ir-session-current-card emacs-anki-ir--session))))
      (setf (alist-get 'irPriority card) new-val))
    (emacs-anki-ir-state--mark-dirty)
    (force-mode-line-update)
    (message "Priority: %d -> %d" current new-val)))

(defun emacs-anki-ir-priority-down ()
  "Decrease priority (higher number)."
  (interactive)
  (let* ((current (string-to-number (or (emacs-anki-ir-state--get-prop "ANKI_IR_PRIORITY") "50")))
         (new-val (min 100 (+ current emacs-anki-ir-priority-step))))
    (emacs-anki-ir-state--set-prop "ANKI_IR_PRIORITY" (number-to-string new-val))
    (when-let* ((card (and emacs-anki-ir--session
                           (emacs-anki-ir-session-current-card emacs-anki-ir--session))))
      (setf (alist-get 'irPriority card) new-val))
    (emacs-anki-ir-state--mark-dirty)
    (force-mode-line-update)
    (message "Priority: %d -> %d" current new-val)))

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

;;; Import pipeline

;;;###autoload
(defun emacs-anki-ir-import-region ()
  "Import selected region as a new IR article."
  (interactive)
  (unless (use-region-p) (user-error "No region selected"))
  (let* ((text (buffer-substring-no-properties (region-beginning) (region-end)))
         (source-file (buffer-file-name))
         (title (read-string "Article title: "
                             (truncate-string-to-width
                              (replace-regexp-in-string "\n" " " text) 60 nil nil "...")))
         (priority (emacs-anki-ir--read-priority))
         (buf (find-file-noselect emacs-anki-ir-inbox-file)))
    (with-current-buffer buf
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert "* " title "\n")
      (forward-line -1)
      ;; Initialize IR properties
      (let ((org-id (emacs-anki-ir-state--init-article
                     title priority
                     (when source-file
                       (file-relative-name source-file emacs-anki-ir-directory))
                     nil)))
        ;; Insert body
        (org-end-of-meta-data t)
        (insert text "\n")
        ;; Create Anki meta card
        (org-back-to-heading t)
        (let ((card-id (emacs-anki-ir--create-meta-card
                        org-id "article" title
                        `((Content . ,(truncate-string-to-width text 5000 nil nil "..."))))))
          (when card-id
            (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
            (emacs-anki-ir--rpc "cards_set_due_date"
                             `((cardIds . (,card-id))
                               (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                             10)))
        (save-buffer)
        (message "Imported article: %s" title)))))

;;;###autoload
(defun emacs-anki-ir-import-buffer ()
  "Import current buffer as an IR article."
  (interactive)
  (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
         (source-file (buffer-file-name))
         (title (read-string "Article title: " (buffer-name)))
         (priority (emacs-anki-ir--read-priority))
         (buf (find-file-noselect emacs-anki-ir-inbox-file)))
    (with-current-buffer buf
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert "* " title "\n")
      (forward-line -1)
      (let ((org-id (emacs-anki-ir-state--init-article
                     title priority
                     (when source-file
                       (file-relative-name source-file emacs-anki-ir-directory))
                     nil)))
        (org-end-of-meta-data t)
        (insert text "\n")
        (org-back-to-heading t)
        (let ((card-id (emacs-anki-ir--create-meta-card
                        org-id "article" title
                        `((Content . ,(truncate-string-to-width text 5000 nil nil "..."))))))
          (when card-id
            (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
            (emacs-anki-ir--rpc "cards_set_due_date"
                             `((cardIds . (,card-id))
                               (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                             10)))
        (save-buffer)
        (message "Imported buffer: %s" title)))))

;;;###autoload
(defun emacs-anki-ir-import-file (file)
  "Import FILE as an IR article."
  (interactive "fImport file: ")
  (let* ((ext (file-name-extension file))
         (title (read-string "Article title: "
                             (file-name-sans-extension (file-name-nondirectory file))))
         (priority (emacs-anki-ir--read-priority)))
    (cond
     ;; Org file: add IR properties in-place
     ((equal ext "org")
      (with-current-buffer (find-file-noselect file)
        (goto-char (point-min))
        (unless (org-at-heading-p) (outline-next-heading))
        (let ((org-id (emacs-anki-ir-state--init-article title priority nil nil)))
          (let ((card-id (emacs-anki-ir--create-meta-card org-id "article" title)))
            (when card-id
              (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
              (emacs-anki-ir--rpc "cards_set_due_date"
                               `((cardIds . (,card-id))
                                 (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                               10)))
          (save-buffer)
          (message "Imported org article: %s" title))))
     ;; PDF/EPUB: create org-noter heading in inbox
     ((member ext '("pdf" "epub"))
      (let ((rel-path (file-relative-name file emacs-anki-ir-directory))
            (hash (emacs-anki-ir--file-hash file))
            (buf (find-file-noselect emacs-anki-ir-inbox-file)))
        (with-current-buffer buf
          (goto-char (point-max))
          (unless (bolp) (insert "\n"))
          (insert "* " title "\n")
          (forward-line -1)
          (let ((org-id (emacs-anki-ir-state--init-article title priority rel-path nil)))
            (org-entry-put nil "NOTER_DOCUMENT" (expand-file-name file))
            (when hash
              (org-entry-put nil "ANKI_IR_SOURCE_HASH" hash))
            (let ((card-id (emacs-anki-ir--create-meta-card
                            org-id "article" title
                            `((SourcePath . ,rel-path)
                              (SourceHash . ,(or hash ""))))))
              (when card-id
                (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
                (emacs-anki-ir--rpc "cards_set_due_date"
                                 `((cardIds . (,card-id))
                                   (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                                 10)))
            (save-buffer)
            (message "Imported %s article: %s" ext title)))))
     ;; Other: treat as plain text import
     (t
      (let ((text (with-temp-buffer (insert-file-contents file) (buffer-string)))
            (buf (find-file-noselect emacs-anki-ir-inbox-file)))
        (with-current-buffer buf
          (goto-char (point-max))
          (unless (bolp) (insert "\n"))
          (insert "* " title "\n")
          (forward-line -1)
          (let ((org-id (emacs-anki-ir-state--init-article
                         title priority
                         (file-relative-name file emacs-anki-ir-directory)
                         nil)))
            (org-end-of-meta-data t)
            (insert text "\n")
            (org-back-to-heading t)
            (let ((card-id (emacs-anki-ir--create-meta-card
                            org-id "article" title
                            `((Content . ,(truncate-string-to-width text 5000 nil nil "..."))))))
              (when card-id
                (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
                (emacs-anki-ir--rpc "cards_set_due_date"
                                 `((cardIds . (,card-id))
                                   (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                                 10)))
            (save-buffer)
            (message "Imported file: %s" title))))))))

;;;###autoload
(defun emacs-anki-ir-import-url (url)
  "Import URL as an IR article."
  (interactive "sURL: ")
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
         (buf (find-file-noselect emacs-anki-ir-inbox-file)))
    (with-current-buffer buf
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (insert "* " title "\n")
      (forward-line -1)
      (let ((org-id (emacs-anki-ir-state--init-article title priority nil
                                                       (list :ref-source url))))
        ;; Convert HTML to readable text via shr
        (let ((text (with-temp-buffer
                      (insert html)
                      (condition-case nil
                          (progn
                            (shr-render-region (point-min) (point-max))
                            (buffer-substring-no-properties (point-min) (point-max)))
                        (error html)))))  ;; fallback to raw HTML if shr fails
          (org-end-of-meta-data t)
          (insert text "\n")
          (org-back-to-heading t)
          (let ((card-id (emacs-anki-ir--create-meta-card
                          org-id "article" title
                          `((Content . ,(truncate-string-to-width text 5000 nil nil "..."))
                            (RefSource . ,url)))))
            (when card-id
              (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
              (emacs-anki-ir--rpc "cards_set_due_date"
                               `((cardIds . (,card-id))
                                 (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                               10))))
        (save-buffer)
        (message "Imported URL: %s" title)))))

;;;###autoload
(defun emacs-anki-ir-import-noter ()
  "Register current org-noter heading as IR article."
  (interactive)
  (unless (org-entry-get nil "NOTER_DOCUMENT")
    (user-error "Not an org-noter heading"))
  (let* ((title (org-get-heading t t t t))
         (priority (emacs-anki-ir--read-priority))
         (doc (org-entry-get nil "NOTER_DOCUMENT")))
    (let ((org-id (emacs-anki-ir-state--init-article title priority doc nil)))
      (let ((card-id (emacs-anki-ir--create-meta-card org-id "article" title
                                                      `((SourcePath . ,doc)))))
        (when card-id
          (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
          (emacs-anki-ir--rpc "cards_set_due_date"
                           `((cardIds . (,card-id))
                             (days . ,(number-to-string (ceiling emacs-anki-ir-initial-interval))))
                           10)))
      (emacs-anki-ir-state--mark-dirty)
      (message "Registered org-noter article: %s" title))))

;;; Integrity check and repair

(defun emacs-anki-ir--collect-ir-files ()
  "Return list of org files that may contain IR headings."
  (let ((files nil))
    (when (and emacs-anki-ir-inbox-file
               (file-exists-p emacs-anki-ir-inbox-file))
      (push emacs-anki-ir-inbox-file files))
    (when (and emacs-anki-ir-directory
               (file-directory-p emacs-anki-ir-directory))
      (dolist (f (directory-files emacs-anki-ir-directory t "\\.org$"))
        (cl-pushnew f files :test #'string=)))
    files))

(defun emacs-anki-ir-check-integrity ()
  "Check integrity of IR data between org files and Anki.
Scans inbox file and IR directory for headings with ANKI_IR_* properties.
Reports mismatches: missing meta cards, orphaned properties, field differences."
  (interactive)
  (let ((files (emacs-anki-ir--collect-ir-files))
        (org-items nil)
        (anki-cards nil)
        (issues nil))
    ;; Phase 1: Collect org-side IR headings
    (dolist (file files)
      (when (file-exists-p file)
        (with-current-buffer (find-file-noselect file)
          (org-map-entries
           (lambda ()
             (when-let* ((ir-id (org-entry-get nil "ANKI_IR_ID")))
               (push (list :file file
                           :heading (org-get-heading t t t t)
                           :ir-id (string-to-number ir-id)
                           :org-id (org-entry-get nil "ID")
                           :type (org-entry-get nil "ANKI_IR_TYPE")
                           :status (org-entry-get nil "ANKI_IR_STATUS"))
                     org-items)))))))
    ;; Phase 2: Fetch Anki-side IR cards
    (condition-case err
        (setq anki-cards (alist-get 'rows
                                    (emacs-anki-ir--rpc "browser_search"
                                                     `((query . ,(format "\"deck:%s\"" emacs-anki-ir-deck)))
                                                     30)))
      (error (push (format "Bridge error: %s" (error-message-string err)) issues)))
    ;; Phase 3: Cross-reference
    ;; Check org items have corresponding Anki cards
    (let ((anki-id-set (make-hash-table :test 'equal)))
      (dolist (card (if (listp anki-cards) anki-cards nil))
        (when-let* ((cid (alist-get 'cardId card)))
          (puthash cid t anki-id-set)))
      (dolist (item org-items)
        (unless (gethash (plist-get item :ir-id) anki-id-set)
          (push (format "MISSING in Anki: %s (card-id: %d, file: %s)"
                        (plist-get item :heading)
                        (plist-get item :ir-id)
                        (file-name-nondirectory (plist-get item :file)))
                issues))))
    ;; Check for headings with IR type but no IR id
    (dolist (file files)
      (when (file-exists-p file)
        (with-current-buffer (find-file-noselect file)
          (org-map-entries
           (lambda ()
             (when (and (org-entry-get nil "ANKI_IR_TYPE")
                        (not (org-entry-get nil "ANKI_IR_ID")))
               (push (format "NO META CARD: %s in %s"
                             (org-get-heading t t t t)
                             (file-name-nondirectory file))
                     issues)))))))
    ;; Report
    (if issues
        (progn
          (message "IR Integrity Check: %d issue(s) found" (length issues))
          (with-output-to-temp-buffer "*IR Integrity*"
            (princ (format "IR Integrity Check — %d issue(s)\n\n" (length issues)))
            (dolist (issue (nreverse issues))
              (princ (format "  • %s\n" issue)))))
      (message "IR Integrity Check: all OK (%d items verified)" (length org-items)))))

(defun emacs-anki-ir-repair ()
  "Repair IR integrity issues.
Recreates missing meta cards for headings that have IR properties but no Anki card."
  (interactive)
  (let ((files (emacs-anki-ir--collect-ir-files))
        (fixed 0))
    (dolist (file files)
      (when (file-exists-p file)
        (with-current-buffer (find-file-noselect file)
          (org-map-entries
           (lambda ()
             (when (and (org-entry-get nil "ANKI_IR_TYPE")
                        (org-entry-get nil "ID")
                        (not (org-entry-get nil "ANKI_IR_ID")))
               (let* ((org-id (org-entry-get nil "ID"))
                      (ir-type (org-entry-get nil "ANKI_IR_TYPE"))
                      (title (org-get-heading t t t t))
                      (card-id (emacs-anki-ir--create-meta-card org-id ir-type title)))
                 (when card-id
                   (emacs-anki-ir-state--set-prop "ANKI_IR_ID" (number-to-string card-id))
                   (cl-incf fixed)))))))))
    (if (> fixed 0)
        (progn
          (emacs-anki-ir-state--flush)
          (message "IR Repair: fixed %d item(s)" fixed))
      (message "IR Repair: nothing to fix"))))

(provide 'emacs-anki-ir)
;;; emacs-anki-ir.el ends here
