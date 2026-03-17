;;; emacs-anki.el --- Terminal-first Emacs frontend for Anki -*- lexical-binding: t; -*-

;; Author: emacs-anki contributors
;; Package-Requires: ((emacs "29.1"))
;; Keywords: tools, learning

(require 'json)
(require 'cl-lib)
(require 'tabulated-list)
(require 'shr)
(require 'subr-x)
(require 'transient)
(require 'easymenu)
(require 'button)
(require 'auth-source nil t)

(defgroup emacs-anki nil
  "Terminal-first frontend for Anki in Emacs."
  :group 'applications)

(defcustom emacs-anki-python-command "python3"
  "Python executable used by the bridge process."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-bridge-script
  (expand-file-name "scripts/emacs_anki_bridge.py" user-emacs-directory)
  "Path to the Python bridge script."
  :type 'file
  :group 'emacs-anki)

(defcustom emacs-anki-collection-path ""
  "Optional path to collection.anki2.
If empty, the bridge auto-discovers a profile collection path."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-stats-renderer 'shr
  "Preferred stats renderer."
  :type '(choice (const :tag "SHR" shr)
                 (const :tag "Xwidget WebKit" xwidget))
  :group 'emacs-anki)

(defcustom emacs-anki-html-renderer 'shr
  "Preferred renderer for card question/answer HTML.
`shr' works in TUI and GUI.
`xwidget' opens a WebKit view in GUI when available."
  :type '(choice (const :tag "SHR" shr)
                 (const :tag "Xwidget WebKit" xwidget))
  :group 'emacs-anki)

(defcustom emacs-anki-stats-default-period 0
  "Default stats period.
0=month, 1=year, 2=all-time."
  :type '(choice (const :tag "Month" 0)
                 (const :tag "Year" 1)
                 (const :tag "All-time" 2))
  :group 'emacs-anki)

(defcustom emacs-anki-browser-default-limit 200
  "Default card limit per browser query."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-sync-poll-interval 1.0
  "Seconds between sync job polling calls."
  :type 'number
  :group 'emacs-anki)

(defcustom emacs-anki-sync-timeout 120
  "Seconds to wait for blocking sync RPC calls."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-sync-full-sync-policy 'auto
  "Policy for server-requested full sync.
`auto' follows server direction except FULL_SYNC conflict,
which requires explicit upload/download choice."
  :type '(choice (const :tag "Auto" auto)
                 (const :tag "Force download" download)
                 (const :tag "Force upload" upload))
  :group 'emacs-anki)

(defcustom emacs-anki-sync-password ""
  "Optional plain-text AnkiWeb password for unattended auto-sync.
Leave empty to require interactive password entry or cached bridge auth."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-use-auth-source t
  "When non-nil, integrate Anki credentials with auth-source."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-auth-source-save-on-login t
  "When non-nil, store login password to auth-source after successful login."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-auth-source-host "ankiweb.net"
  "Host key used for auth-source lookup/storage."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-auth-source-host-aliases
  '("sync.ankiweb.net" "sync3.ankiweb.net")
  "Additional hosts to try during auth-source credential lookup."
  :type '(repeat string)
  :group 'emacs-anki)

(defcustom emacs-anki-auth-source-port "443"
  "Port key used for auth-source lookup/storage."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-auth-source-user ""
  "Fallback auth-source user when login email is not set."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-auto-sync-on-startup t
  "When non-nil, attempt one sync after emacs-anki starts."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-auto-sync-interval 300
  "Periodic auto-sync interval in seconds.
Set to 0 to disable periodic sync."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-auto-sync-idle-seconds 20
  "Minimum idle seconds before periodic auto-sync is allowed to start."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-auto-sync-on-exit t
  "When non-nil, run a final sync on Emacs exit if local changes are pending."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-audio-player-command nil
  "Optional external audio player command for media playback.
When nil, emacs-anki falls back to `mpv', `ffplay', or `play-sound-file'."
  :type '(choice (const :tag "Auto detect" nil)
                 string)
  :group 'emacs-anki)

(defvar emacs-anki--proc nil)
(defvar emacs-anki--proc-buffer " *emacs-anki-bridge*")
(defvar emacs-anki--read-buffer "")
(defvar emacs-anki--seq 0)
(defvar emacs-anki--pending (make-hash-table :test #'equal))

(defvar emacs-anki-auth-email nil)
(defvar emacs-anki--study-deck nil)
(defvar emacs-anki--study-card nil)
(defvar emacs-anki--study-show-back nil)
(defvar emacs-anki--browser-query "")
(defvar emacs-anki--browser-total 0)
(defvar emacs-anki--sync-job-id nil)
(defvar emacs-anki--sync-poll-timer nil)
(defvar emacs-anki--auto-sync-timer nil)
(defvar emacs-anki--startup-sync-timer nil)
(defvar emacs-anki--auto-sync-hooks-installed nil)
(defvar emacs-anki--sync-running nil)
(defvar emacs-anki--sync-dirty nil)
(defvar emacs-anki--startup-sync-done nil)
(defvar emacs-anki--sync-auth-ready nil)
(defvar emacs-anki--stats-period nil)
(defvar emacs-anki--mode-line-sync "")
(defvar emacs-anki--sync-spinner-index 0)
(defvar emacs-anki--collection-path-cache nil)

(defconst emacs-anki--sync-spinner-frames ["-" "\\" "|" "/"])


(defconst emacs-anki--menu-hint-default
  "[RET] study [d] decks [r] review [b] browser [s] stats [y] sync [p] plugins [l] login [c] settings [?] menu")

(defconst emacs-anki--menu-hint-study
  "[SPC] reveal [1-4] rate [A/H/G/E] answer [TAB] buttons [RET] trigger [u] undo [d/b/s/y] move [?] menu")

(defun emacs-anki--menu-hint-for-mode (mode)
  (if (eq mode 'emacs-anki-study-mode)
      emacs-anki--menu-hint-study
    emacs-anki--menu-hint-default))

(defun emacs-anki--insert-inline-help-line (&optional mode)
  (insert (propertize (concat (emacs-anki--menu-hint-for-mode (or mode major-mode)) "\n\n") 'face 'shadow)))

(defun emacs-anki--ensure-inline-help-line (&optional mode)
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char (point-min))
      (when (looking-at-p "\\[")
        (delete-region (point) (line-beginning-position 3)))
      (emacs-anki--insert-inline-help-line mode))))

(defvar emacs-anki--mouse-menu
  (easy-menu-create-menu
   "Emacs-Anki"
   '("Emacs-Anki"
     ["Decks" emacs-anki-decks t]
     ["Review" emacs-anki-study t]
     ["Browser" emacs-anki-browser t]
     ["Stats" emacs-anki-stats t]
     ["Sync" emacs-anki-sync t]
     ["Plugins" emacs-anki-plugins t]
     ["Login" emacs-anki-login-command t]
     ["Settings" emacs-anki-settings t]
     ["Home" emacs-anki-home t]
     ["Menu" emacs-anki-menu t])))

(defconst emacs-anki--menu-bar-spec
  '("Emacs-Anki"
    ["Decks" emacs-anki-decks t]
    ["Review" emacs-anki-study t]
    ["Browser" emacs-anki-browser t]
    ["Stats" emacs-anki-stats t]
    ["Sync" emacs-anki-sync t]
    ["Plugins" emacs-anki-plugins t]
    ["Login" emacs-anki-login-command t]
    ["Settings" emacs-anki-settings t]
    ["Home" emacs-anki-home t]
    ["Menu" emacs-anki-menu t]))

(defun emacs-anki-popup-menu (event)
  "Open mouse menu for EVENT."
  (interactive "e")
  (mouse-set-point event)
  (popup-menu emacs-anki--mouse-menu))

(transient-define-prefix emacs-anki-menu-general ()
  "General emacs-anki command menu."
  [["Move"
    ("d" "Decks" emacs-anki-decks)
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser)
    ("h" "Home" emacs-anki-home)]
   ["Actions"
    ("s" "Stats" emacs-anki-stats)
    ("y" "Sync" emacs-anki-sync)
    ("p" "Plugins" emacs-anki-plugins)
    ("l" "Login" emacs-anki-login-command)
    ("c" "Settings" emacs-anki-settings)]])

(transient-define-prefix emacs-anki-menu-study ()
  "Study-focused command menu."
  [["Study"
    ("SPC" "Reveal" emacs-anki-study-show-answer)
    ("u" "Undo" emacs-anki-study-undo)
    ("n" "Next" emacs-anki-study-next)]
   ["Answers"
    ("a" "Again" emacs-anki-study-answer-again)
    ("h" "Hard" emacs-anki-study-answer-hard)
    ("g" "Good" emacs-anki-study-answer-good)
    ("e" "Easy" emacs-anki-study-answer-easy)]
   ["Move"
    ("d" "Decks" emacs-anki-decks)
    ("b" "Browser" emacs-anki-browser)
    ("s" "Stats" emacs-anki-stats)
    ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-browser ()
  "Browser-focused command menu."
  [["Browser"
    ("RET" "Open card" emacs-anki-browser-open-card)
    ("g" "Refresh" emacs-anki-browser-refresh)]
   ["Move"
    ("d" "Decks" emacs-anki-decks)
    ("r" "Review" emacs-anki-study)
    ("s" "Stats" emacs-anki-stats)
    ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-decks ()
  "Deck-focused command menu."
  [["Decks"
    ("RET" "Study selected deck" emacs-anki-decks-start-study)
    ("g" "Refresh" emacs-anki-decks-refresh)]
   ["Move"
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser)
    ("s" "Stats" emacs-anki-stats)
    ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-stats ()
  "Stats-focused command menu."
  [["Stats"
    ("p" "Period" emacs-anki-stats-set-period)
    ("g" "Refresh" emacs-anki-refresh)]
   ["Move"
    ("d" "Decks" emacs-anki-decks)
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser)
    ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-sync ()
  "Sync-focused command menu."
  [["Sync"
    ("y" "Sync now" emacs-anki-sync)
    ("l" "Login" emacs-anki-login-command)]
   ["Move"
    ("d" "Decks" emacs-anki-decks)
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser)
    ("s" "Stats" emacs-anki-stats)]])

(transient-define-prefix emacs-anki-menu-plugins ()
  "Plugins-focused command menu."
  [["Plugins"
    ("g" "Refresh" emacs-anki-plugins)
    ("c" "Settings" emacs-anki-settings)]
   ["Move"
    ("d" "Decks" emacs-anki-decks)
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser)
    ("s" "Stats" emacs-anki-stats)]])

(transient-define-prefix emacs-anki-menu-card ()
  "Card-focused command menu."
  [["Card"
    ("e" "Edit" emacs-anki-card-edit)
    ("r" "Review" emacs-anki-study)]
   ["Move"
    ("b" "Browser" emacs-anki-browser)
    ("d" "Decks" emacs-anki-decks)
    ("s" "Stats" emacs-anki-stats)
    ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-card-edit ()
  "Card edit-focused command menu."
  [["Card Edit"
    ("C-c C-c" "Save" emacs-anki-card-edit-save)
    ("C-c C-k" "Cancel" emacs-anki-card-edit-cancel)]
   ["Move"
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser)
    ("d" "Decks" emacs-anki-decks)]])

(defun emacs-anki-menu ()
  "Open context-aware transient menu for current emacs-anki buffer."
  (interactive)
  (pcase major-mode
    ('emacs-anki-decks-mode (emacs-anki-menu-decks))
    ('emacs-anki-study-mode (emacs-anki-menu-study))
    ('emacs-anki-browser-mode (emacs-anki-menu-browser))
    ('emacs-anki-card-mode (emacs-anki-menu-card))
    ('emacs-anki-card-edit-mode (emacs-anki-menu-card-edit))
    ('emacs-anki-stats-mode (emacs-anki-menu-stats))
    ('emacs-anki-sync-mode (emacs-anki-menu-sync))
    ('emacs-anki-plugins-mode (emacs-anki-menu-plugins))
    (_ (emacs-anki-menu-general))))

(defun emacs-anki--repo-root ()
  (let* ((source (or load-file-name
                     buffer-file-name
                     (locate-library "emacs-anki")
                     default-directory))
         (dir (if (file-directory-p source)
                  source
                (file-name-directory source))))
    (expand-file-name ".." dir)))

(defun emacs-anki--default-bridge-script ()
  (expand-file-name "scripts/emacs_anki_bridge.py" (emacs-anki--repo-root)))

(defun emacs-anki--ensure-paths ()
  (when (string= emacs-anki-bridge-script
                 (expand-file-name "scripts/emacs_anki_bridge.py" user-emacs-directory))
    (setq emacs-anki-bridge-script (emacs-anki--default-bridge-script))))

(defun emacs-anki--process-live-p ()
  (and emacs-anki--proc (process-live-p emacs-anki--proc)))

(defun emacs-anki--bridge-env ()
  (if (string-empty-p emacs-anki-collection-path)
      nil
    (list (concat "EMACS_ANKI_COLLECTION_PATH=" emacs-anki-collection-path))))

(defun emacs-anki--effective-collection-path ()
  (or (and (stringp emacs-anki-collection-path)
           (not (string-empty-p emacs-anki-collection-path))
           emacs-anki-collection-path)
      emacs-anki--collection-path-cache
      (when (emacs-anki--process-live-p)
        (let* ((config (ignore-errors (emacs-anki--rpc "config_get" nil 20)))
               (path (and (listp config)
                          (alist-get 'collectionPath config nil nil #'equal))))
          (when (and (stringp path) (not (string-empty-p path)))
            (setq emacs-anki--collection-path-cache path))))))

(defun emacs-anki--media-base-url ()
  (let* ((collection-path (emacs-anki--effective-collection-path))
         (collection-dir (and collection-path (file-name-directory (expand-file-name collection-path))))
         (media-dir (and collection-dir (expand-file-name "collection.media" collection-dir))))
    (when (and media-dir (file-directory-p media-dir))
      (concat "file://" (file-name-as-directory media-dir)))))

(defun emacs-anki--media-dir ()
  (let* ((collection-path (emacs-anki--effective-collection-path))
         (collection-dir (and collection-path (file-name-directory (expand-file-name collection-path))))
         (media-dir (and collection-dir (expand-file-name "collection.media" collection-dir))))
    (when (and media-dir (file-directory-p media-dir))
      media-dir)))

(defun emacs-anki--media-file-path (filename)
  (let ((media-dir (emacs-anki--media-dir)))
    (unless media-dir
      (user-error "Could not locate collection.media directory"))
    (expand-file-name filename media-dir)))

(defun emacs-anki-play-media-file (filename)
  "Play media FILENAME from the active Anki collection.media directory."
  (interactive "sMedia filename: ")
  (let ((path (emacs-anki--media-file-path filename)))
    (unless (file-exists-p path)
      (user-error "Media file not found: %s" path))
    (cond
     ((and emacs-anki-audio-player-command
           (executable-find emacs-anki-audio-player-command))
      (start-process "emacs-anki-audio" nil emacs-anki-audio-player-command path))
     ((executable-find "mpv")
      (start-process "emacs-anki-audio" nil "mpv" "--no-terminal" "--really-quiet" path))
     ((executable-find "ffplay")
      (start-process "emacs-anki-audio" nil "ffplay" "-nodisp" "-autoexit" "-loglevel" "quiet" path))
     ((fboundp 'play-sound-file)
      (play-sound-file path))
     (t
      (user-error "No supported audio player found (set emacs-anki-audio-player-command)")))
    (message "Playing media: %s" filename)))

(defun emacs-anki--extract-sound-tags (html)
  (let ((start 0)
        (value (or html ""))
        (files '()))
    (while (string-match "\\[sound:\\([^]]+\\)\\]" value start)
      (push (match-string 1 value) files)
      (setq start (match-end 0)))
    (nreverse files)))

(defun emacs-anki--resolve-anki-play-tokens (html card)
  (let ((start 0)
        (value (or html ""))
        (files '()))
    (while (string-match "\\[anki:play:\\([qa]\\):\\([0-9]+\\)\\]" value start)
      (let* ((side (match-string 1 value))
             (idx (string-to-number (match-string 2 value)))
             (pool (if (equal side "q")
                       (alist-get 'questionAudio card nil nil #'equal)
                     (alist-get 'answerAudio card nil nil #'equal)))
             (file (and (listp pool) (nth idx pool))))
        (when (and (stringp file) (not (string-empty-p file)))
          (push file files)))
      (setq start (match-end 0)))
    (nreverse files)))

(defun emacs-anki--audio-files-for-side (html card side)
  (let* ((question-audio (alist-get 'questionAudio card nil nil #'equal))
         (answer-audio (alist-get 'answerAudio card nil nil #'equal))
         (base (if (eq side 'q)
                   question-audio
                 (append answer-audio
                         (when (alist-get 'replayQuestionAudioOnAnswer card nil nil #'equal)
                           question-audio))))
         (from-sound (emacs-anki--extract-sound-tags html))
         (from-play (emacs-anki--resolve-anki-play-tokens html card)))
    (cl-remove-duplicates
     (seq-filter #'stringp (append base from-play from-sound))
     :test #'equal)))

(defun emacs-anki--strip-media-tokens (html)
  (let ((value (or html "")))
    (setq value (replace-regexp-in-string "\\[anki:play:[^]]+\\]" "" value t t))
    (setq value (replace-regexp-in-string "\\[sound:[^]]+\\]" "" value t t))
    value))

(defun emacs-anki--insert-audio-buttons (files &optional label)
  (when files
    (insert (propertize "Audio: " 'face 'shadow))
    (cl-loop for file in files
             for idx from 1
             do
             (insert-text-button
              (format "[%s%s]" (or label "Play") idx)
              'follow-link t
              'help-echo file
              'action (lambda (_btn)
                        (emacs-anki-play-media-file file)))
             (insert " "))
    (insert "\n")))

(defun emacs-anki--insert-html-section-with-media (html card side)
  (let* ((clean-html (emacs-anki--strip-media-tokens html))
         (audio-files (emacs-anki--audio-files-for-side html card side))
         (label (if (eq side 'q) "Q" "A")))
    (emacs-anki--insert-rendered-html clean-html)
    (insert "\n")
    (emacs-anki--insert-audio-buttons audio-files label)))

(defun emacs-anki--process-filter (_proc chunk)
  (setq emacs-anki--read-buffer (concat emacs-anki--read-buffer chunk))
  (let (line)
    (while (string-match "\n" emacs-anki--read-buffer)
      (setq line (substring emacs-anki--read-buffer 0 (match-beginning 0)))
      (setq emacs-anki--read-buffer (substring emacs-anki--read-buffer (match-end 0)))
      (unless (string-empty-p line)
        (condition-case err
            (emacs-anki--consume-line line)
          (error
           (with-current-buffer (get-buffer-create emacs-anki--proc-buffer)
             (goto-char (point-max))
             (insert (format "\n[emacs-anki ignored non-JSON line]\n%s\nerror: %s\n"
                             line
                             (error-message-string err))))))))))

(defun emacs-anki--process-sentinel (_proc event)
  (unless (emacs-anki--process-live-p)
    (setq emacs-anki--proc nil)
    (emacs-anki--cancel-sync-poll)
    (emacs-anki--sync-reset-state)
    (emacs-anki--cancel-auto-sync-timer)
    (setq emacs-anki--startup-sync-done nil
          emacs-anki--sync-auth-ready nil)
    (maphash
     (lambda (_id ticket)
       (aset ticket 0 t)
       (aset ticket 1 nil)
       (aset ticket 3 (format "Bridge process stopped: %s" (string-trim event))))
     emacs-anki--pending)
    (clrhash emacs-anki--pending)
    (setq emacs-anki--collection-path-cache nil)))

(defun emacs-anki--consume-line (line)
  (let* ((obj (json-parse-string line
                                 :object-type 'alist
                                 :array-type 'list
                                 :false-object nil
                                 :null-object nil))
         (id (alist-get 'id obj nil nil #'equal))
         (ok (alist-get 'ok obj))
         (result (alist-get 'result obj))
         (error (alist-get 'error obj))
         (ticket (gethash id emacs-anki--pending)))
    (when ticket
      (aset ticket 0 t)
      (aset ticket 1 ok)
      (aset ticket 2 result)
      (aset ticket 3 error))))

(defun emacs-anki-start ()
  "Start the backend bridge process."
  (interactive)
  (emacs-anki--ensure-paths)
  (unless (file-exists-p emacs-anki-bridge-script)
    (user-error "Bridge script not found: %s" emacs-anki-bridge-script))
  (unless (emacs-anki--process-live-p)
    (let ((process-environment (append (emacs-anki--bridge-env) process-environment)))
      (setq emacs-anki--proc
            (make-process
             :name "emacs-anki-bridge"
             :buffer emacs-anki--proc-buffer
             :command (list emacs-anki-python-command emacs-anki-bridge-script)
             :coding 'utf-8-unix
             :filter #'emacs-anki--process-filter
             :sentinel #'emacs-anki--process-sentinel)))
    (set-process-query-on-exit-flag emacs-anki--proc nil)
    (setq emacs-anki--read-buffer ""
          emacs-anki--sync-auth-ready nil))
  (emacs-anki--install-auto-sync-hooks)
  (emacs-anki--ensure-auto-sync-timer)
  (emacs-anki--schedule-startup-auto-sync)
  (message "emacs-anki bridge started"))

(defun emacs-anki-stop ()
  "Stop the backend bridge process."
  (interactive)
  (emacs-anki--cancel-sync-poll)
  (emacs-anki--sync-reset-state)
  (emacs-anki--cancel-auto-sync-timer)
  (setq emacs-anki--startup-sync-done nil
        emacs-anki--sync-auth-ready nil
        emacs-anki--collection-path-cache nil)
  (when (emacs-anki--process-live-p)
    (delete-process emacs-anki--proc)
    (setq emacs-anki--proc nil)
    (message "emacs-anki bridge stopped")))

(defun emacs-anki--next-id ()
  (setq emacs-anki--seq (1+ emacs-anki--seq)))

(defun emacs-anki--request (api &optional args timeout)
  (unless (emacs-anki--process-live-p)
    (emacs-anki-start))
  (let* ((id (emacs-anki--next-id))
         (ticket (vector nil nil nil nil))
         (payload (json-encode `((id . ,id) (api . ,api) (args . ,(or args '())))))
         (deadline (+ (float-time) (or timeout 20.0))))
    (puthash id ticket emacs-anki--pending)
    (process-send-string emacs-anki--proc (concat payload "\n"))
    (while (and (not (aref ticket 0)) (emacs-anki--process-live-p) (< (float-time) deadline))
      (accept-process-output emacs-anki--proc 0.1))
    (remhash id emacs-anki--pending)
    (cond
     ((not (aref ticket 0))
      (error "Timeout waiting for backend response for %s" api))
     ((not (aref ticket 1))
      (error "%s" (or (aref ticket 3) "Unknown backend error")))
     (t (aref ticket 2)))))

(defun emacs-anki--rpc (api &optional args timeout)
  (emacs-anki--request api args timeout))

(defun emacs-anki--auth-source-enabled-p ()
  (and emacs-anki-use-auth-source
       (featurep 'auth-source)))

(defun emacs-anki--auth-source-user (&optional email)
  (let ((user (or email emacs-anki-auth-email emacs-anki-auth-source-user "")))
    (unless (string-empty-p user)
      user)))

(defun emacs-anki--auth-source-password (&optional email)
  (when (emacs-anki--auth-source-enabled-p)
    (let* ((user (emacs-anki--auth-source-user email))
           (hosts (delete-dups (cons emacs-anki-auth-source-host
                                     (copy-sequence emacs-anki-auth-source-host-aliases))))
           (build-queries
            (lambda (host)
              (let ((base (list :host host :max 1 :require '(:secret))))
                (delq nil
                      (list
                       (append base
                               (when user (list :user user))
                               (unless (string-empty-p emacs-anki-auth-source-port)
                                 (list :port emacs-anki-auth-source-port)))
                       (append base
                               (when user (list :user user)))
                       (append base
                               (unless (string-empty-p emacs-anki-auth-source-port)
                                 (list :port emacs-anki-auth-source-port)))
                       base)))))
           (queries
            (apply #'append (mapcar build-queries hosts)))
           secret)
      (while (and queries (not secret))
        (let* ((entry (car (apply #'auth-source-search (car queries))))
               (candidate (plist-get entry :secret)))
          (when candidate
            (setq secret (if (functionp candidate) (funcall candidate) candidate))))
        (setq queries (cdr queries)))
      (when (stringp secret)
        secret))))

(defun emacs-anki--auth-source-store (email password)
  (when (and (emacs-anki--auth-source-enabled-p)
             emacs-anki-auth-source-save-on-login
             (fboundp 'auth-source-store)
             (stringp email)
             (not (string-empty-p email))
             (stringp password)
             (not (string-empty-p password)))
    (condition-case err
        (auth-source-store :host emacs-anki-auth-source-host
                           :user email
                           :port emacs-anki-auth-source-port
                           :secret password
                           :create t)
      (error
       (message "emacs-anki auth-source store failed: %s" (error-message-string err))))))

(defun emacs-anki-login (&optional email password)
  "Validate AnkiWeb login and store EMAIL for sync."
  (interactive)
  (let* ((email (or email (read-string "AnkiWeb email: " emacs-anki-auth-email)))
         (password (or password
                       (emacs-anki--auth-source-password email)
                       (read-passwd "AnkiWeb password: "))))
    (emacs-anki--rpc "sync_login"
                     `((email . ,email)
                       (password . ,password))
                      120)
    (setq emacs-anki-auth-email email)
    (setq emacs-anki--sync-auth-ready t)
    (emacs-anki--auth-source-store email password)
    (message "AnkiWeb login verified for %s" email)))

(defun emacs-anki-login-status ()
  "Show saved login email state."
  (interactive)
  (if emacs-anki-auth-email
      (message "Saved AnkiWeb account: %s (auth-source: %s)"
               emacs-anki-auth-email
               (if (emacs-anki--auth-source-password emacs-anki-auth-email) "yes" "no"))
    (message "No AnkiWeb account configured yet")))

(defun emacs-anki-login-command ()
  "Command wrapper to ensure interactive login prompts."
  (interactive)
  (when (fboundp 'select-frame-set-input-focus)
    (select-frame-set-input-focus (selected-frame)))
  (call-interactively #'emacs-anki-login))

(defun emacs-anki--ensure-mode-line-sync ()
  (unless (member 'emacs-anki--mode-line-sync global-mode-string)
    (setq global-mode-string (append global-mode-string '(emacs-anki--mode-line-sync)))))

(defun emacs-anki--set-mode-line-sync (text)
  (emacs-anki--ensure-mode-line-sync)
  (setq emacs-anki--mode-line-sync text)
  (force-mode-line-update t))

(defun emacs-anki--stats-period-value (period)
  (cond
   ((memq period '(0 1 2)) period)
   ((equal period "year") 1)
   ((equal period "all") 2)
   (t 0)))

(defun emacs-anki-stats-set-period ()
  "Choose stats period and refresh stats screen."
  (interactive)
  (setq emacs-anki--stats-period
        (emacs-anki--stats-period-value
         (completing-read "Stats period: " '("month" "year" "all") nil t)))
  (when (derived-mode-p 'emacs-anki-stats-mode)
    (emacs-anki-stats emacs-anki--stats-period)))

(defun emacs-anki-refresh ()
  "Refresh current emacs-anki screen while preserving local UI helpers."
  (interactive)
  (pcase major-mode
    ('emacs-anki-decks-mode (emacs-anki-decks-refresh))
    ('emacs-anki-browser-mode (emacs-anki-browser-refresh))
    ('emacs-anki-study-mode (emacs-anki-study-next))
    ('emacs-anki-plugins-mode (emacs-anki-plugins))
    ('emacs-anki-sync-mode (if emacs-anki--sync-running
                               (emacs-anki--sync-log "[%s] sync running" (format-time-string "%T"))
                             (emacs-anki-sync)))
    ('emacs-anki-stats-mode (emacs-anki-stats emacs-anki--stats-period))
    (_ (emacs-anki-home))))

(defun emacs-anki--add-common-nav-bindings (map)
  (define-key map (kbd "d") #'emacs-anki-decks)
  (define-key map (kbd "r") #'emacs-anki-study)
  (define-key map (kbd "b") #'emacs-anki-browser)
  (define-key map (kbd "s") #'emacs-anki-stats)
  (define-key map (kbd "y") #'emacs-anki-sync)
  (define-key map (kbd "p") #'emacs-anki-plugins)
  (define-key map (kbd "l") #'emacs-anki-login-command)
  (define-key map (kbd "c") #'emacs-anki-settings)
  (define-key map (kbd "h") #'emacs-anki-home)
  (define-key map (kbd "g") #'emacs-anki-refresh)
  (define-key map (kbd "?") #'emacs-anki-menu)
  (define-key map [down-mouse-3] #'emacs-anki-popup-menu)
  map)

(defun emacs-anki--install-menu-bar (map)
  (easy-menu-define nil map "emacs-anki menu" emacs-anki--menu-bar-spec)
  map)

(defun emacs-anki--finalize-special-buffer (&optional mode-fn)
  (goto-char (point-min))
  (emacs-anki--insert-inline-help-line (and (symbolp mode-fn) mode-fn))
  (if mode-fn
      (funcall mode-fn)
    (special-mode)))

(defun emacs-anki--decorate-tabulated-buffer ()
  (let ((inhibit-read-only t))
    (emacs-anki--ensure-inline-help-line major-mode)
    (goto-char (point-min))
    (forward-line 2)))

(defun emacs-anki-settings ()
  "Open package settings."
  (interactive)
  (customize-group 'emacs-anki))

(defun emacs-anki--cancel-sync-poll ()
  (when (timerp emacs-anki--sync-poll-timer)
    (cancel-timer emacs-anki--sync-poll-timer))
  (setq emacs-anki--sync-poll-timer nil))

(defun emacs-anki--sync-reset-state ()
  (setq emacs-anki--sync-poll-timer nil
        emacs-anki--sync-job-id nil
        emacs-anki--sync-running nil
        emacs-anki--sync-spinner-index 0)
  (emacs-anki--set-mode-line-sync ""))

(defun emacs-anki--cancel-periodic-auto-sync-timer ()
  (when (timerp emacs-anki--auto-sync-timer)
    (cancel-timer emacs-anki--auto-sync-timer))
  (setq emacs-anki--auto-sync-timer nil))

(defun emacs-anki--cancel-auto-sync-timer ()
  (emacs-anki--cancel-periodic-auto-sync-timer)
  (when (timerp emacs-anki--startup-sync-timer)
    (cancel-timer emacs-anki--startup-sync-timer))
  (setq emacs-anki--startup-sync-timer nil))

(defun emacs-anki--sync-buffer ()
  (get-buffer-create "*emacs-anki-sync*"))

(defvar emacs-anki-sync-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-sync-mode special-mode "Anki-Sync"
  "Sync progress mode for emacs-anki.")

(defun emacs-anki--sync-log (format-string &rest args)
  (with-current-buffer (emacs-anki--sync-buffer)
    (let ((inhibit-read-only t))
      (goto-char (point-max))
      (insert (apply #'format format-string args) "\n"))))

(defun emacs-anki--post-sync-refresh ()
  (dolist (buffer-name '("*emacs-anki-decks*" "*emacs-anki-browser*" "*emacs-anki*"))
    (let ((buffer (get-buffer buffer-name)))
      (when buffer
        (with-current-buffer buffer
          (condition-case _
              (emacs-anki-refresh)
            (error nil)))))))

(defun emacs-anki--mark-dirty ()
  (setq emacs-anki--sync-dirty t))

(defun emacs-anki--sync-render-final-state ()
  (with-current-buffer (emacs-anki--sync-buffer)
    (let ((inhibit-read-only t))
      (goto-char (point-min))
      (emacs-anki--insert-inline-help-line)
      (emacs-anki-sync-mode))))

(defun emacs-anki--sync-credentials (&optional noninteractive-auto)
  (let* ((email (or emacs-anki-auth-email emacs-anki-auth-source-user ""))
         (password (cond
                    ((not (string-empty-p emacs-anki-sync-password)) emacs-anki-sync-password)
                    ((emacs-anki--auth-source-password email))
                    ((and (not noninteractive-auto) emacs-anki--sync-auth-ready) "")
                    (noninteractive-auto "")
                    (t (read-passwd "AnkiWeb password: ")))))
    (when (and (string-empty-p email) (not noninteractive-auto))
      (call-interactively #'emacs-anki-login-command)
      (setq email (or emacs-anki-auth-email "")))
    (list email password)))

(defun emacs-anki--ensure-auto-sync-timer ()
  (emacs-anki--cancel-periodic-auto-sync-timer)
  (when (> emacs-anki-auto-sync-interval 0)
    (setq emacs-anki--auto-sync-timer
          (run-at-time emacs-anki-auto-sync-interval
                       emacs-anki-auto-sync-interval
                       #'emacs-anki--maybe-auto-sync))))

(defun emacs-anki--startup-auto-sync-run ()
  (setq emacs-anki--startup-sync-timer nil)
  (cond
   ((not (emacs-anki--process-live-p))
    (setq emacs-anki--startup-sync-done nil))
   ((or emacs-anki--sync-running
        (not (emacs-anki--safe-for-auto-sync-p)))
    (setq emacs-anki--startup-sync-timer
          (run-at-time 5 nil #'emacs-anki--startup-auto-sync-run)))
   (t
    (setq emacs-anki--startup-sync-done t)
    (emacs-anki-sync-start t))))

(defun emacs-anki--schedule-startup-auto-sync ()
  (when (and emacs-anki-auto-sync-on-startup
             (not emacs-anki--startup-sync-done)
             (null emacs-anki--startup-sync-timer))
    (setq emacs-anki--startup-sync-timer
          (run-at-time 2 nil #'emacs-anki--startup-auto-sync-run))))

(defun emacs-anki--safe-for-auto-sync-p ()
  (let* ((idle (current-idle-time))
         (idle-seconds (and idle (float-time idle)))
         (mode major-mode))
    (and idle-seconds
         (>= idle-seconds emacs-anki-auto-sync-idle-seconds)
         (not (minibufferp (window-buffer (selected-window))))
         (not (memq mode '(emacs-anki-study-mode emacs-anki-browser-mode))))))

(defun emacs-anki--maybe-auto-sync ()
  (when (and emacs-anki--sync-dirty
             (not emacs-anki--sync-running)
             (emacs-anki--process-live-p)
             (emacs-anki--safe-for-auto-sync-p))
    (emacs-anki-sync-start t)))

(defun emacs-anki--sync-on-exit ()
  (when (and emacs-anki-auto-sync-on-exit
             emacs-anki--sync-dirty
             (not emacs-anki--sync-running)
             (emacs-anki--process-live-p))
    (condition-case err
        (let* ((creds (emacs-anki--sync-credentials t))
               (email (nth 0 creds))
               (password (nth 1 creds)))
          (emacs-anki--rpc "sync_run"
                           `((email . ,email)
                             (password . ,password)
                             (fullSyncMode . ,(symbol-name emacs-anki-sync-full-sync-policy)))
                           emacs-anki-sync-timeout)
          (setq emacs-anki--sync-dirty nil))
      (error
       (with-current-buffer (emacs-anki--sync-buffer)
         (let ((inhibit-read-only t))
           (goto-char (point-max))
           (insert (format "\n[exit-sync] %s\n" (error-message-string err)))))))))

(defun emacs-anki--install-auto-sync-hooks ()
  (unless emacs-anki--auto-sync-hooks-installed
    (add-hook 'kill-emacs-hook #'emacs-anki--sync-on-exit)
    (setq emacs-anki--auto-sync-hooks-installed t)))

(defun emacs-anki--sync-poll ()
  (when emacs-anki--sync-job-id
    (condition-case err
        (let* ((status (emacs-anki--rpc "sync_poll"
                                        `((jobId . ,emacs-anki--sync-job-id))
                                        20))
               (state (alist-get 'state status nil nil #'equal)))
          (pcase state
            ((or "queued" "running")
             (setq emacs-anki--sync-spinner-index
                   (mod (1+ emacs-anki--sync-spinner-index)
                        (length emacs-anki--sync-spinner-frames)))
             (emacs-anki--set-mode-line-sync
              (format " AnkiSync:%s"
                      (aref emacs-anki--sync-spinner-frames emacs-anki--sync-spinner-index)))
             (emacs-anki--sync-log "[%s] sync %s..." (format-time-string "%T") state))
            ("completed"
             (let ((result (alist-get 'result status nil nil #'equal)))
               (emacs-anki--sync-log "[%s] sync completed" (format-time-string "%T"))
               (emacs-anki--sync-log "Sync Output: %S" (alist-get 'syncOutput result nil nil #'equal))
               (emacs-anki--sync-log "Media Status: %S" (alist-get 'mediaStatus result nil nil #'equal))
               (let ((required (alist-get 'fullSyncRequired result nil nil #'equal))
                     (applied (alist-get 'fullSyncApplied result nil nil #'equal))
                     (mode-used (alist-get 'fullSyncModeUsed result nil nil #'equal)))
                 (when (and required (not (string-empty-p required)))
                   (emacs-anki--sync-log "Full sync required: %s" required)
                   (emacs-anki--sync-log "Full sync applied: %s (%s)"
                                        (if applied "yes" "no")
                                        (or mode-used "none"))))
               (setq emacs-anki--sync-dirty nil)
               (setq emacs-anki--sync-auth-ready t)
               (emacs-anki--cancel-sync-poll)
               (emacs-anki--sync-reset-state)
               (emacs-anki--post-sync-refresh)
               (emacs-anki--sync-render-final-state)))
            ("failed"
             (emacs-anki--sync-log "[%s] sync failed" (format-time-string "%T"))
             (emacs-anki--sync-log "%s" (alist-get 'error status nil nil #'equal))
             (emacs-anki--cancel-sync-poll)
             (emacs-anki--sync-reset-state)
             (emacs-anki--sync-render-final-state))))
      (error
       (emacs-anki--sync-log "[sync-poll-error] %s" (error-message-string err))
       (emacs-anki--cancel-sync-poll)
       (emacs-anki--sync-reset-state)
       (emacs-anki--sync-render-final-state)))))

(defun emacs-anki-sync-start (&optional auto)
  "Start sync asynchronously.
When AUTO is non-nil, do not prompt for missing credentials."
  (interactive)
  (unless (emacs-anki--process-live-p)
    (emacs-anki-start))
  (when emacs-anki--sync-running
    (user-error "Sync already running"))
  (let* ((creds (emacs-anki--sync-credentials auto))
         (email (nth 0 creds))
         (password (nth 1 creds)))
    (if (and auto
             (string-empty-p password)
             (not emacs-anki--sync-auth-ready))
        (progn
          (emacs-anki--sync-log "[%s] auto-sync skipped: login required" (format-time-string "%T"))
          (setq emacs-anki--sync-running nil)
          nil)
      (let* ((response (emacs-anki--rpc "sync_start"
                                        `((email . ,email)
                                          (password . ,password)
                                          (fullSyncMode . ,(symbol-name emacs-anki-sync-full-sync-policy)))
                                        20))
             (job-id (alist-get 'jobId response nil nil #'equal)))
        (setq emacs-anki--sync-job-id job-id
              emacs-anki--sync-running t)
         (with-current-buffer (emacs-anki--sync-buffer)
           (let ((inhibit-read-only t))
             (erase-buffer)
             (insert (format "Started sync at %s\n" (format-time-string "%F %T")))
             (insert (format "Job ID: %s\n\n" job-id))
             (insert "Polling sync status asynchronously...\n"))
          (emacs-anki-sync-mode))
        (display-buffer (emacs-anki--sync-buffer))
        (emacs-anki--set-mode-line-sync " AnkiSync:queued")
        (emacs-anki--cancel-sync-poll)
        (setq emacs-anki--sync-poll-timer
              (run-at-time 0 emacs-anki-sync-poll-interval #'emacs-anki--sync-poll))
        job-id))))

(defun emacs-anki-sync ()
  "Interactive sync entrypoint.
Starts async sync job and streams progress to `*emacs-anki-sync*`."
  (interactive)
  (emacs-anki-sync-start nil))

(defvar emacs-anki--deck-table-rows nil)

(defun emacs-anki--deck-entry (row)
  (let* ((name (or (alist-get 'fullname row nil nil #'equal) ""))
         (new (or (alist-get 'newCount row nil nil #'equal) 0))
         (lrn (or (alist-get 'lrnCount row nil nil #'equal) 0))
         (rev (or (alist-get 'revCount row nil nil #'equal) 0))
         (total (+ new lrn rev)))
    (list name (vector name
                       (number-to-string new)
                       (number-to-string lrn)
                       (number-to-string rev)
                       (number-to-string total)))))

(defun emacs-anki--deck-at-point ()
  (let ((entry (tabulated-list-get-entry)))
    (when entry
      (aref entry 0))))

(defun emacs-anki-decks-start-study ()
  "Open study screen for deck at point."
  (interactive)
  (let ((deck (emacs-anki--deck-at-point)))
    (unless deck
      (user-error "No deck at point"))
    (emacs-anki-study deck)))

(defvar emacs-anki-decks-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    (define-key map (kbd "RET") #'emacs-anki-decks-start-study)
    (define-key map (kbd "r") #'emacs-anki-decks-start-study)
    map))

(define-derived-mode emacs-anki-decks-mode tabulated-list-mode "Anki-Decks"
  "Deck list UI for emacs-anki."
  (setq tabulated-list-format [("Deck" 36 t)
                               ("New" 7 t)
                               ("Learn" 7 t)
                               ("Review" 7 t)
                               ("Total" 7 t)])
  (setq tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'emacs-anki-decks-refresh nil t)
  (tabulated-list-init-header))

(defun emacs-anki-decks-refresh ()
  "Refresh deck table rows."
  (interactive)
  (setq emacs-anki--deck-table-rows
        (mapcar #'emacs-anki--deck-entry
                (emacs-anki--rpc "deck_tree_flat" nil 20)))
  (setq tabulated-list-entries emacs-anki--deck-table-rows)
  (tabulated-list-print t)
  (emacs-anki--decorate-tabulated-buffer))

(defun emacs-anki-decks ()
  "Show deck list as tabulated list."
  (interactive)
  (let ((buffer (get-buffer-create "*emacs-anki-decks*")))
    (with-current-buffer buffer
      (emacs-anki-decks-mode)
      (emacs-anki-decks-refresh))
    (pop-to-buffer buffer)))

(defun emacs-anki--render-stats-shr (html)
  (let ((buffer (get-buffer-create "*emacs-anki-stats*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (insert html)
      (goto-char (point-min))
      (let ((dom (libxml-parse-html-region (point-min) (point-max))))
        (erase-buffer)
        (shr-insert-document dom))
      (emacs-anki--finalize-special-buffer #'emacs-anki-stats-mode))
    (pop-to-buffer buffer)))

(defun emacs-anki--render-stats-xwidget (html)
  (let* ((tmp-dir (expand-file-name "emacs-anki" temporary-file-directory))
         (tmp-file (expand-file-name "stats.html" tmp-dir)))
    (make-directory tmp-dir t)
    (with-temp-file tmp-file
      (insert html))
    (xwidget-webkit-browse-url (concat "file://" tmp-file) t)))

(defun emacs-anki--insert-rendered-html (html)
  (let* ((raw (or html ""))
         (start (point))
         (media-base (emacs-anki--media-base-url))
         (shr-base (or media-base shr-base))
         (shr-use-fonts t)
         (shr-use-colors t)
         (shr-inhibit-images nil))
    (insert raw)
    (let ((end (point)))
      (condition-case _
          (let ((dom (libxml-parse-html-region start end)))
            (delete-region start end)
            (goto-char start)
            (shr-insert-document dom))
        (error
         (delete-region start end)
         (goto-char start)
         (insert raw))))))

(defun emacs-anki--xwidget-available-p ()
  (and (eq emacs-anki-html-renderer 'xwidget)
       (display-graphic-p)
       (featurep 'xwidget-internal)
       (fboundp 'xwidget-webkit-browse-url)))

(defun emacs-anki--render-card-webkit (title front back)
  (let* ((tmp-dir (expand-file-name "emacs-anki" temporary-file-directory))
         (tmp-file (expand-file-name "card.html" tmp-dir))
         (media-base (emacs-anki--media-base-url)))
    (make-directory tmp-dir t)
    (with-temp-file tmp-file
      (insert "<html><head><meta charset='utf-8'>")
      (when media-base
        (insert (format "<base href=\"%s\">" media-base)))
      (insert "<style>body{font-family:sans-serif;margin:1.2rem;line-height:1.5;}h2,h3{margin:0.4rem 0;}img{max-width:100%;height:auto;}audio{max-width:100%;}</style>")
      (insert "</head><body>")
      (insert (format "<h2>%s</h2>" (or title "Card")))
      (insert "<h3>Question</h3>")
      (insert (or front ""))
      (insert "<hr><h3>Answer</h3>")
      (insert (or back ""))
      (insert "</body></html>"))
    (condition-case err
        (xwidget-webkit-browse-url (concat "file://" tmp-file) t)
      (error
       (message "xwidget render unavailable: %s" (error-message-string err))
       nil))))

(defun emacs-anki--study-answer-options (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (raw-options (alist-get 'answerOptions target nil nil #'equal)))
    (if (and (listp raw-options) raw-options)
        (mapcar
         (lambda (opt)
           (let* ((rating (or (alist-get 'rating opt nil nil #'equal) ""))
                  (ease (or (alist-get 'ease opt nil nil #'equal) 0))
                  (label (or (alist-get 'label opt nil nil #'equal)
                             (capitalize rating)))
                  (interval (or (alist-get 'interval opt nil nil #'equal) ""))
                  (key (pcase rating
                         ("again" "A")
                         ("hard" "H")
                         ("good" "G")
                         ("easy" "E")
                         (_ ""))))
             (list ease label key interval rating)))
         raw-options)
      (let ((count (or (alist-get 'ansButtonCount target nil nil #'equal) 4)))
        (pcase count
          (2 '((1 "Again" "A" "" "again")
               (2 "Good" "G" "" "good")))
          (3 '((1 "Again" "A" "" "again")
               (2 "Good" "G" "" "good")
               (3 "Easy" "E" "" "easy")))
          (_ '((1 "Again" "A" "" "again")
               (2 "Hard" "H" "" "hard")
               (3 "Good" "G" "" "good")
               (4 "Easy" "E" "" "easy"))))))))

(defun emacs-anki--study-answer-hint ()
  (mapconcat (lambda (opt)
               (let ((interval (nth 3 opt)))
                 (format "%s/%s=%s%s"
                         (nth 0 opt)
                         (nth 2 opt)
                         (nth 1 opt)
                         (if (and interval (not (string-empty-p interval)))
                             (format "(%s)" interval)
                           ""))))
             (emacs-anki--study-answer-options)
             "  "))

(defun emacs-anki--insert-study-answer-buttons ()
  (let ((options (emacs-anki--study-answer-options emacs-anki--study-card)))
    (insert (propertize "Answer Actions: " 'face 'shadow))
    (dolist (opt options)
      (let* ((ease (nth 0 opt))
             (label (nth 1 opt))
             (key (nth 2 opt))
             (interval (nth 3 opt))
             (suffix (if (and interval (not (string-empty-p interval)))
                         (format " (%s)" interval)
                       "")))
        (insert-text-button
         (format "[%s %s%s]" key label suffix)
         'follow-link t
         'action (lambda (_btn)
                   (emacs-anki-study-answer ease)))
        (insert " ")))
    (insert "\n")
    (insert (propertize "TAB/Shift-TAB to move  RET to trigger\n" 'face 'shadow))))

(defun emacs-anki--study-answer-by-rating (rating)
  (let* ((options (emacs-anki--study-answer-options emacs-anki--study-card))
         (matched (seq-find (lambda (opt) (equal (nth 4 opt) rating)) options)))
    (unless matched
      (user-error "Rating %s is not available for this card" rating))
    (emacs-anki-study-answer (nth 0 matched))))

(defvar emacs-anki-stats-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (emacs-anki--add-common-nav-bindings map)
    (define-key map (kbd "p") #'emacs-anki-stats-set-period)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-stats-mode special-mode "Anki-Stats"
  "Stats mode for emacs-anki.")

(defun emacs-anki-stats (&optional period)
  "Render Anki collection stats.
PERIOD is 0 (month), 1 (year), or 2 (all-time)."
  (interactive)
  (let* ((period-value (emacs-anki--stats-period-value
                        (or period emacs-anki--stats-period emacs-anki-stats-default-period)))
         (html (emacs-anki--rpc "stats_report" `((period . ,period-value)) 60))
         (xwidget-ok (and (eq emacs-anki-stats-renderer 'xwidget)
                           (display-graphic-p)
                           (featurep 'xwidget-internal)
                           (fboundp 'xwidget-webkit-browse-url))))
    (setq emacs-anki--stats-period period-value)
    (if xwidget-ok
        (condition-case err
            (emacs-anki--render-stats-xwidget html)
          (error
           (message "xwidget stats render unavailable: %s" (error-message-string err))
           (emacs-anki--render-stats-shr html)))
      (emacs-anki--render-stats-shr html))))

(defun emacs-anki--study-render ()
  (let ((buffer (get-buffer-create "*emacs-anki-study*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (if emacs-anki--study-card
          (let* ((remaining (alist-get 'remaining emacs-anki--study-card nil nil #'equal))
                 (new (or (alist-get 'newCount remaining nil nil #'equal) 0))
                 (lrn (or (alist-get 'lrnCount remaining nil nil #'equal) 0))
                 (rev (or (alist-get 'revCount remaining nil nil #'equal) 0))
                 (front (or (alist-get 'front emacs-anki--study-card nil nil #'equal) ""))
                 (back (or (alist-get 'back emacs-anki--study-card nil nil #'equal) "")))
              (insert (format "Deck: %s\n" (or emacs-anki--study-deck "(current)")))
              (insert (format "Remaining New/Learn/Review: %s/%s/%s\n\n" new lrn rev))
              (insert "Question\n--------\n")
              (emacs-anki--insert-html-section-with-media front emacs-anki--study-card 'q)
              (insert "\n\n")
               (if emacs-anki--study-show-back
                   (progn
                     (insert "Answer\n------\n")
                     (emacs-anki--insert-html-section-with-media back emacs-anki--study-card 'a)
                     (insert (format "\nRate: %s\n" (emacs-anki--study-answer-hint)))
                     (emacs-anki--insert-study-answer-buttons))
                 (insert "Press SPC to reveal answer.\n")))
         (insert "No cards due.\n"))
       (when (and emacs-anki--study-card emacs-anki--study-show-back (emacs-anki--xwidget-available-p))
         (emacs-anki--render-card-webkit
          (format "Deck: %s" (or emacs-anki--study-deck "(current)"))
          (alist-get 'front emacs-anki--study-card nil nil #'equal)
          (alist-get 'back emacs-anki--study-card nil nil #'equal)))
       (emacs-anki--finalize-special-buffer #'emacs-anki-study-mode))
    (pop-to-buffer buffer)))

(defun emacs-anki-study-next ()
  "Fetch and render next study card."
  (interactive)
  (setq emacs-anki--study-card (emacs-anki--rpc "study_next"
                                                 `((deckName . ,(or emacs-anki--study-deck "")))
                                                 20)
        emacs-anki--study-show-back nil)
  (emacs-anki--study-render))

(defun emacs-anki-study-show-answer ()
  "Reveal current card answer."
  (interactive)
  (setq emacs-anki--study-show-back t)
  (emacs-anki--study-render))

(defun emacs-anki-study-answer (ease)
  "Answer current study card with EASE."
  (interactive "nEase (1-4): ")
  (unless emacs-anki--study-card
    (user-error "No study card"))
  (unless emacs-anki--study-show-back
    (user-error "Reveal answer first (press SPC)"))
  (let ((available (mapcar #'car (emacs-anki--study-answer-options emacs-anki--study-card))))
    (unless (memq ease available)
      (user-error "Ease %s not available for this card (available: %s)"
                  ease
                  (mapconcat #'number-to-string available ", "))))
  (let ((card-id (alist-get 'cardId emacs-anki--study-card nil nil #'equal)))
    (setq emacs-anki--study-card
          (emacs-anki--rpc "study_answer"
                           `((cardId . ,card-id)
                             (ease . ,ease))
                           20)
          emacs-anki--study-show-back nil)
    (emacs-anki--mark-dirty)
    (emacs-anki--study-render)))

(defun emacs-anki-study-answer-again ()
  "Answer current card as Again."
  (interactive)
  (emacs-anki--study-answer-by-rating "again"))

(defun emacs-anki-study-answer-hard ()
  "Answer current card as Hard."
  (interactive)
  (emacs-anki--study-answer-by-rating "hard"))

(defun emacs-anki-study-answer-good ()
  "Answer current card as Good."
  (interactive)
  (emacs-anki--study-answer-by-rating "good"))

(defun emacs-anki-study-answer-easy ()
  "Answer current card as Easy."
  (interactive)
  (emacs-anki--study-answer-by-rating "easy"))

(defun emacs-anki-study-undo ()
  "Undo last review operation."
  (interactive)
  (emacs-anki--rpc "study_undo" nil 20)
  (emacs-anki--mark-dirty)
  (emacs-anki-study-next))

(defvar emacs-anki-study-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "SPC") #'emacs-anki-study-show-answer)
    (define-key map (kbd "1") #'emacs-anki-study-answer-again)
    (define-key map (kbd "2") #'emacs-anki-study-answer-hard)
    (define-key map (kbd "3") #'emacs-anki-study-answer-good)
    (define-key map (kbd "4") #'emacs-anki-study-answer-easy)
    (define-key map (kbd "A") #'emacs-anki-study-answer-again)
    (define-key map (kbd "H") #'emacs-anki-study-answer-hard)
    (define-key map (kbd "G") #'emacs-anki-study-answer-good)
    (define-key map (kbd "E") #'emacs-anki-study-answer-easy)
    (define-key map (kbd "TAB") #'forward-button)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "RET") #'push-button)
    (define-key map (kbd "n") #'emacs-anki-study-next)
    (define-key map (kbd "u") #'emacs-anki-study-undo)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-study-mode special-mode "Anki-Study"
  "Study session mode for emacs-anki.")

(defun emacs-anki-study (&optional deck)
  "Open study mode.
When DECK is non-nil, study that deck." 
  (interactive)
  (setq emacs-anki--study-deck deck)
  (when deck
    (emacs-anki--rpc "deck_set_current" `((deck . ,deck)) 20))
  (emacs-anki-study-next))

(defvar emacs-anki--browser-rows nil)
(defvar-local emacs-anki--card-current nil)
(defvar-local emacs-anki--card-edit-note-id nil)
(defvar-local emacs-anki--card-edit-card-id nil)

(defun emacs-anki--browser-entry (row)
  (let* ((card-id (number-to-string (or (alist-get 'cardId row nil nil #'equal) 0)))
         (deck (or (alist-get 'deck row nil nil #'equal) ""))
         (front (or (alist-get 'front row nil nil #'equal) ""))
         (queue (number-to-string (or (alist-get 'queue row nil nil #'equal) 0)))
         (due (number-to-string (or (alist-get 'due row nil nil #'equal) 0))))
    (list card-id (vector card-id deck front queue due))))

(defun emacs-anki-browser-refresh ()
  "Refresh browser rows with current query."
  (interactive)
  (let* ((response (emacs-anki--rpc "browser_search"
                                    `((query . ,emacs-anki--browser-query)
                                      (offset . 0)
                                      (limit . ,emacs-anki-browser-default-limit))
                                    40))
         (rows (alist-get 'rows response nil nil #'equal)))
  (setq emacs-anki--browser-total (or (alist-get 'total response nil nil #'equal) 0)
          emacs-anki--browser-rows (mapcar #'emacs-anki--browser-entry rows)
          tabulated-list-entries emacs-anki--browser-rows)
    (tabulated-list-print t)
    (emacs-anki--decorate-tabulated-buffer)))

(defun emacs-anki-browser-card-at-point ()
  (let ((entry (tabulated-list-get-entry)))
    (when entry
      (string-to-number (aref entry 0)))))

(defvar emacs-anki-card-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "e") #'emacs-anki-card-edit)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-card-mode special-mode "Anki-Card"
  "Card detail mode for emacs-anki.")

(defun emacs-anki--render-card-buffer (card)
  (let ((buffer (get-buffer-create "*emacs-anki-card*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (insert (format "Card %s (Note %s)\n"
                      (alist-get 'cardId card nil nil #'equal)
                      (alist-get 'noteId card nil nil #'equal)))
      (insert (format "Deck: %s\n" (alist-get 'deck card nil nil #'equal)))
      (insert "Edit: press e to open editable field screen\n")
      (insert (format "Tags: %s\n\n" (string-join (alist-get 'tags card nil nil #'equal) ", ")))
      (insert "Fields\n------\n")
      (let ((fields (alist-get 'fields card nil nil #'equal)))
        (dolist (pair fields)
          (insert (format "%s: %s\n" (car pair) (cdr pair)))))
      (insert "\nFront HTML\n----------\n")
      (emacs-anki--insert-html-section-with-media (or (alist-get 'front card nil nil #'equal) "") card 'q)
      (insert "\n\nBack HTML\n---------\n")
      (emacs-anki--insert-html-section-with-media (or (alist-get 'back card nil nil #'equal) "") card 'a)
      (when (emacs-anki--xwidget-available-p)
        (emacs-anki--render-card-webkit
         (format "Card %s" (alist-get 'cardId card nil nil #'equal))
         (alist-get 'front card nil nil #'equal)
         (alist-get 'back card nil nil #'equal)))
      (emacs-anki--finalize-special-buffer #'emacs-anki-card-mode)
      (setq-local emacs-anki--card-current card))
    (pop-to-buffer buffer)))

(defun emacs-anki-open-card (card-id)
  "Open detailed card view for CARD-ID." 
  (interactive "nCard ID: ")
  (let ((card (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 20)))
    (emacs-anki--render-card-buffer card)))

(defun emacs-anki-browser-open-card ()
  "Open detailed card view for current browser row."
  (interactive)
  (let ((card-id (emacs-anki-browser-card-at-point)))
    (unless card-id
      (user-error "No card at point"))
    (emacs-anki-open-card card-id)))

(defvar emacs-anki-card-edit-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map text-mode-map)
    (define-key map (kbd "C-c C-c") #'emacs-anki-card-edit-save)
    (define-key map (kbd "C-c C-k") #'emacs-anki-card-edit-cancel)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-card-edit-mode text-mode "Anki-Card-Edit"
  "Card edit mode for emacs-anki.")

(defun emacs-anki-card-edit ()
  "Open editable card fields screen from current card view." 
  (interactive)
  (let* ((card (or emacs-anki--card-current
                   (and (get-buffer "*emacs-anki-card*")
                        (with-current-buffer "*emacs-anki-card*" emacs-anki--card-current)))))
    (unless card
      (user-error "Open a card detail screen first"))
    (let* ((buffer (get-buffer-create "*emacs-anki-card-edit*"))
           (note-id (alist-get 'noteId card nil nil #'equal))
           (card-id (alist-get 'cardId card nil nil #'equal))
           (tags (string-join (alist-get 'tags card nil nil #'equal) ", "))
           (fields (alist-get 'fields card nil nil #'equal)))
      (with-current-buffer buffer
        (erase-buffer)
        (insert (format "Card %s (Note %s)\n\n" card-id note-id))
        (insert (format "Tags: %s\n\n" tags))
        (dolist (pair fields)
          (insert (format "@@FIELD@@ %s\n" (car pair)))
          (insert (format "%s\n\n" (cdr pair))))
        (goto-char (point-min))
        (emacs-anki-card-edit-mode)
        (setq-local emacs-anki--card-edit-note-id note-id)
        (setq-local emacs-anki--card-edit-card-id card-id))
      (pop-to-buffer buffer))))

(defun emacs-anki--card-edit-parse-fields ()
  (let ((fields '()))
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^@@FIELD@@ \\(.+\\)$" nil t)
        (let* ((name (match-string-no-properties 1))
               (start (line-beginning-position 2))
               (end (save-excursion
                      (if (re-search-forward "^@@FIELD@@ \\(.+\\)$" nil t)
                          (match-beginning 0)
                        (point-max))))
               (value (string-trim-right (buffer-substring-no-properties start end))))
          (push (cons name value) fields)
          (goto-char end))))
    (nreverse fields)))

(defun emacs-anki--card-edit-parse-tags ()
  (save-excursion
    (goto-char (point-min))
    (if (re-search-forward "^Tags:[[:space:]]*\\(.*\\)$" nil t)
        (let ((raw (match-string-no-properties 1)))
          (seq-filter (lambda (item) (not (string-empty-p item)))
                      (mapcar #'string-trim (split-string raw "," t))))
      '())))

(defun emacs-anki-card-edit-save ()
  "Save edited card fields and reopen card view." 
  (interactive)
  (unless emacs-anki--card-edit-note-id
    (user-error "No note bound to this edit buffer"))
  (let ((fields (emacs-anki--card-edit-parse-fields))
        (tags (emacs-anki--card-edit-parse-tags)))
    (emacs-anki--rpc "note_update"
                     `((noteId . ,emacs-anki--card-edit-note-id)
                       (fields . ,fields)
                       (tags . ,tags))
                     30)
    (emacs-anki--mark-dirty)
    (message "Card updated")
    (when emacs-anki--card-edit-card-id
      (emacs-anki-open-card emacs-anki--card-edit-card-id))))

(defun emacs-anki-card-edit-cancel ()
  "Cancel card editing and return to card view." 
  (interactive)
  (when emacs-anki--card-edit-card-id
    (emacs-anki-open-card emacs-anki--card-edit-card-id)))

(defvar emacs-anki-browser-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'emacs-anki-browser-open-card)
    (define-key map (kbd "/") #'emacs-anki-browser)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-browser-mode tabulated-list-mode "Anki-Browser"
  "Card browser mode for emacs-anki."
  (setq tabulated-list-format [("Card" 12 t)
                               ("Deck" 24 t)
                               ("Front" 48 t)
                               ("Queue" 8 t)
                               ("Due" 12 t)])
  (setq tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'emacs-anki-browser-refresh nil t)
  (tabulated-list-init-header))

(defun emacs-anki-browser (&optional query)
  "Open browser buffer with QUERY." 
  (interactive)
  (setq emacs-anki--browser-query (or query (read-string "Anki search query: " emacs-anki--browser-query)))
  (let ((buffer (get-buffer-create "*emacs-anki-browser*")))
    (with-current-buffer buffer
      (emacs-anki-browser-mode)
      (emacs-anki-browser-refresh))
    (pop-to-buffer buffer)))

(defun emacs-anki-plugins ()
  "Show installed add-ons from the current profile path."
  (interactive)
  (let* ((result (emacs-anki--rpc "plugins_list" nil 20))
         (rows (alist-get 'rows result nil nil #'equal))
         (addons-path (alist-get 'addonsPath result nil nil #'equal))
         (buffer (get-buffer-create "*emacs-anki-plugins*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (insert (format "Add-ons path: %s\n\n" addons-path))
      (if rows
          (dolist (row rows)
            (insert (format "- %s\n" (alist-get 'name row nil nil #'equal))))
        (insert "No add-ons found in profile path.\n"))
      (emacs-anki--finalize-special-buffer #'emacs-anki-plugins-mode))
    (pop-to-buffer buffer)))

(defvar emacs-anki-plugins-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-plugins-mode special-mode "Anki-Plugins"
  "Plugins mode for emacs-anki.")

(defvar emacs-anki-mode-map
  (let ((map (make-sparse-keymap)))
    (emacs-anki--add-common-nav-bindings map)
    (define-key map (kbd "L") #'emacs-anki-login-status)
    (define-key map (kbd "c") #'emacs-anki-settings)
    (define-key map (kbd "g") #'emacs-anki-home)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-mode special-mode "Emacs-Anki"
  "Main mode for emacs-anki dashboard.")

(defun emacs-anki-home ()
  "Open emacs-anki dashboard." 
  (interactive)
  (emacs-anki-start)
  (let* ((config (emacs-anki--rpc "config_get" nil 20))
         (_ (setq emacs-anki--collection-path-cache
                  (alist-get 'collectionPath config nil nil #'equal)))
         (buffer (get-buffer-create "*emacs-anki*")))
    (with-current-buffer buffer
      (emacs-anki-mode)
      (read-only-mode -1)
      (erase-buffer)
      (emacs-anki--insert-inline-help-line)
      (insert "emacs-anki\n\n")
      (insert (format "Current Deck : %s\n" (alist-get 'currentDeck config nil nil #'equal)))
      (insert (format "Current Model: %s\n" (alist-get 'currentModel config nil nil #'equal)))
      (insert (format "Collection   : %s\n\n" (alist-get 'collectionPath config nil nil #'equal)))
      (insert "Flow\n")
      (insert "  d  Decks -> RET to Study\n")
      (insert "  r  Study (current deck)\n")
      (insert "  b  Browser\n")
      (insert "  s  Stats\n")
      (insert "  y  Sync\n")
      (insert "  p  Plugins\n")
      (insert "  l  Login (verify credentials)\n")
      (insert "  L  Login status\n")
      (insert "  c  Settings\n")
      (insert "  g  Refresh\n")
      (insert "  ?  Quick menu\n")
      (goto-char (point-min))
      (read-only-mode 1))
    (pop-to-buffer buffer)))

(defun emacs-anki ()
  "Open emacs-anki deck list entry screen."
  (interactive)
  (emacs-anki-decks))

(provide 'emacs-anki)

;;; emacs-anki.el ends here
