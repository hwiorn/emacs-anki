;;; emacs-anki-ux.el --- Evil bindings, context actions, and Org sync check -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Adds three UX layers to `emacs-anki':
;; 1. Org document sync check (`emacs-anki-org-sync-check') comparing headings
;;    in the current Org buffer against Anki via batched `notes_info'.
;; 2. Evil-mode integration for `tabulated-list-mode' buffers (Decks, Browser)
;;    and Study/Home/Stats/Sync/Mindmap/Palace/IR/LWT views, programmatically
;;    mirroring every real keymap binding while preserving Evil navigation
;;    (`j'/`k'/`gg'/`G'/`gr'/`:') and handling lazy-loaded modules safely.
;; 3. Context-aware actions via both Emacs `context-menu-mode' (right click)
;;    and terminal-friendly keyboard dispatch (`emacs-anki-context-actions',
;;    bound to `a').

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'emacs-anki-backend)

(declare-function evil-define-key* "evil-core" (state keymap key def &rest bindings))
(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-normalize-keymaps "evil-core" (&optional state))
(declare-function emacs-anki--rpc "emacs-anki" (api &optional args timeout))
(declare-function emacs-anki-decks "emacs-anki" ())
(declare-function emacs-anki-decks-open-detail "emacs-anki" ())
(declare-function emacs-anki-decks-browse "emacs-anki" ())
(declare-function emacs-anki-decks-toggle-subtree "emacs-anki" ())
(declare-function emacs-anki-decks-collapse-all "emacs-anki" ())
(declare-function emacs-anki-decks-expand-all "emacs-anki" ())
(declare-function emacs-anki-decks-create "emacs-anki" ())
(declare-function emacs-anki-decks-custom-study "emacs-anki" ())
(declare-function emacs-anki-refresh "emacs-anki" ())
(declare-function emacs-anki-browser "emacs-anki" (&optional query))
(declare-function emacs-anki-browser-open-card "emacs-anki" ())
(declare-function emacs-anki-browser-search "emacs-anki" ())
(declare-function emacs-anki-browser-tags-add "emacs-anki" ())
(declare-function emacs-anki-browser-tags-remove "emacs-anki" ())
(declare-function emacs-anki-browser-set-flag "emacs-anki" ())
(declare-function emacs-anki-browser-suspend-card "emacs-anki" ())
(declare-function emacs-anki-browser-unsuspend-card "emacs-anki" ())
(declare-function emacs-anki-browser-bury-card "emacs-anki" ())
(declare-function emacs-anki-browser-unbury-card "emacs-anki" ())
(declare-function emacs-anki-browser-forget-card "emacs-anki" ())
(declare-function emacs-anki-browser-reschedule-card "emacs-anki" ())
(declare-function emacs-anki-browser-set-due-date "emacs-anki" ())
(declare-function emacs-anki-browser-study-selected "emacs-anki" ())
(declare-function emacs-anki-open-org-note "emacs-anki" ())
(declare-function emacs-anki-study "emacs-anki" (&optional deck))
(declare-function emacs-anki-study-show-answer "emacs-anki" ())
(declare-function emacs-anki-study-answer-again "emacs-anki" ())
(declare-function emacs-anki-study-answer-hard "emacs-anki" ())
(declare-function emacs-anki-study-answer-good "emacs-anki" ())
(declare-function emacs-anki-study-answer-easy "emacs-anki" ())
(declare-function emacs-anki-study-undo "emacs-anki" ())
(declare-function emacs-anki-study-type-answer "emacs-anki" ())
(declare-function emacs-anki-stop-audio "emacs-anki" ())
(declare-function emacs-anki-study-bury-card "emacs-anki" ())
(declare-function emacs-anki-study-suspend-card "emacs-anki" ())
(declare-function emacs-anki-study-set-flag "emacs-anki" ())
(declare-function emacs-anki-study-layout-menu "emacs-anki" ())
(declare-function emacs-anki-study-customize-style "emacs-anki" (&optional preset))
(declare-function emacs-anki-stats "emacs-anki" ())
(declare-function emacs-anki-sync "emacs-anki" ())
(declare-function emacs-anki-home "emacs-anki" ())
(declare-function emacs-anki-settings "emacs-anki" ())
(declare-function emacs-anki-mindmap-open "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-action-at-point "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-browse-at-point "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-toggle-grouping "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-filter "emacs-anki-mindmap" (deck-prefix))
(declare-function emacs-anki-mindmap-clear-filter "emacs-anki-mindmap" ())
(declare-function emacs-anki-mindmap-export-svg "emacs-anki-mindmap" (outfile))
(declare-function emacs-anki-mindmap-refresh "emacs-anki-mindmap" ())
(declare-function emacs-anki-image-occlusion-create "emacs-anki-image-occlusion" ())
(declare-function emacs-anki-palace-open "emacs-anki-palace" (palace-name))
(declare-function emacs-anki-palace-create "emacs-anki-palace" (palace-name setting loci-csv &optional deck))
(declare-function emacs-anki-palace-toggle-walk-mode "emacs-anki-palace" ())
(declare-function emacs-anki-palace-reveal-at-point "emacs-anki-palace" ())
(declare-function emacs-anki-palace-open-locus-at-point "emacs-anki-palace" ())
(declare-function emacs-anki-palace-bind-at-point "emacs-anki-palace" ())
(declare-function emacs-anki-palace-unbind-at-point "emacs-anki-palace" ())
(declare-function emacs-anki-palace-add-locus "emacs-anki-palace" (locus-name &optional deck))
(declare-function emacs-anki-palace-browse "emacs-anki-palace" ())
(declare-function emacs-anki-palace-next-locus "emacs-anki-palace" ())
(declare-function emacs-anki-palace-prev-locus "emacs-anki-palace" ())
(declare-function emacs-anki-palace-refresh "emacs-anki-palace" ())
(declare-function emacs-anki-lwt-highlight-buffer "emacs-anki-lwt" ())
(declare-function emacs-anki-lwt-clear-highlights "emacs-anki-lwt" ())
(declare-function emacs-anki-org-push-buffer "emacs-anki" ())
(declare-function emacs-anki-org-push-subtree "emacs-anki" ())
(declare-function emacs-anki-org-sync-buffer-async "emacs-anki" ())
(declare-function emacs-anki-org-sync-dir "emacs-anki" (directory &optional sync))
(declare-function emacs-anki-org-import-notes-async "emacs-anki" ())

(defvar emacs-anki-mode-map)
(defvar emacs-anki-decks-mode-map)
(defvar emacs-anki-browser-mode-map)
(defvar emacs-anki-study-mode-map)
(defvar emacs-anki-stats-mode-map)
(defvar emacs-anki-sync-mode-map)
(defvar emacs-anki-ir-dashboard-mode-map)
(defvar emacs-anki-mindmap-mode-map)
(defvar emacs-anki-palace-mode-map)
(defvar emacs-anki-lwt-lookup-mode-map)
(defvar emacs-anki--study-show-back)

(defcustom emacs-anki-ux-enable-context-menu t
  "When non-nil, register `emacs-anki-ux-context-menu' in `context-menu-functions'."
  :type 'boolean
  :group 'emacs-anki)

