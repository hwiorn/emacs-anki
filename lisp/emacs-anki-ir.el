;;; emacs-anki-ir.el --- Incremental reading for emacs-anki -*- lexical-binding: t; -*-

;;; Commentary:
;; SuperMemo-grade incremental reading where Org stores content/metadata
;; and Anki serves as an invisible SRS scheduling engine.

;;; Code:

(require 'cl-lib)

;;; Configuration

(defcustom emacs-anki-ir-deck "IR"
  "Anki deck name for incremental reading."
  :type 'string :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-priority-step 10
  "Amount to change priority with +/- keys."
  :type 'integer :group 'emacs-anki-ir)

;;; IR Meta Note Type

(defconst emacs-anki-ir-meta-note-type "IR Meta"
  "Name of the Anki note type for IR meta cards.")

(defun emacs-anki-ir--meta-model-spec ()
  "Return IR Meta model specification for provisioning.
Follows existing pattern from `emacs-anki-ovcloze-note-type-spec'."
  `((name . ,emacs-anki-ir-meta-note-type)
    (type . "basic")
    (fields . ("IRType" "Title" "OrgID" "SourcePath" "SourceHash"
               "ParentOrgID" "RefTitle" "RefAuthor" "RefSource"))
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
Uses `note_type_ensure' with spec wrapper, matching existing ovcloze pattern."
  (emacs-anki--rpc "note_type_ensure"
                   `((spec . ,(emacs-anki-ir--meta-model-spec)))
                   20))

;;; Meta card creation helper

(defun emacs-anki-ir--create-meta-card (org-id ir-type title &optional fields-extra)
  "Create an IR meta card in Anki and return the card ID.
ORG-ID is the org-id UUID. IR-TYPE is \"article\" or \"extract\".
TITLE is the display title. FIELDS-EXTRA is an optional alist of additional fields."
  (emacs-anki-ir--ensure-meta-model)
  (let* ((fields `((IRType . ,ir-type)
                   (Title . ,title)
                   (OrgID . ,org-id)))
         (fields (append fields (or fields-extra nil)))
         (result (emacs-anki--rpc "note_create"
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
  later-queue)       ;; cards deferred with "later today"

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
  "Fetch due cards, enrich meta cards with org data, sort, return queue."
  (let ((raw-cards (emacs-anki-ir--fetch-due-cards))
        enriched)
    (dolist (card raw-cards)
      (if (eq (emacs-anki-ir--classify-card card) 'content)
          (push card enriched)
        ;; Meta card: resolve OrgID from fields
        (let* ((fields (alist-get 'fields card))
               (org-id (alist-get 'OrgID fields)))
          (if (not org-id)
              (message "[IR] Skipping card %s: no OrgID" (alist-get 'cardId card))
            (let ((loc (org-id-find org-id)))
              (if (not loc)
                  (message "[IR] Skipping card %s: org-id %s not found" (alist-get 'cardId card) org-id)
                ;; Enrich card with org data
                (let* ((file (car loc))
                       (pos (cdr loc))
                       (priority emacs-anki-ir-default-priority)
                       (ir-type "article")
                       (ir-created "")
                       (review-count 0))
                  (with-current-buffer (find-file-noselect file)
                    (save-excursion
                      (goto-char pos)
                      (let ((p (org-entry-get nil "ANKI_IR_PRIORITY")))
                        (when p (setq priority (string-to-number p))))
                      (let ((t_ (org-entry-get nil "ANKI_IR_TYPE")))
                        (when t_ (setq ir-type t_)))
                      (let ((c (org-entry-get nil "ANKI_IR_CREATED")))
                        (when c (setq ir-created c)))
                      (let ((r (org-entry-get nil "ANKI_IR_REVIEW_COUNT")))
                        (when r (setq review-count (string-to-number r))))))
                  (let ((enriched-card (copy-alist card)))
                    (push (cons 'irPriority priority) enriched-card)
                    (push (cons 'irType ir-type) enriched-card)
                    (push (cons 'irCreated ir-created) enriched-card)
                    (push (cons 'irOrgFile file) enriched-card)
                    (push (cons 'irOrgPoint pos) enriched-card)
                    (push (cons 'irReviewCount review-count) enriched-card)
                    (push enriched-card enriched)))))))))
    (emacs-anki-ir--sort-queue (nreverse enriched))))

;;; Session lifecycle

;;;###autoload
(defun emacs-anki-ir-read ()
  "Start an incremental reading session."
  (interactive)
  (when emacs-anki-ir--session
    (user-error "IR session already active. Use Q to quit first"))
  (message "[IR] Building queue...")
  (let ((queue (emacs-anki-ir--build-queue)))
    (if (null queue)
        (message "[IR] No due cards found.")
      (setq emacs-anki-ir--session
            (make-emacs-anki-ir-session
             :queue queue
             :current-index 0
             :started-at (current-time)
             :stats '(:articles-read 0 :extracts-made 0 :clozes-made 0)
             :later-queue nil))
      (message "[IR] Session started: %d cards" (length queue))
      (emacs-anki-ir--present-card (nth 0 queue)))))

(defun emacs-anki-ir--advance ()
  "Flush dirty buffers, move to next card or end session."
  (emacs-anki-ir-state--flush)
  (let* ((session emacs-anki-ir--session)
         (next-idx (1+ (emacs-anki-ir-session-current-index session)))
         (queue (emacs-anki-ir-session-queue session)))
    (if (< next-idx (length queue))
        (progn
          (setf (emacs-anki-ir-session-current-index session) next-idx)
          (emacs-anki-ir--present-card (nth next-idx queue)))
      ;; Main queue exhausted — check later-queue
      (let ((later (emacs-anki-ir-session-later-queue session)))
        (if later
            (progn
              (setf (emacs-anki-ir-session-queue session) (nreverse later))
              (setf (emacs-anki-ir-session-later-queue session) nil)
              (setf (emacs-anki-ir-session-current-index session) 0)
              (message "[IR] Processing deferred cards...")
              (emacs-anki-ir--present-card
               (nth 0 (emacs-anki-ir-session-queue session))))
          (emacs-anki-ir--end-session))))))

(defun emacs-anki-ir--present-card (card)
  "Present CARD: open source for meta cards, skip content cards for now."
  (let ((session emacs-anki-ir--session))
    (setf (emacs-anki-ir-session-current-card session) card)
    (if (eq (emacs-anki-ir--classify-card card) 'meta)
        ;; Meta card: open the org source and enable reading mode
        (let ((file (alist-get 'irOrgFile card))
              (pos (alist-get 'irOrgPoint card)))
          (if (and file pos)
              (progn
                (let ((buf (find-file-noselect file)))
                  (setf (emacs-anki-ir-session-current-buffer session) buf)
                  (switch-to-buffer buf)
                  (goto-char pos)
                  (org-show-entry)
                  (recenter 0)
                  (emacs-anki-ir-reading-mode 1)))
            (message "[IR] Meta card missing org location, skipping")
            (emacs-anki-ir--advance)))
      ;; Content card: skip for now
      (message "[IR] Content card — will be reviewed after reading phase")
      (emacs-anki-ir--advance))))

(defun emacs-anki-ir--end-session ()
  "Display statistics, flush buffers, clear session."
  (when emacs-anki-ir--session
    ;; Disable reading mode in current buffer if active
    (when emacs-anki-ir-reading-mode
      (emacs-anki-ir-reading-mode -1))
    (emacs-anki-ir-state--flush)
    (let* ((session emacs-anki-ir--session)
           (elapsed (float-time (time-subtract (current-time)
                                               (emacs-anki-ir-session-started-at session))))
           (stats (emacs-anki-ir-session-stats session))
           (total (length (emacs-anki-ir-session-queue session))))
      (message "[IR] Session complete: %d cards in %.0f min | articles:%d extracts:%d clozes:%d"
               total (/ elapsed 60.0)
               (or (plist-get stats :articles-read) 0)
               (or (plist-get stats :extracts-made) 0)
               (or (plist-get stats :clozes-made) 0)))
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
           (count (or (alist-get 'irReviewCount card) 0)))
      (format " [IR] %s %d/%d | P:%s | Read #%s "
              (capitalize ir-type) idx total priority count))))

;;; Reading minor mode

(defvar emacs-anki-ir-reading-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "e") #'emacs-anki-ir-extract)
    (define-key map (kbd "E") #'emacs-anki-ir-extract-scheduled)
    (define-key map (kbd "c") #'emacs-anki-ir-cloze)
    (define-key map (kbd "q") #'emacs-anki-ir-qa)
    (define-key map (kbd "h") #'emacs-anki-ir-highlight)
    (define-key map (kbd "x") #'emacs-anki-ir-ignore)
    (define-key map (kbd "g") #'emacs-anki-ir-good)
    (define-key map (kbd "a") #'emacs-anki-ir-again)
    (define-key map (kbd "l") #'emacs-anki-ir-later-today)
    (define-key map (kbd "D") #'emacs-anki-ir-done)
    (define-key map (kbd "d") #'emacs-anki-ir-dismiss)
    (define-key map (kbd "p") #'emacs-anki-ir-postpone)
    (define-key map (kbd "s") #'emacs-anki-ir-split)
    (define-key map (kbd "+") #'emacs-anki-ir-priority-up)
    (define-key map (kbd "-") #'emacs-anki-ir-priority-down)
    (define-key map (kbd "r") #'emacs-anki-ir-read-point)
    (define-key map (kbd "R") #'emacs-anki-ir-read-point-clear)
    (define-key map (kbd "o") #'emacs-anki-ir-open-source)
    (define-key map (kbd "t") #'emacs-anki-ir-locate-children)
    (define-key map (kbd "i") #'emacs-anki-ir-info)
    (define-key map (kbd "n") #'emacs-anki-ir-next)
    (define-key map (kbd "N") #'emacs-anki-ir-previous)
    (define-key map (kbd "?") #'emacs-anki-ir-help)
    (define-key map (kbd "Q") #'emacs-anki-ir-quit)
    map))

(define-minor-mode emacs-anki-ir-reading-mode
  "Minor mode for IR reading session."
  :lighter " IR"
  :keymap emacs-anki-ir-reading-mode-map
  (if emacs-anki-ir-reading-mode
      (setq header-line-format (emacs-anki-ir--header-line))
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
      (emacs-anki--rpc "cards_set_due_date"
                       `((cardIds . (,(alist-get 'cardId card)))
                         (due . ,(format "+%dd" (ceiling new-interval))))
                       10))
    (emacs-anki-ir-state--mark-dirty)
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-again ()
  "Grade Again: short interval, advance."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (let ((again-days (emacs-anki-ir-state--record-again)))
      (emacs-anki--rpc "cards_set_due_date"
                       `((cardIds . (,(alist-get 'cardId card)))
                         (due . ,(format "+%dd" again-days)))
                       10))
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
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (emacs-anki-ir-state--set-status "done")
    (emacs-anki--rpc "cards_suspend" `((cardIds . (,(alist-get 'cardId card)))) 10)
    (emacs-anki-ir-state--mark-dirty)
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-dismiss ()
  "Dismiss: suspend meta card, no further value."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session)))
    (emacs-anki-ir-state--set-status "dismissed")
    (emacs-anki--rpc "cards_suspend" `((cardIds . (,(alist-get 'cardId card)))) 10)
    (emacs-anki-ir-state--mark-dirty)
    (emacs-anki-ir--advance)))

(defun emacs-anki-ir-postpone ()
  "Postpone to future date."
  (interactive)
  (when-let* ((session emacs-anki-ir--session)
              (card (emacs-anki-ir-session-current-card session))
              (days (read-number "Postpone days: " 30)))
    (emacs-anki--rpc "cards_set_due_date"
                     `((cardIds . (,(alist-get 'cardId card)))
                       (due . ,(format "+%dd" days)))
                     10)
    (emacs-anki-ir--advance)))

;;; Navigation & utility stubs (to be implemented in Task 7)

(defun emacs-anki-ir-extract ()
  "Extract region as child. (Not yet implemented.)"
  (interactive)
  (message "[IR] Extract: not yet implemented"))

(defun emacs-anki-ir-extract-scheduled ()
  "Extract with scheduled review. (Not yet implemented.)"
  (interactive)
  (message "[IR] Extract-scheduled: not yet implemented"))

(defun emacs-anki-ir-cloze ()
  "Create cloze from region. (Not yet implemented.)"
  (interactive)
  (message "[IR] Cloze: not yet implemented"))

(defun emacs-anki-ir-qa ()
  "Create Q&A card from region. (Not yet implemented.)"
  (interactive)
  (message "[IR] Q&A: not yet implemented"))

(defun emacs-anki-ir-highlight ()
  "Highlight region. (Not yet implemented.)"
  (interactive)
  (message "[IR] Highlight: not yet implemented"))

(defun emacs-anki-ir-ignore ()
  "Mark region as ignored. (Not yet implemented.)"
  (interactive)
  (message "[IR] Ignore: not yet implemented"))

(defun emacs-anki-ir-split ()
  "Split article at point. (Not yet implemented.)"
  (interactive)
  (message "[IR] Split: not yet implemented"))

(defun emacs-anki-ir-read-point ()
  "Set read point at current position. (Not yet implemented.)"
  (interactive)
  (message "[IR] Read-point: not yet implemented"))

(defun emacs-anki-ir-read-point-clear ()
  "Clear read point. (Not yet implemented.)"
  (interactive)
  (message "[IR] Read-point-clear: not yet implemented"))

(defun emacs-anki-ir-open-source ()
  "Open original source. (Not yet implemented.)"
  (interactive)
  (message "[IR] Open-source: not yet implemented"))

(defun emacs-anki-ir-locate-children ()
  "Show child extracts. (Not yet implemented.)"
  (interactive)
  (message "[IR] Locate-children: not yet implemented"))

(defun emacs-anki-ir-info ()
  "Show card info. (Not yet implemented.)"
  (interactive)
  (message "[IR] Info: not yet implemented"))

(defun emacs-anki-ir-next ()
  "Jump to next card without grading. (Not yet implemented.)"
  (interactive)
  (message "[IR] Next: not yet implemented"))

(defun emacs-anki-ir-previous ()
  "Jump to previous card. (Not yet implemented.)"
  (interactive)
  (message "[IR] Previous: not yet implemented"))

(defun emacs-anki-ir-help ()
  "Show IR keybinding help. (Not yet implemented.)"
  (interactive)
  (message "[IR] Help: not yet implemented"))

(defun emacs-anki-ir-quit ()
  "Quit the current IR session."
  (interactive)
  (emacs-anki-ir--end-session))

(defun emacs-anki-ir-priority-up ()
  "Increase priority (lower number). (Not yet implemented.)"
  (interactive)
  (message "[IR] Priority-up: not yet implemented"))

(defun emacs-anki-ir-priority-down ()
  "Decrease priority (higher number). (Not yet implemented.)"
  (interactive)
  (message "[IR] Priority-down: not yet implemented"))

(provide 'emacs-anki-ir)
;;; emacs-anki-ir.el ends here
