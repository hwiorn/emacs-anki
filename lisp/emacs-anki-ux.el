;;; emacs-anki-ux.el --- Evil bindings, context actions, and Org sync check -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Adds three UX layers to `emacs-anki':
;; 1. Org document sync check (`emacs-anki-org-sync-check') comparing headings
;;    in the current Org buffer against Anki via batched `notes_info'.
;; 2. Evil-mode integration for `tabulated-list-mode' buffers (Decks, Browser)
;;    and Study/Home/Stats/Sync/IR views, preserving `j'/`k' navigation while
;;    keeping all `emacs-anki' action keys active in normal/motion state.
;; 3. Context-aware actions via both Emacs `context-menu-mode' (right click)
;;    and terminal-friendly keyboard dispatch (`emacs-anki-context-actions',
;;    bound to `a').

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'emacs-anki-backend)

(declare-function evil-define-key* "evil-core" (state keymap key def &rest bindings))
(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function emacs-anki--rpc "emacs-anki" (api &optional args timeout))
(declare-function emacs-anki-decks "emacs-anki" ())
(declare-function emacs-anki-decks-start-study "emacs-anki" ())
(declare-function emacs-anki-decks-toggle-collapse "emacs-anki" ())
(declare-function emacs-anki-decks-browse-deck "emacs-anki" ())
(declare-function emacs-anki-decks-create-deck "emacs-anki" (&optional name))
(declare-function emacs-anki-decks-refresh "emacs-anki" ())
(declare-function emacs-anki-browser "emacs-anki" (&optional query))
(declare-function emacs-anki-browser-open-card "emacs-anki" ())
(declare-function emacs-anki-browser-edit-note "emacs-anki" ())
(declare-function emacs-anki-browser-refresh "emacs-anki" ())
(declare-function emacs-anki-browser-add-tags "emacs-anki" ())
(declare-function emacs-anki-browser-remove-tags "emacs-anki" ())
(declare-function emacs-anki-browser-suspend "emacs-anki" ())
(declare-function emacs-anki-browser-unsuspend "emacs-anki" ())
(declare-function emacs-anki-browser-bury "emacs-anki" ())
(declare-function emacs-anki-browser-unbury "emacs-anki" ())
(declare-function emacs-anki-browser-forget "emacs-anki" ())
(declare-function emacs-anki-browser-reschedule "emacs-anki" ())
(declare-function emacs-anki-browser-delete-notes "emacs-anki" ())
(declare-function emacs-anki-study "emacs-anki" (&optional deck))
(declare-function emacs-anki-study-show-answer "emacs-anki" ())
(declare-function emacs-anki-study-answer-again "emacs-anki" ())
(declare-function emacs-anki-study-answer-hard "emacs-anki" ())
(declare-function emacs-anki-study-answer-good "emacs-anki" ())
(declare-function emacs-anki-study-answer-easy "emacs-anki" ())
(declare-function emacs-anki-study-undo "emacs-anki" ())
(declare-function emacs-anki-study-replay-audio "emacs-anki" ())
(declare-function emacs-anki-stop-audio "emacs-anki" ())
(declare-function emacs-anki-study-edit-note "emacs-anki" ())
(declare-function emacs-anki-study-bury-card "emacs-anki" ())
(declare-function emacs-anki-study-suspend-card "emacs-anki" ())
(declare-function emacs-anki-study-set-layout "emacs-anki" (&optional layout))
(declare-function emacs-anki-study-customize-style "emacs-anki" (&optional preset))
(declare-function emacs-anki-stats "emacs-anki" ())
(declare-function emacs-anki-sync "emacs-anki" ())
(declare-function emacs-anki-home "emacs-anki" ())
(declare-function emacs-anki-settings "emacs-anki" ())
(declare-function emacs-anki-login-command "emacs-anki" ())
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
(declare-function emacs-anki-palace-open-locus-at-point "emacs-anki-palace" ())
(declare-function emacs-anki-palace-bind-at-point "emacs-anki-palace" ())
(declare-function emacs-anki-palace-browse "emacs-anki-palace" ())
(declare-function emacs-anki-palace-next-locus "emacs-anki-palace" ())
(declare-function emacs-anki-palace-prev-locus "emacs-anki-palace" ())
(declare-function emacs-anki-palace-refresh "emacs-anki-palace" ())
(declare-function emacs-anki-org-push-buffer "emacs-anki" ())
(declare-function emacs-anki-org-push-subtree "emacs-anki" ())
(declare-function emacs-anki-org-pull-buffer "emacs-anki" ())

(defvar emacs-anki-decks-mode-map)
(defvar emacs-anki-browser-mode-map)
(defvar emacs-anki-study-mode-map)
(defvar emacs-anki-home-mode-map)
(defvar emacs-anki-stats-mode-map)
(defvar emacs-anki-sync-mode-map)
(defvar emacs-anki-ir-dashboard-mode-map)
(defvar emacs-anki-mindmap-mode-map)
(defvar emacs-anki-palace-mode-map)
(defvar emacs-anki--study-card)
(defvar emacs-anki--study-show-answer)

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

(defun emacs-anki-ux-browser-set-flag (flag)
  "Set FLAG (0..7) on the card at point in the browser."
  (interactive
   (list (string-to-number
          (completing-read "Flag (0=Clear 1=Red 2=Orange 3=Green 4=Blue 5=Pink 6=Turquoise 7=Purple): "
                           '("0" "1" "2" "3" "4" "5" "6" "7") nil t))))
  (let ((cid (emacs-anki-ux--browser-current-card-id)))
    (unless cid (user-error "No card at point"))
    (emacs-anki--rpc "cards_set_flag" `((cardIds . (,cid)) (flag . ,flag)) 20)
    (message "Set flag %d on card %d" flag cid)))

(defun emacs-anki-ux-context-action-specs ()
  "Return context-aware action specs `(LABEL . COMMAND)' for the current buffer."
  (cond
   ((derived-mode-p 'emacs-anki-decks-mode)
    '(("Study Deck" . emacs-anki-decks-start-study)
      ("Browse Deck" . emacs-anki-decks-browse-deck)
      ("Toggle Collapse" . emacs-anki-decks-toggle-collapse)
      ("Create Deck / Subdeck" . emacs-anki-decks-create-deck)
      ("Refresh Decks" . emacs-anki-decks-refresh)
      ("Statistics" . emacs-anki-stats)
      ("Sync Collection" . emacs-anki-sync)
      ("Mindmap" . emacs-anki-mindmap-open)
      ("Open Memory Palace" . emacs-anki-palace-open)
      ("Create Image Occlusion" . emacs-anki-image-occlusion-create)
      ("Dashboard Home" . emacs-anki-home)
      ("Settings" . emacs-anki-settings)))
   ((derived-mode-p 'emacs-anki-browser-mode)
    '(("Open Card Detail" . emacs-anki-browser-open-card)
      ("Edit Note" . emacs-anki-browser-edit-note)
      ("Copy Card ID" . emacs-anki-ux-browser-copy-card-id)
      ("Set Flag (0-7)" . emacs-anki-ux-browser-set-flag)
      ("Add Tags" . emacs-anki-browser-add-tags)
      ("Remove Tags" . emacs-anki-browser-remove-tags)
      ("Suspend Card" . emacs-anki-browser-suspend)
      ("Unsuspend Card" . emacs-anki-browser-unsuspend)
      ("Bury Card" . emacs-anki-browser-bury)
      ("Unbury Card" . emacs-anki-browser-unbury)
      ("Forget / Reset Card" . emacs-anki-browser-forget)
      ("Reschedule Card" . emacs-anki-browser-reschedule)
      ("Delete Note" . emacs-anki-browser-delete-notes)
      ("Refresh Browser" . emacs-anki-browser-refresh)))
   ((derived-mode-p 'emacs-anki-study-mode)
    (append
     (if (and (boundp 'emacs-anki--study-show-answer) emacs-anki--study-show-answer)
         '(("Rate: Again (1)" . emacs-anki-study-answer-again)
           ("Rate: Hard (2)" . emacs-anki-study-answer-hard)
           ("Rate: Good (3)" . emacs-anki-study-answer-good)
           ("Rate: Easy (4)" . emacs-anki-study-answer-easy))
       '(("Show Answer" . emacs-anki-study-show-answer)))
     '(("Undo Last Answer" . emacs-anki-study-undo)
       ("Replay Audio" . emacs-anki-study-replay-audio)
       ("Stop Audio" . emacs-anki-stop-audio)
       ("Edit Current Note" . emacs-anki-study-edit-note)
       ("Bury Card" . emacs-anki-study-bury-card)
       ("Suspend Card" . emacs-anki-study-suspend-card)
       ("Switch Study Layout" . emacs-anki-study-set-layout)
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
    '(("Open Locus in Browser" . emacs-anki-palace-open-locus-at-point)
      ("Bind Item at Locus" . emacs-anki-palace-bind-at-point)
      ("Browse Whole Palace" . emacs-anki-palace-browse)
      ("Next Locus" . emacs-anki-palace-next-locus)
      ("Previous Locus" . emacs-anki-palace-prev-locus)
      ("Refresh Palace" . emacs-anki-palace-refresh)
      ("Back to Decks" . emacs-anki-decks)))
   ((derived-mode-p 'org-mode)
    '(("Check Org Sync Status" . emacs-anki-org-sync-check)
      ("Push Buffer to Anki" . emacs-anki-org-push-buffer)
      ("Push Subtree to Anki" . emacs-anki-org-push-subtree)
      ("Pull Notes from Anki" . emacs-anki-org-pull-buffer)
      ("Create Image Occlusion" . emacs-anki-image-occlusion-create)
      ("Open Memory Palace" . emacs-anki-palace-open)
      ("Open Decks" . emacs-anki-decks)
      ("Open Card Browser" . emacs-anki-browser)))
   (t
    '(("Open Decks" . emacs-anki-decks)
      ("Open Dashboard Home" . emacs-anki-home)
      ("Open Card Browser" . emacs-anki-browser)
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

;;; 3. Evil-Mode Compatibility for Tabulated & Anki Modes

(defun emacs-anki-ux-setup-evil ()
  "Configure Evil normal/motion state bindings for `emacs-anki' modes.
Preserves `j'/`k'/`gg'/`G'/`/' navigation in `tabulated-list-mode' buffers
while keeping `emacs-anki' action keys accessible."
  (when (featurep 'evil)
    (dolist (mode '(emacs-anki-decks-mode
                    emacs-anki-browser-mode
                    emacs-anki-study-mode
                    emacs-anki-home-mode
                    emacs-anki-stats-mode
                    emacs-anki-sync-mode
                    emacs-anki-ir-dashboard-mode
                    emacs-anki-mindmap-mode
                    emacs-anki-palace-mode
                    emacs-anki-lwt-lookup-mode))
      (evil-set-initial-state mode 'normal))
    (when (boundp 'emacs-anki-decks-mode-map)
      (evil-define-key* '(normal motion) emacs-anki-decks-mode-map
        (kbd "RET") #'emacs-anki-decks-start-study
        (kbd "TAB") #'emacs-anki-decks-toggle-collapse
        "gr" #'emacs-anki-decks-refresh
        "b" #'emacs-anki-browser
        "B" #'emacs-anki-decks-browse-deck
        "s" #'emacs-anki-stats
        "y" #'emacs-anki-sync
        "l" #'emacs-anki-login-command
        "c" #'emacs-anki-settings
        "a" #'emacs-anki-context-actions
        "q" #'quit-window))
    (when (boundp 'emacs-anki-browser-mode-map)
      (evil-define-key* '(normal motion) emacs-anki-browser-mode-map
        (kbd "RET") #'emacs-anki-browser-open-card
        "e" #'emacs-anki-browser-edit-note
        "gr" #'emacs-anki-browser-refresh
        "t" #'emacs-anki-browser-add-tags
        "T" #'emacs-anki-browser-remove-tags
        "S" #'emacs-anki-browser-suspend
        "U" #'emacs-anki-browser-unsuspend
        "B" #'emacs-anki-browser-bury
        "F" #'emacs-anki-browser-forget
        "K" #'emacs-anki-browser-reschedule
        "D" #'emacs-anki-browser-delete-notes
        "a" #'emacs-anki-context-actions
        "q" #'quit-window))
    (when (boundp 'emacs-anki-study-mode-map)
      (evil-define-key* '(normal motion) emacs-anki-study-mode-map
        (kbd "SPC") #'emacs-anki-study-show-answer
        (kbd "RET") #'emacs-anki-study-show-answer
        "1" #'emacs-anki-study-answer-again
        "2" #'emacs-anki-study-answer-hard
        "3" #'emacs-anki-study-answer-good
        "4" #'emacs-anki-study-answer-easy
        "u" #'emacs-anki-study-undo
        "r" #'emacs-anki-study-replay-audio
        "e" #'emacs-anki-study-edit-note
        "V" #'emacs-anki-study-customize-style
        "a" #'emacs-anki-context-actions
        "q" #'quit-window))
    (when (boundp 'emacs-anki-mindmap-mode-map)
      (evil-define-key* '(normal motion) emacs-anki-mindmap-mode-map
        (kbd "RET") #'emacs-anki-mindmap-action-at-point
        "B" #'emacs-anki-mindmap-browse-at-point
        "v" #'emacs-anki-mindmap-toggle-grouping
        "/" #'emacs-anki-mindmap-filter
        "c" #'emacs-anki-mindmap-clear-filter
        "x" #'emacs-anki-mindmap-export-svg
        "gr" #'emacs-anki-mindmap-refresh
        "a" #'emacs-anki-context-actions
        "q" #'quit-window))
    (when (boundp 'emacs-anki-palace-mode-map)
      (evil-define-key* '(normal motion) emacs-anki-palace-mode-map
        (kbd "RET") #'emacs-anki-palace-open-locus-at-point
        "b" #'emacs-anki-palace-bind-at-point
        "B" #'emacs-anki-palace-browse
        "gr" #'emacs-anki-palace-refresh
        "a" #'emacs-anki-context-actions
        "q" #'quit-window))))

(defun emacs-anki-ux-install ()
  "Wire context menus, keyboard context-action bindings, and Evil hooks."
  (dolist (hook '(emacs-anki-decks-mode-hook
                  emacs-anki-browser-mode-hook
                  emacs-anki-study-mode-hook
                  emacs-anki-home-mode-hook
                  org-mode-hook))
    (add-hook hook #'emacs-anki-ux--install-context-menu))
  (when (boundp 'emacs-anki-decks-mode-map)
    (define-key emacs-anki-decks-mode-map (kbd "a") #'emacs-anki-context-actions))
  (when (boundp 'emacs-anki-browser-mode-map)
    (define-key emacs-anki-browser-mode-map (kbd "a") #'emacs-anki-context-actions))
  (when (boundp 'emacs-anki-study-mode-map)
    (define-key emacs-anki-study-mode-map (kbd "V") #'emacs-anki-study-customize-style)
    (define-key emacs-anki-study-mode-map (kbd "C-c .") #'emacs-anki-context-actions))
  (with-eval-after-load 'evil
    (emacs-anki-ux-setup-evil)))

(provide 'emacs-anki-ux)
;;; emacs-anki-ux.el ends here