;;; 1. Org Document Sync Check

(defun emacs-anki-org-sync-check--collect-entries ()
  "Scan the current Org buffer for entries with `ANKI_DECK' or `ANKI_NOTE_ID'.
Returns a list of plists (:heading :pos :note-id :deck :note-type)."
  (let (entries)
    (save-excursion
      (goto-char (point-min))
      (org-map-entries
       (lambda ()
         (let ((nid-str (org-entry-get (point) "ANKI_NOTE_ID"))
               (deck (org-entry-get (point) "ANKI_DECK"))
               (ntype (org-entry-get (point) "ANKI_NOTE_TYPE")))
           (when (or nid-str deck ntype)
             (push (list :heading (org-get-heading t t t t)
                         :pos (point)
                         :note-id (when (and nid-str (string-match-p "\\`[0-9]+\\'" (string-trim nid-str)))
                                    (string-to-number (string-trim nid-str)))
                         :deck (or deck "")
                         :note-type (or ntype "Basic"))
                   entries))))))
    (nreverse entries)))

(defun emacs-anki-org-sync-check-buffer (&optional buffer)
  "Check sync status of all Anki headings in BUFFER (default: current buffer).
Returns an alist of `total', `synced', `unpushed', `missing', and `items'."
  (with-current-buffer (or buffer (current-buffer))
    (unless (derived-mode-p 'org-mode)
      (user-error "Not an Org buffer: %s" (buffer-name)))
    (let* ((entries (emacs-anki-org-sync-check--collect-entries))
           (note-ids (delq nil (mapcar (lambda (e) (plist-get e :note-id)) entries)))
           (remote-rows (if note-ids
                            (emacs-anki--rpc "notes_info" `((notes . ,note-ids)) 20)
                          nil))
           (remote-map (make-hash-table :test 'eql))
           (synced 0)
           (unpushed 0)
           (missing 0)
           (items nil))
      (dolist (row remote-rows)
        (when (and (listp row) (alist-get 'noteId row))
          (puthash (alist-get 'noteId row) row remote-map)))
      (dolist (entry entries)
        (let* ((nid (plist-get entry :note-id))
               (status (cond
                        ((null nid)
                         (cl-incf unpushed)
                         'unpushed)
                        ((gethash nid remote-map)
                         (cl-incf synced)
                         'synced)
                        (t
                         (cl-incf missing)
                         'missing-remote))))
          (push (append entry (list :status status)) items)))
      `((total . ,(length entries))
        (synced . ,synced)
        (unpushed . ,unpushed)
        (missing . ,missing)
        (items . ,(nreverse items))))))

;;;###autoload
(defun emacs-anki-org-sync-check ()
  "Check the current Org document's Anki sync status and display a summary buffer."
  (interactive)
  (let* ((src-buf (current-buffer))
         (report (emacs-anki-org-sync-check-buffer src-buf))
         (out (get-buffer-create "*emacs-anki-org-sync-check*")))
    (with-current-buffer out
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "Org Sync Check: %s\n" (buffer-name src-buf)))
        (insert (make-string 60 ?=) "\n")
        (insert (format "Total: %d  |  Synced: %d  |  Unpushed: %d  |  Missing in Anki: %d\n\n"
                        (alist-get 'total report)
                        (alist-get 'synced report)
                        (alist-get 'unpushed report)
                        (alist-get 'missing report)))
        (dolist (item (alist-get 'items report))
          (let ((status (plist-get item :status))
                (pos (plist-get item :pos))
                (heading (plist-get item :heading))
                (nid (plist-get item :note-id)))
            (insert-text-button
             (format "[%-14s] %s%s\n"
                     (upcase (symbol-name status))
                     heading
                     (if nid (format " (note:%d)" nid) ""))
             'action (lambda (_btn)
                       (when (buffer-live-p src-buf)
                         (pop-to-buffer src-buf)
                         (goto-char pos)))
             'follow-link t))))
      (special-mode)
      (goto-char (point-min)))
    (pop-to-buffer out)
    report))

;;; 2. Context Actions (Keyboard + Mouse `context-menu-mode')

(defun emacs-anki-ux--browser-current-card-id ()
  "Return the card ID at point in `*emacs-anki-browser*', or nil."
  (when (derived-mode-p 'emacs-anki-browser-mode)
    (let ((id (tabulated-list-get-id)))
      (cond ((integerp id) id)
            ((and (stringp id) (string-match-p "\\`[0-9]+\\'" id))
             (string-to-number id))
            (t nil)))))

(defun emacs-anki-ux-browser-copy-card-id ()
  "Copy the card ID at point in the browser to the kill ring."
  (interactive)
  (let ((cid (emacs-anki-ux--browser-current-card-id)))
    (unless cid (user-error "No card at point"))
    (kill-new (number-to-string cid))
    (message "Copied Card ID: %d" cid)))

(defun emacs-anki-ux-context-action-specs ()
  "Return context-aware action specs `(LABEL . COMMAND)' for the current buffer.
Every COMMAND listed here is a real interactive command."
  (cond
   ((derived-mode-p 'emacs-anki-decks-mode)
    '(("Open / Study Deck" . emacs-anki-decks-open-detail)
      ("Browse Deck" . emacs-anki-decks-browse)
      ("Toggle Subdeck Collapse" . emacs-anki-decks-toggle-subtree)
      ("Expand All Subdecks" . emacs-anki-decks-expand-all)
      ("Collapse All Subdecks" . emacs-anki-decks-collapse-all)
      ("Create Deck / Subdeck" . emacs-anki-decks-create)
      ("Custom Study" . emacs-anki-decks-custom-study)
      ("Refresh Decks" . emacs-anki-refresh)
      ("Statistics" . emacs-anki-stats)
      ("Sync Collection" . emacs-anki-sync)
      ("Mindmap" . emacs-anki-mindmap-open)
      ("Open Memory Palace" . emacs-anki-palace-open)
      ("Create Image Occlusion" . emacs-anki-image-occlusion-create)
      ("Dashboard Home" . emacs-anki-home)
      ("Settings" . emacs-anki-settings)))
   ((derived-mode-p 'emacs-anki-browser-mode)
    '(("Open Card Detail" . emacs-anki-browser-open-card)
      ("Open Org Note" . emacs-anki-open-org-note)
      ("Search Browser" . emacs-anki-browser-search)
      ("Study Selected Cards" . emacs-anki-browser-study-selected)
      ("Copy Card ID" . emacs-anki-ux-browser-copy-card-id)
      ("Set Flag (0-7)" . emacs-anki-browser-set-flag)
      ("Add Tags" . emacs-anki-browser-tags-add)
      ("Remove Tags" . emacs-anki-browser-tags-remove)
      ("Suspend Card" . emacs-anki-browser-suspend-card)
      ("Unsuspend Card" . emacs-anki-browser-unsuspend-card)
      ("Bury Card" . emacs-anki-browser-bury-card)
      ("Unbury Card" . emacs-anki-browser-unbury-card)
      ("Set Due Date" . emacs-anki-browser-set-due-date)
      ("Reschedule Card" . emacs-anki-browser-reschedule-card)
      ("Forget / Reset Card" . emacs-anki-browser-forget-card)
      ("Refresh Browser" . emacs-anki-refresh)))
   ((derived-mode-p 'emacs-anki-study-mode)
    (append
     (if (and (boundp 'emacs-anki--study-show-back) emacs-anki--study-show-back)
         '(("Rate: Again (1)" . emacs-anki-study-answer-again)
           ("Rate: Hard (2)" . emacs-anki-study-answer-hard)
           ("Rate: Good (3)" . emacs-anki-study-answer-good)
           ("Rate: Easy (4)" . emacs-anki-study-answer-easy))
       '(("Show Answer" . emacs-anki-study-show-answer)))
     '(("Undo Last Answer" . emacs-anki-study-undo)
       ("Type Answer" . emacs-anki-study-type-answer)
       ("Stop Audio" . emacs-anki-stop-audio)
       ("Open Org Note" . emacs-anki-open-org-note)
       ("Set Flag (0-7)" . emacs-anki-study-set-flag)
       ("Bury Card" . emacs-anki-study-bury-card)
       ("Suspend Card" . emacs-anki-study-suspend-card)
       ("Switch Study Layout" . emacs-anki-study-layout-menu)
       ("Customize Study UI Style" . emacs-anki-study-customize-style)
       ("Back to Decks" . emacs-anki-decks))))
   ((derived-mode-p 'emacs-anki-mindmap-mode)
    '(("Study Deck / Open Note" . emacs-anki-mindmap-action-at-point)
      ("Browse Deck / Tag" . emacs-anki-mindmap-browse-at-point)
      ("Toggle Grouping (Deck / Tag)" . emacs-anki-mindmap-toggle-grouping)
      ("Filter by Deck Prefix" . emacs-anki-mindmap-filter)
      ("Clear Filter" . emacs-anki-mindmap-clear-filter)
      ("Export Styled SVG" . emacs-anki-mindmap-export-svg)
      ("Refresh Mindmap" . emacs-anki-mindmap-refresh)
      ("Back to Decks" . emacs-anki-decks)))
   ((derived-mode-p 'emacs-anki-palace-mode)
    '(("Toggle Walk/Recall Quiz Mode" . emacs-anki-palace-toggle-walk-mode)
      ("Reveal Locus at Point" . emacs-anki-palace-reveal-at-point)
      ("Open Locus in Browser" . emacs-anki-palace-open-locus-at-point)
      ("Bind Item at Locus" . emacs-anki-palace-bind-at-point)
      ("Clear / Unbind Locus" . emacs-anki-palace-unbind-at-point)
      ("Add New Locus" . emacs-anki-palace-add-locus)
      ("Browse Whole Palace" . emacs-anki-palace-browse)
      ("Next Locus" . emacs-anki-palace-next-locus)
      ("Previous Locus" . emacs-anki-palace-prev-locus)
      ("Refresh Palace" . emacs-anki-palace-refresh)
      ("Back to Decks" . emacs-anki-decks)))
   ((derived-mode-p 'org-mode)
    '(("Check Org Sync Status" . emacs-anki-org-sync-check)
      ("Sync Buffer to Anki (Async)" . emacs-anki-org-sync-buffer-async)
      ("Sync Directory to Anki (Async)" . emacs-anki-org-sync-dir)
      ("Push Buffer to Anki" . emacs-anki-org-push-buffer)
      ("Push Subtree to Anki" . emacs-anki-org-push-subtree)
      ("Import Notes from Anki (Async)" . emacs-anki-org-import-notes-async)
      ("LWT Highlight Vocabulary" . emacs-anki-lwt-highlight-buffer)
      ("LWT Clear Highlights" . emacs-anki-lwt-clear-highlights)
      ("Create Image Occlusion" . emacs-anki-image-occlusion-create)
      ("Create Memory Palace" . emacs-anki-palace-create)
      ("Open Memory Palace" . emacs-anki-palace-open)
      ("Open Decks" . emacs-anki-decks)
      ("Open Card Browser" . emacs-anki-browser)))
   (t
    '(("Open Decks" . emacs-anki-decks)
      ("Open Dashboard Home" . emacs-anki-home)
      ("Open Card Browser" . emacs-anki-browser)
      ("Mindmap" . emacs-anki-mindmap-open)
      ("Open Memory Palace" . emacs-anki-palace-open)
      ("Create Image Occlusion" . emacs-anki-image-occlusion-create)
      ("Statistics" . emacs-anki-stats)
      ("Sync Collection" . emacs-anki-sync)
      ("Settings" . emacs-anki-settings)))))

;;;###autoload
(defun emacs-anki-context-actions ()
  "Prompt for and run a context-aware `emacs-anki' action for the current buffer."
  (interactive)
  (let* ((specs (emacs-anki-ux-context-action-specs))
         (choice (completing-read "Anki action: " (mapcar #'car specs) nil t))
         (cmd (cdr (assoc choice specs))))
    (when (commandp cmd)
      (call-interactively cmd))))

(defun emacs-anki-ux-context-menu (menu _click)
  "Populate Emacs `context-menu-mode' MENU with `emacs-anki' actions."
  (let ((specs (emacs-anki-ux-context-action-specs)))
    (when specs
      (define-key-after menu [emacs-anki-sep] menu-bar-separator)
      (let ((sub (make-sparse-keymap "Emacs Anki")))
        (dolist (spec specs)
          (define-key-after sub
            (vector (intern (format "emacs-anki-ctx-%s" (cdr spec))))
            `(menu-item ,(car spec) ,(cdr spec))))
        (define-key-after menu [emacs-anki-submenu]
          `(menu-item "Emacs Anki" ,sub)))))
  menu)

(defun emacs-anki-ux--install-context-menu ()
  "Attach `emacs-anki-ux-context-menu' locally to `context-menu-functions'."
  (when (and emacs-anki-ux-enable-context-menu
             (boundp 'context-menu-functions))
    (add-hook 'context-menu-functions #'emacs-anki-ux-context-menu nil t)))

;;; 3. Evil-Mode Compatibility for ALL Tabulated & Anki Modes

(defconst emacs-anki-ux--evil-reserved-keys
  '("j" "k" "g" "G" ":" "C-d" "C-u" "C-f" "C-b" "v" "V")
  "Evil navigation/visual keys preserved in non-study modes unless overridden.")

(defconst emacs-anki-ux--evil-mode-maps
  '((emacs-anki-mode . emacs-anki-mode-map)
    (emacs-anki-decks-mode . emacs-anki-decks-mode-map)
    (emacs-anki-deck-mode . emacs-anki-deck-mode-map)
    (emacs-anki-browser-mode . emacs-anki-browser-mode-map)
    (emacs-anki-card-mode . emacs-anki-card-mode-map)
    (emacs-anki-study-mode . emacs-anki-study-mode-map)
    (emacs-anki-stats-mode . emacs-anki-stats-mode-map)
    (emacs-anki-sync-mode . emacs-anki-sync-mode-map)
    (emacs-anki-plugins-mode . emacs-anki-plugins-mode-map)
    (emacs-anki-mindmap-mode . emacs-anki-mindmap-mode-map)
    (emacs-anki-palace-mode . emacs-anki-palace-mode-map)
    (emacs-anki-ir-dashboard-mode . emacs-anki-ir-dashboard-mode-map)
    (emacs-anki-lwt-lookup-mode . emacs-anki-lwt-lookup-mode-map)
    (emacs-anki-io-editor-mode . emacs-anki-io-editor-mode-map))
  "Alist of `(MAJOR-MODE . KEYMAP-SYMBOL)' mirrored into Evil normal/motion state.")

(defun emacs-anki-ux--evil-skip-key-p (kdesc)
  "Return non-nil when key description KDESC is a non-keyboard event to skip."
  (or (string-prefix-p "<mouse-" kdesc)
      (string-prefix-p "<down-mouse-" kdesc)
      (string-prefix-p "<drag-mouse-" kdesc)
      (string-prefix-p "<double-mouse-" kdesc)
      (string-prefix-p "<triple-mouse-" kdesc)
      (string-prefix-p "<wheel-" kdesc)
      (member kdesc '("<mouse-movement>" "<menu-bar>" "<tool-bar>"
                      "<header-line>" "<mode-line>" "<remap>"))))

(defun emacs-anki-ux--bind-evil-map (mode map-sym)
  "Configure Evil normal/motion bindings for MODE from MAP-SYM.
Mirrors every real `emacs-anki' command in MAP-SYM while preserving Evil
navigation (`j', `k', `gg', `G', `:') and mapping `gr' to the mode's `g'
refresh command."
  (when (and (featurep 'evil) (boundp map-sym))
    (let* ((map (symbol-value map-sym))
           (reserved (cond
                      ((eq mode 'emacs-anki-io-editor-mode)
                       '("j" "k" ":"))
                      ((memq mode '(emacs-anki-study-mode emacs-anki-mindmap-mode))
                       '("j" "k" "g" ":" "C-d" "C-u" "C-f" "C-b"))
                      (t emacs-anki-ux--evil-reserved-keys)))
           (refresh-cmd (and (not (eq mode 'emacs-anki-io-editor-mode))
                             (lookup-key map (kbd "g"))))
           (own-q (lookup-key map (kbd "q")))
           (bindings nil))
      (evil-set-initial-state mode 'normal)
      ;; Mirror direct own bindings from MAP (skipping inherited parent maps)
      (map-keymap
       (lambda (ev def)
         (when (and (symbolp def) (fboundp def)
                    (not (memq def '(digit-argument negative-argument
                                     previous-line next-line))))
           (let ((kdesc (key-description (vector ev))))
             (unless (or (member kdesc reserved)
                         (emacs-anki-ux--evil-skip-key-p kdesc))
               (push def bindings)
               (push (vector ev) bindings)))))
       map)
      ;; Always bind `gr' to refresh if the mode defines `g'
      (when (and (symbolp refresh-cmd) (fboundp refresh-cmd))
        (push refresh-cmd bindings)
        (push (kbd "gr") bindings))
      ;; Bind `q' to `quit-window' unless the mode already defines its own `q'
      (unless (and (symbolp own-q) (fboundp own-q) (not (eq own-q #'quit-window)))
        (push #'quit-window bindings)
        (push (kbd "q") bindings))
      (when bindings
        (apply #'evil-define-key* '(normal motion) map bindings)
        (when (fboundp 'evil-normalize-keymaps)
          (evil-normalize-keymaps))))))

(defun emacs-anki-ux--bind-evil-minor-modes ()
  "Bind Evil normal/motion keys for `emacs-anki' minor modes that shadow Evil."
  (when (and (featurep 'evil)
             (boundp 'emacs-anki-ir-reading-mode-map)
             (fboundp 'emacs-anki-ir-menu))
    (evil-define-key* '(normal motion)
                      (symbol-value 'emacs-anki-ir-reading-mode-map)
                      (kbd "`") #'emacs-anki-ir-menu)
    (when (fboundp 'evil-normalize-keymaps)
      (evil-normalize-keymaps))))

(defun emacs-anki-ux-setup-evil ()
  "Configure Evil normal/motion state bindings for every loaded `emacs-anki' mode."
  (when (featurep 'evil)
    (dolist (pair emacs-anki-ux--evil-mode-maps)
      (emacs-anki-ux--bind-evil-map (car pair) (cdr pair)))
    (emacs-anki-ux--bind-evil-minor-modes)))

(defun emacs-anki-ux-install ()
  "Wire context menus, keyboard context-action bindings, and Evil hooks."
  (dolist (hook '(emacs-anki-mode-hook
                  emacs-anki-decks-mode-hook
                  emacs-anki-browser-mode-hook
                  emacs-anki-study-mode-hook
                  org-mode-hook))
    (add-hook hook #'emacs-anki-ux--install-context-menu))
  (when (boundp 'emacs-anki-mode-map)
    (define-key emacs-anki-mode-map (kbd "a") #'emacs-anki-context-actions))
  (when (boundp 'emacs-anki-decks-mode-map)
    (define-key emacs-anki-decks-mode-map (kbd "a") #'emacs-anki-context-actions))
  (when (boundp 'emacs-anki-browser-mode-map)
    (define-key emacs-anki-browser-mode-map (kbd "a") #'emacs-anki-context-actions))
  (when (boundp 'emacs-anki-study-mode-map)
    (define-key emacs-anki-study-mode-map (kbd "V") #'emacs-anki-study-customize-style)
    (define-key emacs-anki-study-mode-map (kbd "C-c .") #'emacs-anki-context-actions))
  ;; Bind Evil both when Evil loads after us AND when lazy modules load after Evil
  (with-eval-after-load 'evil
    (emacs-anki-ux-setup-evil))
  (dolist (mod-pair '((emacs-anki-mindmap emacs-anki-mindmap-mode . emacs-anki-mindmap-mode-map)
                      (emacs-anki-palace emacs-anki-palace-mode . emacs-anki-palace-mode-map)
                      (emacs-anki-ir-dashboard emacs-anki-ir-dashboard-mode . emacs-anki-ir-dashboard-mode-map)
                      (emacs-anki-lwt emacs-anki-lwt-lookup-mode . emacs-anki-lwt-lookup-mode-map)
                      (emacs-anki-io-editor emacs-anki-io-editor-mode . emacs-anki-io-editor-mode-map)))
    (let ((feat (nth 0 mod-pair))
          (mode (nth 1 mod-pair))
          (map-sym (cddr mod-pair)))
      (with-eval-after-load feat
        (emacs-anki-ux--bind-evil-map mode map-sym))))
  (with-eval-after-load 'emacs-anki-ir
    (emacs-anki-ux--bind-evil-minor-modes)))

(provide 'emacs-anki-ux)
;;; emacs-anki-ux.el ends here
