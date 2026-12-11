;;; emacs-anki.el --- Terminal-first Emacs frontend for Anki -*- lexical-binding: t; -*-

;; Author: emacs-anki contributors
;; Package-Requires: ((emacs "29.1"))
;; Keywords: tools, learning
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.
;;
;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

(require 'json)
;; Owns `emacs-anki--rpc' and the backend choice.  Required up here because
;; `emacs-anki--ensure-backend-ready' reads `emacs-anki-backend' and would
;; otherwise compile against an unknown variable.  `emacs-anki--request' below
;; stays the bridge implementation and keeps its name, so the tests that mock
;; the RPC boundary are unaffected.
(require 'emacs-anki-backend)
(require 'cl-lib)
(require 'tabulated-list)
(require 'shr)
(require 'subr-x)
(require 'transient)
(require 'easymenu)
(require 'button)
(require 'dom)

(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-up-heading-safe "org" ())
(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-map-entries "org" (func &optional match scope &rest skip))
(declare-function org-outline-level "org" ())
(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))
(declare-function org-end-of-meta-data "org" (&optional epom))
(declare-function org-end-of-subtree "org" (&optional invisible-ok to-heading))
(declare-function org-entry-put "org" (pom property value))
(declare-function org-entry-delete "org" (pom property))
(declare-function org-element-cache-reset "org-element" (&optional all no-persistence))
(declare-function org-attach-expand "org-attach" (file))
(declare-function org-agenda-files "org-agenda" (&optional unrestricted archive))
(declare-function org-export-string-as "ox" (string backend &optional body-only ext-plist))
(declare-function emacs-anki-ovcloze-note-type-spec "emacs-anki-ovcloze" (&optional note-type-name))
(declare-function emacs-anki-cloze-overlapper-note-type-spec "emacs-anki-cloze-overlapper" (&optional note-type-name))
(declare-function emacs-anki-lpcg-note-type-spec "emacs-anki-lpcg" (&optional note-type-name))
(declare-function emacs-anki--org-expand-line-specs "emacs-anki-lpcg" (spec))
(declare-function emacs-anki--org-push-line-notes "emacs-anki-lpcg" (specs))
(declare-function emacs-anki-mchoice-note-type-spec "emacs-anki-mchoice" (&optional note-type-name))
(declare-function emacs-anki--org-subtree-fields-mchoice "emacs-anki-mchoice" ())
(declare-function emacs-anki--study-mchoice-family-p "emacs-anki-mchoice" (&optional card))
(declare-function emacs-anki--study-render-mchoice-from-fields "emacs-anki-mchoice" (&optional card is-back))
(declare-function emacs-anki--mchoice-cleanup "emacs-anki-mchoice" ())
(declare-function emacs-anki--mchoice-attach-properties "emacs-anki-mchoice" ())
(declare-function emacs-anki--mchoice-apply-faces "emacs-anki-mchoice" ())
(declare-function emacs-anki-io--family-p "emacs-anki-image-occlusion" (&optional card))
(declare-function emacs-anki-io--render-card "emacs-anki-image-occlusion" (card is-back))
(declare-function emacs-anki-io-note-type-spec "emacs-anki-image-occlusion" (&optional format name))
(declare-function emacs-anki-io--org-subtree-fields "emacs-anki-image-occlusion" (&optional settings))
(defvar emacs-anki-io-default-format)
(declare-function emacs-anki-palace-note-type-spec "emacs-anki-palace" (&optional note-type-name))
(declare-function emacs-anki-palace--org-subtree-fields "emacs-anki-palace" (&optional allow-palace))
(declare-function emacs-anki-palace--org-within-palace-p "emacs-anki-palace" ())
(defvar emacs-anki-palace-note-type)
(defvar org-html-htmlize-output-type)
(let* ((base-dir (file-name-directory (or load-file-name buffer-file-name)))
       (vendor-dir (and base-dir (expand-file-name "vendor" base-dir))))
  (when (and vendor-dir (file-directory-p vendor-dir))
    (add-to-list 'load-path vendor-dir)))
(defun emacs-anki--require-optional (feature)
  "Load FEATURE if possible and return non-nil on success.
A vendored optional package may declare dependencies that are absent from a
vanilla session, and `require' only honours its NOERROR argument when the
feature file itself is missing.  An error raised while loading the file would
otherwise abort loading emacs-anki, so it is demoted to nil here and callers
fall back to their built-in implementations."
  (condition-case nil
      (require feature nil t)
    (error nil)))

(emacs-anki--require-optional 'enlight)
(emacs-anki--require-optional 'grid)
(emacs-anki--require-optional 'auth-source)

(declare-function grid-make-row "grid" (row))
(declare-function grid-make-column "grid" (column))

(defgroup emacs-anki nil
  "Terminal-first frontend for Anki in Emacs."
  :group 'applications)

(defface emacs-anki-hint-key-face
  '((t (:inherit font-lock-keyword-face :weight bold)))
  "Face for key tokens in inline help hints."
  :group 'emacs-anki)

(defface emacs-anki-hint-label-face
  '((t (:inherit shadow)))
  "Face for action labels in inline help hints."
  :group 'emacs-anki)

(defface emacs-anki-study-meta-label-face
  '((t (:inherit shadow)))
  "Face for study overview labels."
  :group 'emacs-anki)

(defface emacs-anki-study-deck-face
  '((t (:inherit mode-line-emphasis :weight bold :height 1.05)))
  "Face for current study deck name."
  :group 'emacs-anki)

(defface emacs-anki-study-new-count-face
  '((t (:inherit success :weight bold)))
  "Face for New card count in study overview."
  :group 'emacs-anki)

(defface emacs-anki-study-learn-count-face
  '((t (:inherit warning :weight bold)))
  "Face for Learn card count in study overview."
  :group 'emacs-anki)

(defface emacs-anki-study-review-count-face
  '((t (:inherit font-lock-builtin-face :weight bold)))
  "Face for Review card count in study overview."
  :group 'emacs-anki)

(defface emacs-anki-study-marked-face
  '((t (:inherit font-lock-warning-face :weight bold)))
  "Face for marked-card indicator in study mode."
  :group 'emacs-anki)

(defface emacs-anki-study-leech-face
  '((t (:inherit error :weight bold)))
  "Face for leech-card indicator in study mode."
  :group 'emacs-anki)

(defface emacs-anki-answer-again-face
  '((t (:foreground "#E74C3C" :weight bold)))
  "Face for Again answer action button."
  :group 'emacs-anki)

(defface emacs-anki-answer-hard-face
  '((t (:foreground "#E67E22" :weight bold)))
  "Face for Hard answer action button."
  :group 'emacs-anki)

(defface emacs-anki-answer-good-face
  '((t (:foreground "#27AE60" :weight bold)))
  "Face for Good answer action button."
  :group 'emacs-anki)

(defface emacs-anki-answer-easy-face
  '((t (:foreground "#3498DB" :weight bold)))
  "Face for Easy answer action button."
  :group 'emacs-anki)

(defface emacs-anki-study-cloze-placeholder-face
  '((t (:foreground "#3498DB" :weight bold)))
  "Face for cloze placeholders such as `[...]` in study view."
  :group 'emacs-anki)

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

(defcustom emacs-anki-auto-webview-for-script-templates t
  "When non-nil, auto-open xwidget for JavaScript-heavy templates in GUI.
This keeps script-driven card templates usable when SHR cannot reproduce them."
  :type 'boolean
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

(defcustom emacs-anki-browser-entry-behavior 'search-first
  "Behavior of Browser entry command.
`open' opens browser immediately with current query.
`search-first' prompts query first and then opens browser with results."
  :type '(choice (const :tag "Open browser" open)
                 (const :tag "Search cards first" search-first))
  :group 'emacs-anki)

(defcustom emacs-anki-sync-poll-interval 1.0
  "Seconds between sync job polling calls."
  :type 'number
  :group 'emacs-anki)

(defcustom emacs-anki-export-poll-interval 0.5
  "Seconds between export job polling calls."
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

(defcustom emacs-anki-auto-sync-quiet-seconds 10
  "Minimum quiet seconds after local mutations before auto-sync can start."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-auto-sync-on-exit t
  "When non-nil, run a final sync on Emacs exit if local changes are pending."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-default-deck "Default"
  "Default deck name used when org subtree omits `ANKI_DECK`."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-org-note-style 'field-headings
  "Default org note style for org->anki conversion.
`field-headings' follows anki-editor style (child headings are fields).
`heading-body' follows anki-helper style (heading as Front, body as Back).
`ovcloze' exports to the dedicated ovcloze model.
`overlapper' exports to Cloze Overlapper-compatible fields.
`lpcg' exports to LPCG-compatible fields."
  :type '(choice (const :tag "Field headings (anki-editor)" field-headings)
                 (const :tag "Heading + body (anki-helper)" heading-body)
                 (const :tag "OVCloze" ovcloze)
                 (const :tag "Cloze Overlapper" overlapper)
                 (const :tag "LPCG" lpcg)
                 (const :tag "Multiple Choice" mchoice))
  :group 'emacs-anki)

(defcustom emacs-anki-org-import-note-style 'field-headings
  "Default style for anki->org import conversion.
`field-headings' emits child headings per field (anki-editor style).
`heading-body' maps heading to Front and body to Back/Text (anki-helper style).
`remnote' maps heading to prompt and body to bullet-style answers.
`ovcloze' maps note text into ovcloze-style list entries.
`overlapper' and `lpcg' keep dedicated model semantics."
  :type '(choice (const :tag "Field headings (anki-editor)" field-headings)
                 (const :tag "Heading + body (anki-helper)" heading-body)
                 (const :tag "RemNote-like heading + bullets" remnote)
                 (const :tag "OVCloze" ovcloze)
                 (const :tag "Cloze Overlapper" overlapper)
                 (const :tag "LPCG" lpcg)
                 (const :tag "Multiple Choice" mchoice))
  :group 'emacs-anki)

(defcustom emacs-anki-org-ovcloze-source 'auto
  "Source granularity for `ovcloze' style export.
`auto' prefers Org list items when present, otherwise paragraph segmentation.
`list' always consumes ordered list items from subtree body.
`line' always consumes non-empty physical lines from subtree body.
`unordered' always consumes unordered list items from subtree body.
`paragraph' always consumes plain body text segmentation."
  :type '(choice (const :tag "Auto" auto)
                  (const :tag "Ordered list items" list)
                  (const :tag "Line units" line)
                  (const :tag "Unordered list items" unordered)
                  (const :tag "Paragraph text" paragraph))
  :group 'emacs-anki)

(defcustom emacs-anki-org-ovcloze-line-end 'punctuation
  "Boundary rule for `ovcloze' paragraph segmentation.
`line' splits by non-empty visual lines.
`punctuation' splits by sentence-ending punctuation.
`paragraph' splits by blank-line-separated paragraphs."
  :type '(choice (const :tag "Line end" line)
                 (const :tag "Sentence punctuation" punctuation)
                 (const :tag "Paragraph break" paragraph))
  :group 'emacs-anki)

(defcustom emacs-anki-org-ovcloze-context-size 1
  "How many previous segments to include for ovcloze overlap context."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-org-ovcloze-template-style 'emacs-anki
  "Template preset for ovcloze generated question rows.
`emacs-anki' keeps the terminal-friendly list format.
`anki' uses an Anki-like plain line format.
`overlapper' uses an overlapper-inspired row format."
  :type '(choice (const :tag "emacs-anki" emacs-anki)
                 (const :tag "anki" anki)
                 (const :tag "overlapper" overlapper))
  :group 'emacs-anki)

(defcustom emacs-anki-org-ovcloze-note-type "Cloze (ovcloze)"
  "Default note type for `ovcloze' style export."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-study-enhanced-cloze nil
  "Hide every deletion on the front of an overlapping-cloze card.

This is Enhanced Cloze: instead of showing the deletions just before the
active one as context, the front starts with all of them hidden, and `v'
uncovers the next one while `V' uncovers the card's own -- so no deletion
gives another away before it has been recalled.  `v' and `V' work with this
off too, uncovering what lies beyond the context."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-ovcloze-max-fields 20
  "How many deletions around the active one an ovcloze card shows by default.

It named the `Qn\=' fields the exporter used to generate, one per deletion,
which stored the whole text once each.  Those fields are gone -- the text is
stored once, in `Original\=' -- and this is now only the size of the window the
renderer falls back to for deletions the reader has not answered yet."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-org-overlapper-note-type "Cloze (overlapping)"
  "Default note type for `overlapper' style export."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-org-lpcg-note-type "LPCG 1.0"
  "Default note type for `lpcg' style export."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-org-mchoice-note-type "emacs-anki-mchoice"
  "Default note type for `mchoice' style export."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-org-import-chunk-size 15
  "How many notes to import per async batch from Anki to Org."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-org-import-upsert-existing t
  "When non-nil, Anki->Org import updates existing subtrees by `ANKI_NOTE_ID`.
When nil, import always appends new subtrees at point."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-import-download-media t
  "When non-nil, import copies referenced Anki media files near the Org buffer.
Copied media is referenced as `[[file:...]]` in imported fields."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-sync-update-changed-only t
  "When non-nil, Org->Anki sync updates only entries whose content hash changed.
Entries with matching `ANKI_CONTENT_HASH` are skipped."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-export-note-fields-on-push t
  "When non-nil, org note fields are exported to HTML before push/sync.
Set to nil to send raw org text to Anki fields."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-fontify-src-blocks t
  "When non-nil, export BEGIN_SRC blocks with htmlize when available.
If htmlize is unavailable, source blocks are exported as plain text HTML."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-src-htmlize-output-type 'inline-css
  "Value for `org-html-htmlize-output-type' during org field export.
Use `inline-css' for self-contained colorized code in Anki HTML fields.
Set to nil to disable htmlize-based source fontification."
  :type '(choice (const :tag "No htmlize fontification" nil)
                 (const :tag "Class-based CSS" css)
                 (const :tag "Inline CSS" inline-css))
  :group 'emacs-anki)

(defcustom emacs-anki-org-htmlize-search-paths nil
  "Extra directories searched when loading `htmlize' in isolated sessions.
Each entry may be a package directory containing `htmlize.el' directly,
or a parent directory containing straight/elpa layout subdirectories."
  :type '(repeat directory)
  :group 'emacs-anki)

(defcustom emacs-anki-org-cloze-syntax-style 'native
  "Cloze authoring mode for org->anki conversion.
`native' keeps literal Anki cloze markers `{{cN::...}}'.
`emphasis' converts configured org emphasis markers into incremental clozes
for Cloze notes while exporting field text."
  :type '(choice (const :tag "Native {{cN::...}} markers" native)
                 (const :tag "Convert org emphasis to cloze" emphasis))
  :group 'emacs-anki)

(defcustom emacs-anki-org-cloze-emphasis-markers '(?*)
  "Org emphasis delimiter chars converted to clozes when enabled.
For example `(?*)' treats `*word*' as `{{c1::word}}' in Cloze notes."
  :type '(repeat character)
  :group 'emacs-anki)

(defcustom emacs-anki-org-enable-inline-card-syntax t
  "When non-nil, parse inline RemNote-like card delimiters in Front text.
Supported delimiters are `>>', `<<', `<>', `>>>', `<<<', `<><',
`>>1.', `<<1.', `<>1.', and `>>A)'."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-org-note-search-paths nil
  "Optional file/dir paths used when locating Org notes from cards.
When nil, emacs-anki uses `org-agenda-files' if available.
Each directory entry is searched recursively for `*.org' files."
  :type '(repeat (choice file directory))
  :group 'emacs-anki)

(defcustom emacs-anki-org-note-search-batch-size 8
  "How many org files to scan per async batch when locating notes."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-org-create-chunk-size 200
  "Number of org-derived notes to create or update per batch RPC call."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-audio-player-command nil
  "Optional external audio player command for media playback.
When nil, emacs-anki falls back to `mpv', `ffplay', or `play-sound-file'."
  :type '(choice (const :tag "Auto detect" nil)
                 string)
  :group 'emacs-anki)

(defcustom emacs-anki-image-max-width-ratio 0.98
  "Maximum rendered image width as ratio of the current window width."
  :type 'number
  :group 'emacs-anki)

(defcustom emacs-anki-study-layout 'auto
  "Preferred study layout when answer is revealed.
`auto' selects split orientation from current window shape.
`fullscreen' keeps a single study buffer.
`horizontal-half' shows Question/Answer side-by-side.
`vertical-half' shows Question/Answer top-and-bottom."
  :type '(choice (const :tag "Auto" auto)
                 (const :tag "Fullscreen" fullscreen)
                 (const :tag "Horizontal half (left/right)" horizontal-half)
                 (const :tag "Vertical half (top/bottom)" vertical-half))
  :group 'emacs-anki)

(defcustom emacs-anki-study-content-centering 'always
  "How study content should be horizontally centered.
`always' centers the card canvas like Anki Desktop (default).
`auto' follows template alignment signals.
`never' aligns content to the left edge."
  :type '(choice (const :tag "Always center content (Anki-style)" always)
                 (const :tag "Auto (template-driven)" auto)
                 (const :tag "Left-aligned (never center)" never))
  :group 'emacs-anki)

(defcustom emacs-anki-study-max-width 88
  "Maximum character width of the centered study card canvas on wide windows."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-study-center-chrome t
  "When non-nil and study content is centered, also center header and actions."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-study-top-padding 1
  "Number of blank lines inserted above the study card overview."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-study-autoplay-question-audio t
  "When non-nil, automatically play the first question audio on new cards."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-study-autoplay-answer-audio t
  "When non-nil, automatically play the first answer audio on reveal."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-study-show-overview nil
  "When non-nil, show deck and remaining counters in study mode."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-study-show-flag t
  "When non-nil, show current card flag in study mode when present."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-study-show-leech t
  "When non-nil, show current card leech marker in study mode when present."
  :type 'boolean
  :group 'emacs-anki)

(defcustom emacs-anki-study-horizontal-min-pane-width 40
  "Minimum per-pane width to keep horizontal Q/A layout readable.
If horizontal panes are narrower than this during answer view, layout falls
back to vertical for that render."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-study-auto-fullscreen-min-width 200
  "Minimum window width for auto fullscreen study layout."
  :type 'integer
  :group 'emacs-anki)

(defcustom emacs-anki-study-auto-fullscreen-min-height 48
  "Minimum window height for auto fullscreen study layout."
  :type 'integer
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
(defvar emacs-anki--study-typed-input nil)
(defvar emacs-anki--study-typed-checked nil)
(defvar emacs-anki--study-typed-correct nil)
(defvar emacs-anki--browser-query "")
(defvar emacs-anki--browser-query-history nil)
(defconst emacs-anki--browser-query-snippets
  '(""
    "deck:current"
    "deck:*"
    "deck:foo::bar"
    "-deck:filtered"
    "tag:marked"
    "tag:leech"
    "tag:*"
    "tag:*foo*"
    "is:new"
    "is:learn"
    "is:review"
    "is:due"
    "is:suspended"
    "is:buried"
    "flag:0"
    "flag:1"
    "flag:2"
    "flag:3"
    "flag:4"
    "flag:5"
    "flag:6"
    "flag:7"
    "nid:"
    "cid:"
    "front:"
    "back:"
    "note:"
    "card:"
    "rated:1"
    "rated:1:2"
    "added:7"
    "prop:due<=1"
    "prop:lapses>7"
    "(tag:foo or tag:bar)")
  "Helpful Anki browser query snippets for completion.")
(defvar emacs-anki--browser-total 0)
(defvar emacs-anki--sync-job-id nil)
(defvar emacs-anki--sync-started-at nil)
(defvar emacs-anki--sync-poll-timer nil)
(defvar emacs-anki--export-job-id nil)
(defvar emacs-anki--export-poll-timer nil)
(defvar emacs-anki--auto-sync-timer nil)
(defvar emacs-anki--startup-sync-timer nil)
(defvar emacs-anki--auto-sync-hooks-installed nil)
(defvar emacs-anki--sync-running nil)
(defvar emacs-anki--export-running nil)
(defvar emacs-anki--sync-last-auto nil)
(defvar emacs-anki--sync-dirty nil)
(defvar emacs-anki--startup-sync-done nil)
(defvar emacs-anki--sync-auth-ready nil)
(defvar emacs-anki--sync-last-dirty-at nil)
(defvar emacs-anki--sync-last-dirty-reason nil)
(defvar emacs-anki--stats-period nil)
(defvar emacs-anki--mode-line-sync "")
(defvar emacs-anki--sync-spinner-index 0)
(defvar emacs-anki--collection-path-cache nil)
(defvar emacs-anki--shr-default-tag-img nil)
(defvar emacs-anki-study-mode-map)
(defvar emacs-anki--render-max-width-chars nil)
(defvar emacs-anki--study-resize-guard nil)
(defvar emacs-anki--render-window nil)
(defvar emacs-anki--render-use-fonts t)
(defvar emacs-anki--study-last-autoplay-token nil)
(defvar emacs-anki--bridge-script-mtime nil)
(defvar emacs-anki--org-create-job nil)
(defvar emacs-anki--org-create-timer nil)
(defvar emacs-anki--org-sync-job nil)
(defvar emacs-anki--org-sync-timer nil)
(defvar emacs-anki--org-media-cache nil)
(defvar emacs-anki--org-htmlize-available nil)
(defvar emacs-anki--org-open-note-job nil)
(defvar emacs-anki--org-open-note-timer nil)
(defvar emacs-anki--org-import-job nil)
(defvar emacs-anki--org-import-timer nil)

(defconst emacs-anki--org-content-hash-property "ANKI_CONTENT_HASH")

(defconst emacs-anki--org-import-hash-property "ANKI_IMPORT_HASH"
  "Property holding a note's field hash in import's own representation.

`emacs-anki--org-content-hash-property' hashes fields in whatever space
sync last pushed them (raw, or HTML-exported when
`emacs-anki-org-export-note-fields-on-push' is non-nil); import computes a
hash from the different, always-raw representation it reads a card back
in (`emacs-anki--org-import-note-hash').  Comparing an import-space hash
against a push-space one never reliably matches (CRITICAL-A): once a note
had ever been pushed, import's own skip check read every later import of
it as changed, rewrote it from Anki's own (possibly lossy, re-exported)
representation, and pushed that straight back on the very next sync, even
when nothing on the Anki side had actually changed.

This property is written in import's space by both directions: sync
computes it from the exact value it is about to send, run through the
same normalization import applies to a value fetched from Anki, so a
later import sees a hash it can compare itself against directly; import
itself also stamps it from the `note-hash' it already computed for the
note it just wrote, so two imports in a row with no intervening sync (and
no Anki-side change) also skip.

Meaningful only for the two styles import itself renders,
`field-headings' and `heading-body' (see
`emacs-anki--org-spec-import-hash'); a note pushed in another style has no
`ANKI_IMPORT_HASH', and import's skip check falls back to comparing
`emacs-anki--org-content-hash-property', matching its pre-round-5
behavior for that case.")

(defconst emacs-anki--org-import-hash-version "v2:"
  "Prefix on every `ANKI_IMPORT_HASH' value written by the CURRENT hash
algorithm (`emacs-anki--org-import-note-hash'/
`emacs-anki--org-spec-import-hash', via `emacs-anki--org-import-hash-tag').

CRITICAL-R7-1 (round 7): before this version, the shr-based HTML->plain-text
step inside `emacs-anki--org-import-html-to-org' returned shr's rendered
text with shr's own text properties (`face', wrap/line-prefix from
`shr-indentation', and similar) still attached, and
`emacs-anki--org-content-hash' hashes `prin1-to-string' of its input, which
serializes those properties right alongside the text. Any field that had
ever gone through that path -- in practice most fields, since
`emacs-anki-org-export-note-fields-on-push' wraps even plain text in
`<p>...</p>' by default -- got a hash that could never again equal one
computed from the org side's always-property-free
`buffer-substring-no-properties' read
(`emacs-anki--org-import-current-content-hash'), even moments after being
stamped with nothing edited in between. Fixed at the source
(`emacs-anki--html-to-plain-text' now reads the shr buffer with
`buffer-substring-no-properties').

That source fix changes the hash space for any field that ever exercised
the shr path: a value already on disk, computed under the OLD
(property-poisoned) algorithm, can never again equal a freshly computed
one, even though the underlying text never changed. Tagging every hash
this version computes with this prefix, and treating a stored value that
does not carry it as though `ANKI_IMPORT_HASH' were simply absent (see
`emacs-anki--org-entry-import-hash'), routes every such note through the
SAME already-safe \"no baseline yet\" paths this code already has for a
note that never had the property at all (MAJOR-C's bootstrap-on-skip; M6's
own \"nothing to detect a conflict against\"; import's own legacy
`ANKI_CONTENT_HASH' fallback) -- so upgrading to this fix costs each
previously-affected note exactly one push/pull cycle to acquire a freshly
tagged baseline, not a permanent refusal loop (an untagged value is never
compared against a fresh one, so it can never mismatch forever) and not
silent data loss (the same conflict/local-edit protections that already
guard a baseline-less note keep guarding it during that one cycle).")

(defun emacs-anki--org-import-hash-tag (hash)
  "Prefix HASH with `emacs-anki--org-import-hash-version', or return nil
unchanged. Every writer of `ANKI_IMPORT_HASH' must route its computed
value through this function; see that constant's docstring."
  (and hash (concat emacs-anki--org-import-hash-version hash)))

(defconst emacs-anki--org-fingerprint-property "ANKI_ORG_FINGERPRINT"
  "Property holding a note subtree's deterministic org-text fingerprint.

Distinct from `emacs-anki--org-content-hash-property', which hashes a
note's Anki-facing field values (raw or HTML-exported, depending on the
push pipeline) and is used to detect when those values need pushing.
This property instead hashes the subtree's own literal org text --
heading, drawer, and body -- and exists only to answer \"did the user
edit this heading's org text since import or sync last touched it\".

The two cannot substitute for each other: once a note is pushed, its
ANKI_CONTENT_HASH reflects the HTML-exported form of its fields, but a
later import computes a fresh hash from the raw (unexported) fields to
compare against -- the two pipelines represent the same text
differently, so that comparison never matches and a synced note's next
import always reported (wrongly) that it had local edits.  Comparing
raw org text against a raw org text snapshot instead needs no shared
representation with either push pipeline.")

(add-hook 'window-size-change-functions #'emacs-anki--study-window-size-change)

(defconst emacs-anki--sync-spinner-frames ["-" "\\" "|" "/"])

(defconst emacs-anki--script-template-hidden-element-ids
  '("static_keys" "random_keys" "choices" "typeans" "scr-keyboard" "HintButton" "correctAnswer" "btn-reveal"
    "anki-cloze" "cloze-config" "default-cloze-config" "cloze-source" "rendered-cloze" "reveal-all-button")
  "Element IDs commonly used as JS template helper/noise blocks.")

(defconst emacs-anki--simple-cloze-overlapper-hidden-element-ids
  '("cloze-original" "cloze-overlapping-config" "cloze-js-rendered")
  "Element IDs removed for simple cloze-overlapper fallback rendering.")

(defconst emacs-anki--simple-cloze-overlapper-visible-element-ids
  '("cloze-anki-rendered" "cloze-is-back")
  "Element IDs unhidden for simple cloze-overlapper fallback rendering.")


(defconst emacs-anki--menu-hint-default
  '(("d" "decks" "deck_tree_flat") ("r" "review" "study_next")
    ("b" "browser" "browser_search") ("s" "stats" "stats_report")
    ("y" "sync" "sync_start") ("p" "plugins" "plugins_list")
    ("i/x" "io" "note_create" "export_start")
    ("I/X" "io+" "note_create" "export_start")
    ("l" "login" "sync_login") ("c" "settings") ("?" "menu"))
  "Help-line entries for the dashboard.

Each entry is (KEYS LABEL . APIS): the keys as they are shown, the word next
to them, and the API names the command behind them needs.  An entry with no
API needs no backend and is always offered; an entry with several is offered
while any one of them is served, because its keys do different things.

The APIs live here rather than in a table keyed on the letter.  A letter does
not identify a command: `B\=' browses from the deck table and buries in the
browser, and one table answered the same for both.  Everything absent from
that table was also offered unconditionally, which was most of the browser.")

(defconst emacs-anki--menu-hint-decks
  '(("RET" "deck") ("TAB" "collapse") ("B" "browse" "browser_search")
    ("P" "custom-study" "filtered_deck_create")
    ("R/E/O" "filtered" "filtered_deck_rebuild" "filtered_deck_empty"
     "filtered_deck_order_labels")
    ("b" "browser" "browser_search") ("s" "stats" "stats_report")
    ("y" "sync" "sync_start") ("p" "plugins" "plugins_list")
    ("i/x" "io" "note_create" "export_start")
    ("I/X" "io+" "note_create" "export_start")
    ("l" "login" "sync_login") ("c" "settings") ("?" "menu"))
  "Help-line entries for the deck table.  See `emacs-anki--menu-hint-default\='.")

(defconst emacs-anki--menu-hint-deck
  '(("RET" "study" "study_next") ("P" "custom-study" "filtered_deck_create")
    ("B" "browse" "browser_search")
    ("R/E/O" "filtered" "filtered_deck_rebuild" "filtered_deck_empty"
     "filtered_deck_order_labels")
    ("d" "decks" "deck_tree_flat") ("b" "browser" "browser_search")
    ("s" "stats" "stats_report") ("y" "sync" "sync_start")
    ("i/x" "io" "note_create" "export_start")
    ("I/X" "io+" "note_create" "export_start") ("?" "menu"))
  "Help-line entries for a deck\='s detail view.")

(defconst emacs-anki--menu-hint-study
  '(("SPC" "reveal") ("v/V" "uncover") ("t" "type") ("1-4" "rate" "study_answer")
    ("A/H/G/E" "answer" "study_answer") ("TAB" "buttons") ("RET" "trigger")
    ("m/z" "mark/leech" "note_tags_add") ("j/J" "tags" "note_tags_add"
     "note_tags_remove")
    ("f" "flag" "cards_set_flag") ("o" "org") ("L" "layout")
    ("P" "custom" "filtered_deck_create")
    ("R/e" "filtered" "filtered_deck_rebuild" "filtered_deck_empty")
    ("K" "resched" "cards_reschedule") ("u" "undo" "study_undo")
    ("d/b/s/y" "move" "deck_tree_flat" "browser_search" "stats_report"
     "sync_start")
    ("i/x" "io" "note_create" "export_start")
    ("I/X" "io+" "note_create" "export_start") ("?" "menu"))
  "Help-line entries for the reviewer.")

(defconst emacs-anki--menu-hint-browser
  '(("/" "search" "browser_search") ("Q" "cards" "browser_card")
    ("RET" "open" "browser_card") ("o" "org") ("g" "refresh" "browser_search")
    ("P" "study" "study_next") ("m/z" "mark/leech" "browser_card"
     "note_tags_add")
    ("t/T" "tags" "note_tags_add" "note_tags_remove")
    ("f" "flag" "cards_set_flag")
    ("S/U/B/M/N/F" "sched" "cards_suspend" "cards_unsuspend" "cards_bury"
     "cards_unbury" "cards_forget")
    ("K" "resched" "cards_reschedule") ("D" "due" "cards_set_due_date")
    ("d/r/s/y" "move" "deck_tree_flat" "study_next" "stats_report"
     "sync_start")
    ("i/x" "io" "note_create" "export_start")
    ("I/X" "io+" "note_create" "export_start") ("?" "menu"))
  "Help-line entries for the card browser.")

(defconst emacs-anki--flag-choice-alist
  '(("0 None" . 0)
    ("1 Red" . 1)
    ("2 Orange" . 2)
    ("3 Green" . 3)
    ("4 Blue" . 4)
    ("5 Pink" . 5)
    ("6 Turquoise" . 6)
    ("7 Purple" . 7)))

(defconst emacs-anki--filtered-order-alist
  '(("Oldest reviewed first" . "OLDEST_REVIEWED_FIRST")
    ("Random" . "RANDOM")
    ("Intervals ascending" . "INTERVALS_ASCENDING")
    ("Intervals descending" . "INTERVALS_DESCENDING")
    ("Lapses" . "LAPSES")
    ("Added" . "ADDED")
    ("Due" . "DUE")
    ("Reverse added" . "REVERSE_ADDED")
    ("Retrievability ascending" . "RETRIEVABILITY_ASCENDING")
    ("Retrievability descending" . "RETRIEVABILITY_DESCENDING"))
  "Order labels for filtered deck search term sorting.")

(defconst emacs-anki--import-format-choice-alist
  '(("Auto (from extension)" . auto)
    ("Package (.apkg/.colpkg/.zip)" . package)
    ("CSV/Text (delimiter-aware)" . csv))
  "Display labels for import format choice prompt.")

(defconst emacs-anki--export-format-choice-alist
  '(("apkg - Deck package" . "apkg")
    ("colpkg - Full collection package" . "colpkg")
    ("notes_txt - Notes text export" . "notes_txt")
    ("cards_txt - Cards text export" . "cards_txt"))
  "Display labels for export format choice prompt.")

(defun emacs-anki--menu-entry-available-p (entry)
  "Return non-nil when the active backend can serve ENTRY\='s command.
An entry naming no API needs no backend.  An entry naming several is offered
while any one is served: its keys do different things."
  (let ((apis (cddr entry)))
    (or (null apis)
        (seq-some #'emacs-anki-backend-supports-p apis))))

(defun emacs-anki--filter-menu-hint (entries)
  "Drop ENTRIES whose command the active backend cannot serve.

An entry leaves whole.  A menu that lists what the backend refuses overstates
what works; a label left without its key understates it to the point of being
unreadable.  Filtering the entry avoids both."
  (seq-filter #'emacs-anki--menu-entry-available-p entries))

(defun emacs-anki--menu-hint-entries (mode)
  "Return the help-line entries MODE offers under the active backend."
  (emacs-anki--filter-menu-hint
   (cond
    ((eq mode 'emacs-anki-study-mode) emacs-anki--menu-hint-study)
    ((eq mode 'emacs-anki-browser-mode) emacs-anki--menu-hint-browser)
    ((eq mode 'emacs-anki-deck-mode) emacs-anki--menu-hint-deck)
    ((eq mode 'emacs-anki-decks-mode) emacs-anki--menu-hint-decks)
    (t emacs-anki--menu-hint-default))))

(defun emacs-anki--menu-hint-for-mode (mode)
  "Return MODE's help line as text, for the active backend."
  (mapconcat (lambda (entry) (format "[%s] %s" (car entry) (cadr entry)))
             (emacs-anki--menu-hint-entries mode)
             " "))

(defun emacs-anki--insert-inline-help-line (&optional mode)
  (let ((entries (emacs-anki--menu-hint-entries (or mode major-mode)))
        (first t))
    (dolist (entry entries)
      (unless first (insert " "))
      (setq first nil)
      (insert (propertize (format "[%s]" (car entry))
                          'face 'emacs-anki-hint-key-face))
      (insert " ")
      (insert (propertize (cadr entry) 'face 'emacs-anki-hint-label-face)))
    (insert "\n\n")))

(defun emacs-anki--study-chrome-prefix (&optional block-width)
  "Return horizontal left-padding spaces for study chrome blocks."
  (if (and emacs-anki-study-center-chrome
           (not (eq emacs-anki-study-content-centering 'never)))
      (let* ((win-w (max 20 (emacs-anki--study-window-width)))
             (target-w (min win-w (or block-width emacs-anki-study-max-width)))
             (pad (max 0 (/ (- win-w target-w) 2))))
        (if (> pad 0) (make-string pad ?\s) ""))
    ""))

(defun emacs-anki--insert-study-overview (deck new lrn rev &optional left-prefix)
  (let ((pfx (or left-prefix "")))
    (when (> emacs-anki-study-top-padding 0)
      (insert-char ?\n emacs-anki-study-top-padding))
    (insert pfx)
    (insert (propertize "Deck: " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize (or deck "(current)") 'face 'emacs-anki-study-deck-face))
    (insert "\n")
    (insert pfx)
    (insert (propertize "Remaining " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize "New " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize (number-to-string new) 'face 'emacs-anki-study-new-count-face))
    (insert (propertize " / " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize "Learn " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize (number-to-string lrn) 'face 'emacs-anki-study-learn-count-face))
    (insert (propertize " / " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize "Review " 'face 'emacs-anki-study-meta-label-face))
    (insert (propertize (number-to-string rev) 'face 'emacs-anki-study-review-count-face))
    (insert "\n\n")))

(defun emacs-anki--study-card-flag (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (raw (or (alist-get 'flag target nil nil #'equal)
                  (alist-get 'userFlag target nil nil #'equal)
                  (alist-get 'flags target nil nil #'equal)
                  0)))
    (max 0 (min 7 (if (numberp raw) raw (string-to-number (format "%s" raw)))))))

(defun emacs-anki--study-card-marked-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (marked (or (alist-get 'marked target nil nil #'equal)
                     (alist-get 'isMarked target nil nil #'equal)
                     (alist-get 'mark target nil nil #'equal)
                     nil))
         (tags (alist-get 'tags target nil nil #'equal)))
    (or (and (numberp marked) (> marked 0))
        (and (stringp marked)
             (member (downcase marked) '("1" "t" "true" "yes" "marked")))
        (eq marked t)
        (and (listp tags)
             (seq-some (lambda (tag)
                         (string= (downcase (format "%s" tag)) "marked"))
                       tags)))))

(defun emacs-anki--study-card-leech-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (leech (or (alist-get 'leech target nil nil #'equal)
                    (alist-get 'isLeech target nil nil #'equal)
                    nil))
         (tags (alist-get 'tags target nil nil #'equal)))
    (or (and (numberp leech) (> leech 0))
        (and (stringp leech)
             (member (downcase leech) '("1" "t" "true" "yes" "leech")))
        (eq leech t)
        (and (listp tags)
             (seq-some (lambda (tag)
                         (string= (downcase (format "%s" tag)) "leech"))
                       tags)))))

(defun emacs-anki--study-detect-card-flag (card-id)
  (let ((flag 0)
        (idx 1))
    (while (and (<= idx 7) (= flag 0))
      (let* ((query (format "cid:%s flag:%s" card-id idx))
             (res (ignore-errors
                    (emacs-anki--rpc "browser_search"
                                     `((query . ,query)
                                       (offset . 0)
                                       (limit . 1))
                                     20)))
             (rows (and res (alist-get 'rows res nil nil #'equal))))
        (when rows
          (setq flag idx))
        (setq idx (1+ idx))))
    flag))

(defun emacs-anki--study-detect-card-marked (card-id)
  (let* ((query (format "cid:%s tag:marked" card-id))
         (res (ignore-errors
                (emacs-anki--rpc "browser_search"
                                 `((query . ,query)
                                   (offset . 0)
                                   (limit . 1))
                                 20)))
         (rows (and res (alist-get 'rows res nil nil #'equal))))
    (and rows t)))

(defun emacs-anki--study-detect-card-leech (card-id)
  (let* ((query (format "cid:%s tag:leech" card-id))
         (res (ignore-errors
                (emacs-anki--rpc "browser_search"
                                 `((query . ,query)
                                   (offset . 0)
                                   (limit . 1))
                                 20)))
         (rows (and res (alist-get 'rows res nil nil #'equal))))
    (and rows t)))

(defun emacs-anki--study-enrich-markers (card)
  (if (not card)
      card
    (let* ((card-id (alist-get 'cardId card nil nil #'equal))
           (has-flag (or (assoc 'flag card)
                         (assoc 'userFlag card)
                         (assoc 'flags card)))
           (has-marked (or (assoc 'marked card)
                           (assoc 'isMarked card)
                           (assoc 'mark card)
                           (assoc 'tags card)))
           (has-leech (or (assoc 'leech card)
                          (assoc 'isLeech card)
                          (assoc 'tags card))))
      (if (or (not card-id) (and has-flag has-marked has-leech))
          card
        (let ((result card))
          (unless has-flag
            (setq result (cons (cons 'flag (emacs-anki--study-detect-card-flag card-id)) result)))
          (unless has-marked
            (setq result (cons (cons 'marked (emacs-anki--study-detect-card-marked card-id)) result)))
          (unless has-leech
            (setq result (cons (cons 'leech (emacs-anki--study-detect-card-leech card-id)) result)))
          result)))))

(defun emacs-anki--study-flag-label-color (flag)
  (pcase flag
    (1 '("Red" "#E74C3C"))
    (2 '("Orange" "#E67E22"))
    (3 '("Green" "#27AE60"))
    (4 '("Blue" "#3498DB"))
    (5 '("Pink" "#E84393"))
    (6 '("Turquoise" "#1ABC9C"))
    (7 '("Purple" "#8E44AD"))
    (_ nil)))

(defun emacs-anki--flag-label (flag)
  (or (car (emacs-anki--study-flag-label-color flag))
      "None"))

(defun emacs-anki--read-flag (&optional prompt)
  (or (alist-get
       (completing-read (or prompt "Flag (0-7): ")
                        (mapcar #'car emacs-anki--flag-choice-alist)
                        nil t nil nil "0 None")
       emacs-anki--flag-choice-alist nil nil #'equal)
      0))

(defun emacs-anki--read-filtered-order (&optional prompt)
  (or (alist-get
       (completing-read (or prompt "Filtered order: ")
                        (mapcar #'car emacs-anki--filtered-order-alist)
                        nil t nil nil "Oldest reviewed first")
       emacs-anki--filtered-order-alist nil nil #'equal)
      "OLDEST_REVIEWED_FIRST"))

(defun emacs-anki--read-reschedule-range (&optional min-prompt max-prompt)
  (let* ((min-days (read-number (or min-prompt "Minimum interval days: ") 1))
         (max-days (read-number (or max-prompt "Maximum interval days: ") min-days)))
    (when (< min-days 0)
      (user-error "Minimum interval must be >= 0"))
    (when (< max-days min-days)
      (user-error "Maximum interval must be >= minimum interval"))
    (list min-days max-days)))

(defun emacs-anki--insert-study-markers (card)
  (let* ((flag (emacs-anki--study-card-flag card))
         (flag-meta (emacs-anki--study-flag-label-color flag))
         (marked (emacs-anki--study-card-marked-p card))
         (leech (and emacs-anki-study-show-leech
                     (emacs-anki--study-card-leech-p card)))
         pieces)
    (when marked
      (push (propertize "[Marked]" 'face 'emacs-anki-study-marked-face) pieces))
    (when leech
      (push (propertize "[Leech]" 'face 'emacs-anki-study-leech-face) pieces))
    (when flag-meta
      (push (propertize (format "[Flag: %s]" (car flag-meta))
                        'face `(:foreground ,(cadr flag-meta) :weight bold))
            pieces))
    (when pieces
      (insert (propertize "Marks: " 'face 'emacs-anki-study-meta-label-face))
      (insert (mapconcat #'identity (nreverse pieces) " "))
      (insert "\n\n"))))

(defun emacs-anki--insert-section-heading (title)
  (insert (propertize (format "=== %s ===\n" title)
                      'face '(:weight bold :height 1.1)))
  (insert (propertize (make-string (+ 8 (length title)) ?-) 'face 'shadow))
  (insert "\n"))

(defun emacs-anki--ensure-inline-help-line (&optional mode)
  "Put the help line, and any caveat, at the top of the buffer exactly once.

Rewritten on every print rather than set once.  `tabulated-list-print' does
not own the lines above its entries, so this is where text that must survive
a refresh lives -- and `header-line-format' is not, because
`tabulated-list-init-header' takes that variable for the column header."
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char (point-min))
      ;; Delete the block this function wrote last time, however many lines it
      ;; was.  Counting lines here is what made adding one to it unsafe.
      (let ((end (next-single-property-change (point) 'emacs-anki-help-block)))
        (when (get-text-property (point) 'emacs-anki-help-block)
          (delete-region (point) (or end (point-max)))))
      (let ((start (point)))
        (emacs-anki--insert-inline-help-line mode)
        (let ((caveat (and (eq (or mode major-mode) 'emacs-anki-decks-mode)
                           (emacs-anki--deck-counts-caveat))))
          (when caveat
            (insert (propertize caveat 'face 'emacs-anki-hint-label-face))
            (insert "\n\n")))
        (put-text-property start (point) 'emacs-anki-help-block t)))))

(defvar emacs-anki--mouse-menu
  (easy-menu-create-menu
   "Emacs-Anki"
   '("Emacs-Anki"
     ["Decks" emacs-anki-decks t]
     ["Review" emacs-anki-study t]
     ["Browser" emacs-anki-browser-entry t]
     ["Stats" emacs-anki-stats t]
     ["Sync" emacs-anki-sync t]
     ["Plugins" emacs-anki-plugins t]
     ["Import" emacs-anki-import-file t]
     ["Import (Advanced)" emacs-anki-import-file-advanced t]
     ["Export" emacs-anki-export-file t]
     ["Export (Advanced)" emacs-anki-export-file-advanced t]
     ["Login" emacs-anki-login-command t]
     ["Settings" emacs-anki-settings t]
     ["Home" emacs-anki-home t]
     ["Menu" emacs-anki-menu t])))

(defvar emacs-anki--mouse-menu-decks
  (easy-menu-create-menu
   "Deck"
   '("Deck"
     ["Open deck details" emacs-anki-decks-open-detail t]
     ["Toggle collapse" emacs-anki-decks-toggle-subtree t]
     ["Collapse all" emacs-anki-decks-collapse-all t]
     ["Expand all" emacs-anki-decks-expand-all t]
     ["Browse selected deck" emacs-anki-decks-browse t]
     ["Custom study" emacs-anki-decks-custom-study t]
     ["Rebuild filtered" emacs-anki-decks-filtered-rebuild t]
     ["Empty filtered" emacs-anki-decks-filtered-empty t]
     ["Filtered order labels" emacs-anki-decks-filtered-order-labels t]
     ["Main menu" emacs-anki-menu t])))

(defvar emacs-anki--mouse-menu-deck
  (easy-menu-create-menu
   "Deck Detail"
   '("Deck Detail"
     ["Start study" emacs-anki-decks-start-study t]
     ["Browse deck" emacs-anki-decks-browse t]
     ["Custom study" emacs-anki-decks-custom-study t]
     ["Rebuild filtered" emacs-anki-decks-filtered-rebuild t]
     ["Empty filtered" emacs-anki-decks-filtered-empty t]
     ["Filtered order labels" emacs-anki-decks-filtered-order-labels t]
     ["Back to decks" emacs-anki-decks t]
     ["Main menu" emacs-anki-menu t])))

(defvar emacs-anki--mouse-menu-study
  (easy-menu-create-menu
   "Study"
   '("Study"
     ["Reveal answer" emacs-anki-study-show-answer t]
     ["Type answer" emacs-anki-study-type-answer t]
     ["Toggle marked" emacs-anki-study-toggle-marked t]
     ["Toggle leech tag (info)" emacs-anki-study-toggle-leech t]
     ["Add tags" emacs-anki-study-tags-add t]
     ["Remove tags" emacs-anki-study-tags-remove t]
     ["Answer Again" emacs-anki-study-answer-again t]
     ["Answer Hard" emacs-anki-study-answer-hard t]
     ["Answer Good" emacs-anki-study-answer-good t]
     ["Answer Easy" emacs-anki-study-answer-easy t]
     ["Custom study query" emacs-anki-study-custom-study t]
     ["Rebuild filtered" emacs-anki-study-filtered-rebuild t]
     ["Empty filtered" emacs-anki-study-filtered-empty t]
     ["Set flag" emacs-anki-study-set-flag t]
     ["Reschedule interval" emacs-anki-study-reschedule-card t]
     ["Set due" emacs-anki-study-set-due-date t]
     ["Undo" emacs-anki-study-undo t]
     ["Main menu" emacs-anki-menu t])))

(defvar emacs-anki--mouse-menu-browser
  (easy-menu-create-menu
   "Browser"
   '("Browser"
     ["Search" emacs-anki-browser-search t]
     ["Search cards" emacs-anki-browser-search-cards t]
     ["Study selected" emacs-anki-browser-study-selected t]
     ["Open card" emacs-anki-browser-open-card t]
     ["Refresh" emacs-anki-browser-refresh t]
     "--"
     ["Suspend" emacs-anki-browser-suspend-card t]
     ["Unsuspend" emacs-anki-browser-unsuspend-card t]
     ["Bury" emacs-anki-browser-bury-card t]
     ["Bury note" emacs-anki-browser-bury-note t]
     ["Unbury" emacs-anki-browser-unbury-card t]
     ["Forget" emacs-anki-browser-forget-card t]
     ["Set flag" emacs-anki-browser-set-flag t]
     ["Set due" emacs-anki-browser-set-due-date t]
     ["Reschedule interval" emacs-anki-browser-reschedule-card t]
     "--"
     ["Toggle marked tag" emacs-anki-browser-toggle-marked t]
     ["Toggle leech tag (info)" emacs-anki-browser-toggle-leech t]
     ["Add tags" emacs-anki-browser-tags-add t]
     ["Remove tags" emacs-anki-browser-tags-remove t]
     ["Main menu" emacs-anki-menu t])))

(defconst emacs-anki--menu-bar-spec
  '("Emacs-Anki"
    ["Decks" emacs-anki-decks t]
    ["Review" emacs-anki-study t]
    ["Browser" emacs-anki-browser-entry t]
    ["Stats" emacs-anki-stats t]
    ["Sync" emacs-anki-sync t]
    ["Plugins" emacs-anki-plugins t]
    ["Import" emacs-anki-import-file t]
    ["Import (Advanced)" emacs-anki-import-file-advanced t]
    ["Export" emacs-anki-export-file t]
    ["Export (Advanced)" emacs-anki-export-file-advanced t]
    ["Login" emacs-anki-login-command t]
    ["Settings" emacs-anki-settings t]
    ["Home" emacs-anki-home t]
    ["Menu" emacs-anki-menu t]))

(defun emacs-anki-popup-menu (event)
  "Open mouse menu for EVENT."
  (interactive "e")
  (when event
    (mouse-set-point event))
  (popup-menu
   (pcase major-mode
     ('emacs-anki-decks-mode emacs-anki--mouse-menu-decks)
     ('emacs-anki-deck-mode emacs-anki--mouse-menu-deck)
     ('emacs-anki-study-mode emacs-anki--mouse-menu-study)
     ('emacs-anki-browser-mode emacs-anki--mouse-menu-browser)
     (_ emacs-anki--mouse-menu))))

(transient-define-prefix emacs-anki-menu-general ()
  "General emacs-anki command menu."
  [["Move"
    ("d" "Decks" emacs-anki-decks)
    ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser-entry)
    ("h" "Home" emacs-anki-home)]
   ["Actions"
     ("s" "Stats" emacs-anki-stats)
     ("y" "Sync" emacs-anki-sync)
     ("p" "Plugins" emacs-anki-plugins)
     ("v" "CSV preview" emacs-anki-import-csv-preview)
     ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
    ("X" "Export (advanced)" emacs-anki-export-file-advanced)
    ("l" "Login" emacs-anki-login-command)
    ("c" "Settings" emacs-anki-settings)]])

(transient-define-prefix emacs-anki-menu-study ()
  "Study-focused command menu."
  [["Study"
    ("SPC" "Reveal" emacs-anki-study-show-answer)
    ("t" "Type answer" emacs-anki-study-type-answer)
    ("u" "Undo" emacs-anki-study-undo)
    ("n" "Next" emacs-anki-study-next)
    ("L" "Layout" emacs-anki-study-layout-menu)]
   ["Answers"
    ("a" "Again" emacs-anki-study-answer-again)
    ("h" "Hard" emacs-anki-study-answer-hard)
    ("g" "Good" emacs-anki-study-answer-good)
    ("E" "Easy" emacs-anki-study-answer-easy)]
   ["Card"
    ("S" "Suspend" emacs-anki-study-suspend-card)
    ("U" "Unsuspend" emacs-anki-study-unsuspend-card)
    ("B" "Bury" emacs-anki-study-bury-card)
    ("M" "Bury note" emacs-anki-study-bury-note)
    ("N" "Unbury" emacs-anki-study-unbury-card)
     ("F" "Forget" emacs-anki-study-forget-card)
     ("m" "Toggle marked" emacs-anki-study-toggle-marked)
     ("z" "Toggle leech tag (info)" emacs-anki-study-toggle-leech)
     ("j" "Add tags" emacs-anki-study-tags-add)
     ("J" "Remove tags" emacs-anki-study-tags-remove)
     ("f" "Set flag" emacs-anki-study-set-flag)
     ("K" "Reschedule interval" emacs-anki-study-reschedule-card)
     ("D" "Set due" emacs-anki-study-set-due-date)]
   ["Custom Study"
    ("P" "Custom study query" emacs-anki-study-custom-study)
    ("R" "Rebuild filtered" emacs-anki-study-filtered-rebuild)
    ("e" "Empty filtered" emacs-anki-study-filtered-empty)]
   ["Move"
      ("d" "Decks" emacs-anki-decks)
      ("b" "Browser" emacs-anki-browser-entry)
      ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
     ("X" "Export (advanced)" emacs-anki-export-file-advanced)
     ("s" "Stats" emacs-anki-stats)
     ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-study-layout-menu ()
  "Study layout menu."
  [["Study Layout"
    ("a" "Auto" emacs-anki-study-layout-auto)
    ("f" "Fullscreen" emacs-anki-study-layout-fullscreen)
    ("h" "Horizontal half (left/right)" emacs-anki-study-layout-horizontal-half)
    ("v" "Vertical half (top/bottom)" emacs-anki-study-layout-vertical-half)]])

(transient-define-prefix emacs-anki-menu-browser ()
  "Browser-focused command menu."
  [["Browser"
    ("/" "Search" emacs-anki-browser-search)
    ("Q" "Search cards" emacs-anki-browser-search-cards)
    ("P" "Study selected" emacs-anki-browser-study-selected)
    ("h" "Query help" emacs-anki-browser-query-help)
    ("RET" "Open card" emacs-anki-browser-open-card)
    ("g" "Refresh" emacs-anki-browser-refresh)
    ("S" "Suspend" emacs-anki-browser-suspend-card)
    ("U" "Unsuspend" emacs-anki-browser-unsuspend-card)
    ("B" "Bury" emacs-anki-browser-bury-card)
    ("M" "Bury note" emacs-anki-browser-bury-note)
    ("N" "Unbury" emacs-anki-browser-unbury-card)
    ("F" "Forget" emacs-anki-browser-forget-card)
    ("m" "Toggle marked" emacs-anki-browser-toggle-marked)
    ("z" "Toggle leech tag (info)" emacs-anki-browser-toggle-leech)
    ("t" "Add tags" emacs-anki-browser-tags-add)
    ("T" "Remove tags" emacs-anki-browser-tags-remove)
    ("f" "Set flag" emacs-anki-browser-set-flag)
    ("K" "Reschedule interval" emacs-anki-browser-reschedule-card)
    ("D" "Set due" emacs-anki-browser-set-due-date)]
   ["Move"
     ("d" "Decks" emacs-anki-decks)
     ("r" "Review" emacs-anki-study)
     ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
     ("X" "Export (advanced)" emacs-anki-export-file-advanced)
     ("s" "Stats" emacs-anki-stats)
     ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-decks ()
  "Deck-focused command menu."
    [["Decks"
     ("RET" "Open deck details" emacs-anki-decks-open-detail)
     ("TAB" "Toggle collapse subtree" emacs-anki-decks-toggle-subtree)
     ("B" "Browse selected deck" emacs-anki-decks-browse)
     ("P" "Custom study" emacs-anki-decks-custom-study)
     ("g" "Refresh" emacs-anki-decks-refresh)
       ("C" "Create deck" emacs-anki-decks-create)
      ("v" "CSV preview" emacs-anki-import-csv-preview)
      ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
     ("X" "Export (advanced)" emacs-anki-export-file-advanced)
     ("R" "Rebuild filtered" emacs-anki-decks-filtered-rebuild)
     ("E" "Empty filtered" emacs-anki-decks-filtered-empty)
     ("O" "Filtered order labels" emacs-anki-decks-filtered-order-labels)
     ("+" "Expand all" emacs-anki-decks-expand-all)
     ("-" "Collapse all" emacs-anki-decks-collapse-all)]
   ["Move"
     ("r" "Review" emacs-anki-study)
    ("b" "Browser" emacs-anki-browser-entry)
     ("s" "Stats" emacs-anki-stats)
     ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-deck ()
  "Deck detail command menu."
    [["Deck"
      ("RET" "Start study" emacs-anki-decks-start-study)
      ("B" "Browse deck" emacs-anki-decks-browse)
      ("P" "Custom study" emacs-anki-decks-custom-study)
      ("R" "Rebuild filtered" emacs-anki-decks-filtered-rebuild)
      ("E" "Empty filtered" emacs-anki-decks-filtered-empty)
      ("O" "Filtered order labels" emacs-anki-decks-filtered-order-labels)
      ("d" "Back to decks" emacs-anki-decks)]
     ["Move"
      ("b" "Browser" emacs-anki-browser-entry)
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
      ("b" "Browser" emacs-anki-browser-entry)
      ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
     ("X" "Export (advanced)" emacs-anki-export-file-advanced)
     ("y" "Sync" emacs-anki-sync)]])

(transient-define-prefix emacs-anki-menu-sync ()
  "Sync-focused command menu."
  [["Sync"
    ("y" "Sync now" emacs-anki-sync)
    ("l" "Login" emacs-anki-login-command)]
   ["Move"
      ("d" "Decks" emacs-anki-decks)
      ("r" "Review" emacs-anki-study)
      ("b" "Browser" emacs-anki-browser-entry)
      ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
     ("X" "Export (advanced)" emacs-anki-export-file-advanced)
     ("s" "Stats" emacs-anki-stats)]])

(transient-define-prefix emacs-anki-menu-plugins ()
  "Plugins-focused command menu."
   [["Plugins"
     ("g" "Refresh" emacs-anki-plugins)
     ("i" "Import" emacs-anki-import-file)
     ("I" "Import (advanced)" emacs-anki-import-file-advanced)
     ("x" "Export" emacs-anki-export-file)
     ("X" "Export (advanced)" emacs-anki-export-file-advanced)
     ("c" "Settings" emacs-anki-settings)]
   ["Move"
      ("d" "Decks" emacs-anki-decks)
      ("r" "Review" emacs-anki-study)
     ("b" "Browser" emacs-anki-browser-entry)
     ("s" "Stats" emacs-anki-stats)]])

(transient-define-prefix emacs-anki-menu-card ()
  "Card-focused command menu."
  [["Card"
    ("e" "Edit" emacs-anki-card-edit)
    ("S" "Suspend" emacs-anki-card-suspend)
    ("U" "Unsuspend" emacs-anki-card-unsuspend)
    ("B" "Bury" emacs-anki-card-bury)
    ("M" "Bury note" emacs-anki-card-bury-note)
    ("N" "Unbury" emacs-anki-card-unbury)
    ("F" "Forget" emacs-anki-card-forget)
    ("t" "Add tags" emacs-anki-card-tags-add)
    ("T" "Remove tags" emacs-anki-card-tags-remove)
    ("f" "Set flag" emacs-anki-card-set-flag)
    ("K" "Reschedule interval" emacs-anki-card-reschedule)
    ("D" "Set due" emacs-anki-card-set-due-date)
    ("r" "Review" emacs-anki-study)]
   ["Move"
    ("b" "Browser" emacs-anki-browser-entry)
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
    ("b" "Browser" emacs-anki-browser-entry)
    ("d" "Decks" emacs-anki-decks)]])

(defun emacs-anki-menu ()
  "Open context-aware transient menu for current emacs-anki buffer."
  (interactive)
  (pcase major-mode
    ('emacs-anki-decks-mode (emacs-anki-menu-decks))
    ('emacs-anki-deck-mode (emacs-anki-menu-deck))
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

(defun emacs-anki--media-directory-for (collection-path)
  "Return where COLLECTION-PATH\='s media lives, whether or not it exists.

Named after the collection file, which is Anki\='s own rule: measured against
Anki 26.8.1, `collection.anki2\=' gets `collection.media\=' and `mydeck.anki2\='
gets `mydeck.media\='.  Assuming the first name is right only while the file
is called that, and the pure Emacs backend writes media where Anki would --
so under any other name the images would arrive somewhere the cards never
look."
  (when collection-path
    (let* ((full (expand-file-name collection-path))
           (base (file-name-sans-extension (file-name-nondirectory full))))
      (expand-file-name (concat base ".media") (file-name-directory full)))))

(defun emacs-anki--media-base-url ()
  (let ((media-dir (emacs-anki--media-directory-for
                    (emacs-anki--effective-collection-path))))
    (when (and media-dir (file-directory-p media-dir))
      (concat "file://" (file-name-as-directory media-dir)))))

(defun emacs-anki--media-dir ()
  (let ((media-dir (emacs-anki--media-directory-for
                    (emacs-anki--effective-collection-path))))
    (when (and media-dir (file-directory-p media-dir))
      media-dir)))

(defvar emacs-anki--audio-process nil
  "Active external audio player process, stopped before playing the next clip.")

(defvar-local emacs-anki--study-last-window-size nil
  "Last `(WIDTH . HEIGHT)' rendered in the study window.")

(defun emacs-anki--media-file-path (filename)
  (let ((media-dir (emacs-anki--media-dir)))
    (unless media-dir
      (user-error "Could not locate the collection's media directory"))
    (let* ((root (file-name-as-directory (expand-file-name media-dir)))
           (resolved (expand-file-name filename root)))
      (unless (string-prefix-p root resolved)
        (user-error "Refusing media path outside collection.media: %s" filename))
      resolved)))

(defun emacs-anki--file-url-to-path (url)
  (when (and (stringp url) (string-prefix-p "file://" url))
    (url-unhex-string (substring url (length "file://")))))

(defun emacs-anki--image-max-width-pixels ()
  (when (display-graphic-p)
    (let* ((window (and (window-live-p emacs-anki--render-window)
                        emacs-anki--render-window))
           (char-width (max 1 (or (and window (frame-char-width (window-frame window)))
                                  (frame-char-width)
                                  8)))
           (override (and emacs-anki--render-max-width-chars
                          (integerp emacs-anki--render-max-width-chars)
                          (> emacs-anki--render-max-width-chars 0)
                          (* char-width emacs-anki--render-max-width-chars)))
           (window-pixels (ignore-errors (window-pixel-width window)))
           (frame-pixels (ignore-errors (frame-pixel-width (and window (window-frame window)))))
           (pixel-width (cond
                         (override override)
                         ((and (numberp window-pixels) (> window-pixels 0)) window-pixels)
                         ((and (numberp frame-pixels) (> frame-pixels 0)) frame-pixels)
                         (t nil))))
      (when pixel-width
        (max 100 (floor (* emacs-anki-image-max-width-ratio pixel-width)))))))

(defun emacs-anki--resolve-image-src-path (src)
  (cond
   ((or (not (stringp src)) (string-empty-p src)) nil)
   ((string-prefix-p "file://" src)
    (emacs-anki--file-url-to-path src))
   ((or (string-prefix-p "http://" src)
        (string-prefix-p "https://" src)
        (string-prefix-p "data:" src))
    nil)
   ((file-name-absolute-p src)
    src)
   (t
    (let ((media-dir (emacs-anki--media-dir)))
      (and media-dir (expand-file-name src media-dir))))))

(defun emacs-anki--shr-tag-img (dom)
  (let* ((src (dom-attr dom 'src))
         (alt (or (dom-attr dom 'alt) "[image]"))
         (file-path (emacs-anki--resolve-image-src-path src))
         (max-width (emacs-anki--image-max-width-pixels)))
    (condition-case _
        (cond
         ((not (display-graphic-p))
          (insert (propertize (format "[Image: %s]" (or src alt)) 'face 'shadow)))
         ((and file-path (file-readable-p file-path))
          (let ((image (if max-width
                           (create-image file-path nil nil :max-width max-width)
                         (create-image file-path nil nil))))
            (shr-ensure-newline)
            (insert-image image alt)
            (shr-ensure-newline)))
         ((and emacs-anki--shr-default-tag-img
               (or (and (stringp src) (string-prefix-p "http://" src))
                   (and (stringp src) (string-prefix-p "https://" src))
                   (and (stringp src) (string-prefix-p "data:" src))))
          (funcall emacs-anki--shr-default-tag-img dom))
         (t
          (insert (format "[Image missing: %s]" (or src "")))))
      (error
       (if emacs-anki--shr-default-tag-img
           (funcall emacs-anki--shr-default-tag-img dom)
         (insert (format "[Image error: %s]" (or src ""))))))))

(defun emacs-anki-stop-audio ()
  "Stop any currently playing `emacs-anki' external audio process."
  (interactive)
  (when (and emacs-anki--audio-process (process-live-p emacs-anki--audio-process))
    (ignore-errors (delete-process emacs-anki--audio-process)))
  (setq emacs-anki--audio-process nil))

(defun emacs-anki-play-media-file (filename)
  "Play media FILENAME from the active Anki collection.media directory."
  (interactive "sMedia filename: ")
  (let ((path (emacs-anki--media-file-path filename)))
    (unless (file-exists-p path)
      (user-error "Media file not found: %s" path))
    (emacs-anki-stop-audio)
    (cond
     ((and emacs-anki-audio-player-command
           (executable-find emacs-anki-audio-player-command))
      (setq emacs-anki--audio-process
            (start-process "emacs-anki-audio" nil emacs-anki-audio-player-command path)))
     ((executable-find "mpv")
      (setq emacs-anki--audio-process
            (start-process "emacs-anki-audio" nil "mpv" "--no-terminal" "--really-quiet" "--" path)))
     ((executable-find "ffplay")
      (setq emacs-anki--audio-process
            (start-process "emacs-anki-audio" nil "ffplay" "-nodisp" "-autoexit" "-loglevel" "quiet" path)))
     ((executable-find "afplay")
      (setq emacs-anki--audio-process
            (start-process "emacs-anki-audio" nil "afplay" path)))
     ((fboundp 'play-sound-file)
      (play-sound-file path))
     (t
      (user-error "No supported audio player found (set emacs-anki-audio-player-command)")))
    (message "Playing media: %s" filename)))

(defun emacs-anki--extract-sound-tags (html)
  (let ((case-fold-search t)
        (start 0)
        (value (or html ""))
        (files '()))
    (while (string-match "\\[sound:\\([^]]+\\)\\]" value start)
      (let ((name (string-trim (match-string 1 value))))
        (unless (string-empty-p name)
          (push name files)))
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

(defun emacs-anki--insert-html-section-with-media (html card side &optional audio-html)
  (let* ((io-rendered (and (stringp html)
                           (get-text-property 0 'emacs-anki-io-rendered html)))
         (clean-html (if io-rendered html (emacs-anki--strip-media-tokens html)))
         (audio-files (unless io-rendered
                        (emacs-anki--audio-files-for-side (or audio-html html) card side)))
         (label (if (eq side 'q) "Q" "A")))
    (if io-rendered
        (insert clean-html)
      (emacs-anki--insert-rendered-html clean-html))
    (insert "\n")
    (when audio-files
      (emacs-anki--insert-audio-buttons audio-files label))))

(defun emacs-anki--process-filter (_proc chunk)
  (if (not (string-search "\n" chunk))
      (setq emacs-anki--read-buffer
            (cond
             ((listp emacs-anki--read-buffer) (cons chunk emacs-anki--read-buffer))
             ((string-empty-p emacs-anki--read-buffer) (list chunk))
             (t (list chunk emacs-anki--read-buffer))))
    (let* ((buf (if (listp emacs-anki--read-buffer)
                    (apply #'concat (nreverse (cons chunk emacs-anki--read-buffer)))
                  (concat emacs-anki--read-buffer chunk)))
           (start 0)
           nl)
      (while (setq nl (string-search "\n" buf start))
        (let ((line (substring buf start nl)))
          (setq start (1+ nl))
          (unless (string-empty-p line)
            (condition-case err
                (emacs-anki--consume-line line)
              (error
               (with-current-buffer (get-buffer-create emacs-anki--proc-buffer)
                 (goto-char (point-max))
                 (insert (format "\n[emacs-anki ignored non-JSON line]\n%s\nerror: %s\n"
                                 line
                                 (error-message-string err)))))))))
      (setq emacs-anki--read-buffer
            (if (< start (length buf)) (substring buf start) "")))))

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
             :connection-type 'pipe
             :coding 'utf-8-unix
             :filter #'emacs-anki--process-filter
             :sentinel #'emacs-anki--process-sentinel)))
    (set-process-query-on-exit-flag emacs-anki--proc nil)
    (setq emacs-anki--read-buffer ""
          emacs-anki--sync-auth-ready nil
          emacs-anki--bridge-script-mtime
          (nth 5 (file-attributes emacs-anki-bridge-script))))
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
        emacs-anki--collection-path-cache nil
        emacs-anki--bridge-script-mtime nil)
  (when (emacs-anki--process-live-p)
    (delete-process emacs-anki--proc)
    (setq emacs-anki--proc nil)
    (message "emacs-anki bridge stopped")))

(defun emacs-anki--bridge-script-newer-p ()
  (let ((mtime (nth 5 (file-attributes emacs-anki-bridge-script))))
    (and emacs-anki--bridge-script-mtime
         mtime
         (time-less-p emacs-anki--bridge-script-mtime mtime))))

(defun emacs-anki--maybe-restart-stale-bridge ()
  (when (and (emacs-anki--process-live-p)
             (emacs-anki--bridge-script-newer-p))
    (emacs-anki-stop)))

(defun emacs-anki--next-id ()
  (setq emacs-anki--seq (1+ emacs-anki--seq)))

(defun emacs-anki--ensure-backend-ready ()
  "Prepare whichever backend is selected to serve a request.

Only the bridge backend has a process to start.  Starting it regardless would
put a Python process and an Emacs SQLite handle on one collection at the same
time, which is the two-writer case the backend layer exists to prevent."
  (when (eq emacs-anki-backend 'anki-native)
    (unless (emacs-anki--process-live-p)
      (emacs-anki-start))))

(defun emacs-anki--backend-live-p ()
  "Return non-nil when the active backend can serve a request right now.

The bridge serves once its process is running.  The pure Emacs backend has no
process at all -- it serves in this one -- so it is live as soon as there is a
collection for it to open.  Auto-sync asked `emacs-anki--process-live-p'
instead, which is never true for the second, so it never ran there."
  (if (eq emacs-anki-backend 'emacs-anki)
      (and (stringp emacs-anki-collection-path)
           (not (string-empty-p emacs-anki-collection-path)))
    (emacs-anki--process-live-p)))

(defconst emacs-anki--credential-apis '("sync_login" "sync_start" "sync_run")
  "Bridge RPC names whose arguments may carry plaintext sync passwords.")

(defun emacs-anki--request (api &optional args timeout)
  (emacs-anki--maybe-restart-stale-bridge)
  (unless (emacs-anki--process-live-p)
    (emacs-anki-start))
  (let* ((sensitive (member api emacs-anki--credential-apis))
         (debug-on-error (if sensitive nil debug-on-error))
         (backtrace-on-error-noninteractive
          (if sensitive nil backtrace-on-error-noninteractive))
         (id (emacs-anki--next-id))
         (ticket (vector nil nil nil nil))
         (payload nil)
         (frame nil)
         (deadline (+ (float-time) (or timeout 20.0))))
    (puthash id ticket emacs-anki--pending)
    (unwind-protect
        (progn
          (setq payload (json-encode `((id . ,id) (api . ,api) (args . ,(or args '())))))
          (setq frame (concat payload "\n"))
          (when sensitive
            (ignore-errors (clear-string payload)))
          (process-send-string emacs-anki--proc frame))
      (when sensitive
        (when (stringp payload) (ignore-errors (clear-string payload)))
        (when (stringp frame) (ignore-errors (clear-string frame)))))
    (while (and (not (aref ticket 0)) (emacs-anki--process-live-p) (< (float-time) deadline))
      (accept-process-output emacs-anki--proc 0.1))
    (remhash id emacs-anki--pending)
    (cond
     ((not (aref ticket 0))
      (error "Timeout waiting for backend response for %s" api))
     ((not (aref ticket 1))
      (error "%s" (or (aref ticket 3) "Unknown backend error")))
     (t (aref ticket 2)))))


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

(defun emacs-anki--assert-sync-allowed (api)
  "Signal unless the active backend can serve sync API and may reach the server.

Refuses before any credential prompt, not after it.  Gating the bridge process
stopped a process from starting; it did not stop the command, and the prompt
sat ahead of the refusal -- so the user typed an AnkiWeb password for an
operation that was never going to run.  A backend that can sync but is not
allowed to reach the configured server refuses too, and asking for a password
first would be asking for it on behalf of a request that never goes out."
  (unless (emacs-anki-backend-supports-p api)
    (signal 'emacs-anki-unsupported
            (list api "the active backend cannot sync")))
  (when (fboundp 'emacs-anki-elisp-sync--assert-endpoint-usable)
    (when (eq emacs-anki-backend 'emacs-anki)
      (emacs-anki-elisp-sync--assert-endpoint-usable))))

(defun emacs-anki-login (&optional email password)
  "Validate AnkiWeb login and store EMAIL for sync."
  (interactive)
  (emacs-anki--assert-sync-allowed "sync_login")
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
    ('emacs-anki-deck-mode (emacs-anki-deck-refresh))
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
  (define-key map (kbd "b") #'emacs-anki-browser-entry)
  (let ((j-binding (lookup-key map (kbd "j")))
        (k-binding (lookup-key map (kbd "k"))))
    (when (or (null j-binding) (numberp j-binding))
      (define-key map (kbd "j") #'next-line))
    (when (or (null k-binding) (numberp k-binding))
      (define-key map (kbd "k") #'previous-line)))
  (define-key map (kbd "s") #'emacs-anki-stats)
  (define-key map (kbd "y") #'emacs-anki-sync)
  (define-key map (kbd "p") #'emacs-anki-plugins)
  (define-key map (kbd "i") #'emacs-anki-import-file)
  (define-key map (kbd "I") #'emacs-anki-import-file-advanced)
  (define-key map (kbd "x") #'emacs-anki-export-file)
  (define-key map (kbd "X") #'emacs-anki-export-file-advanced)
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
    (forward-line 2)
    (when (eq major-mode 'emacs-anki-decks-mode)
      (while (and (not (eobp)) (null (tabulated-list-get-id)))
        (forward-line 1)))))

(defun emacs-anki--after-tabulated-list-print (&rest _)
  (when (derived-mode-p 'emacs-anki-decks-mode)
    (emacs-anki--decorate-tabulated-buffer)))

(advice-add 'tabulated-list-print :after #'emacs-anki--after-tabulated-list-print)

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
        emacs-anki--sync-started-at nil
        emacs-anki--sync-running nil
        emacs-anki--sync-spinner-index 0)
  (emacs-anki--set-mode-line-sync ""))

(defun emacs-anki--sync-elapsed-seconds ()
  (when (numberp emacs-anki--sync-started-at)
    (max 0.0 (- (float-time) emacs-anki--sync-started-at))))

(defun emacs-anki--sync-log-final-status (status &optional detail)
  (let ((elapsed (emacs-anki--sync-elapsed-seconds)))
    (emacs-anki--sync-log "Sync Result: %s" status)
    (when (and detail (not (string-empty-p detail)))
      (emacs-anki--sync-log "Sync Detail: %s" detail))
    (emacs-anki--sync-log "Finished at: %s" (format-time-string "%F %T"))
    (when elapsed
      (emacs-anki--sync-log "Elapsed: %.1fs" elapsed))))

(defun emacs-anki--cancel-export-poll ()
  (when (timerp emacs-anki--export-poll-timer)
    (cancel-timer emacs-anki--export-poll-timer))
  (setq emacs-anki--export-poll-timer nil))

(defun emacs-anki--export-reset-state ()
  (setq emacs-anki--export-poll-timer nil
        emacs-anki--export-job-id nil
        emacs-anki--export-running nil))

(defun emacs-anki--export-poll ()
  (when emacs-anki--export-job-id
    (condition-case err
        (let* ((status (emacs-anki--rpc "export_poll"
                                        `((jobId . ,emacs-anki--export-job-id))
                                        20))
               (state (alist-get 'state status nil nil #'equal)))
          (pcase state
            ((or "queued" "running") nil)
            ("completed"
             (let* ((result (alist-get 'result status nil nil #'equal))
                    (count (or (alist-get 'count result nil nil #'equal) 0))
                    (path (alist-get 'path result nil nil #'equal)))
               (emacs-anki--cancel-export-poll)
               (emacs-anki--export-reset-state)
               (message "Exported %s items to %s" count path)))
            ("failed"
             (emacs-anki--cancel-export-poll)
             (emacs-anki--export-reset-state)
             (message "Export failed: %s" (or (alist-get 'error status nil nil #'equal)
                                               "unknown error")))))
      (error
       (emacs-anki--cancel-export-poll)
       (emacs-anki--export-reset-state)
       (message "[export-poll-error] %s" (error-message-string err))))))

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

(defun emacs-anki--sync-extract-traceback-summary (traceback-text)
  (let ((lines (reverse (split-string (or traceback-text "") "\n" t)))
        summary)
    (while (and lines (null summary))
      (let ((line (string-trim (pop lines))))
        (unless (or (string-empty-p line)
                    (string-prefix-p "Traceback " line)
                    (string-prefix-p "File " line))
          (setq summary line))))
    summary))

(defun emacs-anki--sync-failed-detail (status)
  (let* ((error-code (alist-get 'errorCode status nil nil #'equal))
         (error-text (or (alist-get 'error status nil nil #'equal)
                         (emacs-anki--sync-extract-traceback-summary
                          (alist-get 'traceback status nil nil #'equal))
                         "unknown error"))
         (summary (if (string-match-p "Traceback (most recent call last):" error-text)
                      (or (emacs-anki--sync-extract-traceback-summary error-text)
                          error-text)
                    error-text)))
    (if (equal error-code "FULL_SYNC_CONFLICT")
        (format "%s (set emacs-anki-sync-full-sync-policy to 'download or 'upload, then sync again)"
                summary)
      summary)))

(defun emacs-anki--sync-handle-full-sync-conflict (status error-text)
  (when (and (equal (alist-get 'errorCode status nil nil #'equal) "FULL_SYNC_CONFLICT")
             (eq emacs-anki-sync-full-sync-policy 'auto)
             (not emacs-anki--sync-last-auto))
    (let ((choice (read-char-choice
                   "Full sync conflict: [d]ownload server->local, [u]pload local->server, [c]ancel: "
                   '(?d ?u ?c))))
      (pcase choice
        (?d
         (emacs-anki--sync-log "Retrying sync with fullSyncMode=download")
         (emacs-anki-sync-start nil "download")
         t)
        (?u
         (emacs-anki--sync-log "Retrying sync with fullSyncMode=upload")
         (emacs-anki-sync-start nil "upload")
         t)
        (_
         (emacs-anki--sync-log-final-status "FAILED" error-text)
         (emacs-anki--sync-log "Sync cancelled by user due to full sync conflict.")
         t)))))

(defun emacs-anki--post-sync-refresh ()
  (dolist (buffer-name '("*emacs-anki-decks*" "*emacs-anki-deck*" "*emacs-anki-browser*" "*emacs-anki*"))
    (let ((buffer (get-buffer buffer-name)))
      (when buffer
        (with-current-buffer buffer
          (condition-case _
              (emacs-anki-refresh)
            (error nil)))))))

(defun emacs-anki--mark-dirty (&optional reason)
  (setq emacs-anki--sync-dirty t
        emacs-anki--sync-last-dirty-at (float-time)
        emacs-anki--sync-last-dirty-reason reason))

(defun emacs-anki--sync-render-final-state ()
  (with-current-buffer (emacs-anki--sync-buffer)
    (let ((inhibit-read-only t))
      (goto-char (point-min))
      (emacs-anki--insert-inline-help-line)
      (emacs-anki-sync-mode))))

(defun emacs-anki--sync-credentials (&optional noninteractive-auto)
  (let* ((email (or emacs-anki-auth-email emacs-anki-auth-source-user ""))
         (password (cond
                    ((and (not noninteractive-auto) emacs-anki--sync-auth-ready) "")
                    ((not (string-empty-p emacs-anki-sync-password)) emacs-anki-sync-password)
                    ((emacs-anki--auth-source-password email))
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

(defun emacs-anki--auto-sync-start ()
  "Start an automatic sync, logging a refusal instead of raising it.

Called from timers.  A backend that refuses -- the pure one before AnkiWeb's
sync path is verified, say -- would otherwise signal out of the timer function
on every interval; the sync buffer is where a refusal is read."
  (condition-case err
      (emacs-anki-sync-start t)
    (error
     (emacs-anki--sync-log "[%s] auto-sync failed: %s"
                           (format-time-string "%T") (error-message-string err))
     nil)))

(defun emacs-anki--startup-auto-sync-run ()
  (setq emacs-anki--startup-sync-timer nil)
  (cond
   ((not (emacs-anki--backend-live-p))
    (setq emacs-anki--startup-sync-done nil))
   ((or emacs-anki--sync-running
        (not (emacs-anki--safe-for-auto-sync-p)))
    (setq emacs-anki--startup-sync-timer
          (run-at-time 5 nil #'emacs-anki--startup-auto-sync-run)))
   (t
    (setq emacs-anki--startup-sync-done t)
    (emacs-anki--auto-sync-start))))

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
         (not (memq mode '(emacs-anki-study-mode emacs-anki-browser-mode emacs-anki-deck-mode))))))

(defun emacs-anki--maybe-auto-sync ()
  (let* ((now (float-time))
         (quiet-ready
          (or (null emacs-anki--sync-last-dirty-at)
              (>= (- now emacs-anki--sync-last-dirty-at)
                  (max 0 emacs-anki-auto-sync-quiet-seconds)))))
    (when (and emacs-anki--sync-dirty
               quiet-ready
               (not emacs-anki--sync-running)
               (emacs-anki--backend-live-p)
               (emacs-anki--safe-for-auto-sync-p))
      (emacs-anki--auto-sync-start))))

(defun emacs-anki--sync-on-exit ()
  (when (and emacs-anki-auto-sync-on-exit
             emacs-anki--sync-dirty
             (not emacs-anki--sync-running)
             (emacs-anki--backend-live-p))
    (condition-case err
        (let* ((creds (emacs-anki--sync-credentials t))
               (email (nth 0 creds))
               (password (nth 1 creds)))
           (emacs-anki--rpc "sync_run"
                            `((email . ,email)
                              (password . ,password)
                              (fullSyncMode . ,(symbol-name emacs-anki-sync-full-sync-policy)))
                            emacs-anki-sync-timeout)
          (setq emacs-anki--sync-dirty nil
                emacs-anki--sync-last-dirty-at nil
                emacs-anki--sync-last-dirty-reason nil))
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
                (emacs-anki--sync-log-final-status "SUCCESS")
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
                (setq emacs-anki--sync-dirty nil
                      emacs-anki--sync-last-dirty-at nil
                      emacs-anki--sync-last-dirty-reason nil)
                (setq emacs-anki--sync-auth-ready t)
               (emacs-anki--cancel-sync-poll)
               (emacs-anki--sync-reset-state)
               (emacs-anki--post-sync-refresh)
               (emacs-anki--sync-render-final-state)))
            ("failed"
              (let ((error-text (emacs-anki--sync-failed-detail status)))
                (emacs-anki--cancel-sync-poll)
                (emacs-anki--sync-reset-state)
                (unless (emacs-anki--sync-handle-full-sync-conflict status error-text)
                  (emacs-anki--sync-log "[%s] sync failed" (format-time-string "%T"))
                  (emacs-anki--sync-log-final-status "FAILED" error-text)
                  (emacs-anki--sync-render-final-state)))
              )))
      (error
        (emacs-anki--sync-log "[sync-poll-error] %s" (error-message-string err))
        (emacs-anki--sync-log-final-status "FAILED" "poll error")
        (emacs-anki--cancel-sync-poll)
        (emacs-anki--sync-reset-state)
        (emacs-anki--sync-render-final-state)))))

(defun emacs-anki-sync-start (&optional auto full-sync-mode-override)
  "Start sync asynchronously.
When AUTO is non-nil, do not prompt for missing credentials.
When FULL-SYNC-MODE-OVERRIDE is non-nil, use it for this sync run."
  (interactive)
  (emacs-anki--ensure-backend-ready)
  (emacs-anki--assert-sync-allowed "sync_start")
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
          (emacs-anki--sync-log-final-status "SKIPPED" "login required")
          (setq emacs-anki--sync-running nil)
          nil)
      (if (not (emacs-anki-backend-supports-p "sync_poll"))
          ;; No job runner behind this backend: it syncs and returns.  Driving
          ;; it through the job path left a poll timer chasing a `jobId' that
          ;; was never issued, and `emacs-anki--sync-running' true for ever,
          ;; so the first sync looked like a hang and every later one was
          ;; refused as already running.
          (emacs-anki--sync-synchronously email password)
      (let* ((response (emacs-anki--rpc "sync_start"
                                        `((email . ,email)
                                          (password . ,password)
                                          (fullSyncMode . ,(or full-sync-mode-override
                                                               (symbol-name emacs-anki-sync-full-sync-policy))))
                                        20))
             (job-id (alist-get 'jobId response nil nil #'equal)))
        (setq emacs-anki--sync-job-id job-id
              emacs-anki--sync-started-at (float-time)
              emacs-anki--sync-running t
              emacs-anki--sync-last-auto auto)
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
        job-id)))))

(defun emacs-anki--sync-synchronously (email password)
  "Run a sync that finishes before it returns, and report what it did.

Used for a backend with no job runner.  The result goes to the same buffer
the asynchronous path writes to, so the user reads the outcome in the place
they already look for it."
  (cl-flet ((report (line)
              (with-current-buffer (emacs-anki--sync-buffer)
                (let ((inhibit-read-only t))
                  (erase-buffer)
                  (insert (format "Sync at %s\n\n" (format-time-string "%F %T")))
                  (insert line))
                (emacs-anki-sync-mode))
              (display-buffer (emacs-anki--sync-buffer))
              (emacs-anki--set-mode-line-sync nil)))
    (condition-case err
        (let* ((reply (emacs-anki--rpc "sync_run"
                                       `((email . ,email) (password . ,password))
                                       emacs-anki-sync-timeout))
               (outcome (or (alist-get 'status reply nil nil #'equal) "done")))
          (report (format "Result: %s\n" outcome))
          (emacs-anki--sync-log-final-status "COMPLETED" outcome)
          (setq emacs-anki--sync-dirty nil
                emacs-anki--sync-last-dirty-at nil
                emacs-anki--sync-last-dirty-reason nil)
          (message "Sync: %s" outcome)
          outcome)
      (error
       ;; Reported, then re-raised.  Returning the failure as a string made it
       ;; a non-empty value indistinguishable from a successful status, so a
       ;; caller testing the return value read a failure as a success.
       (report (format "Failed: %s\n" (error-message-string err)))
       (emacs-anki--sync-log-final-status "FAILED" (error-message-string err))
       (signal (car err) (cdr err))))))

(defun emacs-anki-sync ()
  "Interactive sync entrypoint.
Starts async sync job and streams progress to `*emacs-anki-sync*`."
  (interactive)
  (emacs-anki-sync-start nil))

(defvar emacs-anki--deck-table-rows nil)
(defvar emacs-anki--deck-collapsed (make-hash-table :test 'equal))
(defvar-local emacs-anki--deck-current nil)

(defun emacs-anki--deck-canonical-name (name)
  (string-trim (substring-no-properties (format "%s" (or name "")))))

(defun emacs-anki--deck-parent-name (name)
  (let* ((parts (split-string (emacs-anki--deck-canonical-name name) "::" t)))
    (when (> (length parts) 1)
      (mapconcat #'identity (butlast parts) "::"))))

(defun emacs-anki--deck-hidden-by-collapse-p (name)
  (let ((parent (emacs-anki--deck-parent-name name))
        hidden)
    (while (and parent (not hidden))
      (when (gethash parent emacs-anki--deck-collapsed)
        (setq hidden t))
      (setq parent (emacs-anki--deck-parent-name parent)))
    hidden))

(defun emacs-anki--deck-has-children-p (name entries)
  (let ((prefix (concat (emacs-anki--deck-canonical-name name) "::"))
        found)
    (while (and entries (not found))
      (when (string-prefix-p prefix
                             (emacs-anki--deck-canonical-name (caar entries)))
        (setq found t))
      (setq entries (cdr entries)))
    found))

(defun emacs-anki--deck-entries-visible (entries)
  (let ((children-map (make-hash-table :test 'equal))
        visible)
    (dolist (entry entries)
      (let ((parent (emacs-anki--deck-parent-name (car entry))))
        (when parent
          (puthash parent t children-map))))
    (dolist (entry entries)
      (let* ((name (emacs-anki--deck-canonical-name (car entry)))
             (columns (cadr entry)))
        (unless (emacs-anki--deck-hidden-by-collapse-p name)
          (let* ((child-p (gethash name children-map))
                 (prefix (if child-p
                             (if (gethash name emacs-anki--deck-collapsed) "[+] " "[-] ")
                           "    "))
                 (base-name (emacs-anki--deck-display-name name))
                 (rendered-columns (if (vectorp columns)
                                       (copy-sequence columns)
                                     (vconcat columns))))
            (aset rendered-columns 0 (concat prefix base-name))
            (push (list name rendered-columns) visible)))))
    (nreverse visible)))

(defun emacs-anki--deck-counts-caveat ()
  "Return how the active backend\='s deck counts differ from Anki\='s, or nil.

The pure Emacs backend counts what is actually due; Anki caps each deck at its
configured daily limit first.  A deck holding more than its limit therefore
reports the larger, true number here.  Stated on the deck table rather than
only in the README, because that is where someone reads the number."
  (when (eq emacs-anki-backend 'emacs-anki)
    "Counts are true due counts, not capped at each deck's daily limit."))

(defun emacs-anki--decks-render ()
  (let ((anchor (and (tabulated-list-get-id)
                     (emacs-anki--deck-canonical-name (tabulated-list-get-id))))
        (col (current-column)))
    (setq tabulated-list-entries (emacs-anki--deck-entries-visible emacs-anki--deck-table-rows))
    (let ((saved-sort tabulated-list-sort-key))
      (let ((tabulated-list-sort-key nil))
        (tabulated-list-print t))
      (setq tabulated-list-sort-key saved-sort)
      (tabulated-list-init-header))
    (emacs-anki--decorate-tabulated-buffer)
    (when anchor
      (let ((target (emacs-anki--deck-canonical-name anchor))
            found)
        (goto-char (point-min))
        (while (and (not found) (not (eobp)))
          (let ((id (tabulated-list-get-id)))
            (when (and id
                       (equal (emacs-anki--deck-canonical-name id) target))
              (setq found t))
            (unless found
              (forward-line 1))))
        (unless found
          (let ((parent (emacs-anki--deck-parent-name target)))
            (while (and parent (not found))
              (goto-char (point-min))
              (while (and (not found) (not (eobp)))
                (let ((id (tabulated-list-get-id)))
                  (when (and id
                             (equal (emacs-anki--deck-canonical-name id) parent))
                    (setq found t))
                  (unless found
                    (forward-line 1))))
              (setq parent (and (not found) (emacs-anki--deck-parent-name parent))))))
        (when found
          (move-to-column col t))))))

(defun emacs-anki--deck-display-name (fullname)
  (let* ((parts (split-string (or fullname "") "::" t))
         (depth (max 0 (1- (length parts))))
         (name (if parts (car (last parts)) (or fullname ""))))
    (if (= depth 0)
        name
      (concat (make-string (* 2 depth) ? ) "- " name))))

(defun emacs-anki--deck-entry (row)
  (let* ((name (emacs-anki--deck-canonical-name
                (or (alist-get 'fullname row nil nil #'equal) "")))
         (display-name (emacs-anki--deck-display-name name))
         (new (or (alist-get 'newCount row nil nil #'equal) 0))
         (lrn (or (alist-get 'lrnCount row nil nil #'equal) 0))
         (rev (or (alist-get 'revCount row nil nil #'equal) 0))
         (total (+ new lrn rev)))
    (list name (vector display-name
                       (number-to-string new)
                       (number-to-string lrn)
                       (number-to-string rev)
                       (number-to-string total)))))

(defun emacs-anki--deck-at-point ()
  (let ((id (tabulated-list-get-id)))
    (and id (emacs-anki--deck-canonical-name id))))

(defun emacs-anki--decks-sort-column-index ()
  "Return active deck sort column index, or nil when unavailable."
  (let* ((name-raw (car-safe tabulated-list-sort-key))
         (name (and name-raw
                    (substring-no-properties (format "%s" name-raw))))
         (idx 0)
         found)
    (when (and name (vectorp tabulated-list-format))
      (while (and (< idx (length tabulated-list-format)) (not found))
        (let* ((col (aref tabulated-list-format idx))
               (col-name-raw (if (vectorp col) (aref col 0) (car-safe col)))
               (col-name (and col-name-raw
                              (substring-no-properties (format "%s" col-name-raw)))))
          (when (equal col-name name)
            (setq found idx)))
        (setq idx (1+ idx))))
    found))

(defun emacs-anki--decks-sort-column-numeric-p (column-index)
  "Return non-nil when COLUMN-INDEX should be sorted numerically."
  (memq column-index '(1 2 3 4)))

(defun emacs-anki--decks-sort-column-value (entry column-index)
  "Extract sortable value from deck ENTRY at COLUMN-INDEX."
  (let* ((columns (cadr entry))
         (raw (if (and (vectorp columns)
                       (integerp column-index)
                       (>= column-index 0)
                       (< column-index (length columns)))
                  (aref columns column-index)
                "")))
    (if (emacs-anki--decks-sort-column-numeric-p column-index)
        (string-to-number (format "%s" raw))
      (downcase (format "%s" raw)))))

(defun emacs-anki--decks-sort-entry-leaf-name (entry)
  "Return leaf deck name for ENTRY id/fullname."
  (let* ((id (emacs-anki--deck-canonical-name (car entry)))
         (parts (split-string id "::" t)))
    (if parts (downcase (car (last parts))) (downcase id))))

(defun emacs-anki--decks-sort-less-p (a b column-index descending)
  "Return non-nil when deck ENTRY A should come before B."
  (let* ((av (emacs-anki--decks-sort-column-value a column-index))
         (bv (emacs-anki--decks-sort-column-value b column-index))
         (a-id (emacs-anki--deck-canonical-name (car a)))
         (b-id (emacs-anki--deck-canonical-name (car b))))
    (cond
     ((and (numberp av) (numberp bv) (/= av bv))
      (if descending (> av bv) (< av bv)))
     ((not (equal av bv))
      (if descending (string< bv av) (string< av bv)))
     (t
      (let ((a-leaf (emacs-anki--decks-sort-entry-leaf-name a))
            (b-leaf (emacs-anki--decks-sort-entry-leaf-name b)))
        (if (not (equal a-leaf b-leaf))
            (if descending (string< b-leaf a-leaf) (string< a-leaf b-leaf))
          (string< a-id b-id)))))))

(defun emacs-anki--decks-apply-hierarchy-sort ()
  "Sort deck entries by siblings while keeping each subtree contiguous."
  (let ((column-index (emacs-anki--decks-sort-column-index))
        (descending (cdr-safe tabulated-list-sort-key)))
    (when (and column-index (listp tabulated-list-entries))
        (let ((nodes (make-hash-table :test 'equal))
            roots)
        (dolist (entry tabulated-list-entries)
          (let ((id (emacs-anki--deck-canonical-name (car entry))))
            (puthash id (list :id id :entry entry :children nil) nodes)))
        (maphash
         (lambda (id _node)
           (let* ((parts (split-string id "::" t))
                  (parent-id (and (> (length parts) 1)
                                  (mapconcat #'identity (butlast parts) "::")))
                  (parent-node (and parent-id (gethash parent-id nodes))))
             (if parent-node
                 (progn
                   (setf (plist-get parent-node :children)
                         (cons id (plist-get parent-node :children)))
                   (puthash parent-id parent-node nodes))
               (setq roots (cons id roots)))))
         nodes)
        (cl-labels
            ((sort-ids (ids)
               (let ((sorted-ids
                      (sort ids
                            (lambda (a-id b-id)
                              (let* ((a-node (gethash a-id nodes))
                                     (b-node (gethash b-id nodes))
                                     (a-entry (plist-get a-node :entry))
                                     (b-entry (plist-get b-node :entry)))
                                (emacs-anki--decks-sort-less-p
                                 a-entry b-entry column-index descending))))))
                 (dolist (id sorted-ids)
                   (let ((node (gethash id nodes)))
                     (setf (plist-get node :children)
                           (sort-ids (plist-get node :children)))
                     (puthash id node nodes)))
                 sorted-ids))
             (flatten-ids (ids)
               (apply #'append
                      (mapcar
                       (lambda (id)
                         (let ((node (gethash id nodes)))
                           (cons (plist-get node :entry)
                                 (flatten-ids (plist-get node :children)))))
                       ids))))
          (setq roots (sort-ids roots))
          (setq tabulated-list-entries (flatten-ids roots)
                emacs-anki--deck-table-rows tabulated-list-entries))))))

(defun emacs-anki-decks-sort ()
  "Sort current decks table and keep inline help styling."
  (interactive)
  (unless emacs-anki--deck-table-rows
    (setq emacs-anki--deck-table-rows tabulated-list-entries))
  (unless tabulated-list-sort-key
    (let* ((first-col (and (vectorp tabulated-list-format)
                           (> (length tabulated-list-format) 0)
                           (aref tabulated-list-format 0)))
           (name (if (vectorp first-col)
                     (aref first-col 0)
                   (car-safe first-col))))
      (when name
        (setq tabulated-list-sort-key (cons name nil)))))
  (setq tabulated-list-entries emacs-anki--deck-table-rows)
  (condition-case _
      (tabulated-list-sort)
    (user-error
      nil))
  (emacs-anki--decks-apply-hierarchy-sort)
  (emacs-anki--decks-render))

(defun emacs-anki-decks-col-sort (event)
  "Sort decks table by clicked header EVENT and restore deck buffer styling."
  (interactive "e")
  (unless emacs-anki--deck-table-rows
    (setq emacs-anki--deck-table-rows tabulated-list-entries))
  (tabulated-list-col-sort event)
  (setq tabulated-list-entries emacs-anki--deck-table-rows)
  (emacs-anki--decks-apply-hierarchy-sort)
  (emacs-anki--decks-render))

(defun emacs-anki-decks-start-study ()
  "Open study screen for selected deck."
  (interactive)
  (let ((deck (emacs-anki--selected-deck-name)))
    (emacs-anki-study deck)))

(defun emacs-anki--deck-row-by-name (deck)
  (seq-find
   (lambda (row)
     (let ((name (emacs-anki--deck-canonical-name
                  (alist-get 'fullname row nil nil #'equal))))
       (string= name deck)))
   (emacs-anki--rpc "deck_tree_flat" nil 20)))

(defun emacs-anki-deck-refresh ()
  "Refresh the current deck detail screen."
  (interactive)
  (let ((deck (or emacs-anki--deck-current
                  (user-error "No deck selected"))))
    (emacs-anki-deck deck)))

(defun emacs-anki-deck (deck)
  "Open deck detail view for DECK."
  (interactive (list (emacs-anki--deck-name-at-point)))
  (let* ((name (emacs-anki--deck-canonical-name deck))
         (row (emacs-anki--deck-row-by-name name))
         (new (or (alist-get 'newCount row nil nil #'equal) 0))
         (lrn (or (alist-get 'lrnCount row nil nil #'equal) 0))
         (rev (or (alist-get 'revCount row nil nil #'equal) 0))
         (total (+ new lrn rev))
         (buffer (get-buffer-create "*emacs-anki-deck*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (insert (propertize "Deck Overview\n" 'face '(:weight bold :height 1.2)))
      (insert (propertize "-------------\n\n" 'face 'shadow))
      (insert (format "Deck: %s\n" name))
      (insert (format "New: %d  Learn: %d  Review: %d  Total: %d\n" new lrn rev total))
      ;; The same numbers as the deck table, so the same caveat: a reader who
      ;; arrived here by pressing RET must not lose the warning on the way.
      (let ((caveat (emacs-anki--deck-counts-caveat)))
        (insert (if caveat (concat caveat "\n\n") "\n")))
      (insert "Actions\n")
      (insert "- RET: Start study\n")
      (insert "- P: Custom study\n")
      (insert "- B: Browse this deck\n")
      (insert "- R/E: Rebuild or empty filtered deck\n")
      (insert "- O: Show filtered order labels\n")
      (insert "- d: Back to deck list\n\n")
      (emacs-anki--finalize-special-buffer #'emacs-anki-deck-mode)
      (setq-local emacs-anki--deck-current name))
    (pop-to-buffer buffer)))

(defun emacs-anki-decks-open-detail ()
  "Open detail view for selected deck from the deck list."
  (interactive)
  (emacs-anki-deck (emacs-anki--deck-name-at-point)))

(defun emacs-anki-decks-browse ()
  "Open browser filtered to the selected deck."
  (interactive)
  (let ((deck (emacs-anki--selected-deck-name)))
    (emacs-anki-browser (format "deck:\"%s\"" deck))))

(defun emacs-anki-decks-toggle-subtree ()
  "Toggle collapsed/expanded state of selected deck subtree."
  (interactive)
  (let ((deck (emacs-anki--deck-name-at-point)))
    (unless (emacs-anki--deck-has-children-p deck emacs-anki--deck-table-rows)
      (user-error "Selected deck has no child decks"))
    (if (gethash deck emacs-anki--deck-collapsed)
        (remhash deck emacs-anki--deck-collapsed)
      (puthash deck t emacs-anki--deck-collapsed))
    (emacs-anki--decks-render)))

(defun emacs-anki-decks-collapse-all ()
  "Collapse every deck subtree that has children."
  (interactive)
  (setq emacs-anki--deck-collapsed (make-hash-table :test 'equal))
  (dolist (entry emacs-anki--deck-table-rows)
    (let ((name (emacs-anki--deck-canonical-name (car entry))))
      (when (emacs-anki--deck-has-children-p name emacs-anki--deck-table-rows)
        (puthash name t emacs-anki--deck-collapsed))))
  (emacs-anki--decks-render))

(defun emacs-anki-decks-expand-all ()
  "Expand all collapsed deck subtrees."
  (interactive)
  (setq emacs-anki--deck-collapsed (make-hash-table :test 'equal))
  (emacs-anki--decks-render))

(defun emacs-anki--deck-name-at-point ()
  (or (and (derived-mode-p 'emacs-anki-decks-mode)
           (emacs-anki--deck-at-point))
      (user-error "No deck at point")))

(defun emacs-anki--selected-deck-name ()
  (emacs-anki--deck-canonical-name
   (or (and (derived-mode-p 'emacs-anki-deck-mode) emacs-anki--deck-current)
       (and (derived-mode-p 'emacs-anki-decks-mode) (emacs-anki--deck-at-point))
       (user-error "No deck selected"))))

(defun emacs-anki--filtered-deck-backend-error-p (err)
  (let ((message-text (error-message-string err)))
    (and (stringp message-text)
         (string-match-p "Deck is not a filtered deck" message-text))))

(defun emacs-anki-decks-filtered-rebuild ()
  "Rebuild selected filtered deck."
  (interactive)
  (let* ((deck (emacs-anki--selected-deck-name))
         (result (condition-case err
                     (emacs-anki--rpc "filtered_deck_rebuild" `((deck . ,deck)) 20)
                   (error
                    (if (emacs-anki--filtered-deck-backend-error-p err)
                        (progn
                          (message "Deck %s is not a filtered deck" deck)
                          nil)
                      (signal (car err) (cdr err)))))))
    (when result
      (let ((count (or (alist-get 'count result nil nil #'equal) 0)))
        (message "Rebuilt filtered deck %s (%s cards)" deck count)
        (emacs-anki--mark-dirty)
        (if (derived-mode-p 'emacs-anki-deck-mode)
            (emacs-anki-deck-refresh)
          (emacs-anki-decks-refresh))))))

(defun emacs-anki-decks-filtered-empty ()
  "Empty selected filtered deck."
  (interactive)
  (let* ((deck (emacs-anki--selected-deck-name))
         (result (condition-case err
                     (emacs-anki--rpc "filtered_deck_empty" `((deck . ,deck)) 20)
                   (error
                    (if (emacs-anki--filtered-deck-backend-error-p err)
                        (progn
                          (message "Deck %s is not a filtered deck" deck)
                          nil)
                      (signal (car err) (cdr err)))))))
    (when result
      (message "Emptied filtered deck %s" deck)
      (emacs-anki--mark-dirty)
      (if (derived-mode-p 'emacs-anki-deck-mode)
          (emacs-anki-deck-refresh)
        (emacs-anki-decks-refresh)))))

(defun emacs-anki-decks-filtered-order-labels ()
  "Show filtered deck order labels from the backend scheduler."
  (interactive)
  (let* ((result (emacs-anki--rpc "filtered_deck_order_labels" nil 20))
         (labels (alist-get 'labels result nil nil #'equal)))
    (if (and (listp labels) labels)
        (message "Filtered order labels: %s" (mapconcat #'identity labels ", "))
      (message "Filtered order labels unavailable"))))

(defun emacs-anki--filtered-deck-create (name query limit order)
  "Create/rebuild filtered deck and return backend response.
NAME is deck name, QUERY is Anki search syntax, LIMIT is card count cap,
and ORDER is backend order enum keyword string."
  (emacs-anki--rpc "filtered_deck_create"
                   `((name . ,name)
                     (query . ,query)
                     (limit . ,limit)
                     (order . ,order)
                     (rebuild . t)
                     (allowEmpty . t)
                     (reschedule . t))
                   30))

(defun emacs-anki-decks-custom-study (name query limit order)
  "Create a filtered deck from QUERY and immediately start study.
This provides a deck-driven custom study workflow."
  (interactive
   (let* ((deck (emacs-anki--selected-deck-name))
           (default-name (format "%s::Custom Study" deck))
           (default-query (format "deck:\"%s\"" deck))
           (name (string-trim (read-string "Filtered deck name: " default-name)))
          (query (string-trim (read-string "Custom study query: " default-query)))
          (limit (read-number "Card limit: " 100))
          (order (emacs-anki--read-filtered-order)))
     (list name query limit order)))
  (when (string-empty-p name)
    (user-error "Filtered deck name is required"))
  (when (string-empty-p query)
    (user-error "Custom study query is required"))
  (when (<= limit 0)
    (user-error "Card limit must be positive"))
  (let* ((result (emacs-anki--filtered-deck-create name query limit order))
         (count (or (alist-get 'count result nil nil #'equal) 0)))
    (emacs-anki--mark-dirty)
    (message "Prepared custom study deck %s (%s cards)" name count)
    (emacs-anki-study name)))

(defun emacs-anki-decks-create (name)
  "Create a new deck named NAME and refresh deck list."
  (interactive (list (read-string "New deck name: ")))
  (let ((trimmed (string-trim name)))
    (when (string-empty-p trimmed)
      (user-error "Deck name is required"))
    (let* ((result (emacs-anki--rpc "deck_create" `((name . ,trimmed)) 20))
           (deck-name (or (alist-get 'name result nil nil #'equal) trimmed)))
      (emacs-anki--mark-dirty)
      (emacs-anki-decks-refresh)
      (message "Created deck %s" deck-name))))

(defvar emacs-anki-decks-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    (define-key map [remap tabulated-list-sort] #'emacs-anki-decks-sort)
    (define-key map [remap tabulated-list-col-sort] #'emacs-anki-decks-col-sort)
    (define-key map (kbd "TAB") #'emacs-anki-decks-toggle-subtree)
    (define-key map (kbd "RET") #'emacs-anki-decks-open-detail)
    (define-key map (kbd "r") #'emacs-anki-decks-open-detail)
    (define-key map (kbd "d") #'emacs-anki-decks-open-detail)
    (define-key map (kbd "B") #'emacs-anki-decks-browse)
    (define-key map (kbd "C") #'emacs-anki-decks-create)
    (define-key map (kbd "P") #'emacs-anki-decks-custom-study)
    (define-key map (kbd "R") #'emacs-anki-decks-filtered-rebuild)
    (define-key map (kbd "E") #'emacs-anki-decks-filtered-empty)
    (define-key map (kbd "O") #'emacs-anki-decks-filtered-order-labels)
    (define-key map (kbd "+") #'emacs-anki-decks-expand-all)
    (define-key map (kbd "-") #'emacs-anki-decks-collapse-all)
    (define-key map (kbd "I") #'emacs-anki-ir-read)
    (define-key map (kbd "M-i") #'emacs-anki-ir-dashboard)
    map))

(defvar emacs-anki-deck-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    (define-key map (kbd "RET") #'emacs-anki-decks-start-study)
    (define-key map (kbd "r") #'emacs-anki-decks-start-study)
    (define-key map (kbd "B") #'emacs-anki-decks-browse)
    (define-key map (kbd "P") #'emacs-anki-decks-custom-study)
    (define-key map (kbd "R") #'emacs-anki-decks-filtered-rebuild)
    (define-key map (kbd "E") #'emacs-anki-decks-filtered-empty)
    (define-key map (kbd "O") #'emacs-anki-decks-filtered-order-labels)
    (define-key map (kbd "d") #'emacs-anki-decks)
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

(define-derived-mode emacs-anki-deck-mode special-mode "Anki-Deck"
  "Deck detail mode for emacs-anki.")

(defun emacs-anki-decks-refresh ()
  "Refresh deck table rows."
  (interactive)
  (setq emacs-anki--deck-table-rows
        (mapcar #'emacs-anki--deck-entry
                (emacs-anki--rpc "deck_tree_flat" nil 20)))
  (emacs-anki--decks-apply-hierarchy-sort)
  (emacs-anki--decks-render))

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

(defun emacs-anki--script-template-html-p (html)
  (let ((raw (or html "")))
    (or (string-match-p "<script\\b" raw)
        (string-match-p "id=[\"']\\(?:static_keys\\|random_keys\\|choices\\|typeans\\|scr-keyboard\\|HintButton\\|correctAnswer\\|btn-reveal\\|cloze-original\\|cloze-anki-rendered\\|cloze-overlapping-config\\|cloze-js-rendered\\|cloze-is-back\\)[\"']" raw))))

(defun emacs-anki--strip-html-elements-by-id (html element-id)
  (let ((value (or html ""))
        (pattern (format "<\\([[:alpha:]][-[:alnum:]]*\\)\\b[^>]*\\bid=[\"']%s[\"'][^>]*>\\(?:.\\|\n\\)*?</\\1>"
                         (regexp-quote element-id))))
    (while (string-match pattern value)
      (setq value (replace-match "" t t value)))
    value))

(defun emacs-anki--strip-html-elements-by-class (html class-name)
  (let ((value (or html ""))
        (pattern
         (format
          "<\\([[:alpha:]][-[:alnum:]]*\\)\\b[^>]*\\bclass=[\"'][^\"']*\\b%s\\b[^\"']*[\"'][^>]*>\\(?:.\\|\n\\)*?</\\1>"
          (regexp-quote class-name))))
    (while (string-match pattern value)
      (setq value (replace-match "" t t value)))
    value))

(defun emacs-anki--strip-display-none-elements (html)
  (let ((value (or html ""))
        (pattern "<\\([[:alpha:]][-[:alnum:]]*\\)\\b[^>]*\\bstyle=[\"'][^\"']*display[[:space:]]*:[[:space:]]*none[^\"']*[\"'][^>]*>\\(?:.\\|\n\\)*?</\\1>"))
    (while (string-match pattern value)
      (setq value (replace-match "" t t value)))
    value))

(defun emacs-anki--strip-hidden-attribute-on-id-element (html element-id)
  (let ((value (or html ""))
        (start 0)
        (pattern
         (format
          "<\\([[:alpha:]][-[:alnum:]]*\\)\\b\\([^>]*\\bid=[\"']%s[\"'][^>]*\\)>"
          (regexp-quote element-id))))
    (while (string-match pattern value start)
      (let* ((tag (match-string 1 value))
             (attrs (match-string 2 value))
             (clean
              (replace-regexp-in-string
               "[ \t\n\r]+hidden\\(?:=[\"'][^\"']*[\"']\\)?"
               ""
               attrs
               t t))
             (replacement (format "<%s%s>" tag clean)))
        (setq value (replace-match replacement t t value))
        (setq start (+ (match-beginning 0) (length replacement))))
      (when (>= start (length value))
        (setq start (length value))))
    value))

(defun emacs-anki--extract-element-inner-html-by-id (html element-id)
  (let ((raw (or html ""))
        (pattern
         (format
          "<\\([[:alpha:]][-[:alnum:]]*\\)\\b[^>]*\\bid=[\"']%s[\"'][^>]*>\\(\\(?:.\\|\n\\)*?\\)</\\1>"
          (regexp-quote element-id))))
    (when (string-match pattern raw)
      (or (match-string 2 raw) ""))))

(defun emacs-anki--simple-overlapper-template-p (html)
  (let ((raw (or html "")))
    (and (string-match-p "id=[\"']cloze-original[\"']" raw)
         (string-match-p "id=[\"']cloze-overlapping-config[\"']" raw))))

(defun emacs-anki--modern-overlapper-template-p (html)
  (let ((raw (or html "")))
    (and (string-match-p "id=[\"']cloze-source[\"']" raw)
         (or (string-match-p "id=[\"']cloze-config[\"']" raw)
             (string-match-p "id=[\"']default-cloze-config[\"']" raw)))))

(defun emacs-anki--overlapper-template-p (html)
  (or (emacs-anki--simple-overlapper-template-p html)
      (emacs-anki--modern-overlapper-template-p html)))

(defun emacs-anki--simple-overlapper-parse-config-flag (raw default)
  (if (or (null raw) (string-empty-p raw))
      default
    (member (downcase (string-trim raw)) '("1" "true" "yes" "y" "on"))))

(defun emacs-anki--simple-overlapper-parse-config (raw)
  (let* ((parts (split-string (or raw "") "[,[:space:]|.]+" t))
         (first (nth 0 parts))
         (second (nth 1 parts))
         (third (nth 2 parts))
         (fourth (nth 3 parts))
         (fifth (nth 4 parts))
         (sixth (nth 5 parts))
         (seventh (nth 6 parts))
         (leading (if (equal first "0") 0 (or (and first (string-to-number first)) 1)))
         (following (or (and second (string-to-number second)) 0))
         (num-hidden (if (or (null third)
                            (string-empty-p third)
                            (string= (downcase third) "true"))
                        9999999
                      (or (string-to-number third) 0)))
         (reveal-all (emacs-anki--simple-overlapper-parse-config-flag fourth nil))
         (reveal-all-placeholders (emacs-anki--simple-overlapper-parse-config-flag fifth nil))
         (clozes-per-card (max 1 (or (and sixth (string-to-number sixth)) 1)))
         (show-next (if (or (null seventh) (string-empty-p seventh))
                        0
                      (or (string-to-number seventh) 0))))
    (list :leading leading
          :following following
          :num-hidden num-hidden
          :reveal-all reveal-all
          :reveal-all-placeholders reveal-all-placeholders
          :clozes-per-card clozes-per-card
          :show-next show-next)))

(defun emacs-anki--modern-overlapper-parse-config (raw)
  (let* ((parts (split-string (or raw "") "[,[:space:]|.]+" t))
         (before (nth 0 parts))
         (after (nth 1 parts))
         (only-context (emacs-anki--simple-overlapper-parse-config-flag (nth 2 parts) nil))
         (reveal-all (emacs-anki--simple-overlapper-parse-config-flag (nth 3 parts) nil))
         (inactive-hints (emacs-anki--simple-overlapper-parse-config-flag (nth 4 parts) nil))
         (leading (if (equal before "0") 0 (or (and before (string-to-number before)) 1)))
         (following (or (and after (string-to-number after)) 0))
         (num-hidden (if only-context 0 9999999)))
    (list :leading leading
          :following following
          :num-hidden num-hidden
          :reveal-all reveal-all
          :reveal-all-placeholders inactive-hints
          :clozes-per-card 1
          :show-next 0)))

(defun emacs-anki--simple-overlapper-collect-tokens (original)
  (let ((start 0)
        (pattern "{{c\\([0-9]+\\)::\\(\\(?:.\\|\n\\)*?\\)\\(?:::\\(\\(?:.\\|\n\\)*?\\)\\)?}}")
        tokens)
    (while (string-match pattern (or original "") start)
      (let* ((full (match-string 0 original))
             (index (string-to-number (or (match-string 1 original) "0")))
             (content (or (match-string 2 original) ""))
             (placeholder (or (match-string 3 original) "..."))
             (token
              (list :start (match-beginning 0)
                    :end (match-end 0)
                    :full full
                    :index index
                    :content content
                    :placeholder placeholder
                    :ask-all (string= content "ask-all"))))
        (push token tokens)
        (setq start (match-end 0))))
    (nreverse tokens)))

(defun emacs-anki--simple-overlapper-render-original (original config current-cloze is-back)
  (let* ((tokens (emacs-anki--simple-overlapper-collect-tokens original))
         (leading (or (plist-get config :leading) 1))
         (following (or (plist-get config :following) 0))
         (num-hidden (or (plist-get config :num-hidden) 9999999))
         (reveal-all (plist-get config :reveal-all))
         (reveal-all-placeholders (plist-get config :reveal-all-placeholders))
         (clozes-per-card (max 1 (or (plist-get config :clozes-per-card) 1)))
         (show-next (max 0 (or (plist-get config :show-next) 0)))
         (current (max 1 (or current-cloze 1)))
         (current-ask-all
          (cl-some (lambda (tok)
                     (and (= (plist-get tok :index) current)
                          (plist-get tok :ask-all)))
                   tokens))
         (cursor 0)
         chunks)
    (dolist (tok tokens)
      (let* ((start (plist-get tok :start))
             (end (plist-get tok :end))
             (idx (plist-get tok :index))
             (ask-all (plist-get tok :ask-all))
             (content (or (plist-get tok :content) ""))
             (placeholder (or (plist-get tok :placeholder) "..."))
             (mark-blue nil)
             replacement)
        (push (substring original cursor start) chunks)
        (cond
         (ask-all
          (setq replacement ""))
         ((or (and (>= idx current)
                   (< idx (+ current clozes-per-card)))
              current-ask-all)
          (setq mark-blue t)
          (setq replacement (if is-back
                                content
                              (format "[%s]" placeholder))))
         ((and (>= idx (- current leading))
               (<= idx (+ current following (1- clozes-per-card))))
          (setq replacement content))
         ((and is-back
               (> show-next 0)
               (>= idx (+ current clozes-per-card))
               (< idx (+ current clozes-per-card show-next)))
          (setq replacement (format "(%s)" content)))
         ((and (>= idx (- current num-hidden leading))
               (<= idx (+ current num-hidden clozes-per-card following -1)))
          (setq replacement
                (if (and is-back reveal-all)
                    content
                  (format "[%s]"
                          (if reveal-all-placeholders
                              placeholder
                            "...")))))
         (t
          (setq replacement "")))
        (when (and mark-blue (not (string-empty-p replacement)))
          (setq replacement (format "<span class=\"cloze\">%s</span>" replacement)))
        (push replacement chunks)
        (setq cursor end)))
    (push (substring original cursor) chunks)
    (string-trim (apply #'concat (nreverse chunks)))))

(defun emacs-anki--simple-overlapper-extra-from-back (html)
  (let* ((raw (or html ""))
         (back-content (emacs-anki--extract-back-content-div-html raw))
         (value raw))
    (setq value (replace-regexp-in-string "<script\\b[^>]*>\\(?:.\\|\n\\)*?</script>" "" value t t))
    (setq value (replace-regexp-in-string "<!--\\(?:.\\|\n\\)*?-->" "" value t t))
    (setq value (replace-regexp-in-string "<cloze-generator\\b[^>]*>\\(?:.\\|\n\\)*?</cloze-generator>" "" value t t))
    (dolist (element-id '("cloze-is-back"
                          "cloze-original"
                          "cloze-anki-rendered"
                          "cloze-overlapping-config"
                          "cloze-js-rendered"
                          "anki-cloze"
                          "cloze-config"
                          "default-cloze-config"
                          "cloze-source"
                          "rendered-cloze"
                          "reveal-all-button"
                          "original"))
      (setq value (emacs-anki--strip-html-elements-by-id value element-id)))
    (dolist (element-id emacs-anki--script-template-hidden-element-ids)
      (setq value (emacs-anki--strip-html-elements-by-id value element-id)))
    (setq value (emacs-anki--strip-html-elements-by-class value "hidden"))
    (setq value (emacs-anki--strip-display-none-elements value))
    (when (and back-content
               (not (string-empty-p (emacs-anki--study-strip-html back-content)))
               (not (string-match-p (regexp-quote back-content) value)))
      (setq value (if (string-empty-p (string-trim value))
                      back-content
                    (concat value "\n" back-content))))
    (string-trim value)))

(defun emacs-anki--study-render-simple-overlapper-html (html &optional card is-back)
  (let* ((raw (or html ""))
         (target (or card emacs-anki--study-card))
         (original (emacs-anki--extract-element-inner-html-by-id raw "cloze-original"))
         (config-raw (emacs-anki--extract-element-inner-html-by-id raw "cloze-overlapping-config")))
    (if (or (null original) (null config-raw))
        raw
      (let* ((config (emacs-anki--simple-overlapper-parse-config config-raw))
             (current-cloze (emacs-anki--study-cloze-index target))
             (rendered (emacs-anki--simple-overlapper-render-original
                        original
                        config
                        current-cloze
                        is-back))
             (extra (and is-back (emacs-anki--simple-overlapper-extra-from-back raw))))
        (if (and extra (not (string-empty-p extra)))
            (concat rendered "\n" extra)
          rendered)))))

(defun emacs-anki--study-render-modern-overlapper-html (html &optional card is-back)
  (let* ((raw (or html ""))
         (target (or card emacs-anki--study-card))
         (source (emacs-anki--extract-element-inner-html-by-id raw "cloze-source"))
         (config-raw (or (emacs-anki--extract-element-inner-html-by-id raw "cloze-config")
                         (emacs-anki--extract-element-inner-html-by-id raw "default-cloze-config"))))
    (if (or (null source) (null config-raw))
        raw
      (let* ((clean-source (replace-regexp-in-string "<!--\\(?:.\\|\n\\)*?-->" "" source t t))
             (config (emacs-anki--modern-overlapper-parse-config config-raw))
             (current-cloze (emacs-anki--study-cloze-index target))
             (rendered (emacs-anki--simple-overlapper-render-original
                        clean-source
                        config
                        current-cloze
                        is-back))
             (extra (and is-back (emacs-anki--simple-overlapper-extra-from-back raw))))
        (if (and extra (not (string-empty-p extra)))
            (concat rendered "\n" extra)
          rendered)))))

(defun emacs-anki--study-render-overlapper-template-html (html &optional card is-back)
  (cond
   ((emacs-anki--simple-overlapper-template-p html)
    (emacs-anki--study-render-simple-overlapper-html html card is-back))
   ((emacs-anki--modern-overlapper-template-p html)
    (emacs-anki--study-render-modern-overlapper-html html card is-back))
   (t (or html ""))))

(defun emacs-anki--study-render-overlapper-from-fields (&optional card is-back)
  (let* ((target (or card emacs-anki--study-card))
         (source (emacs-anki--study-overlapper-source-from-fields target))
         (config-raw (emacs-anki--study-overlapper-config-from-fields target)))
    (when (and source (not (string-empty-p (string-trim source))))
      (emacs-anki--simple-overlapper-render-original
       source
       (emacs-anki--simple-overlapper-parse-config config-raw)
       (emacs-anki--study-cloze-index target)
       is-back))))

(defun emacs-anki--study-ovcloze-family-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (note-type (downcase (format "%s" (or (alist-get 'noteType target nil nil #'equal) ""))))
         (keys (emacs-anki--study-field-keys-lowercase target)))
    (and (or (string= note-type "cloze (ovcloze)")
             (and (string-match-p "cloze" note-type)
                  (string-match-p "ovcloze" note-type)))
         (or (null keys)
              (and (member "original" keys)
                   (member "settings" keys))))))

(defun emacs-anki--study-ovcloze-source-from-fields (&optional card)
  (or (emacs-anki--study-field-value "original" card)
      (emacs-anki--study-field-value "full" card)
      ""))

(defun emacs-anki--study-ovcloze-config-from-fields (&optional card)
  (or (emacs-anki--study-field-value "settings" card)
      "1|list|line|20"))

(defun emacs-anki--study-ovcloze-title-from-fields (&optional card)
  (let ((title (or (emacs-anki--study-field-value "title" card)
                   (emacs-anki--study-field-value "front" card)
                   "")))
    (unless (string-empty-p (string-trim title))
      title)))

(defun emacs-anki--study-ovcloze-wrap-title (content &optional card)
  (let ((title (emacs-anki--study-ovcloze-title-from-fields card)))
    (if title
        (concat "<div class=\"ovcloze-title\">" title "</div>\n" content)
      content)))

(defun emacs-anki--study-ovcloze-parse-config (raw)
  (let* ((normalized (let ((text (or raw "")))
                       (when (string-match-p "<[[:alpha:]][^>]*>" text)
                         (setq text (replace-regexp-in-string "<br\\s-*/?>" "\n" text t t))
                         (setq text (replace-regexp-in-string "<[^>]+>" " " text t t)))
                       (downcase (string-trim (emacs-anki--html-unescape-basic text)))))
         (parts (split-string normalized "[,|;[:space:]]+" t))
         (context (max 0 (string-to-number (or (nth 0 parts) "1"))))
         (mode (let ((candidate (nth 1 parts)))
                 (if (and candidate (member candidate '("list" "auto" "paragraph" "unordered" "line")))
                      candidate
                    "list")))
         (line-end (let ((candidate (nth 2 parts)))
                     (if (and candidate (member candidate '("line" "paragraph" "punctuation")))
                         candidate
                       "line")))
         (window (string-to-number (or (nth 3 parts) "20"))))
    `((context . ,context)
      (mode . ,mode)
      (lineEnd . ,line-end)
      (window . ,(max 1 (if (> window 0) window 20))))))

(defun emacs-anki--study-ovcloze-collect-tokens (original)
  (let ((text (or original ""))
        (scan 0)
        (prev-end 0)
        tokens)
    (while (string-match "{{c\\([0-9]+\\)::\\(.*?\\)\\(?:::\\(.*?\\)\\)?}}" text scan)
      (let* ((beg (match-beginning 0))
             (end (match-end 0))
             (idx (string-to-number (match-string 1 text)))
             (content (or (match-string 2 text) ""))
             (hint (or (match-string 3 text) "..."))
             (between (substring text prev-end beg))
             (newline-count 0)
             (newline-scan 0)
             (br-count 0)
             (br-scan 0)
             (gap-before 0))
        (while (string-match "\n" between newline-scan)
          (setq newline-count (1+ newline-count)
                newline-scan (match-end 0)))
        (while (string-match "<br\\s-*/?>" between br-scan)
          (setq br-count (1+ br-count)
                br-scan (match-end 0)))
        (setq gap-before (max 0 (- (+ newline-count br-count) 1)))
        (while (< (length tokens) idx)
          (setq tokens (append tokens (list nil))))
        (setf (nth (1- idx) tokens)
              `((content . ,content)
                (hint . ,hint)
                (gapBefore . ,gap-before)))
        (setq prev-end end
              scan end)))
    (delq nil tokens)))

(defun emacs-anki--study-ovcloze-window-range (count idx window &optional context)
  (if (<= count window)
      (cons 0 count)
    (let* ((ctx (max 0 (or context 0)))
            (start (min (max 0 (- (1- idx) ctx)) (- count window)))
            (end (+ start window)))
       (cons start end))))

(defconst emacs-anki--ovcloze-active-placeholder-start "\uF111")
(defconst emacs-anki--ovcloze-active-placeholder-end "\uF112")

(defvar emacs-anki--study-mark-active-ovcloze-placeholder nil)

(defun emacs-anki--study-ovcloze-mark-active-placeholder (text)
  (format "%s%s%s"
          emacs-anki--ovcloze-active-placeholder-start
          (or text "")
          emacs-anki--ovcloze-active-placeholder-end))

(defun emacs-anki--study-ovcloze-strip-unordered-marker (text)
  (let ((value (or text "")))
    (if (string-match "\\`[ \t]*[-+*][ \t]+\\(.+\\)\\'" value)
        (match-string 1 value)
      value)))

(defun emacs-anki--study-ovcloze-walk-range (count idx window context revealed)
  "Return (START . END), the token positions to render for deletion IDX.

The window decides what is shown around the active deletion, but it must
not decide what the reader has already earned: an answered deletion in
REVEALED outside it is walked to as well.  START is a zero-based position and
END is exclusive, so deletion number N sits at position N - 1."
  (let* ((range (emacs-anki--study-ovcloze-window-range count idx window context))
         (known (seq-filter (lambda (n) (and (integerp n) (<= 1 n count)))
                            revealed)))
    (cons (if known (min (car range) (1- (apply #'min known))) (car range))
          (if known (max (cdr range) (apply #'max known)) (cdr range)))))

(defun emacs-anki--study-ovcloze-shown-p (n idx context revealed uncovered mask-all)
  "Return non-nil when deletion N, not the active IDX, shows its content.

One rule, used by the renderer and by the commands that uncover deletions,
so what `v' thinks is hidden is exactly what the screen hides.  An earlier
version kept the reveal rule in two places and they had drifted apart.

UNCOVERED deletions always show.  Otherwise, with MASK-ALL -- Enhanced Cloze
on the front -- nothing else does.  Without it, deletions answered on
earlier cards (REVEALED) and the CONTEXT deletions just before IDX show, which
is the overlapping-cloze style."
  (or (memql n uncovered)
      (and (not mask-all)
           (or (memql n revealed)
               (and (< n idx) (>= n (- idx context)))))))

(defun emacs-anki--study-ovcloze-render-source (source config current-cloze is-back
                                                      &optional revealed uncovered
                                                      mask-all)
  "Render SOURCE for CURRENT-CLOZE under CONFIG, for the back when IS-BACK.

REVEALED is the cloze numbers this note has already been answered on.  They
stay visible however far back they are: the window in CONFIG is a default
for deletions the reader has not reached yet, not a rule about what they
have already earned.

UNCOVERED is the deletions uncovered on this card so far, and MASK-ALL hides
every other deletion on the front -- Enhanced Cloze.  See
`emacs-anki--study-ovcloze-shown-p', which is the whole rule."
  (let* ((tokens (emacs-anki--study-ovcloze-collect-tokens source))
         (count (length tokens)))
    (if (zerop count)
        ""
      (let* ((mode (alist-get 'mode config nil nil #'equal))
             (line-end (alist-get 'lineEnd config nil nil #'equal))
             (context (max 0 (or (alist-get 'context config nil nil #'equal) 1)))
             (window (alist-get 'window config nil nil #'equal))
             (idx (max 1 (min count current-cloze)))
             (range (emacs-anki--study-ovcloze-walk-range count idx window context
                                                          revealed))
             (start (car range))
             (end (cdr range))
             (unordered-mode (string= mode "unordered"))
             (list-mode (or (string= mode "list") (string= mode "auto")))
             (line-mode (string= mode "line"))
             (paragraph-block-mode (and (string= mode "paragraph")
                                        (string= line-end "paragraph")))
             lines)
        (when (= start 0)
          (push "<div class=\"ovcloze-edge\">[Beginning]</div>" lines))
        (let ((cursor start))
          (while (< cursor end)
            (let* ((token (nth cursor tokens))
                   (content (alist-get 'content token nil nil #'equal))
                    (hint (alist-get 'hint token nil nil #'equal))
                    (gap-before (or (alist-get 'gapBefore token nil nil #'equal) 0))
                     (active (= (1+ cursor) idx))
                     (context-visible (emacs-anki--study-ovcloze-shown-p
                                       (1+ cursor) idx context revealed
                                       uncovered mask-all))
                     (shown (cond
                             (active
                              (if (or is-back (memql idx uncovered))
                                  content
                                (let ((placeholder (format "[%s]" hint)))
                                  (if emacs-anki--study-mark-active-ovcloze-placeholder
                                      (emacs-anki--study-ovcloze-mark-active-placeholder placeholder)
                                    placeholder))))
                             (context-visible content)
                             (t "[...]"))))
              (when line-mode
                (dotimes (_ gap-before)
                  (push "<div class=\"ovcloze-line-gap\"></div>" lines)))
              (push (cond
                     (unordered-mode
                      (let ((cleaned (emacs-anki--study-ovcloze-strip-unordered-marker shown)))
                        (format "<div class=\"ovcloze-row%s\"><span class=\"ovcloze-bullet\">•</span> <span class=\"ovcloze-body\">%s</span></div>"
                                (if active " ovcloze-active" "")
                                (if active
                                    (format "<span class=\"cloze\">%s</span>" cleaned)
                                  cleaned))))
                     (list-mode
                      (format "<div class=\"ovcloze-row%s\"><span class=\"ovcloze-index\">%d.</span> <span class=\"ovcloze-body\">%s</span></div>"
                              (if active " ovcloze-active" "")
                              (1+ cursor)
                              (if active
                                  (format "<span class=\"cloze\">%s</span>" shown)
                                shown)))
                     (line-mode
                      (format "<div class=\"ovcloze-line%s\"><span class=\"ovcloze-index\">%d.</span> <span class=\"ovcloze-line-body\">%s</span></div>"
                              (if active " ovcloze-active" "")
                              (1+ cursor)
                              (if active
                                  (format "<span class=\"cloze\">%s</span>" shown)
                                shown)))
                     (paragraph-block-mode
                      (format "<p class=\"ovcloze-paragraph%s\">%s</p>"
                              (if active " ovcloze-active" "")
                              (if active
                                  (format "<span class=\"cloze\">%s</span>" shown)
                                shown)))
                     (t
                      (if active
                          (format "<span class=\"ovcloze-sentence-part ovcloze-active\"><span class=\"cloze\">%s</span></span>" shown)
                        (format "<span class=\"ovcloze-sentence-part\">%s</span>" shown))))
                    lines))
            (setq cursor (1+ cursor))))
        (when (= end count)
          (push "<div class=\"ovcloze-edge\">[End]</div>" lines))
        (setq lines (nreverse lines))
        (if (or list-mode unordered-mode line-mode paragraph-block-mode)
            (string-join lines "\n")
          (format "<div class=\"ovcloze-sentence\">%s</div>" (string-join lines " ")))))))

(defun emacs-anki--study-ovcloze-note-reveal (card)
  "Remember that CARD\='s deletion has been shown, when CARD is one.

Only overlapping-cloze notes keep this record, and only when the card
carries both the note it belongs to and which deletion it is."
  (let ((note (and card (alist-get 'noteId card nil nil #'equal)))
        (index (and card (emacs-anki--study-cloze-index card)))
        ;; What makes a card an overlapping cloze here is the same thing the
        ;; renderer uses: a source field with something in it.  There is no
        ;; separate predicate, and inventing one would be a second answer to
        ;; a question already answered.
        (source (and card (emacs-anki--study-ovcloze-source-from-fields card))))
    (when (and note index (> index 0)
               source (not (string-empty-p (string-trim source))))
      (emacs-anki-ovcloze-record-reveal note index))))

(defvar emacs-anki--study-showing 0
  "How many cards the study buffer has been handed so far.
Bumped where a card arrives from the backend, so each showing has its own
number even when the same card comes back.")

(defvar emacs-anki--study-uncovered nil
  "Deletions uncovered on the card being shown, as ((SHOWING . CARD-ID) . NUMBERS).

Keyed to this showing -- `emacs-anki--study-showing' and the card's id --
rather than cleared when the card changes, so a value that names its showing
reads as empty for every other one.  The id alone was not enough: a card
that comes back after undo or in relearning has the same id, and its front
showed what had been uncovered the time before.  The card object's identity
was not enough either: changing the card in place, as setting a flag or
adding its marker keys does, can make a new list head.")

(defun emacs-anki--study-uncovered-for (card)
  "Return the deletions uncovered so far on this showing of CARD, or nil."
  (let ((key (car emacs-anki--study-uncovered)))
    (and card key
         (eql emacs-anki--study-showing (car key))
         (equal (alist-get 'cardId card nil nil #'equal) (cdr key))
         (cdr emacs-anki--study-uncovered))))

(defun emacs-anki--study-enhanced-cloze-front-p (is-back)
  "Return non-nil when Enhanced Cloze should hide every deletion.
Only on the front.  The back keeps the ordinary rule: the card's own
deletion and its context shown, the rest of the window still hidden."
  (and emacs-anki-study-enhanced-cloze (not is-back)))

(defun emacs-anki--study-ovcloze-revealed-unless-masking (card is-back)
  "Return CARD's cross-card reveal record, unless Enhanced Cloze is hiding all.

The addon starts every card fully hidden.  Showing deletions answered on
earlier cards would give back the context it exists to withhold, so while it
is on the record does not decide what the front starts with."
  (unless (emacs-anki--study-enhanced-cloze-front-p is-back)
    (emacs-anki--study-ovcloze-revealed card)))

(defun emacs-anki--study-ovcloze-plan (card)
  "Return what uncovering needs to know about CARD, or refuse by name.

A plist of :idx, the card's own deletion; :context; :start and :end, the
positions on screen; and :revealed, as the renderer would use them."
  (let ((source (and card (emacs-anki--study-ovcloze-source-from-fields card))))
    (unless (and source (not (string-empty-p (string-trim source))))
      (user-error "This card is not an overlapping cloze, so there is nothing to uncover"))
    (let* ((count (length (emacs-anki--study-ovcloze-collect-tokens source)))
           (config (emacs-anki--study-ovcloze-parse-config
                    (emacs-anki--study-ovcloze-config-from-fields card)))
           (context (max 0 (or (alist-get 'context config nil nil #'equal) 1)))
           (idx (max 1 (min count (or (emacs-anki--study-cloze-index card) 1))))
           (revealed (emacs-anki--study-ovcloze-revealed-unless-masking
                      card emacs-anki--study-show-back))
           (range (emacs-anki--study-ovcloze-walk-range
                   count idx (alist-get 'window config nil nil #'equal) context revealed)))
      (list :idx idx :context context :revealed revealed
            :start (car range) :end (cdr range)))))

(defun emacs-anki--study-uncover (card number)
  "Record NUMBER as uncovered on CARD, and show the card again."
  (let ((id (alist-get 'cardId card nil nil #'equal)))
    (setq emacs-anki--study-uncovered
          (cons (cons emacs-anki--study-showing id)
                (sort (cl-adjoin number (emacs-anki--study-uncovered-for card))
                      #'<)))
    (emacs-anki--study-render)))

(defun emacs-anki-study-uncover-next ()
  "Uncover the next hidden deletion on this card, in reading order.

The card's own deletion is skipped -- `emacs-anki-study-uncover-answer' shows
that one -- so each of the others can be recalled before the next gives it
away.  Only deletions on screen are uncovered."
  (interactive)
  (let* ((card emacs-anki--study-card)
         (plan (emacs-anki--study-ovcloze-plan card))
         (idx (plist-get plan :idx))
         (uncovered (emacs-anki--study-uncovered-for card))
         (next (cl-loop for n from (1+ (plist-get plan :start)) to (plist-get plan :end)
                        unless (or (= n idx)
                                   (emacs-anki--study-ovcloze-shown-p
                                    n idx (plist-get plan :context)
                                    (plist-get plan :revealed) uncovered
                                    ;; The side on screen decides, as it
                                    ;; does for the renderer.
                                    (emacs-anki--study-enhanced-cloze-front-p
                                     emacs-anki--study-show-back)))
                        return n)))
    (if next
        (emacs-anki--study-uncover card next)
      (message "Nothing left to uncover on this card"))))

(defun emacs-anki-study-uncover-answer ()
  "Uncover this card's own deletion, without turning the card or grading it."
  (interactive)
  (let* ((card emacs-anki--study-card)
         (plan (emacs-anki--study-ovcloze-plan card)))
    (emacs-anki--study-uncover card (plist-get plan :idx))))

(defun emacs-anki--study-ovcloze-revealed (card)
  "Return the cloze numbers already answered on CARD\='s note.

A card with no note behind it -- a preview, a test fixture -- has no record
and gets nil, which leaves the window in charge."
  (let ((note (and card (alist-get 'noteId card nil nil #'equal))))
    (and note (emacs-anki-ovcloze-revealed-ordinals note))))

(defun emacs-anki--study-render-ovcloze-from-fields (&optional card is-back)
  (let* ((target (or card emacs-anki--study-card))
         (source (emacs-anki--study-ovcloze-source-from-fields target)))
    (when (and source (not (string-empty-p (string-trim source))))
      (emacs-anki--study-ovcloze-wrap-title
       (emacs-anki--study-ovcloze-render-source
        source
        (emacs-anki--study-ovcloze-parse-config
         (emacs-anki--study-ovcloze-config-from-fields target))
        (emacs-anki--study-cloze-index target)
        is-back
        (emacs-anki--study-ovcloze-revealed-unless-masking target is-back)
        (emacs-anki--study-uncovered-for target)
        (emacs-anki--study-enhanced-cloze-front-p is-back))
       target))))

(defun emacs-anki--study-render-ovcloze-template-html (html &optional card is-back)
  (let* ((raw (or html ""))
         (target (or card emacs-anki--study-card))
         (source (emacs-anki--extract-element-inner-html-by-id raw "ovcloze-original"))
         (settings (emacs-anki--extract-element-inner-html-by-id raw "ovcloze-settings")))
    (if (and source settings)
        (emacs-anki--study-ovcloze-wrap-title
         (emacs-anki--study-ovcloze-render-source
          source
          (emacs-anki--study-ovcloze-parse-config settings)
          (emacs-anki--study-cloze-index target)
          (or is-back (not (null (emacs-anki--extract-element-inner-html-by-id raw "ovcloze-is-back"))))
          (emacs-anki--study-ovcloze-revealed-unless-masking target is-back)
          (emacs-anki--study-uncovered-for target)
          (emacs-anki--study-enhanced-cloze-front-p is-back))
         target)
      raw)))

(defun emacs-anki--study-render-known-template-html (html &optional side card)
  (let* ((raw (or html ""))
         (target (or card emacs-anki--study-card))
         (ovcloze-from-fields (and (emacs-anki--study-ovcloze-family-p target)
                                   (emacs-anki--study-render-ovcloze-from-fields
                                    target
                                    (eq side 'a))))
         (from-fields (and (emacs-anki--study-overlapper-family-p target)
                           (emacs-anki--study-render-overlapper-from-fields
                            target
                            (eq side 'a))))
         (mchoice-from-fields (and (emacs-anki--study-mchoice-family-p target)
                                   (emacs-anki--study-render-mchoice-from-fields
                                    target
                                    (eq side 'a))))
         (io-from-fields (and (emacs-anki-io--family-p target)
                              (emacs-anki-io--render-card target (eq side 'a)))))
    (cond
     ((or (string-match-p "id=[\"']ovcloze-original[\"']" raw)
          (string-match-p "id=[\"']ovcloze-settings[\"']" raw))
      (emacs-anki--study-render-ovcloze-template-html
       raw
       target
       (eq side 'a)))
     (ovcloze-from-fields
      ovcloze-from-fields)
     ((and (emacs-anki--study-overlapper-family-p target)
           (emacs-anki--overlapper-template-p raw))
      (emacs-anki--study-render-overlapper-template-html
       raw
       target
       (eq side 'a)))
     (from-fields
      from-fields)
     (mchoice-from-fields
      mchoice-from-fields)
     ((emacs-anki--overlapper-template-p raw)
      (emacs-anki--study-render-overlapper-template-html
       raw
       target
       (eq side 'a)))
     (io-from-fields
      io-from-fields)
     (t raw))))

(defun emacs-anki--sanitize-simple-cloze-overlapper-html (html)
  (let ((value (or html "")))
    (when (or (string-match-p "id=[\"']cloze-original[\"']" value)
              (string-match-p "id=[\"']cloze-anki-rendered[\"']" value)
              (string-match-p "id=[\"']cloze-is-back[\"']" value))
      (dolist (element-id emacs-anki--simple-cloze-overlapper-visible-element-ids)
        (setq value (emacs-anki--strip-hidden-attribute-on-id-element value element-id)))
      (dolist (element-id emacs-anki--simple-cloze-overlapper-hidden-element-ids)
        (setq value (emacs-anki--strip-html-elements-by-id value element-id))))
    value))

(defun emacs-anki--sanitize-script-template-html (html)
  (let ((value (or html "")))
    (setq value (replace-regexp-in-string "<script\\b[^>]*>\\(?:.\\|\n\\)*?</script>" "" value t t))
    (setq value (replace-regexp-in-string "<!--\\(?:.\\|\n\\)*?-->" "" value t t))
    (setq value (emacs-anki--sanitize-simple-cloze-overlapper-html value))
    (dolist (element-id emacs-anki--script-template-hidden-element-ids)
      (setq value (emacs-anki--strip-html-elements-by-id value element-id)))
    (setq value (emacs-anki--strip-html-elements-by-class value "hidden"))
    (setq value (emacs-anki--strip-display-none-elements value))
    value))

(defun emacs-anki--insert-rendered-html (html)
  (let ((raw-source (or html "")))
    ;; IO render path returns propertized text with embedded images;
    ;; insert directly without passing through shr which strips text properties.
    (if (get-text-property 0 'emacs-anki-io-rendered raw-source)
        (insert raw-source)
      (let* ((raw (if (emacs-anki--script-template-html-p raw-source)
                      (emacs-anki--sanitize-script-template-html raw-source)
                    raw-source))
             (start (point))
             (media-base (emacs-anki--media-base-url))
             (shr-base (or media-base shr-base))
             (shr-width (max 20
                             (or emacs-anki--render-max-width-chars
                                 (and (window-live-p emacs-anki--render-window)
                                      (window-body-width emacs-anki--render-window t))
                                 80)))
             (fill-column shr-width)
             (shr-use-fonts emacs-anki--render-use-fonts)
             (shr-use-colors t)
             (shr-inhibit-images nil)
             (emacs-anki--shr-default-tag-img (symbol-function 'shr-tag-img)))
        (insert raw)
        (let ((end (point)))
          (condition-case _
              (let ((dom (libxml-parse-html-region start end)))
                (delete-region start end)
                (goto-char start)
                (cl-letf (((symbol-function 'shr-tag-img) #'emacs-anki--shr-tag-img))
                  (shr-insert-document dom)))
            (error
             (delete-region start end)
             (goto-char start)
             (insert raw))))))))

(defun emacs-anki--xwidget-runtime-available-p ()
  (and (display-graphic-p)
       (featurep 'xwidget-internal)
       (fboundp 'xwidget-webkit-browse-url)))

(defun emacs-anki--script-template-card-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (front (and target (alist-get 'front target nil nil #'equal)))
         (back (and target (alist-get 'back target nil nil #'equal))))
    (or (emacs-anki--script-template-html-p front)
        (emacs-anki--script-template-html-p back))))

(defun emacs-anki--script-template-webview-available-p (&optional card)
  (and emacs-anki-auto-webview-for-script-templates
       (emacs-anki--xwidget-runtime-available-p)
       (emacs-anki--script-template-card-p card)))

(defun emacs-anki--xwidget-available-p ()
  (and (eq emacs-anki-html-renderer 'xwidget)
       (emacs-anki--xwidget-runtime-available-p)))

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

(defun emacs-anki--study-window ()
  (or (get-buffer-window "*emacs-anki-study*" t)
      (selected-window)))

(defun emacs-anki--study-window-width ()
  (let ((window (emacs-anki--study-window)))
    (if (window-live-p window)
        (window-total-width window)
      (window-total-width))))

(defun emacs-anki--study-window-height ()
  (let ((window (emacs-anki--study-window)))
    (if (window-live-p window)
        (window-total-height window)
      (window-total-height))))

(defun emacs-anki--study-layout-resolved ()
  (pcase emacs-anki-study-layout
    ('auto
     (let ((width (emacs-anki--study-window-width))
           (height (emacs-anki--study-window-height)))
       (cond
        ((and (>= width emacs-anki-study-auto-fullscreen-min-width)
              (>= height emacs-anki-study-auto-fullscreen-min-height))
         'fullscreen)
        ((<= width 120)
         'vertical-half)
        ((> (/ (float width) (max 1.0 height)) 1.35) 'horizontal-half)
        (t 'vertical-half))))
    (_ emacs-anki-study-layout)))

(defun emacs-anki-study-set-layout (layout)
  "Set study answer layout to LAYOUT and refresh current study view."
  (setq emacs-anki-study-layout layout)
  (when emacs-anki--study-card
    (emacs-anki--study-render))
  (message "Study layout: %s" (symbol-name (emacs-anki--study-layout-resolved))))

(defun emacs-anki-study-layout-auto ()
  "Use automatic study layout selection."
  (interactive)
  (emacs-anki-study-set-layout 'auto))

(defun emacs-anki-study-layout-fullscreen ()
  "Use fullscreen (single buffer) study layout."
  (interactive)
  (emacs-anki-study-set-layout 'fullscreen))

(defun emacs-anki-study-layout-vertical-half ()
  "Use vertical half (top/bottom split) study layout."
  (interactive)
  (emacs-anki-study-set-layout 'vertical-half))

(defun emacs-anki-study-layout-horizontal-half ()
  "Use horizontal half (left/right split) study layout."
  (interactive)
  (emacs-anki-study-set-layout 'horizontal-half))

(defun emacs-anki--insert-study-answer-buttons (&optional pane-width left-prefix)
  (let ((options (emacs-anki--study-answer-options emacs-anki--study-card)))
    (when (and (stringp left-prefix) (> (length left-prefix) 0))
      (insert left-prefix))
    (insert (propertize "Answer Actions: " 'face 'shadow))
    (dolist (opt options)
      (let* ((ease (nth 0 opt))
             (label (nth 1 opt))
             (key (nth 2 opt))
             (interval (nth 3 opt))
             (rating (nth 4 opt))
             (face (pcase rating
                     ("again" 'emacs-anki-answer-again-face)
                     ("hard" 'emacs-anki-answer-hard-face)
                     ("good" 'emacs-anki-answer-good-face)
                     ("easy" 'emacs-anki-answer-easy-face)
                     (_ 'default)))
             (suffix (if (and interval (not (string-empty-p interval)))
                         (format " (%s)" interval)
                       "")))
        (insert-text-button
         (format "[%s %s%s]" key label suffix)
         'face face
         'follow-link t
          'action (lambda (_btn)
                    (emacs-anki-study-answer ease)))
        (insert " ")))
    (insert "\n")
    (insert (propertize (if (and pane-width (< pane-width 56))
                            "TAB/S-TAB move  RET run\n"
                          "TAB/Shift-TAB to move  RET to trigger\n")
                        'face 'shadow))))

(defun emacs-anki--grid-ready-p ()
  (or (featurep 'grid)
      (emacs-anki--require-optional 'grid)))

(defun emacs-anki--string-line-count (text)
  (if (and (featurep 'enlight) (fboundp 'enlight--count-lines))
      (enlight--count-lines text)
    (with-temp-buffer
      (insert text)
      (count-lines (point-min) (point-max)))))

(defun emacs-anki--string-max-line-width (text)
  (if (and (featurep 'enlight) (fboundp 'enlight--longest-line-length))
      (max 1 (enlight--longest-line-length text))
    (apply #'max (cons 1 (mapcar #'string-width (split-string text "\n"))))))

(defun emacs-anki--study-question-panel-string (front &optional pane-width)
  (with-temp-buffer
    (let ((emacs-anki--render-max-width-chars (and pane-width (max 24 (- pane-width 6))))
          (emacs-anki--render-use-fonts nil))
      (emacs-anki--insert-study-markers emacs-anki--study-card)
      (emacs-anki--insert-html-section-with-media
       (emacs-anki--study-question-html front)
       emacs-anki--study-card
       'q))
    (buffer-string)))

(defun emacs-anki--extract-answer-side-html (html)
  (let* ((raw (or html ""))
         (styles (emacs-anki--extract-style-blocks raw))
         (answer (or (when (string-match "<hr[^>]*id=['\"]?answer['\"]?[^>]*>" raw)
                       (string-trim-left (substring raw (match-end 0))))
                     (let ((start 0)
                           (last-end nil))
                       (while (string-match "<hr[^>]*>" raw start)
                         (setq last-end (match-end 0)
                               start (match-end 0)))
                       (when last-end
                         (string-trim-left (substring raw last-end))))
                     raw)))
    (if (string-empty-p styles)
        answer
      (concat styles answer))))

(defun emacs-anki--extract-style-blocks (html)
  (let ((raw (or html ""))
        (start 0)
        blocks)
    (while (string-match "<style\\b[^>]*>\\(?:.\\|\n\\)*?</style>" raw start)
      (push (match-string 0 raw) blocks)
      (setq start (match-end 0)))
    (mapconcat #'identity (nreverse blocks) "\n")))

(defun emacs-anki--extract-back-content-div-html (html)
  (let ((raw (or html ""))
        (styles (emacs-anki--extract-style-blocks html)))
    (when (string-match
           "<div[^>]*class=[\"'][^\"']*card-content[^\"']*\\bback\\b[^\"']*[\"'][^>]*>"
           raw)
      (let ((start (match-beginning 0))
            (scan (match-end 0))
            (depth 1)
            done)
        (while (and (not done)
                    (string-match "<\\(/?\\)div\\b[^>]*>" raw scan))
          (if (string= (match-string 1 raw) "/")
              (setq depth (1- depth))
            (setq depth (1+ depth)))
          (setq scan (match-end 0))
          (when (<= depth 0)
            (setq done t)))
        (when done
          (let ((segment (substring raw start scan)))
            (if (string-empty-p styles)
                segment
              (concat styles "\n" segment))))))))

(defun emacs-anki--strip-type-answer-markers (html)
  (let ((value (or html "")))
    (setq value (replace-regexp-in-string "\\[\\[type:[^]]+\\]\\]" "" value t t))
    (setq value (replace-regexp-in-string "{{type:[^}]+}}" "" value t t))
    value))

(defun emacs-anki--remove-hidden-html-blocks (html)
  (let ((value (or html ""))
        (pattern "<\\(div\\|section\\|span\\)[^>]*class=[\"'][^\"']*\\bhidden\\b[^\"']*[\"'][^>]*>\\(?:.\\|\n\\)*?</\\1>"))
    (while (string-match pattern value)
      (setq value (replace-match "" t t value)))
    value))

(defun emacs-anki--study-answer-only-p (&optional card)
  (let ((target (or card emacs-anki--study-card)))
    (or (emacs-anki--study-lpcg-family-p target)
        (emacs-anki--study-overlapper-family-p target)
        (emacs-anki-io--family-p target)
        (emacs-anki--study-cloze-card-p target)
        (emacs-anki--study-mchoice-family-p target))))

(defun emacs-anki--study-field-keys-lowercase (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (fields (alist-get 'fields target nil nil #'equal))
         keys)
    (when (listp fields)
      (dolist (entry fields)
        (when (consp entry)
          (push (downcase (format "%s" (car entry))) keys))))
    keys))

(defun emacs-anki--study-field-signature-p (required-fields &optional card)
  (let ((keys (emacs-anki--study-field-keys-lowercase card)))
    (cl-every (lambda (name)
                (member (downcase name) keys))
              required-fields)))

(defun emacs-anki--study-lpcg-family-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (note-type (downcase (format "%s" (or (alist-get 'noteType target nil nil #'equal) ""))))
         (card-type (downcase (format "%s" (or (alist-get 'cardType target nil nil #'equal) ""))))
         (fields (alist-get 'fields target nil nil #'equal)))
    (and (string= note-type "lpcg 1.0")
         (string= card-type "basic")
         (or (null fields)
             (not (listp fields))
             (emacs-anki--study-field-signature-p
              '("line" "context" "title" "author" "sequence" "prompt")
              target)))))

(defun emacs-anki--study-field-value (field-name &optional card)
  (let* ((target (or card emacs-anki--study-card))
         (fields (alist-get 'fields target nil nil #'equal))
         (needle (downcase (format "%s" (or field-name "")))))
    (catch 'found
      (when (listp fields)
        (dolist (entry fields)
          (when (and (consp entry)
                     (string= needle (downcase (format "%s" (car entry)))))
            (throw 'found (format "%s" (or (cdr entry) ""))))))
      nil)))

(defun emacs-anki--study-overlapper-text-field-keys (&optional card)
  (let ((keys (emacs-anki--study-field-keys-lowercase card))
        matches)
    (dolist (key keys (nreverse matches))
      (when (or (string= key "textn")
                (string-match-p "\\`text[0-9]+\\'" key))
        (push key matches)))))

(defun emacs-anki--study-overlapper-source-from-fields (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (idx (emacs-anki--study-cloze-index target))
         (text-by-index (emacs-anki--study-field-value (format "text%d" idx) target))
         (textn (emacs-anki--study-field-value "textn" target))
         (original (emacs-anki--study-field-value "original" target))
         (full (emacs-anki--study-field-value "full" target)))
    (cond
     ((and original
           (not (string-empty-p (string-trim original)))
           (string-match-p "{{c[0-9]+::" original))
      original)
     ((and text-by-index
           (not (string-empty-p (string-trim text-by-index)))
           (string-match-p "{{c[0-9]+::" text-by-index))
      text-by-index)
     ((and textn
           (not (string-empty-p (string-trim textn)))
           (string-match-p "{{c[0-9]+::" textn))
      textn)
     ((and full
           (not (string-empty-p (string-trim full)))
           (string-match-p "{{c[0-9]+::" full))
      full)
     ((and text-by-index (not (string-empty-p (string-trim text-by-index))))
      text-by-index)
     ((and textn (not (string-empty-p (string-trim textn))))
      textn)
     ((and original (not (string-empty-p (string-trim original))))
      original)
     ((and full (not (string-empty-p (string-trim full))))
      full)
     (t nil))))

(defun emacs-anki--study-overlapper-config-from-fields (&optional card)
  (or (emacs-anki--study-field-value "settings" card)
      (emacs-anki--study-field-value "overlapping" card)
      (emacs-anki--study-field-value "before|after|onlycontext|revealall|inactivehints|nohintbrackets" card)
      ""))

(defun emacs-anki--study-overlapper-family-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (note-type (downcase (format "%s" (or (alist-get 'noteType target nil nil #'equal) ""))))
         (card-type (downcase (format "%s" (or (alist-get 'cardType target nil nil #'equal) ""))))
         (fields (alist-get 'fields target nil nil #'equal))
         (keys (emacs-anki--study-field-keys-lowercase target))
         (has-text-field (or (member "textn" keys)
                             (cl-some (lambda (key)
                                        (string-match-p "\\`text[0-9]+\\'" key))
                                      keys))))
    (and (or (string= note-type "cloze (overlapping)")
             (string= note-type "cloze overlapper")
             (and (string-match-p "cloze" note-type)
                  (string-match-p "overlap" note-type)))
         (or (string= card-type "cloze")
              (string-empty-p card-type))
         (or (null fields)
             (not (listp fields))
             (and has-text-field
                  (or (member "original" keys)
                      (member "full" keys)
                      (member "settings" keys)))))))

(defun emacs-anki--study-question-html (front)
  (let ((value (emacs-anki--study-render-known-template-html
                (or front "")
                'q
                emacs-anki--study-card)))
    (if (emacs-anki--study-typed-required-p emacs-anki--study-card)
        (emacs-anki--strip-type-answer-markers value)
      value)))

(defun emacs-anki--study-answer-html (back)
  (let ((value (emacs-anki--study-render-known-template-html
                (or back "")
                'a
                emacs-anki--study-card)))
    (cond
     ((and (emacs-anki--study-cloze-card-p emacs-anki--study-card)
           (emacs-anki--study-typed-required-p emacs-anki--study-card))
      (emacs-anki--remove-hidden-html-blocks
       (or (emacs-anki--extract-back-content-div-html value)
           value)))
     ((emacs-anki--study-cloze-card-p emacs-anki--study-card)
      value)
     (t (emacs-anki--extract-answer-side-html value)))))

(defun emacs-anki--study-cloze-card-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (card-type (downcase (format "%s" (or (alist-get 'cardType target nil nil #'equal) ""))))
         (front (downcase (or (alist-get 'front target nil nil #'equal) "")))
         (back (downcase (or (alist-get 'back target nil nil #'equal) ""))))
    (cond
     ((emacs-anki--study-overlapper-family-p target) t)
     ((emacs-anki--study-lpcg-family-p target) nil)
     ((string= card-type "cloze") t)
     ((string= card-type "basic") nil)
     (t (or (string-match-p "{{c[0-9]+::" front)
            (string-match-p "{{c[0-9]+::" back)
            (string-match-p "\\[\\[oc[0-9]+::" front)
            (string-match-p "\\[\\[oc[0-9]+::" back)
            (string-match-p "data-ordinal=[\"']?[0-9]+" front)
            (string-match-p "data-ordinal=[\"']?[0-9]+" back)
            (and (or (string-match-p "class=[\"'][^\"']*cloze" front)
                     (string-match-p "class=[\"'][^\"']*cloze" back))
                 (or (string-match-p "\\[\\.\\.\\.\\]" front)
                     (string-match-p "\\[\\.\\.\\.\\]" back))))))))

(defun emacs-anki--study-cloze-index (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (raw (alist-get 'clozeIndex target nil nil #'equal))
         (front (or (alist-get 'front target nil nil #'equal) ""))
         (ordinal nil))
    (when (not raw)
      (cond
       ((string-match "data-ordinal=[\"']\\([0-9]+\\)[\"']" front)
        (setq ordinal (string-to-number (match-string 1 front))))
       ((string-match "data-ordinal=\\([0-9]+\\)" front)
        (setq ordinal (string-to-number (match-string 1 front))))))
    (if (emacs-anki--study-cloze-card-p target)
        (max 1 (if (numberp raw)
                   raw
                 (if ordinal ordinal (string-to-number (format "%s" (or raw 1))))))
      1)))

(defun emacs-anki--study-typed-required-p (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (meta (assoc 'typedAnswerRequired target))
         (front (or (alist-get 'front target nil nil #'equal) ""))
         (back (or (alist-get 'back target nil nil #'equal) "")))
    (if meta
        (let ((raw (cdr meta)))
          (or (eq raw t)
              (and (numberp raw) (> raw 0))
              (and (stringp raw)
                   (member (downcase raw) '("1" "t" "true" "yes")))))
      (and (or (string-match-p "\\[\\[type:" front)
               (string-match-p "\\[\\[type:" back)
               (string-match-p "{{type:" front)
               (string-match-p "{{type:" back)
               (string-match-p "id=['\"]?typeans" front)
               (string-match-p "id=['\"]?typeans" back)
               (string-match-p "getElementById(['\"]typeans" front)
               (string-match-p "getElementById(['\"]typeans" back))
           t))))

(defun emacs-anki--study-typed-prompt (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (meta (string-trim (format "%s" (or (alist-get 'typedAnswerPrompt target nil nil #'equal) "")))))
    (if (string-empty-p meta)
        "Type answer"
      meta)))

(defun emacs-anki--study-strip-html (html)
  (let ((text (replace-regexp-in-string "<[^>]+>" " " (or html ""))))
    (setq text (replace-regexp-in-string "&#x\([0-9A-Fa-f]+\);"
                                         (lambda (m)
                                           (char-to-string (string-to-number (match-string 1 m) 16)))
                                         text t t))
    (setq text (replace-regexp-in-string "&#\([0-9]+\);"
                                         (lambda (m)
                                           (char-to-string (string-to-number (match-string 1 m))))
                                         text t t))
    (setq text (replace-regexp-in-string "&nbsp;" " " text t t))
    (setq text (replace-regexp-in-string "&amp;" "&" text t t))
    (setq text (replace-regexp-in-string "&lt;" "<" text t t))
    (setq text (replace-regexp-in-string "&gt;" ">" text t t))
    (setq text (replace-regexp-in-string "&quot;" "\"" text t t))
    (setq text (replace-regexp-in-string "&#39;" "'" text t t))
    (string-trim
     (replace-regexp-in-string "[[:space:]]+" " " text))))

(defun emacs-anki--study-first-cloze-span-text (html start-pattern)
  (let ((start 0)
        value)
    (while (and (not value) (string-match start-pattern html start))
      (let* ((tag-start (match-beginning 0))
             (content-start (match-end 0))
             (tag-end (and content-start (string-match "</span>" html content-start))))
        (if (not tag-end)
            (setq start (or content-start (1+ start)))
          (let* ((span (substring html tag-start (+ tag-end (length "</span>"))))
                 (stripped (emacs-anki--study-strip-html span)))
            (unless (or (string-empty-p stripped) (string= stripped "[...]"))
              (setq value stripped))
            (setq start (+ tag-end (length "</span>")))))))
    value))

(defun emacs-anki--study-typed-expected-from-back (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (back (or (alist-get 'back target nil nil #'equal) ""))
         (ordinal (emacs-anki--study-cloze-index target))
         (ordinal-pattern (format "<span[^>]*class=[\"'][^\"']*cloze[^\"']*[\"'][^>]*data-ordinal=[\"']?%d[\"']?[^>]*>" ordinal))
         (generic-pattern "<span[^>]*class=[\"'][^\"']*cloze[^\"']*[\"'][^>]*>")
         (candidate (emacs-anki--study-first-cloze-span-text back ordinal-pattern)))
    (unless candidate
      (setq candidate (emacs-anki--study-first-cloze-span-text back generic-pattern)))
    (if (or (null candidate) (string= candidate "[...]"))
        ""
      candidate)))

(defun emacs-anki--study-typed-expected (&optional card)
  (let* ((target (or card emacs-anki--study-card))
         (meta (string-trim (format "%s" (or (alist-get 'typedAnswerExpected target nil nil #'equal) "")))))
    (cond
     ((not (string-empty-p meta)) meta)
     ((emacs-anki--study-typed-required-p target)
      (emacs-anki--study-typed-expected-from-back target))
     (t ""))))

(defun emacs-anki--study-normalize-typed-text (text)
  (downcase
   (string-trim
    (replace-regexp-in-string "[[:space:]]+" " " (or text "")))))

(defun emacs-anki--study-check-typed-input (input)
  (let* ((typed (or input ""))
         (expected (emacs-anki--study-typed-expected emacs-anki--study-card))
         (typed-normalized (emacs-anki--study-normalize-typed-text typed))
         (expected-normalized (emacs-anki--study-normalize-typed-text expected))
         (correct (and (not (string-empty-p expected-normalized))
                       (string= typed-normalized expected-normalized))))
    (setq emacs-anki--study-typed-input typed
          emacs-anki--study-typed-checked t
          emacs-anki--study-typed-correct correct)
    correct))

(defun emacs-anki--normalize-grid-panel-content (content pane-width)
  (if (not pane-width)
      content
    (let* ((limit (max 10 (- pane-width 6)))
           (lines (split-string (or content "") "\n" nil))
           (normalized
            (mapcar (lambda (line)
                      (if (string-match-p "\\`-\\{20,\\}\\'" line)
                          (make-string (min limit (length line)) ?-)
                        line))
                    lines)))
      (string-join normalized "\n"))))

(defun emacs-anki--study-highlight-cloze-placeholders (&optional start end)
  (let ((from (or start (point-min)))
        (to (or end (point-max))))
    (save-excursion
      (goto-char from)
      (while (re-search-forward "\\[\\.\\.\\.\\(?:,?[0-9]+\\)?\\]" to t)
        (add-face-text-property
         (match-beginning 0)
         (match-end 0)
         'emacs-anki-study-cloze-placeholder-face
         t)))))

(defun emacs-anki--study-highlight-ovcloze-active-placeholder (&optional start end)
  (let* ((from (or start (point-min)))
         (to (or end (point-max)))
         (start-marker emacs-anki--ovcloze-active-placeholder-start)
         (end-marker emacs-anki--ovcloze-active-placeholder-end))
    (save-excursion
      (goto-char from)
      (while (search-forward start-marker to t)
        (let ((marker-beg (match-beginning 0))
              (content-beg (point)))
          (when (search-forward end-marker to t)
            (let ((content-end (match-beginning 0))
                  (marker-end (match-end 0)))
              (when (< content-beg content-end)
                (add-face-text-property
                 content-beg
                 content-end
                 'emacs-anki-study-cloze-placeholder-face
                 t))
              (delete-region content-end marker-end)
              (delete-region marker-beg content-beg)
              (setq to (- to (length start-marker) (length end-marker)))
              (goto-char marker-beg))))))))

(defun emacs-anki--study-answer-panel-string (back &optional pane-width)
  (with-temp-buffer
    (let ((emacs-anki--render-max-width-chars (and pane-width (max 24 (- pane-width 6))))
          (emacs-anki--render-use-fonts nil))
      (emacs-anki--insert-html-section-with-media (emacs-anki--study-answer-html back)
                                                  emacs-anki--study-card
                                                  'a
                                                  back))
    (emacs-anki--normalize-grid-panel-content (buffer-string) pane-width)))

(defun emacs-anki--study-pane-width (layout total-width)
  (let* ((max-w (max 40 emacs-anki-study-max-width))
         (available (max 20 (- total-width 2)))
         (candidate (pcase layout
                      ('horizontal-half
                       (max 10 (min (/ (- max-w 3) 2)
                                    (/ (max 20 (- total-width 3)) 2))))
                      ('fullscreen (max 20 (min max-w (floor (* total-width 0.78)))))
                      (_ (max 20 (min max-w (floor (* total-width 0.92))))))))
    (if (eq layout 'horizontal-half)
        (min candidate available)
      (max 20 (min candidate available)))))

(defun emacs-anki--study-single-pane-width (total-width)
  (let* ((max-w (max 40 emacs-anki-study-max-width))
         (available (max 20 (- total-width 2)))
         (candidate (max 20 (min max-w (floor (* total-width 0.92))))))
    (max 20 (min candidate available))))

(defun emacs-anki--study-effective-layout (layout include-answer total-width)
  (if (and include-answer
           (eq layout 'horizontal-half)
           (< (emacs-anki--study-pane-width 'horizontal-half total-width)
              emacs-anki-study-horizontal-min-pane-width))
      'vertical-half
    layout))

(defun emacs-anki--study-autoplay-token (card side)
  (list side
        (or (alist-get 'cardId card nil nil #'equal)
            (if (eq side 'q)
                (cons (alist-get 'front card nil nil #'equal)
                      (alist-get 'questionAudio card nil nil #'equal))
              (cons (alist-get 'back card nil nil #'equal)
                    (alist-get 'answerAudio card nil nil #'equal))))))

(defun emacs-anki--study-play-first-audio (files)
  (let ((remaining files)
        (played nil))
    (while (and remaining (not played))
      (let ((candidate (car remaining)))
        (setq remaining (cdr remaining))
        (condition-case _
            (progn
              (emacs-anki-play-media-file candidate)
              (setq played t))
          (error nil))))
    played))

(defun emacs-anki--study-maybe-autoplay-audio ()
  (when emacs-anki--study-card
    (let* ((side (if emacs-anki--study-show-back 'a 'q))
           (enabled (if (eq side 'q)
                        emacs-anki-study-autoplay-question-audio
                      emacs-anki-study-autoplay-answer-audio))
           (html (if (eq side 'q)
                     (or (alist-get 'front emacs-anki--study-card nil nil #'equal) "")
                   (or (alist-get 'back emacs-anki--study-card nil nil #'equal) "")))
           (files (and enabled
                        (emacs-anki--audio-files-for-side html emacs-anki--study-card side)))
           (token (emacs-anki--study-autoplay-token emacs-anki--study-card side)))
      (unless (equal token emacs-anki--study-last-autoplay-token)
        (if files
            (if (emacs-anki--study-play-first-audio files)
                (setq emacs-anki--study-last-autoplay-token token)
              (message "Study audio autoplay skipped: no playable media file"))
          (setq emacs-anki--study-last-autoplay-token token))))))

(defun emacs-anki--pad-to-display-width (text width)
  (let ((pad (- width (string-width text))))
    (if (> pad 0)
        (concat text (make-string pad ?\s))
      text)))

(defun emacs-anki--study-compose-horizontal (question answer pane-width)
  (let* ((gap "   ")
         (q-lines (split-string question "\n"))
         (a-lines (split-string answer "\n"))
         (line-count (max (length q-lines) (length a-lines)))
         lines)
    (dotimes (i line-count)
      (let* ((q (or (nth i q-lines) ""))
             (a (or (nth i a-lines) ""))
             (q-fit (truncate-string-to-width q pane-width 0 nil))
             (a-fit (truncate-string-to-width a pane-width 0 nil)))
        (push (concat (emacs-anki--pad-to-display-width q-fit pane-width)
                      gap
                      (emacs-anki--pad-to-display-width a-fit pane-width))
              lines)))
    (string-join (nreverse lines) "\n")))

(defun emacs-anki--study-grid-string (layout front back &optional include-answer)
  (let* ((width (max 20 (emacs-anki--study-window-width)))
         (effective-layout (emacs-anki--study-effective-layout layout include-answer width))
         (pane-width (if include-answer
                         (emacs-anki--study-pane-width effective-layout width)
                       (emacs-anki--study-single-pane-width width)))
         (question (emacs-anki--study-question-panel-string front pane-width))
         (answer (and include-answer
                      (emacs-anki--study-answer-panel-string back pane-width))))
    (cond
     ((not include-answer)
      question)
     ((eq effective-layout 'horizontal-half)
      (emacs-anki--study-compose-horizontal question answer pane-width))
     (t
      (concat question "\n\n" answer)))))

(defun emacs-anki--study-window-size-change (_frame)
  (let* ((buffer (get-buffer "*emacs-anki-study*"))
         (win (and buffer (get-buffer-window buffer t))))
    (when (and win (not emacs-anki--study-resize-guard))
      (with-current-buffer buffer
        (when (and (derived-mode-p 'emacs-anki-study-mode)
                   emacs-anki--study-card)
          (let ((size (when (windowp win)
                        (cons (window-width win) (window-height win)))))
            (unless (and size (equal size emacs-anki--study-last-window-size))
              (setq emacs-anki--study-last-window-size size)
              (let ((emacs-anki--study-resize-guard t))
                (emacs-anki--study-render)))))))))

(defun emacs-anki--study-template-centered-p (html)
  (let* ((raw (or html ""))
         (value (downcase raw)))
    (setq value (replace-regexp-in-string "<style\\b[^>]*>\\(?:.\\|\\n\\)*?</style>" "" value t t))
    (or (string-match-p "<center\\b" value)
        (string-match-p "\\bstyle=[\"'][^\"']*text-align[[:space:]]*:[[:space:]]*center\\b" value)
        (string-match-p "\\balign=[\"']center[\"']" value)
        (string-match-p "\\bclass=[\"'][^\"']*\\btext-center\\b[^\"']*[\"']" value))))

(defun emacs-anki--study-content-centered-p (front back show-back)
  (pcase emacs-anki-study-content-centering
    ('always t)
    ('never nil)
    (_
     (if show-back
         (or (emacs-anki--study-template-centered-p front)
             (emacs-anki--study-template-centered-p back))
       (emacs-anki--study-template-centered-p front)))))

(defun emacs-anki--insert-centered-content (content &optional vertical-center center-content)
  (let* ((line-count (emacs-anki--string-line-count content))
         (max-width (emacs-anki--string-max-line-width content))
         (top-margin (if vertical-center
                         (max 0 (/ (- (emacs-anki--study-window-height) line-count) 2))
                       0))
         (window-width (max 20 (emacs-anki--study-window-width)))
         (left-padding (if center-content
                           (max 0 (/ (- window-width max-width) 2))
                         0))
         (prefix (if (> left-padding 0)
                     (make-string left-padding ?\s)
                   ""))
         (lines (split-string (or content "") "\n" nil)))
    (insert-char ?\n top-margin)
    (if (> (length prefix) 0)
        (insert (mapconcat (lambda (line) (concat prefix line)) lines "\n"))
      (insert content))))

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
      (setq-local line-prefix nil)
      (let ((emacs-anki--render-window (emacs-anki--study-window))
            center-content)
      (if emacs-anki--study-card
          (let* ((emacs-anki--study-card (emacs-anki--study-enrich-markers emacs-anki--study-card))
                 (emacs-anki--study-mark-active-ovcloze-placeholder t)
                 (front (or (alist-get 'front emacs-anki--study-card nil nil #'equal) ""))
                 (back (or (alist-get 'back emacs-anki--study-card nil nil #'equal) ""))
                 (layout (emacs-anki--study-layout-resolved))
                 (answer-only (emacs-anki--study-answer-only-p emacs-anki--study-card))
                 (effective-layout (emacs-anki--study-effective-layout
                                     layout
                                     emacs-anki--study-show-back
                                     (max 60 (emacs-anki--study-window-width)))))
            (setq center-content (emacs-anki--study-content-centered-p
                                  front
                                  back
                                  emacs-anki--study-show-back))
            (let* ((win-w (max 20 (emacs-anki--study-window-width)))
                   (pane-w (if answer-only
                               (emacs-anki--study-single-pane-width win-w)
                             (emacs-anki--study-pane-width effective-layout win-w)))
                   (chrome-prefix (if center-content
                                      (emacs-anki--study-chrome-prefix pane-w)
                                    "")))
              (when emacs-anki-study-show-overview
                (let* ((remaining (alist-get 'remaining emacs-anki--study-card nil nil #'equal))
                       (new (or (alist-get 'newCount remaining nil nil #'equal) 0))
                       (lrn (or (alist-get 'lrnCount remaining nil nil #'equal) 0))
                       (rev (or (alist-get 'revCount remaining nil nil #'equal) 0)))
                  (emacs-anki--insert-study-overview
                   emacs-anki--study-deck new lrn rev chrome-prefix)))
              (if emacs-anki--study-show-back
                  (progn
                    (let* ((content (if answer-only
                                        (emacs-anki--study-answer-panel-string back pane-w)
                                      (emacs-anki--study-grid-string effective-layout front back t))))
                      (emacs-anki--insert-centered-content
                       content
                       (eq effective-layout 'fullscreen)
                       center-content))
                    (insert "\n")
                    (when (emacs-anki--study-typed-required-p emacs-anki--study-card)
                      (insert chrome-prefix)
                      (insert (propertize "Typed input: " 'face 'emacs-anki-study-meta-label-face))
                      (if emacs-anki--study-typed-checked
                          (insert (propertize (if emacs-anki--study-typed-correct
                                                  "correct"
                                                "incorrect")
                                              'face (if emacs-anki--study-typed-correct
                                                        'emacs-anki-answer-easy-face
                                                      'emacs-anki-answer-again-face)))
                        (insert (propertize "not provided" 'face 'shadow)))
                      (let ((expected (emacs-anki--study-typed-expected emacs-anki--study-card)))
                        (unless (string-empty-p expected)
                          (insert (format " (expected: %s)" expected))))
                      (insert "\n\n"))
                    (emacs-anki--insert-study-answer-buttons pane-w chrome-prefix))
                (let ((content (emacs-anki--study-grid-string effective-layout front nil nil)))
                  (emacs-anki--insert-centered-content
                   content
                   (eq effective-layout 'fullscreen)
                   center-content))
                (insert "\n")
                (insert chrome-prefix)
                (if (emacs-anki--study-typed-required-p emacs-anki--study-card)
                    (progn
                      (if emacs-anki--study-typed-checked
                          (insert (format "Typed input captured. Press SPC to reveal answer (%s).\n"
                                          (if emacs-anki--study-typed-correct "correct" "incorrect")))
                        (insert "Typed input required. Press t to enter answer before reveal.\n")))
                  (insert "Press SPC to reveal answer.\n"))))
            (cond
             ((emacs-anki--study-ovcloze-family-p emacs-anki--study-card)
              (emacs-anki--study-highlight-ovcloze-active-placeholder))
             ((or (emacs-anki--study-cloze-card-p emacs-anki--study-card)
                  (emacs-anki--study-lpcg-family-p emacs-anki--study-card)
                  (emacs-anki--study-overlapper-family-p emacs-anki--study-card))
              (emacs-anki--study-highlight-cloze-placeholders)))
            (when (emacs-anki--study-mchoice-family-p)
              (if emacs-anki--study-show-back
                  (emacs-anki--mchoice-apply-faces)
                (emacs-anki--mchoice-attach-properties)))
            )
          (insert "No cards due.\n"))
        (when (and emacs-anki--study-card emacs-anki--study-show-back
                   (or (emacs-anki--xwidget-available-p)
                       (emacs-anki--script-template-webview-available-p emacs-anki--study-card)))
         (emacs-anki--render-card-webkit
           (format "Deck: %s" (or emacs-anki--study-deck "(current)"))
           (alist-get 'front emacs-anki--study-card nil nil #'equal)
           (alist-get 'back emacs-anki--study-card nil nil #'equal)))
         (emacs-anki--finalize-special-buffer #'emacs-anki-study-mode)
        (if emacs-anki--study-card
            (emacs-anki--study-maybe-autoplay-audio)
          (setq emacs-anki--study-last-autoplay-token nil))))
    (pop-to-buffer buffer)))

(defun emacs-anki-study-next ()
  "Fetch and render next study card."
  (interactive)
  (when (fboundp 'emacs-anki--mchoice-cleanup)
    (emacs-anki--mchoice-cleanup))
  (setq emacs-anki--study-showing (1+ emacs-anki--study-showing))
  (setq emacs-anki--study-card (emacs-anki--rpc "study_next"
                                                 `((deckName . ,(or emacs-anki--study-deck "")))
                                                 20)
        emacs-anki--study-show-back nil
        emacs-anki--study-typed-input nil
        emacs-anki--study-typed-checked nil
        emacs-anki--study-typed-correct nil)
  (emacs-anki--study-render))

(defun emacs-anki-study-show-answer ()
  "Reveal current card answer."
  (interactive)
  (when (and emacs-anki--study-card
             (emacs-anki--study-typed-required-p emacs-anki--study-card)
             (not emacs-anki--study-typed-checked))
    (let ((prompt (emacs-anki--study-typed-prompt emacs-anki--study-card)))
      (emacs-anki--study-check-typed-input
       (read-string (format "%s: " prompt)))))
  (setq emacs-anki--study-show-back t)
  (emacs-anki--study-render))

(defun emacs-anki-study-type-answer ()
  "Enter and check typed answer for current card.
This is used by cloze-input templates such as MemCloze."
  (interactive)
  (unless emacs-anki--study-card
    (user-error "No study card"))
  (unless (emacs-anki--study-typed-required-p emacs-anki--study-card)
    (user-error "Current card does not require typed input"))
  (let ((prompt (emacs-anki--study-typed-prompt emacs-anki--study-card)))
    (if (emacs-anki--study-check-typed-input
         (read-string (format "%s: " prompt)))
        (message "Typed answer: correct")
      (let ((expected (emacs-anki--study-typed-expected emacs-anki--study-card)))
        (if (string-empty-p expected)
            (message "Typed answer captured (expected text unavailable)")
          (message "Typed answer: expected %s" expected)))))
  (emacs-anki--study-render))

(defun emacs-anki--study-card-id ()
  (or (alist-get 'cardId emacs-anki--study-card nil nil #'equal)
      (user-error "No study card")))

(defun emacs-anki--study-card-action (api &optional args)
  (let ((card-id (emacs-anki--study-card-id)))
    (emacs-anki--rpc api
                     (append `((cardIds . (,card-id))) args)
                     20)
    (emacs-anki--mark-dirty)
    (emacs-anki-study-next)))

(defun emacs-anki--tag-present-p (tags tag)
  (let ((needle (downcase (format "%s" tag))))
    (seq-some (lambda (item)
                (string= (downcase (format "%s" item)) needle))
              tags)))

(defun emacs-anki--study-note-tag-action (api tags)
  (let ((card-id (emacs-anki--study-card-id)))
    (emacs-anki--rpc api
                     `((cardIds . (,card-id))
                       (tags . ,tags))
                     20)
    (emacs-anki--mark-dirty)))

(defun emacs-anki-study-tags-add (tags)
  "Add TAGS to current study card note and keep card visible."
  (interactive (list (emacs-anki--read-tag-list "Add tags (space-separated): ")))
  (emacs-anki--study-note-tag-action "note_tags_add" tags)
  (when (emacs-anki--tag-present-p tags "marked")
    (setf (alist-get 'marked emacs-anki--study-card nil t #'equal) t))
  (when (emacs-anki--tag-present-p tags "leech")
    (setf (alist-get 'leech emacs-anki--study-card nil t #'equal) t))
  (emacs-anki--study-render)
  (message "Added tags: %s" (string-join tags ", ")))

(defun emacs-anki-study-tags-remove (tags)
  "Remove TAGS from current study card note and keep card visible."
  (interactive (list (emacs-anki--read-tag-list "Remove tags (space-separated): ")))
  (emacs-anki--study-note-tag-action "note_tags_remove" tags)
  (when (emacs-anki--tag-present-p tags "marked")
    (setf (alist-get 'marked emacs-anki--study-card nil t #'equal) nil))
  (when (emacs-anki--tag-present-p tags "leech")
    (setf (alist-get 'leech emacs-anki--study-card nil t #'equal) nil))
  (emacs-anki--study-render)
  (message "Removed tags: %s" (string-join tags ", ")))

(defun emacs-anki-study-toggle-marked ()
  "Toggle the `marked' tag for current study card note."
  (interactive)
  (let ((marked (emacs-anki--study-card-marked-p emacs-anki--study-card)))
    (emacs-anki--study-note-tag-action (if marked "note_tags_remove" "note_tags_add")
                                       '("marked"))
    (setf (alist-get 'marked emacs-anki--study-card nil t #'equal) (not marked))
    (emacs-anki--study-render)
    (message "Marked tag: %s" (if marked "off" "on"))))

(defun emacs-anki-study-toggle-leech ()
  "Toggle the `leech' tag for current study card note.
Note: Anki can also manage this tag automatically from lapse logic."
  (interactive)
  (let ((leech (emacs-anki--study-card-leech-p emacs-anki--study-card)))
    (emacs-anki--study-note-tag-action (if leech "note_tags_remove" "note_tags_add")
                                       '("leech"))
    (setf (alist-get 'leech emacs-anki--study-card nil t #'equal) (not leech))
    (emacs-anki--study-render)
    (message "Leech tag (info only): %s" (if leech "off" "on"))))

(defun emacs-anki-study-suspend-card ()
  "Suspend current study card and fetch the next card."
  (interactive)
  (emacs-anki--study-card-action "cards_suspend"))

(defun emacs-anki-study-bury-card ()
  "Bury current study card and fetch the next card."
  (interactive)
  (emacs-anki--study-card-action "cards_bury"))

(defun emacs-anki-study-bury-note ()
  "Bury current study note and fetch the next card."
  (interactive)
  (emacs-anki--study-card-action "cards_bury" '((asNote . t))))

(defun emacs-anki-study-unsuspend-card ()
  "Unsuspend current study card and fetch the next card."
  (interactive)
  (emacs-anki--study-card-action "cards_unsuspend"))

(defun emacs-anki-study-unbury-card ()
  "Unbury current study card and fetch the next card."
  (interactive)
  (emacs-anki--study-card-action "cards_unbury"))

(defun emacs-anki-study-forget-card ()
  "Reset current study card as new and fetch the next card."
  (interactive)
  (emacs-anki--study-card-action "cards_forget"))

(defun emacs-anki-study-set-due-date (days)
  "Set due date DAYS for current study card and fetch the next card."
  (interactive "sDue days (e.g. 5 or 5-7): ")
  (emacs-anki--study-card-action "cards_set_due_date" `((days . ,days))))

(defun emacs-anki-study-reschedule-card (min-days max-days)
  "Reschedule current study card into interval range MIN-DAYS..MAX-DAYS."
  (interactive (emacs-anki--read-reschedule-range))
  (emacs-anki--study-card-action "cards_reschedule"
                                 `((minDays . ,min-days)
                                   (maxDays . ,max-days))))

(defun emacs-anki-study-set-flag (flag)
  "Set FLAG (0-7) for current study card and keep current card visible."
  (interactive (list (emacs-anki--read-flag "Study flag (0-7): ")))
  (let* ((card-id (emacs-anki--study-card-id))
         (chosen (if (numberp flag) flag (string-to-number (format "%s" flag)))))
    (emacs-anki--rpc "cards_set_flag"
                     `((cardIds . (,card-id))
                       (flag . ,chosen))
                     20)
    (emacs-anki--mark-dirty)
    (setf (alist-get 'flag emacs-anki--study-card nil t #'equal) chosen)
    (emacs-anki--study-render)
    (message "Set study flag: %s" (emacs-anki--flag-label chosen))))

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
    ;; Before the card is replaced: an overlapping cloze has just shown this
    ;; deletion, and the reader has earned it for good.  The renderer reads
    ;; this back so an answered deletion stays visible once the window has
    ;; moved past it.
    (emacs-anki--study-ovcloze-note-reveal emacs-anki--study-card)
    (setq emacs-anki--study-showing (1+ emacs-anki--study-showing))
    (setq emacs-anki--study-card
          (emacs-anki--rpc "study_answer"
                           `((cardId . ,card-id)
                             (ease . ,ease))
                           20)
          emacs-anki--study-show-back nil
          emacs-anki--study-typed-input nil
          emacs-anki--study-typed-checked nil
          emacs-anki--study-typed-correct nil)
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

(defun emacs-anki--study-deck-name-required ()
  (or emacs-anki--study-deck
      (user-error "Study deck is not set")))

(defun emacs-anki-study-custom-study (name query limit order)
  "Create filtered study deck from QUERY while in study mode."
  (interactive
   (let* ((deck (or emacs-anki--study-deck ""))
          (default-name (if (string-empty-p deck)
                            "Filtered::Custom Study"
                          (format "%s::Custom Study" deck)))
          (default-query (if (string-empty-p deck)
                             ""
                           (format "deck:\"%s\"" deck)))
          (name (string-trim (read-string "Filtered deck name: " default-name)))
          (query (string-trim (read-string "Custom study query: " default-query)))
          (limit (read-number "Card limit: " 100))
          (order (emacs-anki--read-filtered-order)))
     (list name query limit order)))
  (when (string-empty-p name)
    (user-error "Filtered deck name is required"))
  (when (string-empty-p query)
    (user-error "Custom study query is required"))
  (when (<= limit 0)
    (user-error "Card limit must be positive"))
  (let* ((result (emacs-anki--filtered-deck-create name query limit order))
         (count (or (alist-get 'count result nil nil #'equal) 0)))
    (emacs-anki--mark-dirty)
    (message "Prepared custom study deck %s (%s cards)" name count)
    (emacs-anki-study name)))

(defun emacs-anki-study-filtered-rebuild ()
  "Rebuild current filtered study deck."
  (interactive)
  (let* ((deck (emacs-anki--study-deck-name-required))
         (result (condition-case err
                     (emacs-anki--rpc "filtered_deck_rebuild" `((deck . ,deck)) 20)
                   (error
                    (if (emacs-anki--filtered-deck-backend-error-p err)
                        (progn
                          (message "Deck %s is not a filtered deck" deck)
                          nil)
                      (signal (car err) (cdr err)))))))
    (when result
      (let ((count (or (alist-get 'count result nil nil #'equal) 0)))
        (emacs-anki--mark-dirty)
        (message "Rebuilt filtered deck %s (%s cards)" deck count)
        (emacs-anki-study-next)))))

(defun emacs-anki-study-filtered-empty ()
  "Empty current filtered study deck."
  (interactive)
  (let* ((deck (emacs-anki--study-deck-name-required))
         (result (condition-case err
                     (emacs-anki--rpc "filtered_deck_empty" `((deck . ,deck)) 20)
                   (error
                    (if (emacs-anki--filtered-deck-backend-error-p err)
                        (progn
                          (message "Deck %s is not a filtered deck" deck)
                          nil)
                      (signal (car err) (cdr err)))))))
    (when result
      (emacs-anki--mark-dirty)
      (message "Emptied filtered deck %s" deck)
      (emacs-anki-study-next))))

(defvar emacs-anki-study-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "SPC") #'emacs-anki-study-show-answer)
    (define-key map (kbd "t") #'emacs-anki-study-type-answer)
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
    (define-key map (kbd "S") #'emacs-anki-study-suspend-card)
    (define-key map (kbd "U") #'emacs-anki-study-unsuspend-card)
    (define-key map (kbd "B") #'emacs-anki-study-bury-card)
    (define-key map (kbd "M") #'emacs-anki-study-bury-note)
    (define-key map (kbd "N") #'emacs-anki-study-unbury-card)
    (define-key map (kbd "F") #'emacs-anki-study-forget-card)
    (define-key map (kbd "m") #'emacs-anki-study-toggle-marked)
    (define-key map (kbd "z") #'emacs-anki-study-toggle-leech)
    (define-key map (kbd "j") #'emacs-anki-study-tags-add)
    (define-key map (kbd "J") #'emacs-anki-study-tags-remove)
    (define-key map (kbd "f") #'emacs-anki-study-set-flag)
    (define-key map (kbd "o") #'emacs-anki-open-org-note)
    (define-key map (kbd "K") #'emacs-anki-study-reschedule-card)
    (define-key map (kbd "D") #'emacs-anki-study-set-due-date)
    (define-key map (kbd "P") #'emacs-anki-study-custom-study)
    (define-key map (kbd "R") #'emacs-anki-study-filtered-rebuild)
    (define-key map (kbd "e") #'emacs-anki-study-filtered-empty)
    (define-key map (kbd "u") #'emacs-anki-study-undo)
    (define-key map (kbd "L") #'emacs-anki-study-layout-menu)
    (define-key map (kbd "v") #'emacs-anki-study-uncover-next)
    (define-key map (kbd "V") #'emacs-anki-study-uncover-answer)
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
(defvar-local emacs-anki--card-edit-session nil)
(defvar-local emacs-anki--card-edit-field-name nil)
(defvar-local emacs-anki--card-edit-parent-buffer nil)

(defconst emacs-anki--browser-column-registry
  '((card   :label "Card"   :width 12 :field cardId :numeric t)
    (note   :label "Note"   :width 12 :field noteId :numeric t)
    (deck   :label "Deck"   :width 24 :field deck)
    (front  :label "Front"  :width 48 :field front)
    (queue  :label "Queue"  :width 8  :field queue  :numeric t)
    (due    :label "Due"    :width 12 :field due    :numeric t)
    (lapses :label "Lapses" :width 8  :field lapses :numeric t)
    (ivl    :label "Ivl"    :width 8  :field ivl    :numeric t)
    (factor :label "Ease"   :width 8  :field factor :numeric t)
    (reps   :label "Reps"   :width 8  :field reps   :numeric t))
  "Columns the browser can show, and where each reads its value.

`:numeric' columns sort by value rather than by text.  Sorting \"10\" before
\"9\" is the kind of wrong that looks right in a short list, so the
distinction is carried here rather than left to the table's default.")

(defcustom emacs-anki-browser-columns '(card deck front queue due)
  "Columns the card browser shows, in order.

The default is the table that existed before this was configurable.  Ids come
from `emacs-anki--browser-column-registry'; an id it does not define is
reported when the browser opens rather than quietly dropped."
  :type '(repeat symbol)
  :group 'emacs-anki)

(defun emacs-anki--browser-column (id)
  "Return the registry entry for column ID, or signal naming it."
  (or (alist-get id emacs-anki--browser-column-registry)
      (user-error "Unknown browser column `%s'; see `emacs-anki--browser-column-registry'"
                  id)))

(defun emacs-anki--browser-numeric-lessp (column-index)
  "Return a predicate ordering two table entries by COLUMN-INDEX as numbers."
  (lambda (a b)
    (< (string-to-number (aref (cadr a) column-index))
       (string-to-number (aref (cadr b) column-index)))))

(defun emacs-anki--browser-list-format (columns)
  "Return the `tabulated-list-format' vector for COLUMNS."
  (let ((index -1))
    (vconcat
     (mapcar (lambda (id)
               (let ((spec (emacs-anki--browser-column id)))
                 (cl-incf index)
                 (list (plist-get spec :label)
                       (plist-get spec :width)
                       (if (plist-get spec :numeric)
                           (emacs-anki--browser-numeric-lessp index)
                         t))))
             columns))))

(defun emacs-anki--browser-row-vector (row columns)
  "Render ROW as a table entry vector for COLUMNS.

A field the backend did not supply is reported by column name.  Rendered as
an empty cell it would be indistinguishable from a real zero, and the user
would read a missing number as a true one."
  (vconcat
   (mapcar (lambda (id)
             (let* ((spec (emacs-anki--browser-column id))
                    (field (plist-get spec :field))
                    (cell (assq field row)))
               (unless cell
                 (user-error "The backend did not supply `%s' for the `%s' column"
                             field id))
               (let ((value (cdr cell)))
                 (if (stringp value) value (format "%s" value)))))
           columns)))

(defun emacs-anki--browser-entry (row)
  "Return ROW as a `tabulated-list-entries' element, keyed by its card id.
The id stays the key whether or not the card column is shown; the browser's
commands look the card up by it."
  (list (format "%s" (or (alist-get 'cardId row nil nil #'equal) 0))
        (emacs-anki--browser-row-vector row emacs-anki-browser-columns)))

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

(defun emacs-anki--card-current-id ()
  (or (and emacs-anki--card-current
           (alist-get 'cardId emacs-anki--card-current nil nil #'equal))
      (user-error "Open a card detail screen first")))

(defun emacs-anki--card-action (api &optional args)
  (let ((card-id (emacs-anki--card-current-id)))
    (emacs-anki--rpc api
                     (append `((cardIds . (,card-id))) args)
                     20)
    (emacs-anki--mark-dirty)
    (emacs-anki-open-card card-id)))

(defun emacs-anki-card-suspend ()
  "Suspend current card in card detail mode."
  (interactive)
  (emacs-anki--card-action "cards_suspend"))

(defun emacs-anki-card-bury ()
  "Bury current card in card detail mode."
  (interactive)
  (emacs-anki--card-action "cards_bury"))

(defun emacs-anki-card-bury-note ()
  "Bury current card's note in card detail mode."
  (interactive)
  (emacs-anki--card-action "cards_bury" '((asNote . t))))

(defun emacs-anki-card-unsuspend ()
  "Unsuspend current card in card detail mode."
  (interactive)
  (emacs-anki--card-action "cards_unsuspend"))

(defun emacs-anki-card-unbury ()
  "Unbury current card in card detail mode."
  (interactive)
  (emacs-anki--card-action "cards_unbury"))

(defun emacs-anki-card-forget ()
  "Reset current card as new in card detail mode."
  (interactive)
  (emacs-anki--card-action "cards_forget"))

(defun emacs-anki-card-set-due-date (days)
  "Set due date DAYS for current card in card detail mode."
  (interactive "sDue days (e.g. 5 or 5-7): ")
  (emacs-anki--card-action "cards_set_due_date" `((days . ,days))))

(defun emacs-anki-card-reschedule (min-days max-days)
  "Reschedule current card to interval range MIN-DAYS..MAX-DAYS."
  (interactive (emacs-anki--read-reschedule-range))
  (emacs-anki--card-action "cards_reschedule"
                           `((minDays . ,min-days)
                             (maxDays . ,max-days))))

(defun emacs-anki-card-set-flag (flag)
  "Set FLAG (0-7) for current card in card detail mode."
  (interactive (list (emacs-anki--read-flag "Card flag (0-7): ")))
  (let ((chosen (if (numberp flag) flag (string-to-number (format "%s" flag)))))
    (emacs-anki--card-action "cards_set_flag" `((flag . ,chosen)))
    (message "Set card flag: %s" (emacs-anki--flag-label chosen))))

(defun emacs-anki--card-tag-action (api tags)
  (let ((card-id (emacs-anki--card-current-id)))
    (emacs-anki--rpc api
                     `((cardIds . (,card-id))
                       (tags . ,tags))
                     20)
    (emacs-anki--mark-dirty)
    (emacs-anki-open-card card-id)))

(defun emacs-anki-card-tags-add (tags)
  "Add TAGS to current card's note in card detail mode."
  (interactive (list (emacs-anki--read-tag-list "Add tags (space-separated): ")))
  (emacs-anki--card-tag-action "note_tags_add" tags)
  (message "Added tags: %s" (string-join tags ", ")))

(defun emacs-anki-card-tags-remove (tags)
  "Remove TAGS from current card's note in card detail mode."
  (interactive (list (emacs-anki--read-tag-list "Remove tags (space-separated): ")))
  (emacs-anki--card-tag-action "note_tags_remove" tags)
  (message "Removed tags: %s" (string-join tags ", ")))

(defun emacs-anki--card-context-note-id ()
  (or (alist-get 'noteId emacs-anki--card-current nil nil #'equal)
      (alist-get 'noteId emacs-anki--study-card nil nil #'equal)
      (when (derived-mode-p 'emacs-anki-browser-mode)
        (let ((card-id (emacs-anki-browser-card-at-point)))
          (when card-id
            (alist-get 'noteId (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 20) nil nil #'equal))))))

(defun emacs-anki--org-note-search-roots ()
  (or emacs-anki-org-note-search-paths
      (and (fboundp 'org-agenda-files)
           (ignore-errors (org-agenda-files t)))))

(defun emacs-anki--org-note-search-files (roots)
  (let (files)
    (dolist (root roots)
      (let ((path (expand-file-name root)))
        (cond
         ((and (file-regular-p path) (string-match-p "\\.org\\'" path))
          (push path files))
         ((file-directory-p path)
          (setq files (append (directory-files-recursively path "\\.org\\'") files))))))
    (delete-dups (nreverse files))))

(defun emacs-anki--org-note-search-pattern (note-id)
  (format "^[[:space:]]*\\(?:#\\+\\|:\\)\\(?:ANKI_NOTE_ID\\|ATTR_ID\\):[[:space:]]*\"?%d\"?\\b" note-id))

(defun emacs-anki--org-first-match-from-output (text)
  (when (and (stringp text)
             (string-match "^\\(.+?\\):\\([0-9]+\\):" text))
    (cons (match-string 1 text)
          (string-to-number (match-string 2 text)))))

(defun emacs-anki--org-note-search-ripgrep (note-id roots)
  (when (executable-find "rg")
    (let* ((pattern (emacs-anki--org-note-search-pattern note-id))
           (args (append '("--no-messages" "--line-number" "--max-count" "1" "--glob" "*.org" "-e")
                         (list pattern)
                         roots)))
      (with-temp-buffer
        (when (zerop (apply #'process-file "rg" nil t nil args))
          (emacs-anki--org-first-match-from-output (buffer-string)))))))

(defun emacs-anki--org-note-search-grep (note-id roots)
  (when (executable-find "grep")
    (let* ((pattern (emacs-anki--org-note-search-pattern note-id))
           (args (append '("-R" "-n" "-m" "1" "-E" "--include=*.org")
                         (list pattern)
                         roots)))
      (with-temp-buffer
        (when (zerop (apply #'process-file "grep" nil t nil args))
          (emacs-anki--org-first-match-from-output (buffer-string)))))))

(defun emacs-anki--org-note-search-external (note-id roots)
  (or (emacs-anki--org-note-search-ripgrep note-id roots)
      (emacs-anki--org-note-search-grep note-id roots)))

(defun emacs-anki--org-note-id-line-in-file (file note-id)
  (when (and (stringp file) (file-readable-p file))
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (when (re-search-forward
             (format "^\\s-*\\(?:#\\+\\|:\\)\\(?:ANKI_NOTE_ID\\|ATTR_ID\\):\\s-*\"?%d\"?\\b" note-id)
             nil t)
        (line-number-at-pos)))))

(defun emacs-anki--org-open-note-cancel-timer ()
  (when (timerp emacs-anki--org-open-note-timer)
    (cancel-timer emacs-anki--org-open-note-timer))
  (setq emacs-anki--org-open-note-timer nil))

(defun emacs-anki--org-open-note-finish ()
  (let* ((job emacs-anki--org-open-note-job)
         (found (plist-get job :found))
         (note-id (plist-get job :note-id))
         (scanned (plist-get job :scanned)))
    (emacs-anki--org-open-note-cancel-timer)
    (setq emacs-anki--org-open-note-job nil)
    (if (and found (consp found))
        (let ((file (car found))
              (line (cdr found)))
          (find-file file)
          (goto-char (point-min))
          (forward-line (max 0 (1- (or line 1))))
          (when (derived-mode-p 'org-mode)
            (ignore-errors (org-back-to-heading t)))
          (message "Opened note %s in %s" note-id (abbreviate-file-name file)))
      (message "No org note found for ANKI_NOTE_ID=%s (scanned %d files)" note-id scanned))))

(defun emacs-anki--org-open-note-schedule-next ()
  (emacs-anki--org-open-note-cancel-timer)
  (setq emacs-anki--org-open-note-timer
        (run-at-time 0 nil #'emacs-anki--org-open-note-process-next)))

(defun emacs-anki--org-open-note-process-next ()
  (let* ((job emacs-anki--org-open-note-job)
         (phase (plist-get job :phase))
         (roots (plist-get job :roots))
         (pending (plist-get job :pending-files))
         (note-id (plist-get job :note-id))
         (scanned (or (plist-get job :scanned) 0))
         (batch (max 1 emacs-anki-org-note-search-batch-size))
         found)
    (if (or (null job) (null pending))
        (emacs-anki--org-open-note-finish)
      (pcase phase
        ('external
         (setq found (emacs-anki--org-note-search-external note-id roots))
         (if found
             (progn
               (setq emacs-anki--org-open-note-job
                     (plist-put job :found found))
               (emacs-anki--org-open-note-finish))
           (setq emacs-anki--org-open-note-job
                 (plist-put job :phase 'fallback))
           (emacs-anki--org-open-note-schedule-next)))
        (_
         (dotimes (_ batch)
           (when (and pending (not found))
             (let* ((file (car pending))
                    (line (emacs-anki--org-note-id-line-in-file file note-id)))
               (setq pending (cdr pending)
                     scanned (1+ scanned))
               (when line
                 (setq found (cons file line))))))
         (setq emacs-anki--org-open-note-job
               (plist-put job :pending-files pending))
         (setq emacs-anki--org-open-note-job
               (plist-put emacs-anki--org-open-note-job :scanned scanned))
         (if found
             (progn
               (setq emacs-anki--org-open-note-job
                     (plist-put emacs-anki--org-open-note-job :found found))
               (emacs-anki--org-open-note-finish))
           (if pending
               (emacs-anki--org-open-note-schedule-next)
             (emacs-anki--org-open-note-finish))))))))

(defun emacs-anki-open-org-note ()
  "Open Org subtree corresponding to the current card's note ID.
Search runs asynchronously over known org files."
  (interactive)
  (let* ((note-id (emacs-anki--card-context-note-id))
         (roots (emacs-anki--org-note-search-roots))
         (files (emacs-anki--org-note-search-files roots)))
    (unless (and (numberp note-id) (> note-id 0))
      (user-error "No noteId available in current context"))
    (unless files
      (user-error "No org files to search; set `emacs-anki-org-note-search-paths' or `org-agenda-files'"))
    (emacs-anki--org-open-note-cancel-timer)
    (setq emacs-anki--org-open-note-job
          (list :note-id note-id
                :roots roots
                :phase 'external
                :pending-files files
                :scanned 0
                :found nil))
    (message "Searching org files for ANKI_NOTE_ID=%s..." note-id)
    (emacs-anki--org-open-note-schedule-next)))

(defun emacs-anki--org-import-style-from-choice (choice)
  (pcase choice
    ((or "field-headings" "anki-editor") 'field-headings)
    ((or "heading-body" "anki-helper") 'heading-body)
    ((or "remnote" "remnote-like") 'remnote)
    ("ovcloze" 'ovcloze)
    ((or "overlap" "overlapper" "cloze-overlapper") 'overlapper)
    ((or "lpcg") 'lpcg)
    ((or "mchoice" "mc" "multiple-choice") 'mchoice)
    (_ emacs-anki-org-import-note-style)))

(defconst emacs-anki--html-to-plain-text-width 100000
  "`shr-width' used by `emacs-anki--html-to-plain-text', fixed and huge
enough that ordinary field text never wraps (MAJOR-R7-2). See that
function's docstring.")

(defun emacs-anki--html-to-plain-text (value)
  "Render HTML VALUE to plain text via `shr-insert-document', property-free
and independent of the caller's environment or `shr' customization.

CRITICAL-R7-1 (round 7): `shr-insert-document' attaches its own text
properties to the text it inserts (`face', wrap/line-prefix from
`shr-indentation', and similar rendering state). Returning the buffer
WITH those properties (formerly `(buffer-string)') let them leak into
every caller downstream, including `emacs-anki--org-content-hash'
(which hashes `prin1-to-string' of its input, serializing properties
right alongside the text) -- making the hash a function of shr's
rendering context, not just of the text, and permanently unable to
match a hash computed from the org buffer's own always-property-free
`buffer-substring-no-properties' reads. `buffer-substring-no-properties'
here returns only the rendered text, matching every other buffer read
this file's hash-relevant code paths already use.

MAJOR-R7-2 (round 7): stripping properties alone was not enough --
`shr-insert-document' also chooses where to insert LITERAL, hard
newlines to wrap long text, and where it wraps depends on `shr-width'
(the ambient window/frame width, when unset) and, when `shr-use-fonts'
is non-nil (the default), on actual font pixel metrics queried from a
live window (`shr-pixel-column'), which do not exist in a `--batch'
Emacs and are close to meaningless there -- every word of even a short
sentence landed on its own line in an early attempt at this fix,
purely because `frame-char-width' is 1 in `--batch'. Any of these --
the user's own `shr-width'/`shr-indentation' customization (reviewer
probe-shr.el), the frame this happens to run in, `--batch' vs a GUI
frame -- changed the literal text this function returns for identical
HTML, and so changed the hash, for text that never changed at all.
Binding `shr-use-fonts' to nil (character-column filling, not
font-pixel filling) and `shr-width' to
`emacs-anki--html-to-plain-text-width' (fixed and effectively
unbounded, so ordinary field text never wraps) for this call makes the
conversion depend on nothing but VALUE itself."
  (let ((text (or value "")))
    (if (and (string-match-p "<[[:alpha:]][^>]*>" text)
             (fboundp 'libxml-parse-html-region))
        (with-temp-buffer
          (insert text)
          (goto-char (point-min))
          (condition-case _
              (let ((dom (libxml-parse-html-region (point-min) (point-max))))
                (erase-buffer)
                (let ((shr-use-fonts nil)
                      (shr-width emacs-anki--html-to-plain-text-width)
                      (shr-indentation 0))
                  (shr-insert-document dom))
                (string-trim (buffer-substring-no-properties (point-min) (point-max))))
            (error (string-trim text))))
      (string-trim text))))

(defun emacs-anki--html-unescape-basic (value)
  (let ((text (or value "")))
    (setq text (replace-regexp-in-string "&lt;" "<" text t t))
    (setq text (replace-regexp-in-string "&gt;" ">" text t t))
    (setq text (replace-regexp-in-string "&quot;" "\"" text t t))
    (setq text (replace-regexp-in-string "&#39;" "'" text t t))
    (setq text (replace-regexp-in-string "&amp;" "&" text t t))
    text))

(defun emacs-anki--org-content-hash (obj)
  (secure-hash 'sha1 (encode-coding-string (prin1-to-string obj) 'utf-8)))

(defun emacs-anki--org-spec-content-hash (spec)
  (let* ((deck (or (alist-get 'deck spec nil nil #'equal) ""))
         (note-type (or (alist-get 'noteType spec nil nil #'equal) ""))
         (style (or (alist-get 'style spec nil nil #'equal) ""))
         (fields (copy-tree (or (alist-get 'fields spec nil nil #'equal) nil)))
         (tags (sort (copy-sequence (or (alist-get 'tags spec nil nil #'equal) nil)) #'string<))
         (overlap-settings (copy-tree (or (alist-get 'overlapSettings spec nil nil #'equal) nil))))
    (emacs-anki--org-content-hash
     `((deck . ,deck)
       (noteType . ,note-type)
       (style . ,style)
       (overlapSettings . ,overlap-settings)
       (tags . ,tags)
       (fields . ,fields)))))

(defun emacs-anki--org-import-overlap-settings-from-card (card)
  (let ((raw (alist-get 'overlapSettings card nil nil #'equal)))
    (if (listp raw)
        (emacs-anki--org-overlap-settings-resolved raw)
      (emacs-anki--org-overlap-settings-resolved nil))))

(defun emacs-anki--org-entry-content-hash (&optional point)
  (let ((raw (org-entry-get (or point (point)) emacs-anki--org-content-hash-property t)))
    (let ((value (string-trim (or raw ""))))
      (unless (string-empty-p value)
        value))))

(defun emacs-anki--org-set-content-hash-at-marker (marker content-hash)
  (when (and (markerp marker)
             (marker-buffer marker)
             (stringp content-hash)
             (not (string-empty-p content-hash)))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          ;; A marker outside a narrowing would land on its edge, and the
          ;; hash would be written onto whichever heading is there.
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (org-entry-put (point) emacs-anki--org-content-hash-property content-hash))))))

(defun emacs-anki--org-entry-import-hash (&optional point)
  "Return the current `ANKI_IMPORT_HASH' baseline at POINT, or nil.

Also returns nil for a stored value that does not carry
`emacs-anki--org-import-hash-version' -- a hash stamped by the
pre-round-7 (CRITICAL-R7-1) property-poisoned algorithm, or by any
future incompatible change to the hash's inputs. Treating it as absent
routes the note through this code's own existing \"no baseline yet\"
paths instead of comparing two hashes that were never computed the same
way; see that constant's docstring for the full reasoning."
  (let ((raw (org-entry-get (or point (point)) emacs-anki--org-import-hash-property t)))
    (let ((value (string-trim (or raw ""))))
      (unless (string-empty-p value)
        (and (string-prefix-p emacs-anki--org-import-hash-version value)
             (substring value (length emacs-anki--org-import-hash-version)))))))

(defun emacs-anki--org-entry-import-hash-present-untagged-p (&optional point)
  "Return non-nil when `ANKI_IMPORT_HASH' is present at POINT but does
not carry `emacs-anki--org-import-hash-version' -- a legacy pre-v2
baseline `emacs-anki--org-entry-import-hash' treats as absent.

MAJOR-R8-3 (round 8): distinguishing this from a genuinely absent
property matters to `emacs-anki--org-sync-entry-anki-conflict-p' (M6):
\"no baseline was ever recorded\" has nothing to detect a conflict
against and is safe to skip; \"a baseline WAS recorded but this code
cannot read it\" is unknown, and must not silently skip the check
either -- an untagged baseline is not comparable to a fresh hash (the
whole reason it is versioned), but that makes it unverifiable, not
trustworthy."
  (let ((raw (org-entry-get (or point (point)) emacs-anki--org-import-hash-property t)))
    (let ((value (string-trim (or raw ""))))
      (and (not (string-empty-p value))
           (not (string-prefix-p emacs-anki--org-import-hash-version value))))))

(defun emacs-anki--org-set-import-hash-at-marker (marker import-hash)
  "Stamp IMPORT-HASH (a raw hash, as `emacs-anki--org-import-note-hash' or
`emacs-anki--org-spec-import-hash' returns it) at MARKER, tagged with
`emacs-anki--org-import-hash-version' so `emacs-anki--org-entry-import-hash'
recognizes it as computed by the current algorithm."
  (when (and (markerp marker)
             (marker-buffer marker)
             (stringp import-hash)
             (not (string-empty-p import-hash)))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          ;; A marker outside a narrowing would land on its edge, and the
          ;; hash would be written onto whichever heading is there.
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (org-entry-put (point) emacs-anki--org-import-hash-property
                          (emacs-anki--org-import-hash-tag import-hash)))))))

(defun emacs-anki--org-spec-import-hash (spec style)
  "Compute the `emacs-anki--org-import-hash-property' value a later import
will read back for SPEC's fields once they reach Anki, so sync can stamp a
baseline import compares itself against directly instead of the
differently-spaced `emacs-anki--org-content-hash-property' (CRITICAL-A).

SPEC's fields are already in whichever space push last sent (raw, or
HTML-exported); running them through
`emacs-anki--org-import-normalize-fields', the same normalization import
applies to a value `browser_card' hands back, treats them as if Anki
already echoed them back unchanged and computes the hash import will get
on that later fetch, assuming Anki's own storage does not itself further
transform the value.

Only meaningful for STYLE `field-headings' or `heading-body', the two
styles import itself renders (see
`emacs-anki--org-import-current-content-hash'); any other style yields
nil, and the caller leaves `emacs-anki--org-import-hash-property' unset."
  (when (memq style '(field-headings heading-body))
    (emacs-anki--org-spec-content-hash
     `((deck . ,(alist-get 'deck spec nil nil #'equal))
       (noteType . ,(alist-get 'noteType spec nil nil #'equal))
       (style . ,(emacs-anki--org-style-name style))
       (tags . ,(alist-get 'tags spec nil nil #'equal))
       (fields . ,(emacs-anki--org-import-normalize-fields
                   (alist-get 'fields spec nil nil #'equal)))))))

(defconst emacs-anki--org-fingerprint-excluded-properties
  (list "ANKI_NOTE_ID" emacs-anki--org-content-hash-property
        emacs-anki--org-import-hash-property
        emacs-anki--org-fingerprint-property)
  "Property lines import and sync rewrite themselves on every run.

Excluded from `emacs-anki--org-subtree-fingerprint' so stamping one of
them does not itself change the fingerprint, and so a fingerprint taken
before a property was stamped still matches one taken after.")

(defun emacs-anki--org-fingerprint-strip-dynamic-properties (text)
  "Remove TEXT's property lines named in
`emacs-anki--org-fingerprint-excluded-properties'."
  (let ((result (or text "")))
    (dolist (prop emacs-anki--org-fingerprint-excluded-properties)
      (setq result
            (replace-regexp-in-string
             (format "^[ \t]*:%s:.*\n?" (regexp-quote prop))
             ""
             result)))
    result))

(defun emacs-anki--org-subtree-raw-text ()
  "Return the subtree at point verbatim, its heading line through its end."
  (save-excursion
    (org-back-to-heading t)
    (let ((start (point))
          (end (save-excursion (org-end-of-subtree t t) (point))))
      (buffer-substring-no-properties start end))))

(defun emacs-anki--org-subtree-fingerprint ()
  "Compute a deterministic fingerprint of the subtree at point.

Hashes the subtree's literal org text -- heading line, drawer, and body,
whatever style wrote it -- after stripping the property lines import and
sync rewrite themselves (see
`emacs-anki--org-fingerprint-excluded-properties') and trimming trailing
whitespace, so re-stamping a property or an insignificant trailing blank
line never changes the result.

Unlike `emacs-anki--org-spec-content-hash' (which hashes Anki-facing
field values, raw or HTML-exported depending on the push pipeline) this
never runs org's exporter, so it carries none of that pipeline's
nondeterminism: org-html export attaches a fresh random id=\"org...\"
to a headline or block's anchor on every call, so the same subtree's
HTML-exported hash differs from one export to the next (CRITICAL-3) --
a raw-text hash of the same subtree does not."
  (emacs-anki--org-content-hash
   (string-trim-right
    (emacs-anki--org-fingerprint-strip-dynamic-properties
     (emacs-anki--org-subtree-raw-text)))))

(defun emacs-anki--org-entry-fingerprint (&optional point)
  (let ((raw (org-entry-get (or point (point)) emacs-anki--org-fingerprint-property)))
    (let ((value (string-trim (or raw ""))))
      (unless (string-empty-p value)
        value))))

(defun emacs-anki--org-set-raw-fingerprint-at-marker (marker value)
  "Stamp the heading at MARKER with VALUE, an already-computed fingerprint.

Unlike `emacs-anki--org-set-fingerprint-at-marker' (which recomputes the
fingerprint from whatever the buffer looks like when it runs), this writes
exactly the string it is given.  Sync's update-apply path uses this to
stamp the fingerprint an entry was collected with, not one recomputed at
apply time: recomputing there would silently adopt any edit made between
collecting the entry and applying its chunk's result as the new baseline,
hiding it from a later local-edit check instead of leaving it detectable
(CRITICAL-B, reviewer MS1)."
  (when (and (markerp marker) (marker-buffer marker)
             (stringp value) (not (string-empty-p value)))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          ;; A marker outside a narrowing would land on its edge, and the
          ;; fingerprint would be written onto whichever heading is there.
          (widen)
          (goto-char marker)
          (when (ignore-errors (org-back-to-heading t) t)
            (org-entry-put (point) emacs-anki--org-fingerprint-property value)))))))

(defun emacs-anki--org-set-fingerprint-at-marker (marker)
  "Stamp the heading at MARKER with its current
`emacs-anki--org-subtree-fingerprint'."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          ;; A marker outside a narrowing would land on its edge, and the
          ;; fingerprint would be computed for, and written onto, whichever
          ;; heading is there.
          (widen)
          (goto-char marker)
          (when (ignore-errors (org-back-to-heading t) t)
            (org-entry-put (point) emacs-anki--org-fingerprint-property
                            (emacs-anki--org-subtree-fingerprint))))))))

(defun emacs-anki--org-import-media-filename (target)
  (let* ((raw (string-trim (or target "")))
         (value (car (split-string raw "[?#]" t))))
    (unless (or (string-empty-p (or value ""))
                (emacs-anki--org-remote-link-p value)
                (string-prefix-p "_anki/" value)
                (string-prefix-p "data:" value))
      (file-name-nondirectory value))))

(defun emacs-anki--org-import-media-target-dir (marker)
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (file-name-directory (or (buffer-file-name) default-directory)))))

(defun emacs-anki--org-import-copy-media (filename target-dir)
  (when (and emacs-anki-org-import-download-media
             (stringp filename)
             (not (string-empty-p filename))
             (stringp target-dir)
             (not (string-empty-p target-dir)))
    (condition-case nil
        (emacs-anki--rpc "media_export"
                         `((filename . ,filename)
                           (outputDir . ,target-dir)
                           (overwrite . nil))
                         30)
      (error nil))))

(defun emacs-anki--org-import-html-to-org (value &optional media-target-dir)
  (let ((text (or value ""))
        (start 0)
        code-blocks)
    (while (string-match
            "<pre[^>]*>\\s-*<code\\([^>]*\\)>\\(\\(?:.\\|\n\\)*?\\)</code>\\s-*</pre>"
            text
            start)
      ;; Captured as plain integers, immediately: `match-string' calls
      ;; below only need the match data this string-match just set, but
      ;; computing LANG and CODE runs another `string-match' (on ATTRS)
      ;; and `replace-regexp-in-string' calls (inside
      ;; `emacs-anki--html-unescape-basic') of their own, which -- Emacs
      ;; match data is a single global slot, not scoped per string --
      ;; overwrite this one.  `replace-match'/`match-beginning' relying
      ;; on it still being THIS match's data by the time they ran below
      ;; used whatever the last nested call happened to leave behind
      ;; instead, splicing the replacement in at the wrong offset and
      ;; corrupting TEXT (M7, round 6); with two blocks in the same
      ;; call, the corrupted START this loop then continued from could
      ;; make it never advance past the first one, looping forever.
      (let* ((match-start (match-beginning 0))
             (match-end (match-end 0))
             (attrs (or (match-string 1 text) ""))
             (raw-code (or (match-string 2 text) ""))
             (lang (if (string-match "class=[\"'][^\"']*\\(?:language-\\|lang-\\)\\([[:alnum:]_+-]+\\)" attrs)
                       (match-string 1 attrs)
                     ""))
             (token (format "__EMACS_ANKI_SRC_BLOCK_%d__" (length code-blocks)))
             (code (string-trim-right (emacs-anki--html-unescape-basic raw-code)))
             (replacement (if (string-empty-p lang)
                              (format "#+begin_example\n%s\n#+end_example" code)
                            (format "#+begin_src %s\n%s\n#+end_src" lang code))))
        (push (cons token replacement) code-blocks)
        (setq text (concat (substring text 0 match-start) token (substring text match-end))
              start (+ match-start (length token)))))
    (setq start 0)
    (while (string-match "\\[sound:\\([^]]+\\)\\]" text start)
      (let* ((filename (emacs-anki--org-import-media-filename (match-string 1 text)))
             (replacement (if filename
                              (progn
                                (emacs-anki--org-import-copy-media filename media-target-dir)
                                (format "[[file:%s]]" filename))
                            (match-string 0 text))))
        (setq text (replace-match replacement t t text)
              start (+ (match-beginning 0) (length replacement)))))
    (setq start 0)
    (while (string-match "<img\\([^>]*\\)\\bsrc=[\"']\\([^\"']+\\)[\"'][^>]*>" text start)
      (let* ((src (match-string 2 text))
             (filename (emacs-anki--org-import-media-filename src))
             (replacement (if filename
                              (progn
                                (emacs-anki--org-import-copy-media filename media-target-dir)
                                (format "[[file:%s]]" filename))
                            (or src ""))))
        (setq text (replace-match replacement t t text)
              start (+ (match-beginning 0) (length replacement)))))
    (setq start 0)
    (while (string-match "<a\\b[^>]*href=[\"']\\([^\"']+\\)[\"'][^>]*>\\([^<]*\\)</a>" text start)
      (let* ((href (match-string 1 text))
             (label (string-trim (or (match-string 2 text) "")))
             (filename (emacs-anki--org-import-media-filename href))
             (replacement
              (cond
               (filename
                (emacs-anki--org-import-copy-media filename media-target-dir)
                (format "[[file:%s]]" filename))
               ((emacs-anki--org-remote-link-p href)
                (if (string-empty-p label)
                    href
                  (format "[[%s][%s]]" href label)))
               (t (or label href "")))))
        (setq text (replace-match replacement t t text)
              start (+ (match-beginning 0) (length replacement)))))
    (setq text (replace-regexp-in-string "<br\\s-*/?>" "\n" text t t))
    (when (string-match-p "<[[:alpha:]][^>]*>" text)
      (setq text (emacs-anki--html-to-plain-text text)))
    (dolist (pair code-blocks)
      (setq text (replace-regexp-in-string (regexp-quote (car pair)) (cdr pair) text t t)))
    (string-trim-right text)))

(defconst emacs-anki--org-import-leading-star-marker (string #xE000)
  "Character prefixed to a field line that begins with `*' (or already
begins with this same marker -- see the escape function below) so it is
not read as a heading.

Not Org's own comma-quoting convention (a literal `,' before the `*'):
that collides with commas a user or Org itself already writes for
unrelated reasons -- Org's own nested-org src-block fontification
strips one level of leading comma, and a user documenting Org syntax
inside a `#+begin_src org' block may write a literal `,*' of their own
-- and a blanket unescape then could not tell an import-written comma
from either of those apart from a user's, mangling both on push
(CRITICAL-2).

Not a zero-width space (round 4's choice) either: real Anki content can
itself already begin with a zero-width space followed by `*'
(copy-pasted web text, some IME compositions), and unescaping could not
tell that apart from the marker it looks identical to, silently dropping
it on push (MINOR-2 round 5, reviewer r5-zwsp.el).  This is a Private
Use Area codepoint (U+E000) instead: the Unicode standard reserves that block
specifically for application-private markers exactly like this one, so no
keyboard, IME, or document format produces it in ordinary use -- the
property this needed was rarity, not invisibility, which U+200B already
had.  See docs/specs/2026-09-15-org-anki-sync-state-design.md's MINOR-2
section for the full reasoning and its limits.")

(defconst emacs-anki--org-import-legacy-leading-star-marker (string #x200B)
  "Round 4's leading-star escape marker (zero-width space), superseded by
`emacs-anki--org-import-leading-star-marker' (round 5, MINOR-2) for the
reasons that constant's own docstring explains, but still recognized on
READ by `emacs-anki--org-import-unescape-leading-stars' so a note
escaped under round 4's convention and never re-imported or re-pushed
since keeps unescaping correctly (M2, round 6): before this fix, the
unescape function only stripped the CURRENT marker, so a legacy note's
raw push leaked this invisible character straight into the field value
sent to Anki instead of being stripped the way round 4's own code
would have.

Never written again: `emacs-anki--org-import-escape-leading-stars'
still only ever inserts the current marker, so this constant exists
purely to migrate what is already on disk, not to keep using round 4's
flawed choice.")

(defun emacs-anki--org-import-escape-leading-stars (text)
  "Escape a leading, heading-SHAPED run of `*' on any line of TEXT so it
is not read as a heading.

A field's body is plain Anki text, not Org markup, and can contain a
line that begins with one or more literal `*' immediately followed by a
space or tab -- the same shape (`^\\*+[ \\t]') Org's own heading regexp,
and the plain regexp the import machinery itself scans with to find
where a note's fields end (which does not know about `#+begin_...'
blocks, so a line inside one is not protected just by being there),
both read as a headline.  Left as-is, such a line reads as a new
headline the next time anything walks headings that way; each
re-import then wrote another copy of it (M2).
`emacs-anki--org-subtree-body-raw' and
`emacs-anki--org-subtree-fields-field-headings' undo this when reading a
field back for a raw (org-text) push; `emacs-anki--org-normalize-fields'
re-applies it, transiently, around an HTML-exporting push (CRITICAL-2:
Org's own exporter reads an unescaped leading, heading-shaped `*' run as
a real headline too, turning plain field text into a heading in the
pushed HTML) and strips the marker back out of the exported HTML
afterward.

A line whose leading `*' is NOT followed by a space or tab -- Org's own
inline emphasis syntax, `*bold*', in particular -- is left untouched
(C5, round 6 regression): escaping it anyway broke Org's own emphasis
parsing on an HTML-exporting push once the marker landed between the
opening `*' and the word it wraps, since Org requires whitespace,
certain punctuation, or a line start immediately before an emphasis
marker with no non-whitespace character other than the marker itself in
between -- turning `*bold*' into literal asterisks in the pushed HTML
instead of `<b>bold</b>'.

A line that already begins with the marker itself -- real Anki content
happening to start with this Private Use Area character, or a line
escaped by an earlier call -- is ALWAYS escaped by doubling the marker,
regardless of what follows it, rather than left untouched, the same way
a backslash-escaping scheme has to double a literal backslash.  This
makes `emacs-anki--org-import-unescape-leading-stars' unconditionally
safe to strip exactly one leading marker from every line, whatever
follows it and whether or not that line is heading-shaped: a real
leading marker in the user's own content round-trips losslessly, and a
marker left dangling after the user deletes only the visible `*' that
followed it is cleanly removed on the next push instead of leaking into
the field (MINOR-2, bugs a and c)."
  (replace-regexp-in-string
   (concat "^\\(?:\\(" (regexp-quote emacs-anki--org-import-leading-star-marker)
           "\\)\\|\\(\\*+[ \t]\\)\\)")
   (concat emacs-anki--org-import-leading-star-marker "\\1\\2")
   (or text "")))

(defun emacs-anki--org-import-unescape-leading-stars (text)
  "Undo `emacs-anki--org-import-escape-leading-stars' on TEXT: strips
exactly one leading marker from each line, whatever follows it.

Recognizes both the current marker and
`emacs-anki--org-import-legacy-leading-star-marker' (round 4's, M2
round 6), so a note escaped under the superseded convention still
unescapes correctly; whichever one a given line starts with, exactly
one is stripped."
  (replace-regexp-in-string
   (concat "^\\(?:" (regexp-quote emacs-anki--org-import-leading-star-marker)
           "\\|" (regexp-quote emacs-anki--org-import-legacy-leading-star-marker) "\\)")
   "" (or text "")))

(defun emacs-anki--org-import-strip-leading-star-marker (text)
  "Remove a line-leading `emacs-anki--org-import-leading-star-marker' from
TEXT, wherever such a line starts -- or, for a `<pre ...>' block, wherever
the block's own first line of content starts, even when that is not a
true line start.  Kept as a distinct name (from
`emacs-anki--org-import-unescape-leading-stars', which this used to just
delegate to) for the transient HTML-export cleanup call site, since it
now diverges from that plain-org-text unescape to handle a place plain
org text never has.

Used after HTML-exporting a transiently re-escaped field value (see
`emacs-anki--org-import-escape-leading-stars'): Org's HTML exporter puts
a PARAGRAPH's text starting on the line right after its opening `<p>'
tag, so a marker that began an original org line is still at the start
of a line in the exported HTML there -- but for a `#+begin_src'/
`#+begin_example' block, it puts the block's own first line of content
on the SAME line as the opening `<pre class=\"...\">' tag instead, so a
marker escaping a heading-shaped FIRST line of such a block sits right
after that tag, not after a newline, and the plain line-start anchor
missed it, leaking the marker into the HTML pushed to Anki (M1, round
6).  Anchoring the strip to either place (and nowhere else) still
leaves a genuine mid-line occurrence -- part of the user's own content,
not something this module wrote -- untouched (MINOR-2, bug b)."
  (replace-regexp-in-string
   (concat "\\(^\\|<pre\\b[^>]*>\\(?:<code\\b[^>]*>\\)?\\)"
           (regexp-quote emacs-anki--org-import-leading-star-marker))
   "\\1" (or text "")))

(defun emacs-anki--org-field-name-to-string (name)
  "Return field-alist key NAME as a string.

CRITICAL-R8-1 (round 8): a `browser_card' RPC result's `fields' alist
is JSON parsed by `emacs-anki--consume-line' with `:object-type
\\='alist', which interns each field name into a SYMBOL, while
`emacs-anki--org-sync-notes-info-fields' (the `notes_info' batch path)
explicitly re-strings its own field names, and an org-buffer read
(`emacs-anki--org-subtree-fields-field-headings') always produces
STRING keys too.  Hashing (`emacs-anki--org-content-hash' hashes
`prin1-to-string' of its input) two field alists that hold the exact
same names and values but disagree only on whether a key is the symbol
`Front' or the string \"Front\" produces two DIFFERENT hashes -- so a
note fetched through `browser_card' never agreed with the same note's
`notes_info' or org-buffer hash, permanently refusing import or
looping sync's M6 conflict check on a note nobody ever edited.  Used
by `emacs-anki--org-import-normalize-fields', the single point every
`fields' alist passes through before hashing or rendering, so all
three sources land in the same string key space."
  (cond ((stringp name) name)
        ((symbolp name) (symbol-name name))
        (t (format "%s" name))))

(defun emacs-anki--org-import-normalize-fields (fields &optional media-target-dir)
  (mapcar (lambda (pair)
            (cons (emacs-anki--org-field-name-to-string (car pair))
                  (emacs-anki--org-import-html-to-org (cdr pair) media-target-dir)))
          fields))

(defun emacs-anki--org-import-heading-candidate (fields style)
  (let* ((title (string-trim (or (alist-get "Title" fields nil nil #'equal) "")))
         (front (string-trim (or (alist-get "Front" fields nil nil #'equal) "")))
         (back-extra (string-trim (or (alist-get "Back Extra" fields nil nil #'equal) "")))
         (text (string-trim (or (alist-get "Text" fields nil nil #'equal) ""))))
    (pcase style
      ('ovcloze
       (cond
        ((not (string-empty-p title)) title)
        ((not (string-empty-p front)) front)
        (t nil)))
      ('overlapper
       (cond
        ((not (string-empty-p back-extra)) back-extra)
        ((not (string-empty-p front)) front)
        (t nil)))
      ('lpcg
       (cond
        ((not (string-empty-p title)) title)
        ((not (string-empty-p front)) front)
        (t nil)))
      (_
       (cond
        ((not (string-empty-p front)) front)
        ((not (string-empty-p text)) text)
        (t nil))))))

(defun emacs-anki--org-import-heading (fields note-id &optional style)
  (or (emacs-anki--org-import-heading-candidate fields style)
      (format "Imported note %d" note-id)))

(defun emacs-anki--org-import-heading-line (text)
  "Collapse TEXT to a single Org headline-safe line.

A note's headline text comes from a field value, which -- once
`<br>' has become a real newline (`emacs-anki--org-import-html-to-org')
-- can itself contain one.  Left in, a headline written as `PREFIX
TEXT-WITH-A-NEWLINE' becomes two physical lines on disk, and the second
one, if it happens to start with `*', is a phantom headline of its own
the next time anything walks the buffer's outline (r4-front.el F1).  A
literal `*' that ends up elsewhere on the single collapsed line is not
itself a problem: Org's headline regexp only reads the leading run of
`*'s the render always supplies before this text, so `* * literal'
parses as one heading titled `* literal', not two."
  (string-trim (replace-regexp-in-string "[ \t]*[\n\r]+[ \t]*" " " (or text ""))))

(defun emacs-anki--org-import-remnote-body (answer)
  (let* ((raw (replace-regexp-in-string "<br\\s-*/?>" "\n" (or answer "") t t))
         (lines (split-string raw "\n+" t "[ \t]+")))
    (if lines
        (mapconcat (lambda (line) (concat "- " line)) lines "\n")
      "")))

(defun emacs-anki--org-import-tracked-property-pairs (deck note-type tags style &optional overlap-settings extra-properties)
  "Return the (KEY . VALUE) pairs import keeps in sync with Anki, for a
note under DECK/NOTE-TYPE/TAGS/STYLE/OVERLAP-SETTINGS/EXTRA-PROPERTIES.

Excludes `ANKI_NOTE_ID' (identity, never rewritten by an update) and
every hash/fingerprint property (`ANKI_CONTENT_HASH' is never import's
to write at all -- see `emacs-anki--org-import-render-note';
`ANKI_IMPORT_HASH'/`ANKI_ORG_FINGERPRINT' are stamped separately by the
caller once it knows the exact values it just wrote).  Shared by
`emacs-anki--org-import-note-properties' (a fresh `:PROPERTIES:' drawer,
for a brand new note) and
`emacs-anki--org-import-merge-tracked-properties-at-marker' (updating
only these keys on an EXISTING heading's drawer in place, leaving every
other property -- `:ID:', a user's own, anything else -- untouched;
C3, round 6)."
  (let* ((resolved (and (emacs-anki--org-overlap-derived-style-p style)
                        (emacs-anki--org-overlap-settings-resolved overlap-settings)))
         (mode (and resolved (alist-get 'mode resolved nil nil #'equal)))
         (line-end (and resolved (alist-get 'lineEnd resolved nil nil #'equal)))
         (context (and resolved (alist-get 'context resolved nil nil #'equal)))
         (template-style (and resolved (alist-get 'templateStyle resolved nil nil #'equal)))
         (pairs
          (delq nil
                (list (cons "ANKI_DECK" (or deck emacs-anki-org-default-deck))
                      (when (and note-type (not (string-empty-p note-type)))
                        (cons "ANKI_NOTE_TYPE" note-type))
                      (when tags
                        (cons "ANKI_TAGS" (string-join tags " ")))
                      (cons "ANKI_STYLE" (emacs-anki--org-style-name style))
                      (when (emacs-anki--org-overlap-derived-style-p style)
                        (cons "ANKI_OVERLAP_MODE" mode))
                      (when (emacs-anki--org-overlap-derived-style-p style)
                        (cons "ANKI_OVERLAP_LINE_END" line-end))
                      (when (emacs-anki--org-overlap-derived-style-p style)
                        (cons "ANKI_OVERLAP_CONTEXT" (number-to-string context)))
                      (when (emacs-anki--org-overlap-derived-style-p style)
                        (cons "ANKI_OVERLAP_TEMPLATE_STYLE" template-style))
                      (when (eq style 'ovcloze)
                        (cons "ANKI_OVCLOZE_SOURCE" mode))
                      (when (eq style 'ovcloze)
                        (cons "ANKI_OVCLOZE_LINE_END" line-end))
                      (when (eq style 'ovcloze)
                        (cons "ANKI_OVCLOZE_CONTEXT" (number-to-string context)))
                      (when (eq style 'ovcloze)
                        (cons "ANKI_OVCLOZE_TEMPLATE_STYLE" template-style))))))
    (append pairs extra-properties)))

(defun emacs-anki--org-import-note-properties (deck note-type note-id tags style &optional overlap-settings extra-properties)
  "Build the `:PROPERTIES:' drawer text for a brand new imported note
heading.  See `emacs-anki--org-import-tracked-property-pairs' for which
properties this writes and why `ANKI_CONTENT_HASH' is never among them."
  (let ((lines
         (append
          (list ":PROPERTIES:" (format ":ANKI_NOTE_ID: %d" note-id))
          (mapcar (lambda (pair) (format ":%s: %s" (car pair) (cdr pair)))
                  (emacs-anki--org-import-tracked-property-pairs
                   deck note-type tags style overlap-settings extra-properties))
          (list ":END:"))))
    (string-join lines "\n")))

(defun emacs-anki--org-import-merge-tracked-properties-at-marker
    (marker deck note-type tags style &optional overlap-settings extra-properties)
  "Update only the Anki-managed properties on the heading at MARKER,
in place, leaving every other property line -- `:ID:', a user's own,
anything else -- untouched.  See
`emacs-anki--org-import-tracked-property-pairs' for the exact key set.

C3 (round 6): the update path used to replace an existing note's whole
subtree with a freshly rendered one, discarding every property this
function does not touch along with the heading's own title, TODO state,
tags, planning lines, and any org-authored text above the fields --
none of which Anki has any way to send back, so replacing them from a
freshly rendered note silently deleted them every time an Anki-side
field edit was reimported."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (when (ignore-errors (org-back-to-heading t) t)
            (let ((point (point)))
              (dolist (pair (emacs-anki--org-import-tracked-property-pairs
                             deck note-type tags style overlap-settings extra-properties))
                (org-entry-put point (car pair) (cdr pair))))))))))

(defun emacs-anki--org-import-ovcloze-source-text (fields &optional style)
  (pcase style
    ('lpcg
     (or (alist-get "Line" fields nil nil #'equal)
         (alist-get "Prompt" fields nil nil #'equal)
         (alist-get "Back" fields nil nil #'equal)
         (alist-get "Text" fields nil nil #'equal)
         ""))
    ((or 'overlapper 'ovcloze (pred null))
     (or (alist-get "Original" fields nil nil #'equal)
         (alist-get "Full" fields nil nil #'equal)
         (alist-get "Text" fields nil nil #'equal)
         (alist-get "Back" fields nil nil #'equal)
         ""))
    (_
     (or (alist-get "Text" fields nil nil #'equal)
         (alist-get "Back" fields nil nil #'equal)
         ""))))

(defun emacs-anki--org-import-render-note-body (fields style heading-prefix import-mode)
  "Render the body text -- the part of a rendered note below its own
`:PROPERTIES:' drawer -- for FIELDS under STYLE.  HEADING-PREFIX supplies
the stars a `field-headings' child heading needs, one level below
whatever level the note itself renders at; IMPORT-MODE is the resolved
overlap mode for `ovcloze'/`overlapper'/`lpcg'.

Shared by `emacs-anki--org-import-render-note' (a brand new note, or a
full subtree replacement) and the update path's field-content merge
(`emacs-anki--org-import-process-next', C3 round 6), which needs only
this part re-rendered -- not a whole fresh heading, drawer, or any
org-authored content the user wrote around the existing note's fields."
  (pcase style
    ('field-headings
     (mapconcat
      (lambda (pair)
        ;; One level below the note, whatever the note's level: a
        ;; hard-coded `**' made a nested note's fields its siblings.
        (format "%s* %s\n%s"
                heading-prefix
                (car pair)
                (emacs-anki--org-import-escape-leading-stars (cdr pair))))
      fields
      "\n"))
    ('remnote
     (emacs-anki--org-import-remnote-body
      (or (alist-get "Back" fields nil nil #'equal)
          (alist-get "Text" fields nil nil #'equal)
          "")))
    ((or 'ovcloze 'overlapper 'lpcg)
     (emacs-anki--org-import-ovcloze-body
      (emacs-anki--org-import-ovcloze-source-text fields style)
      import-mode))
    (_
     (emacs-anki--org-import-escape-leading-stars
      (or (alist-get "Back" fields nil nil #'equal)
          (alist-get "Text" fields nil nil #'equal)
          "")))))

(defun emacs-anki--org-import-note-plan (card style &optional media-target-dir heading-level)
  "Compute everything needed to render or update-merge an imported note
from CARD/STYLE, as a plist: :deck :note-type :note-id :tags :style (the
STYLE given, possibly downgraded per MAJOR-D) :overlap-settings :fields
:heading-prefix :heading :body :style-extra-properties.

Shared by `emacs-anki--org-import-render-note' (a brand new note, or a
full subtree replacement -- force-import, or a note in any style other
than `field-headings') and the update path's per-field merge
(`emacs-anki--org-import-merge-field-headings-at-marker', C3 round 6),
so both compute the exact same heading, fields, and body from the same
card."
  (let* ((note-id (or (alist-get 'noteId card nil nil #'equal) 0))
         (deck (alist-get 'deck card nil nil #'equal))
         (note-type (alist-get 'noteType card nil nil #'equal))
         (tags (emacs-anki--normalize-tags (alist-get 'tags card nil nil #'equal)))
         (overlap-settings (and (emacs-anki--org-overlap-derived-style-p style)
                                   (emacs-anki--org-import-overlap-settings-from-card card)))
         (fields (emacs-anki--org-import-normalize-fields
                  (alist-get 'fields card nil nil #'equal)
                  media-target-dir))
         (base-heading (emacs-anki--org-import-heading-candidate fields style))
         ;; A `heading-body' Front spanning more than one physical line (a
         ;; card whose Front contains `<br>') cannot become this note's own
         ;; heading line -- an Org headline is always exactly one physical
         ;; line -- so `emacs-anki--org-import-heading-line' would collapse
         ;; the line break to a space, silently changing what a later raw
         ;; push sends to Anki even though the user never edited anything
         ;; (MAJOR-D, reviewer HB1/STUCK1).  `field-headings' has no such
         ;; limit: a field's own body, not the note's heading, carries the
         ;; text, and a body can span as many physical lines as it needs.
         ;; A note whose Front would need collapsing is rendered in that
         ;; style instead, with its own ANKI_STYLE set to match, so nothing
         ;; about it needs collapsing again on a later re-import either.
         (style (if (and (eq style 'heading-body)
                         base-heading
                         (string-match-p "[\n\r]" base-heading))
                    'field-headings
                  style))
          (level (max 1 (or heading-level 1)))
          (heading-prefix (make-string level ?*))
          (fallback-heading (format "Imported note %d" note-id))
          (style-extra-properties
           (pcase style
             ('lpcg
              (let ((author (string-trim (or (alist-get "Author" fields nil nil #'equal) ""))))
                (unless (string-empty-p author)
                  `(("ANKI_AUTHOR" . ,author)))))
             (_ nil)))
          (import-mode (and overlap-settings (alist-get 'mode overlap-settings nil nil #'equal)))
          (heading
           (emacs-anki--org-import-heading-line
            (if (emacs-anki--org-overlap-derived-style-p style)
                (let ((items (emacs-anki--org-import-ovcloze-items
                              (emacs-anki--org-import-ovcloze-source-text fields style))))
                  (or base-heading (car items) fallback-heading))
              (or base-heading fallback-heading))))
          (body (emacs-anki--org-import-render-note-body fields style heading-prefix import-mode)))
    (list :deck deck :note-type note-type :note-id note-id :tags tags
          :style style :overlap-settings overlap-settings :fields fields
          :heading-prefix heading-prefix :heading heading :body body
          :style-extra-properties style-extra-properties)))

(defun emacs-anki--org-import-render-note-from-plan (plan)
  "Render PLAN (`emacs-anki--org-import-note-plan''s return value) as a
brand new note's full text -- heading, drawer, and body."
  (let ((heading-prefix (plist-get plan :heading-prefix)))
    (concat heading-prefix " " (plist-get plan :heading) "\n"
            (emacs-anki--org-import-note-properties
             (plist-get plan :deck)
             (plist-get plan :note-type)
             (plist-get plan :note-id)
             (plist-get plan :tags)
             (plist-get plan :style)
             (plist-get plan :overlap-settings)
             (plist-get plan :style-extra-properties))
            "\n"
            (or (plist-get plan :body) "")
            "\n\n")))

(defun emacs-anki--org-import-render-note (card style &optional media-target-dir heading-level)
  (emacs-anki--org-import-render-note-from-plan
   (emacs-anki--org-import-note-plan card style media-target-dir heading-level)))

(defun emacs-anki--org-import-note-hash (card style &optional media-target-dir)
  "Compute the `ANKI_IMPORT_HASH' value for CARD under STYLE.

Applies the same MAJOR-D `heading-body' -> `field-headings' downgrade
`emacs-anki--org-import-note-plan' does when a card's Front value
contains an embedded newline, BEFORE hashing (M3, round 6): hashing
under the style as requested, unadjusted, baked a style label into the
hash that the actually-rendered text (and a later sync push) never
agreed with, so a downgraded note's stamped hash and a later re-fetch's
freshly computed one disagreed purely from that label mismatch --
looping update/skip every cycle even when the note's fields never
changed."
  (let* ((deck (alist-get 'deck card nil nil #'equal))
         (note-type (alist-get 'noteType card nil nil #'equal))
         (tags (emacs-anki--normalize-tags (alist-get 'tags card nil nil #'equal)))
         (overlap-settings (and (emacs-anki--org-overlap-derived-style-p style)
                                   (emacs-anki--org-import-overlap-settings-from-card card)))
         (fields (emacs-anki--org-import-normalize-fields
                  (alist-get 'fields card nil nil #'equal)
                  media-target-dir))
         (base-heading (emacs-anki--org-import-heading-candidate fields style))
         (style (if (and (eq style 'heading-body)
                         base-heading
                         (string-match-p "[\n\r]" base-heading))
                    'field-headings
                  style))
         (spec `((deck . ,(or deck emacs-anki-org-default-deck))
                  (fields . ,fields)
                  (style . ,(emacs-anki--org-style-name style))))
         (spec (if overlap-settings
                   (append spec `((overlapSettings . ,overlap-settings)))
                 spec))
         (spec (if (and note-type (not (string-empty-p note-type)))
                   (append spec `((noteType . ,note-type)))
                 spec))
         (spec (if tags
                   (append spec `((tags . ,tags)))
                 spec)))
    (emacs-anki--org-spec-content-hash spec)))

(defun emacs-anki--org-import-build-note-index (&optional buffer)
  (let ((index (make-hash-table :test 'eql)))
    (with-current-buffer (or buffer (current-buffer))
      (save-excursion
        (save-restriction
          (widen)
          ;; MAJOR-R7-7: force a fresh, consistent element-cache rebuild
          ;; before this scan, the same fix MAJOR-8 (round 6) already
          ;; applies at `emacs-anki--org-import-field-heading-nested-headings'
          ;; -- see that function's docstring for the full story. This
          ;; function's own `org-map-entries' hung the same way once the
          ;; round-7 fuzz harness was extended to also exercise
          ;; `emacs-anki-org-accept-local-state'/
          ;; `emacs-anki-org-force-import-note-at-point' (MAJOR-R7-5),
          ;; adding enough extra programmatic buffer surgery in the same
          ;; long-lived temp buffer to reach the same stale-cache state.
          (org-element-cache-reset)
          (org-map-entries
           (lambda ()
             (let ((note-id (emacs-anki--org-entry-note-id
                             (org-entry-get (point) "ANKI_NOTE_ID" t))))
               (when (and (numberp note-id) (> note-id 0) (not (gethash note-id index)))
                 (puthash note-id (point-marker) index))))
           nil nil))))
    index))

(defun emacs-anki--org-import-current-content-hash ()
  "Compute the import-style content hash for the note heading at point.

Reads fields the same raw, unexported way
`emacs-anki--org-import-render-note' wrote them (plain org text, not the
push pipeline's HTML-exported fields from `emacs-anki--org-subtree-note-spec'),
so the result can be compared against a hash import itself wrote: the two
pipelines represent the same field text differently, and comparing across
them would read every freshly imported note as locally edited.  Only the
two styles import writes, field-headings and heading-body, are supported;
any other style yields nil, treated by the caller as no signal either
way."
  (let* ((style (emacs-anki--org-style-from-entry))
         (deck (string-trim (or (org-entry-get (point) "ANKI_DECK" t)
                                 emacs-anki-org-default-deck "")))
         (note-type-entry (string-trim (or (org-entry-get (point) "ANKI_NOTE_TYPE" t) "")))
         (note-type (if (string-empty-p note-type-entry)
                        (emacs-anki--org-default-note-type-for-style style)
                      note-type-entry))
         (tags (emacs-anki--org-note-tags (org-entry-get (point) "ANKI_TAGS" t)))
         (fields (pcase style
                   ('field-headings (emacs-anki--org-subtree-fields-field-headings))
                   ('heading-body (emacs-anki--org-subtree-fields-heading-body note-type))
                   (_ nil))))
    (when fields
      (emacs-anki--org-spec-content-hash
       `((deck . ,deck)
         (fields . ,fields)
         (style . ,(emacs-anki--org-style-name style))
         ,@(unless (string-empty-p note-type-entry) `((noteType . ,note-type-entry)))
         ,@(when tags `((tags . ,tags))))))))

(defun emacs-anki--org-import-existing-heading-locally-edited-p (marker)
  "Return non-nil when the heading at MARKER was edited since it was last
stamped with `emacs-anki--org-set-fingerprint-at-marker', OR its current
field content no longer agrees with its own `ANKI_IMPORT_HASH' baseline
(round 7, see the second disjunct's own paragraph below).

The fingerprint import and sync stamp is a snapshot of the subtree's own
literal org text -- heading, drawer, and body -- taken right after they
wrote it; a mismatch against a fresh one computed now means the org text
changed since -- a local edit the user has not pushed -- and replacing
the subtree would silently discard it (M3, and MAJOR-2: unlike the old
ANKI_CONTENT_HASH-based check this compares raw text to raw text, so a
title, tag, TODO/SCHEDULED, drawer property, or body edit above the
first field all change it too, not only a field value).

A heading with no stored fingerprint falls back to the older
ANKI_CONTENT_HASH-based comparison, so a note imported or synced before
this fingerprint existed keeps behaving exactly as it did before (an
imperfect signal -- see CRITICAL-1 -- but not a new regression for a
note this run has not touched) until it is next imported or synced,
which stamps one going forward.

Round 7 (found by the round-7 completion gate's own fuzz run, extended
to exercise `emacs-anki-org-accept-local-state'/
`emacs-anki-org-force-import-note-at-point'; not one of the reviewer's
named findings): a fingerprint match ALONE is not enough once
`emacs-anki-org-accept-local-state' has run. Its field-edited branch
freezes `ANKI_IMPORT_HASH' to whatever ANKI held at accept time (so the
very next import/sync's M6 check agrees and does not re-trigger the
refusal it just resolved) while ALSO re-stamping the fingerprint to the
CURRENT org text (so THAT check stops objecting too) -- but the org
field text accept-local-state is protecting was never actually pushed,
so the frozen import-hash baseline does not describe it. A further
Anki-side change after that accept (before the protected local edit is
ever pushed) makes a fresh re-fetch mismatch the frozen baseline again;
with the fingerprint no longer objecting either, THIS function alone
would say \"not locally edited\" and let import overwrite the
still-unpushed local field text with Anki's newest value, discarding it
silently. Also refusing when the CURRENT org field content (import-
space, via `emacs-anki--org-import-current-content-hash') no longer
equals the stored `ANKI_IMPORT_HASH' -- the same comparison
`emacs-anki-org-accept-local-state' itself makes to decide
field-edited -- catches exactly this: the org side's field content is
provably different from whatever import-space value was last agreed,
independent of whether the raw text happens to match a fingerprint
taken at some point in between. Immediately after a fresh accept (no
further Anki change yet), this disjunct also matches -- both hashes are
identical (each represents the SAME Anki snapshot) -- so it never fires
false; it only fires once Anki has drifted again."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (when (ignore-errors (org-back-to-heading t) t)
            (or
             (let ((stored-fingerprint (emacs-anki--org-entry-fingerprint (point))))
               (if stored-fingerprint
                   (not (equal stored-fingerprint
                               (ignore-errors (emacs-anki--org-subtree-fingerprint))))
                 (let ((stored (emacs-anki--org-entry-content-hash (point)))
                       (current (ignore-errors (emacs-anki--org-import-current-content-hash))))
                   (and stored current (not (equal stored current))))))
             (let ((stored-import-hash (emacs-anki--org-entry-import-hash (point)))
                   (current-field-hash (ignore-errors (emacs-anki--org-import-current-content-hash))))
               (and stored-import-hash current-field-hash
                    (not (equal stored-import-hash current-field-hash)))))))))))

(defun emacs-anki--org-import-existing-heading-owns-note-p (marker note-id)
  "Return non-nil when the heading at MARKER's own ANKI_NOTE_ID is NOTE-ID.

A chunk boundary lets the user delete a tracked note's subtree between
chunks; its marker then falls on whatever heading follows, which can be a
different tracked note.  Reading the property without inheritance and
comparing it against NOTE-ID catches that -- an inherited value would also
match a heading nested under some other note, which is exactly the kind of
heading a stale marker lands on."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (and (ignore-errors (org-back-to-heading t) t)
               (equal (emacs-anki--org-entry-note-id
                       (org-entry-get (point) "ANKI_NOTE_ID"))
                      note-id)))))))

(defun emacs-anki--org-replace-subtree-at-marker (marker text)
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
       (save-restriction
        ;; Widened: in a narrowed buffer a marker outside the narrowing lands
        ;; on its edge, and the wrong subtree would be replaced.
        (widen)
        (goto-char marker)
        (org-back-to-heading t)
        ;; Insert before deleting.  The next note's index marker sits where
        ;; this subtree ends; deleting first collapses it onto START, where
        ;; the replacement then lands, and that note's card would overwrite
        ;; this one.  Deleting the old text after the new keeps it at the end.
        ;; A note nested in this subtree would lose its own ANKI_NOTE_ID the
        ;; same way, so the caller refuses to replace a subtree that holds
        ;; one (see `emacs-anki--org-import-foreign-headings') rather than
        ;; salvaging its index entry after the fact.
        (let* ((start (point))
               (end (save-excursion (org-end-of-subtree t t) (point)))
               (text-length (length text)))
          (insert text)
          (delete-region (+ start text-length) (+ end text-length))
          (set-marker marker start)
          marker))))))

(defun emacs-anki--org-import-foreign-headings (marker text)
  "Return the headings inside the subtree at MARKER that TEXT would not write.

Replacing a subtree deletes everything under it.  A nested note, or headings
the user keeps under a note, would go with it -- unrecoverably when they were
never pushed -- so the caller refuses the replacement when any are found.

A heading that owns its own ANKI_NOTE_ID is always foreign, even when its
title happens to match a line TEXT writes: TEXT never writes a field
heading with its own property drawer, so such a match is a nested note
that plain text comparison alone would wrongly treat as safe to delete."
  (let ((case-fold-search nil)
        (written (let ((lines nil) (start 0))
                   (while (string-match "^\\(\\*+ .*\\)$" text start)
                     (push (string-trim-right (match-string 1 text)) lines)
                     (setq start (match-end 0)))
                   (nreverse lines))))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (let ((end (save-excursion (org-end-of-subtree t t) (point)))
                (foreign nil))
            (forward-line 1)
            (while (re-search-forward "^\\*+ " end t)
              (let* ((heading-start (line-beginning-position))
                     (line (string-trim-right
                            (buffer-substring-no-properties
                             heading-start (line-end-position)))))
                (when (or (org-entry-get heading-start "ANKI_NOTE_ID")
                          (not (member line written)))
                  (push line foreign))))
            (nreverse foreign)))))))

(defun emacs-anki--org-import-field-heading-nested-headings (marker fields)
  "Return the headings nested under one of FIELDS' matching child headings
in the `field-headings' subtree at MARKER: what
`emacs-anki--org-import-merge-field-headings-at-marker' would delete by
overwriting that field's body.  FIELDS is an alist of field name ->
value, as `emacs-anki--org-import-note-plan' returns it.

C3 (round 6): the merge only ever touches a child heading whose title
matches a field FIELDS supplies -- headings the merge does not recognize
(a private sibling heading, or one nested more than one level under the
note that is not itself a field) are never visited at all, so unlike
`emacs-anki--org-import-foreign-headings' this checks only the
sub-content of a MATCHED field heading, not the whole subtree.

A MATCHED heading that itself owns an `ANKI_NOTE_ID' is foreign too, the
same as `emacs-anki--org-import-foreign-headings' already treats it:
a nested note's own heading can happen to read the same as a field name
(reviewer S8), and the merge must never silently absorb it just because
the title matches.

A field's own nested-heading scan reads its body via
`buffer-substring-no-properties' and scans that STRING with
`string-match' rather than searching the live buffer with
`re-search-forward' (MAJOR round-6 fuzz finding): a second live-buffer
regex search inside `org-map-entries''s own callback, while that outer
scan is still walking the buffer, risked the same match-data-clobbering
class of bug MAJOR-7 already found there. That alone did not fully
resolve the hang, though: `org-map-entries' itself still hung advancing
between two headings of a plain, unremarkable two-field subtree, and
`(save-match-data ...)' around the whole callback did not help either.
Bisected to Org's element cache (on by default since Org 9.6): by the
time this runs, the subtree has been through many cycles of
`with-temp-buffer'-local, programmatic surgery this round's own fuzz
harness performs -- direct `org-entry-put' calls, raw `insert', and
repeated `org-cut-subtree'/`org-paste-subtree' pairs relocating other
notes elsewhere in the same buffer -- none of which is guaranteed to
keep that cache consistent the way normal interactive editing does,
and `org-map-entries' relies on it. Binding `org-element-use-cache' to
nil for the call reliably avoided the hang, but changed
`org-map-entries''s own traversal enough to break existing coverage for
a note nested below the top level (the
`emacs-anki-org-import-a-nested-note-keeps-its-fields-under-it' test
and seven siblings, `** Five' / `*** Front'): with the cache off,
`org-map-entries' with `tree' scope stopped visiting a field heading
one level deeper than the default. `(org-element-cache-reset)' right
before the call -- forcing a fresh, consistent rebuild instead of
disabling the cache -- fixed the hang and kept every existing test
passing."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (let ((case-fold-search nil)
                (base-level (org-outline-level))
                nested)
            (org-element-cache-reset)
            (org-map-entries
             (lambda ()
               (when (and (= (org-outline-level) (1+ base-level))
                          (assoc (string-trim (org-get-heading t t t t)) fields))
                 (if (org-entry-get (point) "ANKI_NOTE_ID")
                     (push (string-trim-right
                            (buffer-substring-no-properties
                             (line-beginning-position) (line-end-position)))
                           nested)
                   (let* ((field-end (save-excursion (org-end-of-subtree t t) (point)))
                          (body-start (save-excursion (org-end-of-meta-data t) (point)))
                          (body-text (buffer-substring-no-properties body-start field-end))
                          (scan-start 0))
                     (while (string-match "^\\*+ .*$" body-text scan-start)
                       (push (string-trim-right (match-string 0 body-text)) nested)
                       (setq scan-start (match-end 0)))))))
             nil 'tree)
            (nreverse nested)))))))

(defun emacs-anki--org-import-body-region-nested-headings (marker)
  "Return the headings anywhere in the note at MARKER's own body -- after
its `:PROPERTIES:' drawer and planning line, to the end of its subtree.

Used for every style except `field-headings' (which has its own,
narrower `emacs-anki--org-import-field-heading-nested-headings'): none
of those styles' bodies are supposed to hold a heading of their own, so
any that exist would be silently deleted by
`emacs-anki--org-import-replace-body-at-marker' overwriting the whole
body region (C3, round 6)."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (org-end-of-meta-data t)
          (let ((start (point))
                (end (save-excursion (org-end-of-subtree t t) (point)))
                nested)
            (goto-char start)
            (while (re-search-forward "^\\*+ " end t)
              (push (string-trim-right
                     (buffer-substring-no-properties
                      (line-beginning-position) (line-end-position)))
                    nested))
            (nreverse nested)))))))

(defun emacs-anki--org-import-merge-field-headings-at-marker (marker fields heading-prefix)
  "Update FIELDS (field name -> raw, not-yet-escaped value, as
`emacs-anki--org-import-note-plan' returns it) onto the existing
`field-headings' subtree at MARKER: a child heading whose title exactly
matches a field's name has only its own body replaced -- the heading
line, its own properties, and (once
`emacs-anki--org-import-field-heading-nested-headings' has confirmed
none exist) any content nested under it are never touched.  A field
with no matching child heading gets a fresh one appended at the end of
the subtree instead, the same rendering `emacs-anki--org-import-render-note'
would use for a brand new note (MINOR S2: this resurrects a field
heading the user deleted, matching this code's behavior before this
fix; documented, not solved, in
docs/specs/2026-09-15-org-anki-sync-state-design.md).  Each value is
escaped with `emacs-anki--org-import-escape-leading-stars' right before
it is written, the same as `emacs-anki--org-import-render-note-body'
does for a brand new note -- a field body that itself starts with `*'
must not be read as a heading on the very next buffer walk (M2).

Everything else already in the subtree -- its heading line (title,
TODO state, priority, headline tags), planning line, every property
this update does not itself manage, and any org-authored content above
the first field heading -- is left exactly as it was (C3, round 6):
the whole point of merging field by field instead of replacing the
whole subtree, per the design doc's decision table."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (let* ((case-fold-search nil)
                 (base-level (org-outline-level))
                 ;; A marker, not a plain integer: replacing an earlier
                 ;; field's body in the loop below shifts every later
                 ;; buffer position by the length delta, and a raw
                 ;; integer captured before that would then point at the
                 ;; wrong place once every matched field has been
                 ;; visited, landing an appended field heading mid-way
                 ;; through whatever text now sits at that stale offset.
                 (subtree-end (save-excursion (org-end-of-subtree t t) (point-marker)))
                 (remaining fields))
            ;; MAJOR-R7-7: see `emacs-anki--org-import-build-note-index'.
            (org-element-cache-reset)
            (save-excursion
              (org-map-entries
               (lambda ()
                 (when (and remaining (= (org-outline-level) (1+ base-level)))
                   (let* ((title (string-trim (org-get-heading t t t t)))
                          (hit (assoc title remaining)))
                     (when hit
                       (setq remaining (delq hit remaining))
                       (org-end-of-meta-data t)
                       (let ((start (point))
                             (end (save-excursion (org-end-of-subtree t t) (point))))
                         (delete-region start end)
                         (goto-char start)
                         (insert (emacs-anki--org-import-escape-leading-stars (cdr hit)) "\n"))))))
               nil 'tree))
            (when remaining
              (goto-char subtree-end)
              (unless (bolp) (insert "\n"))
              (dolist (pair remaining)
                (insert (format "%s* %s\n%s\n" heading-prefix (car pair)
                                (emacs-anki--org-import-escape-leading-stars (cdr pair))))))))))))

(defun emacs-anki--org-import-replace-body-at-marker (marker body)
  "Replace the note at MARKER's own body -- after its `:PROPERTIES:'
drawer and planning line, to the end of its subtree -- with BODY,
leaving the heading line, planning line, and drawer untouched (C3,
round 6).  Used for every style except `field-headings', which has its
own `emacs-anki--org-import-merge-field-headings-at-marker'; the caller
has already confirmed via
`emacs-anki--org-import-body-region-nested-headings' that this region
holds no heading of its own to lose."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (org-end-of-meta-data t)
          (let* ((start (point))
                 (end (save-excursion (org-end-of-subtree t t) (point))))
            (delete-region start end)
            (goto-char start)
            (insert (or body "") "\n")))))))

(defun emacs-anki--org-outline-level-at-marker (marker)
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (if (ignore-errors (org-back-to-heading t) t)
              (org-outline-level)
            1))))))

(defun emacs-anki--org-import-existing-marker-style (marker)
  "Return the `ANKI_STYLE' the heading at MARKER currently holds on disk,
or nil when MARKER is invalid.

Used to decide, on an update, whether the freshly planned style
(`emacs-anki--org-import-note-plan''s possibly MAJOR-D-downgraded
`:style') still matches the shape the existing subtree is already in: a
field-by-field merge (C3, round 6) only makes sense when it does --
otherwise the existing subtree's body is not even organized the way the
merge expects (a `heading-body' note has no child field headings to
match against at all), and the update falls back to a full subtree
replace, the same as before this fix, exactly as it already does the
first time MAJOR-D itself downgrades a note."
  (when (and (markerp marker) (marker-buffer marker))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (when (ignore-errors (org-back-to-heading t) t)
            (emacs-anki--org-style-from-entry)))))))

(defun emacs-anki--org-import-cancel-timer ()
  (when (timerp emacs-anki--org-import-timer)
    (cancel-timer emacs-anki--org-import-timer))
  (setq emacs-anki--org-import-timer nil))

(defun emacs-anki--org-import-schedule-next ()
  (emacs-anki--org-import-cancel-timer)
  (setq emacs-anki--org-import-timer
        (run-at-time 0 nil #'emacs-anki--org-import-process-next)))

(defconst emacs-anki--org-import-failure-reasons-shown 5
  "How many failure reasons `emacs-anki--org-import-finish' lists by name
before summarizing the rest as a count, so a large batch's worth of
refusals cannot grow the message without bound.")

(defun emacs-anki--org-import-failure-reasons-summary (reasons)
  "Format REASONS, one per line, capped at
`emacs-anki--org-import-failure-reasons-shown' with the rest folded into
a trailing count.  Returns nil for an empty REASONS."
  (when reasons
    (let* ((total (length reasons))
           (shown (seq-take reasons emacs-anki--org-import-failure-reasons-shown))
           (more (- total (length shown))))
      (concat (string-join shown "\n")
              (when (> more 0) (format "\n...and %d more" more))))))

(defun emacs-anki--org-import-finish ()
  (let* ((job emacs-anki--org-import-job)
         (imported (or (plist-get job :imported) 0))
         (updated (or (plist-get job :updated) 0))
         (skipped (or (plist-get job :skipped) 0))
         (failed (or (plist-get job :failed) 0))
         (palaces (or (plist-get job :palaces) 0))
         ;; Pushed onto in arrival order, so reverse for the order cards
         ;; were actually refused in.
         (failure-reasons (reverse (plist-get job :failure-reasons))))
    (emacs-anki--org-import-cancel-timer)
    (setq emacs-anki--org-import-job nil)
    ;; A refusal's reason (a `user-error', most often: it names the exact
    ;; heading or condition that stopped it) was previously caught by the
    ;; same handler as any other error and folded into the bare `failed'
    ;; count above, leaving no way to tell why without re-running the
    ;; import (M4).  Shown here instead, once import is done with the
    ;; whole batch -- in the SAME `message' call as the summary: two
    ;; separate calls left only the second (the failures list) visible in
    ;; the echo area, since a later `message' call overwrites an earlier
    ;; one there, so the summary counts were never actually seen.
    (message "Org import done: imported %d, updated %d, skipped %d, failed %d%s%s"
             imported updated skipped failed
             (if (> palaces 0)
                 (format "; left %d palace note%s in Anki (open with `emacs-anki-palace-open')"
                         palaces (if (= palaces 1) "" "s"))
               "")
             (let ((summary (emacs-anki--org-import-failure-reasons-summary failure-reasons)))
               (if summary (format "\nOrg import failures:\n%s" summary) "")))))

(defun emacs-anki--org-import-process-next ()
  (let* ((job emacs-anki--org-import-job)
         (pending (plist-get job :pending-card-ids))
         (style (plist-get job :style))
         (marker (plist-get job :target-marker))
         (batch (max 1 emacs-anki-org-import-chunk-size))
         (imported (or (plist-get job :imported) 0))
         (updated (or (plist-get job :updated) 0))
         (skipped (or (plist-get job :skipped) 0))
         (existing-index (or (plist-get job :existing-note-index) (make-hash-table :test 'eql)))
         (failed (or (plist-get job :failed) 0))
         (palaces (or (plist-get job :palaces) 0))
         (failure-reasons (plist-get job :failure-reasons))
         ;; Built at most once per batch, on first need, and reused for
         ;; every relocation this batch triggers: a fresh
         ;; `emacs-anki--org-import-find-note-owner' scan per note made a
         ;; batch with M relocated notes cost O(N x M) instead of O(N) for
         ;; an N-heading buffer (MINOR-3).  Real markers, not raw
         ;; positions, so it stays valid as earlier cards in this same
         ;; batch insert or replace text.
         (relocation-index nil))
    (if (or (null job) (null pending) (not (markerp marker)) (null (marker-buffer marker)))
        (emacs-anki--org-import-finish)
      (dotimes (_ batch)
        (when pending
          (let ((card-id (car pending)))
            (setq pending (cdr pending))
            (condition-case err
                (let* ((card (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 20))
                       (palace (equal (alist-get 'noteType card nil nil #'equal)
                                      emacs-anki-palace-note-type))
                       (note-id (or (alist-get 'noteId card nil nil #'equal) 0))
                       (target-dir (emacs-anki--org-import-media-target-dir marker))
                       (note-hash (emacs-anki--org-import-note-hash card style target-dir))
                       (existing-marker
                        (let ((candidate
                               (and emacs-anki-org-import-upsert-existing
                                    (numberp note-id)
                                    (> note-id 0)
                                    (gethash note-id existing-index))))
                          ;; The index can go stale between chunks: the user
                          ;; deletes the tracked note's subtree, and the
                          ;; marker falls onto the next heading -- some
                          ;; other tracked note.  Without this check that
                          ;; note's card silently replaced the note found
                          ;; there.  Dropping the stale entry and falling
                          ;; through to the new-note path imports the card
                          ;; as new instead: nothing in the buffer holds
                          ;; this note id any more, so that is not a
                          ;; duplicate, and no existing content is touched.
                          ;; A mismatch does not always mean the note is
                          ;; gone, though: the user can move its subtree --
                          ;; cut and paste it, demote it under another note,
                          ;; drag it past a chunk boundary -- without
                          ;; deleting it, and the stale marker then just
                          ;; sits on whatever heading now follows it.
                          ;; Re-scanning the (widened) buffer for the
                          ;; heading that owns this note id finds it again
                          ;; wherever it moved to, instead of importing its
                          ;; card as a duplicate new note (MAJOR-3).  Only
                          ;; when no heading owns it any more -- genuinely
                          ;; deleted -- does the entry get dropped and the
                          ;; card fall through to the new-note path.
                          (if (and candidate
                                   (not (emacs-anki--org-import-existing-heading-owns-note-p
                                         candidate note-id)))
                              (let* ((_ (unless relocation-index
                                          (setq relocation-index
                                                (emacs-anki--org-import-build-note-index
                                                 (marker-buffer marker)))))
                                     (relocated (gethash note-id relocation-index)))
                                (if relocated
                                    (progn (puthash note-id relocated existing-index) relocated)
                                  (progn (remhash note-id existing-index) nil)))
                            candidate)))
                       (heading-level (or (emacs-anki--org-outline-level-at-marker existing-marker) 1))
                       (plan (unless palace
                               (emacs-anki--org-import-note-plan card style target-dir heading-level)))
                       ;; A field-by-field merge (C3) only makes sense when
                       ;; the existing subtree is already organized the way
                       ;; the plan renders it; a style transition (MAJOR-D
                       ;; downgrading `heading-body' to `field-headings' the
                       ;; first time it applies to this note, in particular)
                       ;; falls back to a full subtree replace instead, same
                       ;; as before this fix.
                       (mergeable
                        (and existing-marker plan
                             (eq (plist-get plan :style) 'field-headings)
                             (eq (emacs-anki--org-import-existing-marker-style existing-marker)
                                 'field-headings))))
                  ;; Import has no palace layout.  Written in another style, a
                  ;; locus synced back would carry HTML in its index and name,
                  ;; and the palace could no longer be opened.
                  (cond
                   (palace
                    (setq palaces (1+ palaces)))
                   ;; The stored ANKI_IMPORT_HASH, when present, is already
                   ;; in the same hash space NOTE-HASH is: it is written by
                   ;; both sync (from the exact value it just pushed) and
                   ;; import itself (below), so it always compares like for
                   ;; like.  A note pushed before this property existed, or
                   ;; in a style import does not stamp it for, has none;
                   ;; the fallback then compares against
                   ;; ANKI_CONTENT_HASH the way import always did before
                   ;; this property existed -- an imperfect signal once
                   ;; ANKI_CONTENT_HASH has ever been overwritten by a push
                   ;; in the *other* hash space (CRITICAL-A), but not a new
                   ;; regression for a note this change does not touch.
                   ((and existing-marker
                         (let ((import-hash (emacs-anki--org-entry-import-hash existing-marker)))
                           (if import-hash
                               (equal import-hash note-hash)
                             (equal (emacs-anki--org-entry-content-hash existing-marker) note-hash))))
                      (setq skipped (1+ skipped)))
                   (t
                    (if existing-marker
                        (let ((foreign
                               (if mergeable
                                   (emacs-anki--org-import-field-heading-nested-headings
                                    existing-marker (plist-get plan :fields))
                                 (emacs-anki--org-import-foreign-headings
                                  existing-marker
                                  (emacs-anki--org-import-render-note-from-plan plan)))))
                          (when foreign
                            (user-error "Note %s holds headings import would delete: %s"
                                        note-id (string-join foreign ", ")))
                          (when (emacs-anki--org-import-existing-heading-locally-edited-p
                                 existing-marker)
                            (user-error "Note %s has local org changes since it was last synced; import left it alone.  Run `emacs-anki-org-accept-local-state' on this heading to keep the local text, or `emacs-anki-org-force-import-note-at-point' to overwrite it with Anki's current value"
                                        note-id))
                          ;; C3: only the fields (or, off the merge path,
                          ;; only the body) and the Anki-managed properties
                          ;; are updated -- the heading's own title, TODO
                          ;; state, tags, planning line, every other
                          ;; property, and (on the merge path) any
                          ;; org-authored text above the first field are
                          ;; left exactly as the user wrote them.
                          (emacs-anki--org-import-merge-tracked-properties-at-marker
                           existing-marker (plist-get plan :deck) (plist-get plan :note-type)
                           (plist-get plan :tags) (plist-get plan :style)
                           (plist-get plan :overlap-settings) (plist-get plan :style-extra-properties))
                          (if mergeable
                              (emacs-anki--org-import-merge-field-headings-at-marker
                               existing-marker (plist-get plan :fields) (plist-get plan :heading-prefix))
                            (emacs-anki--org-import-replace-body-at-marker
                             existing-marker (plist-get plan :body)))
                          (emacs-anki--org-set-fingerprint-at-marker existing-marker)
                          (emacs-anki--org-set-import-hash-at-marker existing-marker note-hash)
                          (setq updated (1+ updated)))
                      (with-current-buffer (marker-buffer marker)
                        (save-excursion
                         (save-restriction
                          (widen)
                          ;; A heading has to start its own line, and only a
                          ;; target that already sits at exactly a top-level
                          ;; note's own heading start is left where it is
                          ;; (inserting the new note right before it).
                          ;; Anywhere else in an entry -- mid a heading
                          ;; line, in its drawer, on a heading nested under
                          ;; another note, or in a body line -- moving to
                          ;; the next line was not enough: it could still
                          ;; land inside a drawer (breaking it and losing
                          ;; that note's ANKI_NOTE_ID), or right in the
                          ;; middle of a body (splitting it, so its second
                          ;; half looked like part of the new note and a
                          ;; later re-import of that note deleted it).
                          ;; Moving to the end of the top-level entry the
                          ;; target falls inside is always a safe boundary.
                          (let ((orig (marker-position marker)))
                            (goto-char orig)
                            (if (ignore-errors (org-back-to-heading t) t)
                                (progn
                                  (while (org-up-heading-safe))
                                  (unless (= (point) orig)
                                    (org-end-of-subtree t t)
                                    (unless (bolp) (insert "\n"))))
                              (goto-char orig)
                              (unless (bolp)
                                (forward-line 1)
                                (unless (bolp) (insert "\n")))))
                          (let* ((insert-start (point))
                                 ;; A note whose heading starts here comes
                                 ;; after the new text; only its index marker
                                 ;; moves with it.  Inserting before every
                                 ;; marker would carry the user's point too.
                                 (following
                                  (let (found)
                                    (maphash (lambda (_id m)
                                               (when (and (markerp m)
                                                          (eq (marker-buffer m) (current-buffer))
                                                          (= (marker-position m) insert-start))
                                                 (push m found)))
                                             existing-index)
                                    found)))
                            (insert (emacs-anki--org-import-render-note-from-plan plan))
                            (dolist (m following) (set-marker m (point)))
                            (set-marker marker (point))
                            (save-excursion
                              (goto-char insert-start)
                              (org-back-to-heading t)
                              (org-entry-put (point) emacs-anki--org-fingerprint-property
                                             (emacs-anki--org-subtree-fingerprint))
                              (when (and (stringp note-hash) (not (string-empty-p note-hash)))
                                (org-entry-put (point) emacs-anki--org-import-hash-property
                                               (emacs-anki--org-import-hash-tag note-hash)))
                              (when (and (numberp note-id) (> note-id 0))
                                (puthash note-id (point-marker) existing-index)))))))
                      (setq imported (1+ imported))))))
              (error
               (setq failed (1+ failed))
               (push (error-message-string err) failure-reasons))))))
      (setq emacs-anki--org-import-job (plist-put job :pending-card-ids pending))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :imported imported))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :updated updated))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :skipped skipped))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :existing-note-index existing-index))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :failed failed))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :palaces palaces))
      (setq emacs-anki--org-import-job (plist-put emacs-anki--org-import-job :failure-reasons failure-reasons))
      (if pending
          (emacs-anki--org-import-schedule-next)
        (emacs-anki--org-import-finish)))))

(defun emacs-anki--org-import-note-card-ids (query limit)
  (let* ((result (emacs-anki--rpc "browser_search"
                                  `((query . ,query)
                                    (limit . ,limit))
                                  20))
         (rows (alist-get 'rows result nil nil #'equal))
         (seen (make-hash-table :test 'equal))
         card-ids)
    (dolist (row rows)
      (let ((note-id (alist-get 'noteId row nil nil #'equal))
            (card-id (alist-get 'cardId row nil nil #'equal)))
        (when (and note-id card-id (not (gethash note-id seen)))
          (puthash note-id t seen)
          (push card-id card-ids))))
    (nreverse card-ids)))

(defun emacs-anki-org-import-notes-async (query style limit)
  "Import notes from Anki search QUERY into current org buffer asynchronously.
STYLE selects subtree layout:
field-headings, heading-body, remnote, ovcloze, overlapper, or lpcg.
LIMIT controls max cards fetched from Anki browser search."
  (interactive
   (let* ((query (string-trim (read-string "Anki search query: ")))
          (style-choice (completing-read "Import style: "
                                         '("field-headings" "heading-body" "remnote" "ovcloze" "overlapper" "lpcg" "mchoice")
                                         nil t nil nil
                                         (symbol-name emacs-anki-org-import-note-style)))
          (limit (read-number "Max cards to scan: " 500)))
     (list query (emacs-anki--org-import-style-from-choice style-choice) limit)))
  (unless (derived-mode-p 'org-mode)
    (user-error "Org import command must run in org-mode buffer"))
  (when (string-empty-p query)
    (user-error "Query is required"))
  (let ((card-ids (emacs-anki--org-import-note-card-ids query limit)))
    (unless card-ids
     (user-error "No notes found for query: %s" query))
    (emacs-anki--org-import-cancel-timer)
    (let ((index (emacs-anki--org-import-build-note-index (current-buffer))))
    (setq emacs-anki--org-import-job
          (list :pending-card-ids card-ids
                :style style
                :target-marker (copy-marker (point) t)
                :imported 0
                :updated 0
                :skipped 0
                :existing-note-index index
                :failed 0))
      (message "Importing %d notes to org (%s)..." (length card-ids) style)
      (emacs-anki--org-import-schedule-next))))

(defun emacs-anki-org-accept-local-state ()
  "Accept the current org subtree at point as the agreed sync baseline.

Stamps `emacs-anki--org-fingerprint-property' with the subtree's current
raw-text fingerprint, so a later import no longer refuses this note as
locally edited for a reason that is no longer true -- the user has just
confirmed the current org text is what they want kept.  This fingerprint
restamp is computed purely from the local buffer; when the note's FIELD
content has not itself changed (see below), it is the only work this
command does, so the command contacts Anki only when a field was
actually edited.

When the note's FIELD content has itself diverged from the last agreed
import-space baseline -- a real field edit, not just a heading or
property edit -- this command also re-fetches the note's current
Anki-side value (required -- see CRITICAL-R10-1 below for what happens
when this re-fetch does not succeed; it is not merely attempted and
then ignored) and stamps the hash it computes as `ANKI_IMPORT_HASH',
and clears `ANKI_CONTENT_HASH' (CRITICAL-4, round 6): before this, only
the fingerprint was re-stamped, so a later import -- no longer refused,
since the fingerprint now matches -- still compared the note's STALE
`ANKI_IMPORT_HASH' (from before the edit this command is accepting)
against Anki's current fields, saw them as \"changed\", and pulled them
in right over the local field edit the user just told it to keep
(reviewer r6-scen2.el, scenario R2).  Re-fetching and stamping the real
current value instead makes that comparison agree, so the next import
correctly skips; clearing `ANKI_CONTENT_HASH' makes the next *sync*
recognize the accepted local field text still needs pushing, instead of
leaving Anki holding whatever sync last pushed before the edit.

When the field content has NOT changed -- only the heading, TODO state,
tags, planning line, or some other property were edited -- neither
property is touched: leaving the existing `ANKI_IMPORT_HASH' baseline in
place keeps any genuinely outstanding Anki-side field change detectable
and pullable by a later import, and sync's own `M6' conflict check
(`emacs-anki--org-sync-entry-anki-conflict-p') still refuses to push
the (unrelated, unedited) local field text over it.  Re-fetching and
stamping Anki's CURRENT value unconditionally, as an earlier version of
this fix did, made a heading-only accept silently adopt whatever Anki
happened to hold at that moment as the new baseline, then let sync push
the org side's stale field text right over a field change Anki-side
sync had not even had a chance to detect yet (reviewer r6-scen2.el,
scenario R3).

CRITICAL-R10-1 (round 10): a re-fetch this command DOES attempt --
`field-edited' true, a numeric note id, a style the hash re-fetch
supports -- that still comes back nil is now refused by name instead
of silently proceeding to the \"Accepted...\" message over an
`ANKI_IMPORT_HASH' baseline that never moved.  Before this fix, a
failed re-fetch here was silently swallowed instead: a backend that
could never confirm Anki's side (the pure Emacs backend before
`emacs-anki--org-sync-fetch-import-hash' gained its own fallback, or a
note genuinely deleted on either backend) reported success on every
call while leaving the exact protection this command exists to
provide unset, so a later sync
refused with the same conflict forever with no escape that actually
worked (reviewer probe-d.el, scenario D1).  Nothing is written -- not
even the fingerprint -- until a needed re-fetch is known to have
succeeded, so a refusal here leaves the heading exactly as it was."
  (interactive)
  (emacs-anki--org-ensure-context)
  (save-excursion
    (org-back-to-heading t)
    (let* ((note-id (org-entry-get (point) "ANKI_NOTE_ID"))
           (note-id-num (emacs-anki--org-entry-note-id note-id)))
      (unless note-id
        (user-error "Heading has no ANKI_NOTE_ID; nothing to accept a baseline for"))
      (let* ((stored-import-hash (emacs-anki--org-entry-import-hash (point)))
             (current-field-hash (ignore-errors (emacs-anki--org-import-current-content-hash)))
             ;; No baseline, or no comparable current hash (a style
             ;; import does not render), can't confirm the field was
             ;; untouched -- treat conservatively as if it was, and
             ;; protect it the same way a confirmed field edit is.
             (field-edited (or (null stored-import-hash)
                                (null current-field-hash)
                                (not (equal stored-import-hash
                                            current-field-hash))))
             (style (and field-edited (emacs-anki--org-style-from-entry)))
             (refetchable (and field-edited note-id-num
                               (memq style '(field-headings heading-body))))
             (import-hash
              (and refetchable
                   (emacs-anki--org-sync-fetch-import-hash note-id-num style))))
        (when (and refetchable (not import-hash))
          (user-error "Note %s's current Anki-side value could not be confirmed (the re-fetch failed, or the note no longer resolves in Anki -- it may have been deleted); its `ANKI_IMPORT_HASH' baseline was NOT updated, so the local text was NOT accepted.  Try again once Anki is reachable" note-id))
        (org-entry-put (point) emacs-anki--org-fingerprint-property
                        (emacs-anki--org-subtree-fingerprint))
        (when field-edited
          (org-entry-delete (point) emacs-anki--org-content-hash-property)
          (when import-hash
            (org-entry-put (point) emacs-anki--org-import-hash-property
                            (emacs-anki--org-import-hash-tag import-hash)))))
      (message "Accepted current org text as the synced baseline for note %s" note-id))))

(defun emacs-anki--org-import-card-id-for-note (note-id)
  "Return an Anki card id belonging to NOTE-ID, or nil if none is found."
  (let* ((result (emacs-anki--rpc "browser_search"
                                  `((query . ,(format "nid:%d" note-id)) (limit . 1))
                                  20))
         (rows (alist-get 'rows result nil nil #'equal)))
    (alist-get 'cardId (car rows) nil nil #'equal)))

(defun emacs-anki-org-force-import-note-at-point ()
  "Overwrite the org subtree at point with its current Anki field values,
bypassing the local-edit refusal.

Destructive: asks for confirmation (`yes-or-no-p') before contacting
Anki or touching the buffer, since it discards whatever local text or
edits the heading held (MINOR, round 6).

Use this when `emacs-anki-org-accept-local-state' is the wrong call --
the org text should not win, Anki's current fields should. Still refuses
when the subtree holds a heading import would delete (see
`emacs-anki--org-import-foreign-headings'); that protects content
unrelated to this conflict and is never what this command is for
(MAJOR-C). Supports only the two styles import itself renders,
`field-headings' and `heading-body'; for any other `ANKI_STYLE' use the
buffer or query-based import commands instead."
  (interactive)
  (emacs-anki--org-ensure-context)
  (save-excursion
    (org-back-to-heading t)
    (let* ((note-id (emacs-anki--org-entry-note-id (org-entry-get (point) "ANKI_NOTE_ID")))
           (style (emacs-anki--org-style-from-entry))
           (marker (point-marker)))
      (unless (and (numberp note-id) (> note-id 0))
        (user-error "Heading has no ANKI_NOTE_ID to import from Anki"))
      (unless (memq style '(field-headings heading-body))
        (user-error "Force-import only supports field-headings/heading-body styles; this heading's ANKI_STYLE is %s" style))
      ;; Destructive: overwrites this heading's own text with Anki's
      ;; current fields, discarding whatever local edits it held.
      ;; Confirmed before any RPC call, so a decline never contacts
      ;; Anki either (MINOR, round 6).
      (unless (yes-or-no-p (format "Force-import note %s from Anki, overwriting the org subtree at point? " note-id))
        (user-error "Force-import of note %s cancelled" note-id))
      (let* ((card-id (emacs-anki--org-import-card-id-for-note note-id))
             (_ (unless card-id (user-error "No Anki card found for note %s" note-id)))
             (card (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 20))
             (target-dir (emacs-anki--org-import-media-target-dir marker))
             (note-hash (emacs-anki--org-import-note-hash card style target-dir))
             (heading-level (emacs-anki--org-outline-level-at-marker marker))
             (text (emacs-anki--org-import-render-note card style target-dir heading-level))
             (foreign (emacs-anki--org-import-foreign-headings marker text)))
        (when foreign
          (user-error "Note %s holds headings import would delete: %s" note-id (string-join foreign ", ")))
        (emacs-anki--org-replace-subtree-at-marker marker text)
        (emacs-anki--org-set-fingerprint-at-marker marker)
        (emacs-anki--org-set-import-hash-at-marker marker note-hash)
        (message "Force-imported note %s from Anki" note-id)))))

(defvar emacs-anki-card-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "e") #'emacs-anki-card-edit)
    (define-key map (kbd "S") #'emacs-anki-card-suspend)
    (define-key map (kbd "U") #'emacs-anki-card-unsuspend)
    (define-key map (kbd "B") #'emacs-anki-card-bury)
    (define-key map (kbd "M") #'emacs-anki-card-bury-note)
    (define-key map (kbd "N") #'emacs-anki-card-unbury)
    (define-key map (kbd "F") #'emacs-anki-card-forget)
    (define-key map (kbd "t") #'emacs-anki-card-tags-add)
    (define-key map (kbd "T") #'emacs-anki-card-tags-remove)
    (define-key map (kbd "f") #'emacs-anki-card-set-flag)
    (define-key map (kbd "o") #'emacs-anki-open-org-note)
    (define-key map (kbd "K") #'emacs-anki-card-reschedule)
    (define-key map (kbd "D") #'emacs-anki-card-set-due-date)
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
      (insert "\n")
      (emacs-anki--insert-section-heading "Question")
      (emacs-anki--insert-html-section-with-media (or (alist-get 'front card nil nil #'equal) "") card 'q)
      (insert "\n\n")
      (emacs-anki--insert-section-heading "Answer")
      (emacs-anki--insert-html-section-with-media (or (alist-get 'back card nil nil #'equal) "") card 'a)
      (when (or (emacs-anki--xwidget-available-p)
                (emacs-anki--script-template-webview-available-p card))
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

(defun emacs-anki-browser--card-id-at-point ()
  (or (emacs-anki-browser-card-at-point)
      (user-error "No card at point")))

(defun emacs-anki-browser--card-action (api &optional args)
  (let ((card-id (emacs-anki-browser--card-id-at-point)))
    (emacs-anki--rpc api
                     (append `((cardIds . (,card-id))) args)
                     20)
    (emacs-anki--mark-dirty)
    (emacs-anki-browser-refresh)))

(defun emacs-anki-browser--selected-card-ids ()
  "Return unique browser card ids from active region, else current row id."
  (if (use-region-p)
      (let ((start (min (region-beginning) (region-end)))
            (end (max (region-beginning) (region-end)))
            ids)
        (save-excursion
          (goto-char start)
          (beginning-of-line)
          (while (<= (point) end)
            (let ((id (tabulated-list-get-id)))
              (when id
                (push (string-to-number (format "%s" id)) ids)))
            (forward-line 1)))
        (setq ids (delete-dups (nreverse ids)))
        (or ids (list (emacs-anki-browser--card-id-at-point))))
    (list (emacs-anki-browser--card-id-at-point))))

(defun emacs-anki--cid-query (card-ids)
  "Build a cid query from CARD-IDS list."
  (format "cid:%s" (mapconcat #'number-to-string card-ids ",")))

(defun emacs-anki-browser-study-selected (&optional name limit order)
  "Create a filtered deck from selected browser cards and start study.
Use an active region in browser to include multiple rows; without region,
the card at point is used."
  (interactive)
  (let* ((ids (emacs-anki-browser--selected-card-ids))
         (query (emacs-anki--cid-query ids))
         (default-name (format "Filtered::Selection %s" (format-time-string "%m%d-%H%M")))
         (deck-name (or name (string-trim (read-string "Filtered deck name: " default-name))))
         (deck-limit (or limit (read-number "Card limit: " (length ids))))
         (deck-order (or order (emacs-anki--read-filtered-order)))
         (result (emacs-anki--filtered-deck-create deck-name query deck-limit deck-order))
         (count (or (alist-get 'count result nil nil #'equal) 0)))
    (when (string-empty-p deck-name)
      (user-error "Filtered deck name is required"))
    (when (<= deck-limit 0)
      (user-error "Card limit must be positive"))
    (emacs-anki--mark-dirty)
    (message "Prepared selected-card study deck %s (%s cards)" deck-name count)
    (emacs-anki-study deck-name)))

(defun emacs-anki-browser-suspend-card ()
  "Suspend browser card at point."
  (interactive)
  (emacs-anki-browser--card-action "cards_suspend"))

(defun emacs-anki-browser-bury-card ()
  "Bury browser card at point."
  (interactive)
  (emacs-anki-browser--card-action "cards_bury"))

(defun emacs-anki-browser-bury-note ()
  "Bury browser note at point."
  (interactive)
  (emacs-anki-browser--card-action "cards_bury" '((asNote . t))))

(defun emacs-anki-browser-unsuspend-card ()
  "Unsuspend browser card at point."
  (interactive)
  (emacs-anki-browser--card-action "cards_unsuspend"))

(defun emacs-anki-browser-unbury-card ()
  "Unbury browser card at point."
  (interactive)
  (emacs-anki-browser--card-action "cards_unbury"))

(defun emacs-anki-browser-forget-card ()
  "Reset browser card at point as new."
  (interactive)
  (emacs-anki-browser--card-action "cards_forget"))

(defun emacs-anki-browser-set-due-date (days)
  "Set due date DAYS for browser card at point."
  (interactive "sDue days (e.g. 5 or 5-7): ")
  (emacs-anki-browser--card-action "cards_set_due_date" `((days . ,days))))

(defun emacs-anki-browser-reschedule-card (min-days max-days)
  "Reschedule selected browser cards into interval range MIN-DAYS..MAX-DAYS.
With active region, apply to rows in region; otherwise apply to card at point."
  (interactive (emacs-anki--read-reschedule-range))
  (let ((ids (emacs-anki-browser--selected-card-ids)))
    (emacs-anki--rpc "cards_reschedule"
                     `((cardIds . ,ids)
                       (minDays . ,min-days)
                       (maxDays . ,max-days))
                     20)
    (emacs-anki--mark-dirty)
    (emacs-anki-browser-refresh)))

(defun emacs-anki-browser-set-flag (flag)
  "Set FLAG (0-7) for browser card at point."
  (interactive (list (emacs-anki--read-flag "Browser flag (0-7): ")))
  (let ((chosen (if (numberp flag) flag (string-to-number (format "%s" flag)))))
    (emacs-anki-browser--card-action "cards_set_flag" `((flag . ,chosen)))
    (message "Set browser flag: %s" (emacs-anki--flag-label chosen))))

(defun emacs-anki-browser-tags-add (tags)
  "Add TAGS to browser card note at point."
  (interactive (list (emacs-anki--read-tag-list "Add tags (space-separated): ")))
  (emacs-anki-browser--card-action "note_tags_add" `((tags . ,tags)))
  (message "Added tags: %s" (string-join tags ", ")))

(defun emacs-anki-browser-tags-remove (tags)
  "Remove TAGS from browser card note at point."
  (interactive (list (emacs-anki--read-tag-list "Remove tags (space-separated): ")))
  (emacs-anki-browser--card-action "note_tags_remove" `((tags . ,tags)))
  (message "Removed tags: %s" (string-join tags ", ")))

(defun emacs-anki-browser-toggle-marked ()
  "Toggle the `marked' note tag for browser card at point."
  (interactive)
  (let* ((card-id (emacs-anki-browser--card-id-at-point))
         (card (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 20))
         (tags (or (alist-get 'tags card nil nil #'equal) '()))
         (marked (emacs-anki--tag-present-p tags "marked")))
    (emacs-anki-browser--card-action (if marked "note_tags_remove" "note_tags_add")
                                     '((tags . ("marked"))))
    (message "Marked tag: %s" (if marked "off" "on"))))

(defun emacs-anki-browser-toggle-leech ()
  "Toggle the `leech' note tag for browser card at point.
Note: Anki can also manage this tag automatically from lapse logic."
  (interactive)
  (let* ((card-id (emacs-anki-browser--card-id-at-point))
         (card (emacs-anki--rpc "browser_card" `((cardId . ,card-id)) 20))
         (tags (or (alist-get 'tags card nil nil #'equal) '()))
         (leech (emacs-anki--tag-present-p tags "leech")))
    (emacs-anki-browser--card-action (if leech "note_tags_remove" "note_tags_add")
                                     '((tags . ("leech"))))
    (message "Leech tag (info only): %s" (if leech "off" "on"))))

(defvar emacs-anki-card-edit-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map text-mode-map)
    (define-key map (kbd "C-c C-c") #'emacs-anki-card-edit-save)
    (define-key map (kbd "C-c C-k") #'emacs-anki-card-edit-cancel)
    (define-key map (kbd "e") #'emacs-anki-card-edit-open-field)
    (define-key map (kbd "t") #'emacs-anki-card-edit-edit-tags)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-card-edit-mode text-mode "Anki-Card-Edit"
  "Card edit mode for emacs-anki.")

(defvar emacs-anki-card-edit-field-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map text-mode-map)
    (define-key map (kbd "C-c C-c") #'emacs-anki-card-edit-field-save)
    (define-key map (kbd "C-c C-k") #'emacs-anki-card-edit-field-cancel)
    (define-key map (kbd "C-c C-m") #'emacs-anki-card-edit-field-insert-media)
    map))

(define-derived-mode emacs-anki-card-edit-field-mode text-mode "Anki-Field-Edit"
  "Per-field edit mode for emacs-anki card edit sessions.")

(defun emacs-anki--card-edit-session-from-card (card)
  "Build session plist from CARD payload."
  (list :note-id (alist-get 'noteId card nil nil #'equal)
        :card-id (alist-get 'cardId card nil nil #'equal)
        :fields (copy-tree (alist-get 'fields card nil nil #'equal))
        :tags (copy-sequence (or (alist-get 'tags card nil nil #'equal) '()))
        :dirty nil))

(defun emacs-anki--card-edit-session-field-names (session)
  "Return field names from SESSION in original order."
  (mapcar #'car (plist-get session :fields)))

(defun emacs-anki--card-edit-session-field-value (session field)
  "Return FIELD value from SESSION."
  (or (alist-get field (plist-get session :fields) nil nil #'equal) ""))

(defun emacs-anki--card-edit-session-set-field (session field value)
  "Set FIELD VALUE in SESSION and mark it dirty."
  (let ((fields (copy-tree (plist-get session :fields))))
    (if (assoc field fields)
        (setf (alist-get field fields nil nil #'equal) value)
      (setq fields (append fields (list (cons field value)))))
    (plist-put session :fields fields)
    (plist-put session :dirty t)
    session))

(defun emacs-anki--card-edit-session-set-tags (session tags)
  "Set TAGS in SESSION and mark dirty."
  (plist-put session :tags tags)
  (plist-put session :dirty t)
  session)

(defun emacs-anki--card-edit-overview-at-point-field ()
  "Return field name at point in overview buffer, if any."
  (save-excursion
    (beginning-of-line)
    (when (looking-at "^\\* \\(.+\\)$")
      (match-string-no-properties 1))))

(defun emacs-anki--card-edit-render-overview ()
  "Render card-edit overview from `emacs-anki--card-edit-session'."
  (let* ((session emacs-anki--card-edit-session)
         (dirty (plist-get session :dirty))
         (note-id (plist-get session :note-id))
         (card-id (plist-get session :card-id))
         (tags (plist-get session :tags))
         (fields (plist-get session :fields))
         (inhibit-read-only t))
    (erase-buffer)
    (insert (format "Card %s (Note %s)\n" card-id note-id))
    (insert (format "Dirty: %s\n" (if dirty "yes" "no")))
    (insert "Actions: [C-c C-c] Save  [C-c C-k] Cancel  [e] Edit field  [t] Edit tags\n\n")
    (insert (format "Tags: %s\n\n" (string-join tags ", ")))
    (insert "Fields\n------\n")
    (dolist (pair fields)
      (let* ((name (car pair))
             (value (cdr pair))
             (preview (car (split-string (or value "") "\n"))))
        (insert (format "* %s\n" name))
        (insert (format "  %s\n\n" (or preview "")))))
    (goto-char (point-min))
    (read-only-mode 1)
    (setq-local emacs-anki--card-edit-note-id note-id)
    (setq-local emacs-anki--card-edit-card-id card-id)))

(defun emacs-anki--card-edit-discard-confirmed-p ()
  "Return non-nil when it is safe to discard pending card-edit changes."
  (or (not (plist-get emacs-anki--card-edit-session :dirty))
      (yes-or-no-p "Discard unsaved card edits? ")))

(defun emacs-anki--card-edit-kill-buffer-query ()
  "Block killing edit buffer when dirty unless user confirms discard."
  (emacs-anki--card-edit-discard-confirmed-p))

(defun emacs-anki-card-edit ()
  "Open editable card fields screen from current card view." 
  (interactive)
  (let* ((card (or emacs-anki--card-current
                   (and (get-buffer "*emacs-anki-card*")
                        (with-current-buffer "*emacs-anki-card*" emacs-anki--card-current)))))
    (unless card
      (user-error "Open a card detail screen first"))
    (let* ((buffer (get-buffer-create "*emacs-anki-card-edit*"))
           (session (emacs-anki--card-edit-session-from-card card)))
      (with-current-buffer buffer
        (emacs-anki-card-edit-mode)
        (setq-local emacs-anki--card-edit-session session)
        (emacs-anki--card-edit-render-overview)
        (setq-local kill-buffer-query-functions
                    (cons #'emacs-anki--card-edit-kill-buffer-query
                          kill-buffer-query-functions)))
      (pop-to-buffer buffer))))

(defun emacs-anki-card-edit-open-field (&optional field)
  "Open per-field edit buffer for FIELD in current card-edit session."
  (interactive)
  (unless emacs-anki--card-edit-session
    (user-error "No card edit session"))
  (let* ((fields (emacs-anki--card-edit-session-field-names emacs-anki--card-edit-session))
         (target (or field
                     (emacs-anki--card-edit-overview-at-point-field)
                     (completing-read "Field: " fields nil t)))
         (value (emacs-anki--card-edit-session-field-value emacs-anki--card-edit-session target))
         (parent (current-buffer))
         (buffer (get-buffer-create "*emacs-anki-card-edit-field*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (read-only-mode -1)
        (erase-buffer)
        (insert value)
        (set-buffer-modified-p nil)
        (goto-char (point-min))
        (emacs-anki-card-edit-field-mode)
        (setq-local emacs-anki--card-edit-parent-buffer parent)
        (setq-local emacs-anki--card-edit-field-name target)
        (setq-local kill-buffer-query-functions
                    (cons #'emacs-anki--card-edit-field-kill-buffer-query
                          kill-buffer-query-functions)))
      (setq header-line-format
            (format "Editing field: %s  [C-c C-c] Save  [C-c C-k] Cancel  [C-c C-m] Add media"
                    target)))
    (pop-to-buffer buffer)))

(defun emacs-anki--card-edit-field-kill-buffer-query ()
  "Prompt when killing a modified per-field edit buffer."
  (or (not (buffer-modified-p))
      (yes-or-no-p "Discard unsaved field edits? ")))

(defun emacs-anki--media-reference-token (filename)
  "Build a field token for imported media FILENAME."
  (let ((ext (downcase (or (file-name-extension filename) ""))))
    (cond
     ((member ext '("png" "jpg" "jpeg" "gif" "webp" "svg" "bmp"))
      (format "<img src=\"%s\">" filename))
     ((member ext '("mp3" "wav" "ogg" "m4a" "flac" "aac"))
      (format "[sound:%s]" filename))
     (t filename))))

(defun emacs-anki-card-edit-field-insert-media (path)
  "Import media from PATH and insert canonical token at point."
  (interactive (list (read-file-name "Media file: " nil nil t)))
  (let* ((result (condition-case err
                     (emacs-anki--rpc "media_import" `((path . ,path)) 30)
                   (error
                    (user-error "%s" (error-message-string err)))))
         (filename (alist-get 'filename result nil nil #'equal))
         (token (emacs-anki--media-reference-token filename)))
    (insert token)
    (message "Inserted media token: %s" token)))

(defun emacs-anki-card-edit-field-save ()
  "Save current field buffer content back to parent edit session."
  (interactive)
  (unless (and (buffer-live-p emacs-anki--card-edit-parent-buffer)
               emacs-anki--card-edit-field-name)
    (user-error "No parent edit session"))
  (let ((value (buffer-substring-no-properties (point-min) (point-max)))
        (field emacs-anki--card-edit-field-name)
        (parent emacs-anki--card-edit-parent-buffer))
    (with-current-buffer parent
      (setq-local emacs-anki--card-edit-session
                  (emacs-anki--card-edit-session-set-field emacs-anki--card-edit-session field value))
      (emacs-anki--card-edit-render-overview))
    (set-buffer-modified-p nil)
    (kill-buffer (current-buffer))
    (pop-to-buffer parent)
    (message "Updated field: %s" field)))

(defun emacs-anki-card-edit-field-cancel ()
  "Cancel per-field editing and return to card-edit overview."
  (interactive)
  (unless (buffer-live-p emacs-anki--card-edit-parent-buffer)
    (user-error "No parent edit session"))
  (let ((parent emacs-anki--card-edit-parent-buffer))
    (when (kill-buffer (current-buffer))
      (pop-to-buffer parent))))

(defun emacs-anki-card-edit-edit-tags ()
  "Edit session tags in one prompt (comma-separated)."
  (interactive)
  (unless emacs-anki--card-edit-session
    (user-error "No card edit session"))
  (let* ((current (string-join (plist-get emacs-anki--card-edit-session :tags) ", "))
         (raw (read-string "Tags (comma-separated): " current))
         (tags (seq-filter (lambda (item) (not (string-empty-p item)))
                           (mapcar #'string-trim (split-string raw "," t)))))
    (setq-local emacs-anki--card-edit-session
                (emacs-anki--card-edit-session-set-tags emacs-anki--card-edit-session tags))
    (emacs-anki--card-edit-render-overview)))

(defun emacs-anki-card-edit-save ()
  "Save edited card fields and reopen card view." 
  (interactive)
  (unless (and emacs-anki--card-edit-session emacs-anki--card-edit-note-id)
    (user-error "No note bound to this edit buffer"))
  (let ((fields (plist-get emacs-anki--card-edit-session :fields))
        (tags (plist-get emacs-anki--card-edit-session :tags)))
    (emacs-anki--rpc "note_update"
                     `((noteId . ,emacs-anki--card-edit-note-id)
                        (fields . ,fields)
                        (tags . ,tags))
                      30)
    (plist-put emacs-anki--card-edit-session :dirty nil)
    (emacs-anki--mark-dirty)
    (message "Card updated")
    (when emacs-anki--card-edit-card-id
      (emacs-anki-open-card emacs-anki--card-edit-card-id))))

(defun emacs-anki-card-edit-cancel ()
  "Cancel card editing and return to card view." 
  (interactive)
  (when (and emacs-anki--card-edit-card-id
             (emacs-anki--card-edit-discard-confirmed-p))
    (emacs-anki-open-card emacs-anki--card-edit-card-id)))

(defvar emacs-anki-browser-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'emacs-anki-browser-open-card)
    (define-key map (kbd "/") #'emacs-anki-browser-search)
    (define-key map (kbd "P") #'emacs-anki-browser-study-selected)
    (define-key map (kbd "h") #'emacs-anki-browser-query-help)
    (define-key map (kbd "S") #'emacs-anki-browser-suspend-card)
    (define-key map (kbd "U") #'emacs-anki-browser-unsuspend-card)
    (define-key map (kbd "B") #'emacs-anki-browser-bury-card)
    (define-key map (kbd "M") #'emacs-anki-browser-bury-note)
    (define-key map (kbd "N") #'emacs-anki-browser-unbury-card)
    (define-key map (kbd "F") #'emacs-anki-browser-forget-card)
    (define-key map (kbd "m") #'emacs-anki-browser-toggle-marked)
    (define-key map (kbd "z") #'emacs-anki-browser-toggle-leech)
    (define-key map (kbd "t") #'emacs-anki-browser-tags-add)
    (define-key map (kbd "T") #'emacs-anki-browser-tags-remove)
    (define-key map (kbd "f") #'emacs-anki-browser-set-flag)
    (define-key map (kbd "o") #'emacs-anki-open-org-note)
    (define-key map (kbd "K") #'emacs-anki-browser-reschedule-card)
    (define-key map (kbd "D") #'emacs-anki-browser-set-due-date)
    (emacs-anki--add-common-nav-bindings map)
    (emacs-anki--install-menu-bar map)
    map))

(define-derived-mode emacs-anki-browser-mode tabulated-list-mode "Anki-Browser"
  "Card browser mode for emacs-anki."
  (setq tabulated-list-format
        (emacs-anki--browser-list-format emacs-anki-browser-columns))
  (setq tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'emacs-anki-browser-refresh nil t)
  (tabulated-list-init-header))

(defun emacs-anki-browser (&optional query)
  "Open browser buffer.
When QUERY is non-nil, set the browser query before refreshing." 
  (interactive)
  (when query
    (setq emacs-anki--browser-query (string-trim query)))
  (let ((buffer (get-buffer-create "*emacs-anki-browser*")))
    (with-current-buffer buffer
      (emacs-anki-browser-mode)
      (emacs-anki-browser-refresh))
    (pop-to-buffer buffer)))

(defun emacs-anki--read-browser-query (&optional prompt initial)
  (string-trim
   (completing-read (or prompt "Anki search query: ")
                    emacs-anki--browser-query-snippets
                    nil nil
                    initial
                    'emacs-anki--browser-query-history
                    initial)))

(defun emacs-anki-browser-query-help ()
  "Show common Anki browser query examples and operators."
  (interactive)
  (let ((buffer (get-buffer-create "*emacs-anki-browser-query-help*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (insert "Anki Browser Query Examples\n\n")
      (insert "- Tags: tag:marked, tag:leech, tag:*foo*, -tag:bar\n")
      (insert "- Decks: deck:current, deck:foo::bar, -deck:filtered\n")
      (insert "- States: is:new, is:review, is:due, is:suspended\n")
      (insert "- Fields/Type: front:word, back:*hint*, note:Cloze, card:1\n")
      (insert "- IDs: cid:12345, nid:67890\n")
      (insert "- Date/Props: rated:1:2, added:7, prop:due<=1, prop:lapses>7\n")
      (insert "- Logic: (tag:foo or tag:bar) -is:buried\n\n")
      (insert "Use / in browser to run query in-place, or Q to open browser from query.\n")
      (emacs-anki--finalize-special-buffer))
    (pop-to-buffer buffer)))

(defun emacs-anki-browser-search-cards (&optional query)
  "Prompt QUERY (Anki search syntax) and open browser with results." 
  (interactive)
  (let ((chosen (or query
                    (emacs-anki--read-browser-query
                     "Search cards (Anki query): "
                     emacs-anki--browser-query))))
    (emacs-anki-browser chosen)))

(defun emacs-anki-browser-entry ()
  "Entry command for Browser according to `emacs-anki-browser-entry-behavior'."
  (interactive)
  (if (eq emacs-anki-browser-entry-behavior 'search-first)
      (call-interactively #'emacs-anki-browser-search-cards)
    (emacs-anki-browser)))

(defun emacs-anki-browser-search (query)
  "Prompt for QUERY and refresh browser results in-place."
  (interactive (list (emacs-anki--read-browser-query "Anki search query: " emacs-anki--browser-query)))
  (setq emacs-anki--browser-query (string-trim query))
  (if (derived-mode-p 'emacs-anki-browser-mode)
      (emacs-anki-browser-refresh)
    (emacs-anki-browser emacs-anki--browser-query)))

(defun emacs-anki--export-default-extension (format)
  (pcase format
    ("apkg" "apkg")
    ("colpkg" "colpkg")
    (_ "txt")))

(defun emacs-anki--read-bool (prompt default)
  (let* ((hint (if default "Y/n" "y/N"))
         (value (downcase (string-trim (read-string (format "%s (%s): " prompt hint))))))
    (cond
     ((string-empty-p value) default)
     ((member value '("y" "yes" "true" "1")) t)
     ((member value '("n" "no" "false" "0")) nil)
     (t (user-error "Please answer yes or no")))))

(defun emacs-anki--split-space-tags (raw)
  (let ((text (string-trim (or raw ""))))
    (and (not (string-empty-p text))
         (split-string text "[ \t]+" t))))

(defun emacs-anki--normalize-tag-delimiter (tag)
  (let ((value (string-trim (or tag ""))))
    (when (not (string-empty-p value))
      (setq value (replace-regexp-in-string "\\(?:[:]+\\)" "::" value))
      (setq value (replace-regexp-in-string "\\`::+" "" value))
      (setq value (replace-regexp-in-string "::+\\'" "" value))
      (when (not (string-empty-p value))
        value))))

(defun emacs-anki--normalize-tags (tags)
  (let ((seen (make-hash-table :test 'equal))
        normalized)
    (dolist (tag tags)
      (let ((value (emacs-anki--normalize-tag-delimiter tag)))
        (when (and value (not (gethash value seen)))
          (puthash value t seen)
          (push value normalized))))
    (nreverse normalized)))

(defun emacs-anki--org-note-tags (raw)
  (let ((text (string-trim (or raw ""))))
    (let ((tags (and (not (string-empty-p text))
                     (split-string text "[, \t\n]+" t))))
      (when tags
        (emacs-anki--normalize-tags tags)))))

(defun emacs-anki--org-style-from-entry ()
  (let ((raw (string-trim (or (org-entry-get (point) "ANKI_STYLE" t) ""))))
    (pcase (downcase raw)
      ((or "" "default") emacs-anki-org-note-style)
      ((or "field-headings" "fields" "anki-editor") 'field-headings)
      ((or "heading-body" "title-body" "anki-helper") 'heading-body)
      ("ovcloze" 'ovcloze)
      ((or "overlap" "overlapper" "cloze-overlapper" "cloze_overlapper") 'overlapper)
      ((or "lpcg") 'lpcg)
      ((or "mchoice" "mc" "multiple-choice") 'mchoice)
      ((or "image-occlusion" "io") 'image-occlusion)
      ("palace" 'palace)
      (_ (user-error "Unknown ANKI_STYLE: %s" raw)))))

(defun emacs-anki--org-field-format-enabled-p ()
  (let* ((raw (org-entry-get (point) "ANKI_FORMAT" t))
         (value (and raw (downcase (string-trim raw)))))
    (if (null value)
        emacs-anki-org-export-note-fields-on-push
      (not (member value '("nil" "false" "0" "no"))))))

(defun emacs-anki--org-note-type-cloze-p (note-type)
  (and (stringp note-type)
       (string-match-p "\\`cloze\\b" (downcase note-type))))

(defun emacs-anki--org-subtree-body-raw ()
  (save-excursion
    (org-back-to-heading t)
    (org-end-of-meta-data t)
    (let ((start (point))
          (end (save-excursion (org-end-of-subtree t t) (point))))
      (emacs-anki--org-import-unescape-leading-stars
       (string-trim-right (buffer-substring-no-properties start end))))))

(defvar emacs-anki--org-batch-cache-reset-active nil
  "Non-nil while an outer batch scan has already reset the org-element
cache once for its own traversal (MINOR, round 8: see
`emacs-anki--org-collect-entries').

Several per-note field readers reset the cache themselves (MAJOR-R7-7)
so their own NESTED `org-map-entries' call sees a fresh one. Called
once per note from inside an outer `org-map-entries' scan, that reset
also invalidates the cache the outer scan itself relies on for its own
traversal, forcing a full rebuild on every note instead of once for
the whole scan (17-58% slower on a 50-400 note buffer, reviewer
probe-perf.el). An outer scan that never mutates the buffer between
notes can instead reset once up front and bind this to t for its
duration; a reader that checks it then skips its own redundant reset.
Left unbound (nil) everywhere else, so a reader invoked on its own --
or from a scan that DOES mutate the buffer between notes, where a
stale cache would be unsafe, not just slower -- keeps resetting on
every call exactly as before.")

(defun emacs-anki--org-subtree-fields-field-headings ()
  (save-excursion
    (org-back-to-heading t)
    (let ((base-level (org-outline-level))
          fields)
      ;; MAJOR-R7-7: see `emacs-anki--org-import-build-note-index'. This
      ;; function backs `emacs-anki--org-import-current-content-hash',
      ;; called far more often once `emacs-anki-org-accept-local-state'
      ;; and MAJOR-R7-6's own extra check both call it too.
      (unless emacs-anki--org-batch-cache-reset-active
        (org-element-cache-reset))
      (org-map-entries
       (lambda ()
         (when (= (org-outline-level) (1+ base-level))
           (let* ((field (string-trim (org-get-heading t t t t)))
                  (value
                   (save-excursion
                     (org-end-of-meta-data t)
                     (let ((start (point))
                           (end (save-excursion (org-end-of-subtree t t) (point))))
                       (emacs-anki--org-import-unescape-leading-stars
                        (string-trim-right (buffer-substring-no-properties start end)))))))
             (when (not (string-empty-p field))
               (push (cons field value) fields)))))
       nil 'tree)
      (nreverse fields))))

(defun emacs-anki--org-subtree-fields-heading-body (note-type)
  (save-excursion
    (org-back-to-heading t)
    (let* ((heading (string-trim (org-get-heading t t t t)))
           (body (emacs-anki--org-subtree-body-raw))
           fields)
      (if (emacs-anki--org-note-type-cloze-p note-type)
          (progn
            (push (cons "Text" body) fields)
            (unless (string-empty-p heading)
              (push (cons "Back Extra" heading) fields)))
        (push (cons "Front" heading) fields)
        (push (cons "Back" body) fields))
      (nreverse fields))))

(defun emacs-anki--org-media-cache-ensure ()
  (unless (hash-table-p emacs-anki--org-media-cache)
    (setq emacs-anki--org-media-cache (make-hash-table :test 'equal)))
  emacs-anki--org-media-cache)

(defun emacs-anki--org-file-extension (path)
  (downcase (or (file-name-extension (or path "")) "")))

(defun emacs-anki--org-image-extension-p (path)
  (member (emacs-anki--org-file-extension path)
          '("png" "jpg" "jpeg" "gif" "webp" "svg" "bmp")))

(defun emacs-anki--org-audio-extension-p (path)
  (member (emacs-anki--org-file-extension path)
          '("mp3" "wav" "ogg" "m4a" "flac" "aac" "opus" "oga")))

(defun emacs-anki--org-remote-link-p (target)
  (string-match-p "\\`\\(?:https?\\|data\\|mailto\\):" (or target "")))

(defun emacs-anki--org-attachment-link-p (target)
  (string-prefix-p "attachment:" (or target "")))

(defun emacs-anki--org-resolve-attachment-path (target)
  (let ((name (string-trim (substring (or target "") (length "attachment:")))))
    (when (and (not (string-empty-p name))
               (require 'org-attach nil t)
               (fboundp 'org-attach-expand))
      (condition-case nil
          (org-attach-expand name)
        (error nil)))))

(defun emacs-anki--org-resolve-media-path (target source-dir)
  (let ((value (string-trim (or target ""))))
    (cond
     ((or (string-empty-p value)
          (emacs-anki--org-remote-link-p value)
          (string-prefix-p "#" value))
      nil)
     ((emacs-anki--org-attachment-link-p value)
      (emacs-anki--org-resolve-attachment-path value))
     ((string-prefix-p "file://" value)
      (url-unhex-string (substring value (length "file://"))))
     ((string-prefix-p "file:" value)
      (expand-file-name (substring value (length "file:")) source-dir))
     ((file-name-absolute-p value) value)
     (t (expand-file-name value source-dir)))))

(defun emacs-anki--org-import-media-target (target source-dir)
  (let* ((path (emacs-anki--org-resolve-media-path target source-dir))
         (cache (emacs-anki--org-media-cache-ensure)))
    (when (and path (file-exists-p path))
      (or (gethash path cache)
          (let* ((result (emacs-anki--rpc "media_import" `((path . ,path)) 30))
                 (filename (alist-get 'filename result nil nil #'equal)))
            (puthash path filename cache)
            filename)))))

(defun emacs-anki--org-rewrite-html-media (html source-dir)
  (let ((value (or html ""))
        (start 0))
    (while (string-match "<img\\([^>]*\\)\\bsrc=[\"']\\([^\"']+\\)[\"']\\([^>]*\\)>" value start)
      (let* ((before (match-string 1 value))
             (src (match-string 2 value))
             (after (match-string 3 value))
             (filename (emacs-anki--org-import-media-target src source-dir)))
        (if filename
            (let ((replacement (format "<img%s src=\"%s\"%s>" before filename after)))
              (setq value (replace-match replacement t t value)
                    start (+ (match-beginning 0) (length replacement))))
          (setq start (match-end 0)))))
    (setq start 0)
    (while (string-match "<a\\b[^>]*href=[\"']\\([^\"']+\\)[\"'][^>]*>\\([^<]*\\)</a>" value start)
      (let* ((href (match-string 1 value))
             (filename (emacs-anki--org-import-media-target href source-dir)))
        (if (and filename (emacs-anki--org-audio-extension-p filename))
            (let ((replacement (format "[sound:%s]" filename)))
              (setq value (replace-match replacement t t value)
                    start (+ (match-beginning 0) (length replacement))))
          (setq start (match-end 0)))))
    value))

(defun emacs-anki--org-htmlize-candidate-files ()
  (let* ((straight-roots
          '(
            "~/.config/emacs/.local/straight"
            "~/.config/doom/.local/straight"
            "~/.emacs.d/.local/straight"))
         (elpa-roots
          '(
            "~/.config/emacs/elpa"
            "~/.emacs.d/elpa"))
         (roots
          (delete-dups
           (append (mapcar #'expand-file-name emacs-anki-org-htmlize-search-paths)
                   (mapcar #'expand-file-name straight-roots)
                   (mapcar #'expand-file-name elpa-roots))))
         files)
    (dolist (root roots)
      (when (file-directory-p root)
        (let ((direct (expand-file-name "htmlize.el" root))
              (nested (expand-file-name "htmlize/htmlize.el" root))
              (repo (expand-file-name "repos/htmlize/htmlize.el" root)))
          (when (file-exists-p direct)
            (push direct files))
          (when (file-exists-p nested)
            (push nested files))
          (when (file-exists-p repo)
            (push repo files)))
        (dolist (build (directory-files root t "\\`build-[^./]+\\'" t))
          (let ((build-file (expand-file-name "htmlize/htmlize.el" build)))
            (when (file-exists-p build-file)
              (push build-file files))))
        (dolist (pkg (directory-files root t "\\`htmlize-[0-9].*\\'" t))
          (let ((pkg-file (expand-file-name "htmlize.el" pkg)))
            (when (file-exists-p pkg-file)
              (push pkg-file files))))))
    (delete-dups (nreverse files))))

(defun emacs-anki--ensure-htmlize ()
  (or emacs-anki--org-htmlize-available
      (setq emacs-anki--org-htmlize-available
            (or (require 'htmlize nil t)
                (catch 'loaded
                  (dolist (file (emacs-anki--org-htmlize-candidate-files))
                    (let ((dir (file-name-directory file)))
                      (when (and dir (file-directory-p dir))
                        (add-to-list 'load-path dir)
                        (when (require 'htmlize nil t)
                          (throw 'loaded t)))))
                  nil)))))

(defun emacs-anki--org-export-string-html (text)
  (require 'ox)
  (require 'ox-html)
  (let ((org-html-htmlize-output-type
         (if (and emacs-anki-org-fontify-src-blocks
                  emacs-anki-org-src-htmlize-output-type
                  (emacs-anki--ensure-htmlize))
             emacs-anki-org-src-htmlize-output-type
           nil)))
    (org-export-string-as
     (or text "")
     'html
     t
     '(:with-toc nil
       :with-tags nil
       :with-priority nil
       :section-numbers nil
       :html-preamble nil
       :html-postamble nil))))

(defun emacs-anki--org-cloze-next-index (used)
  (let ((index 1))
    (while (gethash index used)
      (setq index (1+ index)))
    (puthash index t used)
    index))

(defun emacs-anki--org-cloze-collect-explicit-indices (text)
  (let ((used (make-hash-table :test 'eql))
        (start 0))
    (while (and text
                (string-match "{{\\([^{}]+\\)}}" text start))
      (let* ((end (match-end 0))
             (token (string-trim (or (match-string 1 text) "")))
             (idx
              (cond
               ((string-match "\\`c\\([0-9]+\\)::" token)
                (string-to-number (match-string 1 token)))
               ((string-match "\\`\\([0-9]+\\)::" token)
                (string-to-number (match-string 1 token)))
               (t nil))))
        (when (and idx (> idx 0))
          (puthash idx t used))
        (setq start end)))
    used))

(defun emacs-anki--org-cloze-normalize-token (token used)
  (cond
   ((or (null token) (string-empty-p token)) nil)
   ((string-match "\\`c\\([0-9]+\\)::\\(.+\\)\\'" token)
    (let ((index (string-to-number (match-string 1 token)))
          (content (match-string 2 token)))
      (puthash index t used)
      (format "{{c%d::%s}}" index content)))
   ((string-match "\\`\\([0-9]+\\)::\\(.+\\)\\'" token)
    (let ((index (string-to-number (match-string 1 token)))
          (content (match-string 2 token)))
      (puthash index t used)
      (format "{{c%d::%s}}" index content)))
   ((string-match "::" token)
    (let* ((separator (match-beginning 0))
           (term (string-trim (substring token 0 separator)))
           (hint (string-trim (substring token (+ separator 2))))
           (index (emacs-anki--org-cloze-next-index used)))
      (if (or (string-empty-p term) (string-empty-p hint))
          nil
        (format "{{c%d::%s::%s}}" index term hint))))
   (t
    (let ((content (string-trim token)))
      (if (string-empty-p content)
          nil
        (let ((index (emacs-anki--org-cloze-next-index used)))
          (format "{{c%d::%s}}" index content)))))))

(defun emacs-anki--org-cloze-normalize-text (text)
  (if (or (null text) (string-empty-p text))
      (cons text 0)
    (let ((value text)
          (used (emacs-anki--org-cloze-collect-explicit-indices text))
          (start 0)
          (pieces nil)
          (max-index 0))
      (while (string-match "{{\\([^{}]+\\)}}" value start)
        (let* ((beg (match-beginning 0))
               (end (match-end 0))
               (token (string-trim (or (match-string 1 value) "")))
               (replacement (emacs-anki--org-cloze-normalize-token token used)))
          (push (substring value start beg) pieces)
          (push (or replacement (match-string 0 value)) pieces)
          (setq start end)))
      (push (substring value start) pieces)
      (setq value (apply #'concat (nreverse pieces)))
      (maphash (lambda (k _v)
                 (setq max-index (max max-index k)))
               used)
      (cons value max-index))))

(defun emacs-anki--org-cloze-target-field-p (name style)
  (or (equal name "Text")
      (and (eq style 'field-headings) (equal name "Front"))))

(defun emacs-anki--org-field-merge-primary-with-body (primary body)
  (let ((left (string-trim (or primary "")))
        (right (string-trim (or body ""))))
    (cond
     ((and (string-empty-p left) (string-empty-p right)) "")
     ((string-empty-p left) right)
     ((string-empty-p right) left)
     (t (concat left "\n" right)))))

(defun emacs-anki--org-inline-card-delimiter-match (value)
  (when value
    (let* ((tokens '("<<1." "<>1." ">>1." ">>A)" "<<<" "<><" ">>>" "==" "<<" "<>" "><" ">>"))
           (pattern (concat "\\`\\(.*?\\)\\s-*\\(" (regexp-opt tokens) "\\)\\s-*\\(.*\\)\\'")))
      (when (string-match pattern value)
        (list (string-trim (match-string 1 value))
              (match-string 2 value)
              (string-trim (match-string 3 value)))))))

(defun emacs-anki--org-apply-inline-card-syntax (fields note-type)
  (if (or (not emacs-anki-org-enable-inline-card-syntax)
          (emacs-anki--org-note-type-cloze-p note-type))
      fields
    (let* ((front (alist-get "Front" fields nil nil #'equal))
           (back (alist-get "Back" fields nil nil #'equal))
           (match (emacs-anki--org-inline-card-delimiter-match front)))
      (if (null match)
          fields
        (pcase-let* ((`(,lhs ,token ,rhs) match)
                     (reverse-token (member token '("<<" "<<<" "<<1.")))
                     (forward-text (emacs-anki--org-field-merge-primary-with-body rhs back))
                     (reverse-text (emacs-anki--org-field-merge-primary-with-body lhs ""))
                     (new-front (if reverse-token
                                    (if (string-empty-p forward-text) rhs forward-text)
                                  lhs))
                     (new-back (if reverse-token
                                   reverse-text
                                 (if (string-empty-p forward-text)
                                     back
                                   forward-text))))
          (mapcar (lambda (field)
                    (pcase (car field)
                      ("Front" (cons "Front" (or new-front "")))
                      ("Back" (cons "Back" (or new-back "")))
                      (_ field)))
                  fields))))))

(defun emacs-anki--org-cloze-transform-emphasis (text &optional start-index)
  (if (or (null emacs-anki-org-cloze-emphasis-markers)
          (null text)
          (string-empty-p text))
      (cons text (or start-index 0))
    (let ((value text)
          (counter (or start-index 0)))
      (dolist (marker emacs-anki-org-cloze-emphasis-markers)
        (let* ((delim (regexp-quote (char-to-string marker)))
               (pattern (format "%s\\([^%s]+\\)%s" delim delim delim))
               (start 0))
          (while (string-match pattern value start)
            (let ((content (string-trim (or (match-string 1 value) ""))))
              (if (string-empty-p content)
                  (setq start (match-end 0))
                (setq counter (1+ counter))
                (let ((replacement (format "{{c%d::%s}}" counter content)))
                  (setq value (replace-match replacement t t value)
                        start (+ (match-beginning 0) (length replacement)))))))))
      (cons value counter))))

(defun emacs-anki--org-normalize-fields (fields note-type source-dir export-html style)
  (let ((cloze-counter 0)
        (fields (emacs-anki--org-apply-inline-card-syntax fields note-type))
        normalized)
    (dolist (field fields)
      (let* ((name (car field))
             (value (or (cdr field) ""))
             (value
              (if (and (emacs-anki--org-note-type-cloze-p note-type)
                       (emacs-anki--org-cloze-target-field-p name style))
                  (pcase-let ((`(,converted . ,next-counter)
                               (emacs-anki--org-cloze-normalize-text value)))
                    (setq cloze-counter (max cloze-counter next-counter))
                    converted)
                value))
             (value
              (if (and (emacs-anki--org-note-type-cloze-p note-type)
                       (eq emacs-anki-org-cloze-syntax-style 'emphasis)
                       (emacs-anki--org-cloze-target-field-p name style))
                   (pcase-let ((`(,converted . ,next-counter)
                                (emacs-anki--org-cloze-transform-emphasis value cloze-counter)))
                     (setq cloze-counter next-counter)
                    converted)
                value))
             (value
              (if export-html
                  ;; VALUE here is plain field text (any escape import wrote
                  ;; for a leading `*' was already undone reading it back,
                  ;; see `emacs-anki--org-subtree-fields-field-headings').
                  ;; Org's own HTML exporter reads an unescaped leading `*'
                  ;; as a real headline the same way the buffer's own
                  ;; outline scan does, turning plain field text into a
                  ;; heading in the pushed HTML (CRITICAL-2); re-escaping
                  ;; just for the export call, then stripping the marker
                  ;; back out of the result, keeps the exported HTML a
                  ;; faithful rendering of the plain text instead.
                  (emacs-anki--org-rewrite-html-media
                   (emacs-anki--org-import-strip-leading-star-marker
                    (emacs-anki--org-export-string-html
                     (emacs-anki--org-import-escape-leading-stars value)))
                   source-dir)
                value)))
        (push (cons name value) normalized)))
    (nreverse normalized)))

(defun emacs-anki--org-ensure-context ()
  (require 'org)
  (unless (derived-mode-p 'org-mode)
    (user-error "This command requires org-mode buffer")))

(defun emacs-anki--org-default-note-type-for-style (style)
  (pcase style
    ('ovcloze emacs-anki-org-ovcloze-note-type)
    ('overlapper emacs-anki-org-overlapper-note-type)
    ('lpcg emacs-anki-org-lpcg-note-type)
    ('mchoice emacs-anki-org-mchoice-note-type)
    ('image-occlusion (if (eq emacs-anki-io-default-format 'ioe)
                          "Image Occlusion Enhanced"
                        "Image Occlusion"))
    ('palace emacs-anki-palace-note-type)
    (_ "")))

(defun emacs-anki--org-note-type-spec-for-style (style note-type)
  (pcase style
    ('ovcloze
     (emacs-anki-ovcloze-note-type-spec note-type))
    ('overlapper
     (emacs-anki-cloze-overlapper-note-type-spec note-type))
    ('lpcg
     (emacs-anki-lpcg-note-type-spec note-type))
    ('mchoice
     (emacs-anki-mchoice-note-type-spec note-type))
    ('image-occlusion
     (emacs-anki-io-note-type-spec emacs-anki-io-default-format note-type))
    ('palace
     (emacs-anki-palace-note-type-spec note-type))
    (_ nil)))

(defun emacs-anki--org-subtree-note-spec (&optional allow-empty)
  (save-excursion
    (org-back-to-heading t)
    (let* ((deck (string-trim (or (org-entry-get (point) "ANKI_DECK" t)
                                   emacs-anki-org-default-deck
                                   "")))
            (note-type-entry (string-trim (or (org-entry-get (point) "ANKI_NOTE_TYPE" t) "")))
            (tags (emacs-anki--org-note-tags (org-entry-get (point) "ANKI_TAGS" t)))
            (style (emacs-anki--org-style-from-entry))
            (default-note-type (emacs-anki--org-default-note-type-for-style style))
            ;; A palace is always the palace note type: an inherited
            ;; ANKI_NOTE_TYPE would add the palace fields to that type, and
            ;; `emacs-anki-palace-open' searches this one only.
            (note-type (if (or (eq style 'palace)
                               (string-empty-p note-type-entry))
                           default-note-type
                         note-type-entry))
            (export-html (and (emacs-anki--org-field-format-enabled-p)
                              (not (memq style '(ovcloze mchoice image-occlusion palace)))))
            (source-dir (file-name-directory (or (buffer-file-name) default-directory)))
            (overlap-settings (and (memq style '(ovcloze overlapper lpcg))
                                   (emacs-anki--org-overlap-settings-from-entry)))
            (style-result
             (pcase style
               ('ovcloze (emacs-anki--org-subtree-fields-ovcloze overlap-settings))
               ('overlapper (emacs-anki--org-subtree-fields-overlapper overlap-settings))
               ('lpcg (emacs-anki--org-subtree-fields-lpcg overlap-settings))
               ('mchoice (emacs-anki--org-subtree-fields-mchoice))
               ('image-occlusion
                (require 'emacs-anki-image-occlusion)
                (emacs-anki-io--org-subtree-fields))
               ('palace (emacs-anki-palace--org-subtree-fields allow-empty))
               (_ nil)))
            (resolved-overlap-settings (and style-result
                                            (plist-get style-result :settings)))
             (fields
              (pcase style
                ('field-headings (emacs-anki--org-subtree-fields-field-headings))
                ('heading-body (emacs-anki--org-subtree-fields-heading-body note-type))
                ('ovcloze (plist-get style-result :fields))
                ('overlapper (plist-get style-result :fields))
                ('lpcg (plist-get style-result :fields))
                ('mchoice (plist-get style-result :fields))
                ('image-occlusion (plist-get style-result :fields))
                ('palace (plist-get style-result :fields))
                (_ (user-error "Unsupported org note style: %s" style))))
             (note-type-spec (and (memq style '(ovcloze overlapper lpcg mchoice image-occlusion palace))
                                  (emacs-anki--org-note-type-spec-for-style style note-type)))
             (spec nil))
      (when (and (not (eq style 'palace))
                 (equal note-type emacs-anki-palace-note-type))
        (user-error "%S names the %s note type; its notes are made from a heading with ANKI_STYLE: palace"
                    (org-get-heading t t t t) note-type))
      (when (and fields
                 (memq style '(ovcloze overlapper))
                 (not (emacs-anki--org-note-type-cloze-p note-type)))
        (if allow-empty
            (setq fields nil)
          (user-error "%s style requires Cloze note type" (emacs-anki--org-style-name style))))
      (when (string-empty-p deck)
        (if allow-empty
            (setq fields nil)
          (user-error "Missing ANKI_DECK property and default deck is empty")))
      (when (null fields)
        (unless allow-empty
          (if (eq style 'heading-body)
              (user-error "No Anki content found in subtree for heading-body style")
            (user-error "No Anki fields found in subtree (add child headings like Front/Back)"))))
      (when fields
        (setq fields (emacs-anki--org-normalize-fields fields note-type source-dir export-html style)))
      (when fields
        (setq spec `((deck . ,deck)
                      (fields . ,fields)
                      (style . ,(emacs-anki--org-style-name style))))
        (when-let* ((extra (and (eq style 'lpcg)
                                (plist-get style-result :extra-line-fields))))
          (setq spec (append spec
                             `((extraLineFields
                                . ,(mapcar (lambda (line-fields)
                                             (emacs-anki--org-normalize-fields
                                              line-fields note-type source-dir
                                              export-html style))
                                           extra))))))
        (when (memq style '(ovcloze overlapper lpcg))
          (setq spec (append spec `((overlapSettings . ,resolved-overlap-settings)))))
        (unless (string-empty-p note-type)
          (setq spec (append spec `((noteType . ,note-type)))))
        (when note-type-spec
          (setq spec (append spec `((noteTypeSpec . ,note-type-spec)))))
        (when tags
          (setq spec (append spec `((tags . ,tags))))))
      spec)))

(defun emacs-anki--org-collect-note-specs (&optional scope)
  (emacs-anki--org-ensure-context)
  (let (notes)
    (save-excursion
      (save-restriction
        (widen)
        (pcase scope
          ('subtree
           (let ((spec (emacs-anki--org-subtree-note-spec nil)))
             (when spec
               (dolist (line-spec (emacs-anki--org-expand-line-specs spec))
                 (push line-spec notes)))))
          (_
           ;; MAJOR-R7-7: see `emacs-anki--org-import-build-note-index'.
           (org-element-cache-reset)
           (org-map-entries
            (lambda ()
              (let ((spec (emacs-anki--org-skipping-non-notes
                           (lambda () (emacs-anki--org-subtree-note-spec t)))))
                (when spec
                  (dolist (line-spec (emacs-anki--org-expand-line-specs spec))
                    (push line-spec notes)))))
             nil
             nil)))))
    (when (seq-find (lambda (spec)
                      (equal (alist-get 'style spec nil nil #'equal) "palace"))
                    notes)
      (user-error "Palaces are created with `emacs-anki-org-sync-buffer', which records each locus's note id; pushing twice would duplicate every locus"))
    (nreverse notes)))

(defun emacs-anki--org-skipping-non-notes (collect)
  "Return what COLLECT returns for the heading at point, or nil on error.
A heading that cannot become a note is passed over when walking a buffer,
except inside a palace: a palace is one walk, so leaving out a refused locus
would create it with a place missing, and the refusal is signalled instead.
A heading outside palace style that names the palace note type is signalled
too, so the note it holds is not left out without a word, and so is an
occlusion heading -- one naming its image -- that cannot be exported.  So is
an LPCG heading of several lines, which sync would otherwise reduce to its
first line's note."
  (condition-case err
      (funcall collect)
    (error
     (if (or (eq (car err) 'emacs-anki-lpcg-sync-unsupported)
             (emacs-anki-palace--org-within-palace-p)
             (equal (string-trim (or (org-entry-get (point) "ANKI_NOTE_TYPE" t) ""))
                    emacs-anki-palace-note-type)
             (org-entry-get (point) "ANKI_IO_IMAGE"))
         (signal (car err) (cdr err))
       nil))))

(defun emacs-anki--org-strip-note-type-spec (spec)
  (assq-delete-all 'noteTypeSpec (copy-alist spec)))

(defun emacs-anki--org-ensure-note-type-specs (notes)
  "Ensure all unique noteTypeSpec in NOTES are provisioned via the bridge.
Calls note_type_ensure RPC once per unique note type name."
  (let ((seen (make-hash-table :test 'equal)))
    (dolist (note notes)
      (let* ((spec (alist-get 'noteTypeSpec note nil nil #'equal))
             (name (and spec (alist-get 'name spec nil nil #'equal))))
        (when (and name (not (gethash name seen)))
          (puthash name t seen)
          (emacs-anki--rpc "note_type_ensure" `((spec . ,spec)) 30))))))

(defun emacs-anki--org-prepare-note-specs-for-create (notes &optional _ensured-cache)
  (emacs-anki--org-ensure-note-type-specs notes)
  ;; Filter out IO-handled specs (IOE path already created notes via RPC)
  (mapcar #'emacs-anki--org-strip-note-type-spec
          (cl-remove-if (lambda (spec)
                          (assoc "_io_handled"
                                 (alist-get 'fields spec nil nil #'equal)))
                        notes)))

(defun emacs-anki--org-create-notes-individually (notes)
  (let ((created 0)
        (failed 0)
        errors)
    (dolist (note notes)
      (condition-case err
          (progn
            (emacs-anki--rpc "note_create" note 120)
            (setq created (1+ created)))
        (error
         (setq failed (1+ failed)
               errors (append errors
                              (list (list (cons 'error (error-message-string err)))))))))
    `((count . ,created)
      (failed . ,failed)
      (errors . ,errors))))

(defun emacs-anki--org-create-buffer ()
  (get-buffer-create "*emacs-anki-org-create*"))

(defun emacs-anki--org-create-log (format-string &rest args)
  (with-current-buffer (emacs-anki--org-create-buffer)
    (let ((inhibit-read-only t))
      (goto-char (point-max))
      (insert (apply #'format format-string args) "\n"))))

(defun emacs-anki--org-create-cancel-timer ()
  (when (timerp emacs-anki--org-create-timer)
    (cancel-timer emacs-anki--org-create-timer))
  (setq emacs-anki--org-create-timer nil))

(defun emacs-anki--org-create-pop-chunk (notes chunk-size)
  (let ((remaining notes)
        (count 0)
        chunk)
    (while (and remaining (< count (max 1 chunk-size)))
      (push (car remaining) chunk)
      (setq remaining (cdr remaining)
            count (1+ count)))
    (cons (nreverse chunk) remaining)))

(defun emacs-anki--org-create-finish ()
  (let* ((job emacs-anki--org-create-job)
         (created (or (plist-get job :created) 0))
         (failed (or (plist-get job :failed) 0))
         (elapsed (if (plist-get job :started-at)
                      (- (float-time) (plist-get job :started-at))
                    0.0)))
    (emacs-anki--org-create-cancel-timer)
    (setq emacs-anki--org-create-job nil)
    (setq emacs-anki--org-media-cache nil)
    (when (> created 0)
      (emacs-anki--mark-dirty 'org-create))
    (emacs-anki--org-create-log "Finished: created=%d failed=%d elapsed=%.2fs" created failed elapsed)
    (with-current-buffer (emacs-anki--org-create-buffer)
      (emacs-anki--finalize-special-buffer))
    (display-buffer (emacs-anki--org-create-buffer))
    (message "Org->Anki finished: %d created, %d failed" created failed)))

(defun emacs-anki--org-create-schedule-next ()
  (emacs-anki--org-create-cancel-timer)
  (setq emacs-anki--org-create-timer
        (run-at-time 0 nil #'emacs-anki--org-create-process-next)))

(defun emacs-anki--org-create-process-next ()
  (let* ((job emacs-anki--org-create-job)
         (notes (plist-get job :notes)))
    (if (null notes)
        (emacs-anki--org-create-finish)
      (let* ((split (emacs-anki--org-create-pop-chunk notes emacs-anki-org-create-chunk-size))
             (chunk (car split))
             (prepared-chunk (emacs-anki--org-prepare-note-specs-for-create chunk))
             (remaining (cdr split))
             (created (or (plist-get job :created) 0))
             (failed (or (plist-get job :failed) 0))
             (errors (or (plist-get job :errors) nil)))
        (condition-case err
            (let* ((response (emacs-anki--rpc "notes_create_batch"
                                              `((notes . ,prepared-chunk)
                                                (continueOnError . t))
                                              120))
                   (count (or (alist-get 'count response nil nil #'equal) 0))
                   (failed-count (or (alist-get 'failed response nil nil #'equal) 0))
                   (batch-errors (or (alist-get 'errors response nil nil #'equal) nil)))
              (setq created (+ created count)
                    failed (+ failed failed-count)
                    errors (append errors batch-errors))
              (emacs-anki--org-create-log
               "[%s] batch created=%d failed=%d remaining=%d"
               (format-time-string "%T")
               count
               failed-count
               (length remaining)))
          (error
           (let* ((fallback (emacs-anki--org-create-notes-individually prepared-chunk))
                  (count (or (alist-get 'count fallback nil nil #'equal) 0))
                  (failed-count (or (alist-get 'failed fallback nil nil #'equal) 0))
                  (fallback-errors (or (alist-get 'errors fallback nil nil #'equal) nil)))
             (setq created (+ created count)
                   failed (+ failed failed-count)
                   errors (append errors
                                  (list (list (cons 'error (error-message-string err))))
                                  fallback-errors))
            (emacs-anki--org-create-log
             "[%s] batch timeout/error, fallback note_create used: created=%d failed=%d remaining=%d (%s)"
             (format-time-string "%T")
             count
             failed-count
             (length remaining)
             (error-message-string err))))
        (setq job (plist-put job :notes remaining))
        (setq job (plist-put job :created created))
        (setq job (plist-put job :failed failed))
        (setq job (plist-put job :errors errors))
        (setq emacs-anki--org-create-job job)
        (if remaining
            (emacs-anki--org-create-schedule-next)
          (emacs-anki--org-create-finish)))))))

(defun emacs-anki--org-create-start (notes)
  (when emacs-anki--org-create-job
    (user-error "Org->Anki job already running"))
  (unless (and (listp notes) notes)
    (user-error "No notes to create"))
  (setq emacs-anki--org-create-job
        (list :notes notes
              :created 0
              :failed 0
              :errors nil
              :started-at (float-time)))
  (setq emacs-anki--org-media-cache (make-hash-table :test 'equal))
  (with-current-buffer (emacs-anki--org-create-buffer)
    (read-only-mode -1)
    (erase-buffer)
    (insert (format "Started org->anki async create at %s\n" (format-time-string "%F %T")))
    (insert (format "Total notes: %d\n" (length notes)))
    (insert (format "Chunk size : %d\n\n" (max 1 emacs-anki-org-create-chunk-size))))
  (display-buffer (emacs-anki--org-create-buffer))
  (emacs-anki--org-create-schedule-next)
  (message "Started org->anki async create: %d notes" (length notes)))

(defun emacs-anki-org-push-subtree (&optional async)
  "Create one Anki note from current org subtree.
With prefix ASYNC, queue it in async chunk worker.
An LPCG subtree makes a note per line and is always pushed synchronously,
because the ids of those notes are written back to it."
  (interactive "P")
  (let* ((emacs-anki--org-media-cache (make-hash-table :test 'equal))
         (specs (emacs-anki--org-collect-note-specs 'subtree))
         (spec (car specs)))
    ;; Skip RPC if IO already handled creation (IOE path)
    (cond
     ((assoc "_io_handled" (alist-get 'fields spec nil nil #'equal))
      (emacs-anki--mark-dirty 'org-create)
      (message "Image Occlusion Enhanced notes created via IO pipeline"))
     ((equal (alist-get 'style spec nil nil #'equal) "lpcg")
      (emacs-anki--org-push-line-notes specs))
     (t
      (if async
          (emacs-anki--org-create-start (list spec))
        (let* ((prepared (car (emacs-anki--org-prepare-note-specs-for-create (list spec))))
               (result (emacs-anki--rpc "note_create" prepared 60))
               (note-id (alist-get 'noteId result nil nil #'equal)))
          (when (and note-id (numberp note-id) (> note-id 0))
            (org-entry-put (point) "ANKI_NOTE_ID" (number-to-string note-id)))
          (emacs-anki--mark-dirty 'org-create)
          (message "Created note %s (%s cards)"
                   note-id
                   (alist-get 'cardsCreated result nil nil #'equal))))))))

(defun emacs-anki-org-push-buffer (&optional async)
  "Create Anki notes from all note-like headings in current org buffer.
With prefix ASYNC, process notes in async chunk batches."
  (interactive "P")
  (let ((emacs-anki--org-media-cache (make-hash-table :test 'equal))
        (notes (emacs-anki--org-collect-note-specs 'file)))
    (unless notes
      (user-error "No Anki note subtrees found in this buffer"))
    (if async
        (emacs-anki--org-create-start notes)
      (let* ((prepared-notes (emacs-anki--org-prepare-note-specs-for-create notes))
             (response (condition-case _
                           (emacs-anki--rpc "notes_create_batch"
                                            `((notes . ,prepared-notes)
                                              (continueOnError . t))
                                            120)
                         (error
                          (emacs-anki--org-create-notes-individually prepared-notes))))
             (count (or (alist-get 'count response nil nil #'equal) 0))
             (failed (or (alist-get 'failed response nil nil #'equal) 0)))
        (when (> count 0)
          (emacs-anki--mark-dirty 'org-create))
        (message "Org->Anki done: created %d, failed %d" count failed)))))

(defun emacs-anki-org-push-buffer-async ()
  "Async convenience wrapper for `emacs-anki-org-push-buffer'."
  (interactive)
  (emacs-anki-org-push-buffer t))

(defun emacs-anki-org-set-style (style)
  "Set `ANKI_STYLE` property on current org subtree.
STYLE must be one of:
`field-headings`, `heading-body`, `ovcloze`, `overlapper`, `lpcg`,
`mchoice`, or `palace`."
  (interactive
   (list
    (intern
     (completing-read
      "Org note style: "
      '("field-headings" "heading-body" "ovcloze" "overlapper" "lpcg" "mchoice" "palace")
      nil t nil nil (symbol-name emacs-anki-org-note-style)))))
  (emacs-anki--org-ensure-context)
  (save-excursion
    (org-back-to-heading t)
    (org-entry-put
     (point)
     "ANKI_STYLE"
     (if (memq style '(field-headings heading-body ovcloze overlapper lpcg mchoice palace))
          (emacs-anki--org-style-name style)
        (user-error "Unsupported style: %s" style))))
  (message "Set ANKI_STYLE=%s" (symbol-name style)))

(defun emacs-anki--org-entry-note-id (raw)
  (let ((text (string-trim (or raw ""))))
    (when (and (not (string-empty-p text))
               (string-match-p "\\`[0-9]+\\'" text))
      (string-to-number text))))

(defun emacs-anki--org-subtree-entry (&optional allow-empty)
  (save-excursion
    (org-back-to-heading t)
    (let ((spec (emacs-anki--org-subtree-note-spec allow-empty)))
      (when (alist-get 'extraLineFields spec)
        (signal 'emacs-anki-lpcg-sync-unsupported
                (list (format "%S makes one note per line, and sync tracks one note id per heading; use `emacs-anki-org-push-subtree'"
                              (org-get-heading t t t t)))))
      (when spec
        (list :marker (point-marker)
              :heading (org-get-heading t t t t)
              ;; A locus owns its note id: inherited, one id above a palace
              ;; would make every locus overwrite the same note.
              :note-id (emacs-anki--org-entry-note-id
                        (org-entry-get (point) "ANKI_NOTE_ID"
                                       (not (equal (alist-get 'style spec nil nil #'equal)
                                                   "palace"))))
              :content-hash-current (emacs-anki--org-entry-content-hash (point))
              :content-hash-computed (emacs-anki--org-spec-content-hash spec)
              ;; The hash a later import will read this note's fields back
              ;; as, once pushed -- nil for a style import does not render
              ;; (see `emacs-anki--org-spec-import-hash'); CRITICAL-A.
              :import-hash-computed
              (emacs-anki--org-spec-import-hash
               spec (emacs-anki--org-import-style-from-choice
                     (alist-get 'style spec nil nil #'equal)))
              ;; A deterministic snapshot of this heading's own raw org
              ;; text, for `emacs-anki--org-sync-entry-still-there-p' to
              ;; compare against later: unlike :content-hash-computed (an
              ;; HTML-exported hash for detecting when fields need
              ;; pushing), this needs no re-export at apply time, so it is
              ;; immune to org-html export's per-call nondeterminism
              ;; (CRITICAL-3).
              :org-fingerprint-computed (emacs-anki--org-subtree-fingerprint)
              :spec spec)))))

(defun emacs-anki--org-collect-entries (&optional scope)
  (emacs-anki--org-ensure-context)
  (let (entries)
    (save-excursion
      (save-restriction
        (widen)
        (pcase scope
          ('subtree
           (let ((entry (emacs-anki--org-subtree-entry nil)))
             (when entry
               (push entry entries))))
          (_
           ;; MAJOR-R7-7: see `emacs-anki--org-import-build-note-index'.
           ;; MINOR (round 8): this scan never mutates the buffer between
           ;; notes (it only reads), so it can safely claim the reset for
           ;; its own run via `emacs-anki--org-batch-cache-reset-active'
           ;; instead of letting each note's own field reader invalidate
           ;; the cache this outer `org-map-entries' is itself relying on.
           (org-element-cache-reset)
           (let ((emacs-anki--org-batch-cache-reset-active t))
             (org-map-entries
              (lambda ()
                (let ((entry (emacs-anki--org-skipping-non-notes
                              (lambda () (emacs-anki--org-subtree-entry t)))))
                  (when entry
                    (push entry entries))))
              nil
              nil))))))
    (nreverse entries)))

(defun emacs-anki--org-sync-buffer ()
  (get-buffer-create "*emacs-anki-org-sync*"))

(defun emacs-anki--org-sync-log (format-string &rest args)
  (with-current-buffer (emacs-anki--org-sync-buffer)
    (let ((inhibit-read-only t))
      (goto-char (point-max))
      (insert (apply #'format format-string args) "\n"))))

(defun emacs-anki--org-set-note-id-at-marker (marker note-id)
  (when (and (markerp marker)
             (marker-buffer marker)
             (numberp note-id)
             (> note-id 0))
    (with-current-buffer (marker-buffer marker)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          (org-back-to-heading t)
          (org-entry-put (point) "ANKI_NOTE_ID" (number-to-string note-id)))))))

(defun emacs-anki--org-sync-partition-entries (entries)
  (let (create-entries update-entries)
    (dolist (entry entries)
      (if (plist-get entry :note-id)
          (push entry update-entries)
        (push entry create-entries)))
    (list (nreverse create-entries) (nreverse update-entries))))

(defun emacs-anki--org-sync-build-create-specs (entries)
  (mapcar (lambda (entry) (plist-get entry :spec)) entries))

(defun emacs-anki--org-sync-build-update-specs (entries)
  (mapcar
   (lambda (entry)
     (let* ((spec (plist-get entry :spec))
            (note-id (plist-get entry :note-id))
            (fields (alist-get 'fields spec nil nil #'equal))
            (tags (alist-get 'tags spec nil nil #'equal))
            (payload `((noteId . ,note-id)
                       (fields . ,fields))))
       (when tags
         (setq payload (append payload `((tags . ,tags)))))
       payload))
   entries))

(defun emacs-anki--org-sync-bootstrap-missing-fingerprint (entry)
  "Stamp ENTRY's collected fingerprint when sync is skipping its push and
the heading has no `emacs-anki--org-fingerprint-property' yet.

A note synced before that property existed (or whose property was
otherwise lost) has no baseline for
`emacs-anki--org-import-existing-heading-locally-edited-p' to compare
against; its fallback then compares hashes from two different push/import
representations (the same mismatch CRITICAL-A fixed for import's skip
check) and reads the note as locally edited forever, because a *skipped*
push never used to reach the code that would otherwise stamp one
(MAJOR-C, reviewer LEG1). Content unchanged enough for sync to skip
pushing is exactly the condition under which it is safe to adopt the
current org text as that baseline.

Does nothing when a fingerprint is already present, even a stale one: an
edit outside the pushed fields (a heading, a tag, an :ID:,
`org-indent-region') legitimately changes the fingerprint without
changing what sync would push, and overwriting it here on every skip
would silently erase the very protection that mismatch exists for
\(MAJOR-2, round 4\). That case is for
`emacs-anki-org-accept-local-state' to resolve explicitly instead."
  (let ((marker (plist-get entry :marker))
        (fingerprint (plist-get entry :org-fingerprint-computed)))
    (when (and (markerp marker) (marker-buffer marker) fingerprint
               (null (emacs-anki--org-entry-fingerprint marker)))
      (emacs-anki--org-set-raw-fingerprint-at-marker marker fingerprint))))

(defun emacs-anki--org-sync-select-update-entries (entries)
  (if (not emacs-anki-org-sync-update-changed-only)
      entries
    (seq-filter
     (lambda (entry)
       (let ((current-hash (plist-get entry :content-hash-current))
             (computed-hash (plist-get entry :content-hash-computed)))
         (if (or (null current-hash)
                 (null computed-hash)
                 (not (string= current-hash computed-hash)))
             t
           (emacs-anki--org-sync-bootstrap-missing-fingerprint entry)
           nil)))
     entries)))

(defun emacs-anki--org-sync-notes-info-fields (row)
  "Flatten ROW (one `notes_info' result row) FIELDS into an alist of
\(NAME . VALUE), ordered the same way `browser_card' already orders a
note's fields -- by the note type's own field order -- using the
`order' the bridge's `notes_info' names explicitly on each entry,
instead of relying on JSON object key order surviving the round trip."
  (mapcar #'cdr
          (sort (mapcar (lambda (pair)
                           (cons (or (alist-get 'order (cdr pair) nil nil #'equal) 0)
                                 (cons (symbol-name (car pair))
                                       (alist-get 'value (cdr pair) nil nil #'equal))))
                         (alist-get 'fields row nil nil #'equal))
                (lambda (a b) (< (car a) (car b))))))

(defun emacs-anki--org-sync-batch-fetch-import-hashes (requests)
  "REQUESTS is a list of (NOTE-ID . STYLE) pairs (duplicate NOTE-IDs
allowed). Return a hash table mapping each distinct, resolvable
NOTE-ID to the `ANKI_IMPORT_HASH' a fresh re-fetch computes for it --
the same value `emacs-anki--org-sync-fetch-import-hash' would return
for that NOTE-ID one at a time -- but for every NOTE-ID in REQUESTS
combined into ONE `browser_search' and ONE `notes_info' round trip,
instead of two RPCs per NOTE-ID (MAJOR-R7-3, round 7: the M6 pre-check
before a push and the CRITICAL-1 real-hash stamp after one each made
this same round trip per note, so a chunk of N notes needing either
cost 4N RPCs total, growing linearly with the chunk size instead of
staying flat).

`browser_search' with a single combined `nid:A OR nid:B OR ...' query
gives every requested note's DECK (a card-level property `notes_info'
does not return, since a note can have more than one card); `notes_info'
gives fields/tags/note-type for every requested id in one call, answering
`{}' at a missing id's position rather than shifting later ids out of
position (see `notes_info' in scripts/emacs_anki_bridge.py). A NOTE-ID
this call cannot resolve (deleted, or genuinely absent from either
response) is simply left out of the result, the same as
`emacs-anki--org-sync-fetch-import-hash' returning nil for it."
  (let ((hashes (make-hash-table :test 'eql))
        (ids (delete-dups (mapcar #'car requests))))
    (when ids
      (condition-case err
          (let* ((query (mapconcat (lambda (id) (format "nid:%d" id)) ids " OR "))
                 (initial-limit (length ids))
                 (search (emacs-anki--rpc "browser_search"
                                          `((query . ,query) (limit . ,initial-limit))
                                          20))
                 (total (or (alist-get 'total search nil nil #'equal) 0))
                 ;; CRITICAL-R8-2: `browser_search' slices by CARD, not by
                 ;; note (`scripts/emacs_anki_bridge.py's `find_cards'), so
                 ;; `limit . (length ids)' under-fetches whenever a note in
                 ;; this batch has more than one card -- a later note then
                 ;; silently falls off the slice instead of resolving.
                 ;; `total' reports the true pre-slice card count
                 ;; regardless of LIMIT; when it exceeds what was just
                 ;; requested, one more round trip asking for exactly that
                 ;; many rows is guaranteed to cover every matching card.
                 (search (if (> total initial-limit)
                             (emacs-anki--rpc "browser_search"
                                              `((query . ,query) (limit . ,total))
                                              20)
                           search))
                 (rows (alist-get 'rows search nil nil #'equal))
                 (deck-by-id (make-hash-table :test 'eql))
                 (info (emacs-anki--rpc "notes_info" `((notes . ,ids)) 20))
                 (row-by-id (make-hash-table :test 'eql)))
            (dolist (row rows)
              (let ((nid (alist-get 'noteId row nil nil #'equal)))
                (when (and nid (not (gethash nid deck-by-id)))
                  (puthash nid (alist-get 'deck row nil nil #'equal) deck-by-id))))
            ;; MINOR (round 8): parallel `for' clauses stop silently at
            ;; whichever list is shorter, dropping every id past that
            ;; point from ROW-BY-ID with no signal -- a real bridge always
            ;; answers `notes_info' with one row per requested id (see
            ;; this function's own docstring), so a mismatch means the
            ;; backend did not honor that contract.
            (unless (= (length ids) (length info))
              (message "emacs-anki: notes_info returned %d row(s) for %d requested id(s)"
                       (length info) (length ids)))
            (cl-loop for id in ids
                     for note-row in info
                     do (when (and note-row (alist-get 'noteId note-row nil nil #'equal))
                          (puthash id note-row row-by-id)))
            (dolist (request requests)
              (let ((note-id (car request))
                    (style (cdr request)))
                (when (and (memq style '(field-headings heading-body))
                           (not (gethash note-id hashes)))
                  (let ((deck (gethash note-id deck-by-id))
                        (row (gethash note-id row-by-id)))
                    (when (and deck row)
                      (let* ((card `((noteId . ,note-id)
                                     (deck . ,deck)
                                     (noteType . ,(alist-get 'modelName row nil nil #'equal))
                                     (tags . ,(alist-get 'tags row nil nil #'equal))
                                     (fields . ,(emacs-anki--org-sync-notes-info-fields row))))
                             (hash (emacs-anki--org-import-note-hash card style nil)))
                        (when hash (puthash note-id hash hashes)))))))))
        ;; MINOR (round 8): this used to be a bare `(error nil)' -- one
        ;; bad id invalidated the ENTIRE batch's re-fetch (every caller
        ;; sees PREFETCHED as simply empty) with no way to tell "nothing
        ;; needed re-fetching" from "the re-fetch itself failed".
        (error (message "emacs-anki: batch import-hash prefetch failed: %s"
                        (error-message-string err))
               nil)))
    hashes))

(defun emacs-anki--org-sync-entry-anki-conflict-reason (entry prefetched)
  "Return why ENTRY -- already selected for update, meaning its org text
has changed since the last agreed push -- must not be pushed because
Anki's own side cannot be confirmed unchanged, or nil when it can be
pushed.  One of three symbols when refusing:

`anki-edited' -- ENTRY's fresh re-fetched hash, looked up in PREFETCHED
\(a hash table `emacs-anki--org-sync-batch-fetch-import-hashes' already
built for every candidate entry in this sync's batch, MAJOR-R7-3, round
7\), disagrees with its stored `ANKI_IMPORT_HASH', the baseline sync or
import last agreed Anki held: Anki's fields really did change since --
the \"both sides edited\" case the decision table lacked a row for (M6,
round 6).

`unresolved' -- ENTRY has both a stored baseline and a `:note-id' --
meaning this check WAS asked to verify it -- but PREFETCHED has no
entry for it: the re-fetch could not confirm Anki's current fields
either way (the whole prefetch round trip failing, transiently or
otherwise, or the note no longer resolving at all -- deleted in Anki,
MINOR round 9, probe-r9.el scenario G).  CRITICAL-R8-2 (round 8) made
this fail SAFE (refuse) rather than fail open, and it still does; what
MAJOR-R9-2 (round 9) changes is that a caller now learns this is the
unconfirmed case, not a confirmed one, because treating the two the
same led `emacs-anki--org-sync-conflict-message' to recommend
`emacs-anki-org-accept-local-state' as though Anki definitely had not
also changed -- which, the moment it coincides with a real simultaneous
Anki-side edit, turns that recommendation into exactly the silent
overwrite M6 exists to refuse (reviewer probe D).

`untagged-legacy' -- ENTRY's stored `ANKI_IMPORT_HASH' is PRESENT but
untagged (a pre-v2 legacy baseline,
`emacs-anki--org-entry-import-hash-present-untagged-p').
`emacs-anki--org-entry-import-hash' reads it as `stored' = nil, which
would otherwise be indistinguishable from \"no baseline was ever
recorded\" (MAJOR-R8-3, round 8) -- so a note migrating through the v2
hash-version upgrade window, edited on BOTH sides, would skip this
check entirely and lose its Anki-side edit silently.  An untagged
baseline cannot be compared to a fresh hash either way (that mismatch
is exactly what versioning exists to avoid), so the only safe answer is
unknown -> refuse; it costs the note one manual
`emacs-anki-org-accept-local-state'/`emacs-anki-org-force-import-note-
at-point' resolution during the migration window, not a silent loss.

With no baseline to compare against at all (no `ANKI_NOTE_ID' or no
stored `ANKI_IMPORT_HASH' yet) this returns nil: pushing is not
knowingly overwriting anything this check has a baseline for."
  (let* ((marker (plist-get entry :marker))
         (note-id (plist-get entry :note-id))
         (stored (and marker (marker-buffer marker)
                      (emacs-anki--org-entry-import-hash marker))))
    (cond
     ((and stored note-id)
      (let ((fresh (gethash note-id prefetched)))
        (cond
         ((null fresh) 'unresolved)
         ((not (equal fresh stored)) 'anki-edited)
         (t nil))))
     ((and note-id marker (marker-buffer marker)
           (emacs-anki--org-entry-import-hash-present-untagged-p marker))
      'untagged-legacy)
     (t nil))))

(defun emacs-anki--org-sync-entry-anki-conflict-p (entry prefetched)
  "Return non-nil when ENTRY must not be pushed because Anki's side
cannot be confirmed unchanged.  A yes/no wrapper around
`emacs-anki--org-sync-entry-anki-conflict-reason' for callers, such as
`emacs-anki--org-sync-partition-conflicted-entries', that only need to
decide whether to skip the push, not why."
  (and (emacs-anki--org-sync-entry-anki-conflict-reason entry prefetched) t))

(defun emacs-anki--org-sync-entries-import-requests (entries)
  "Return ENTRIES as a list of (NOTE-ID . STYLE), the shape
`emacs-anki--org-sync-batch-fetch-import-hashes' takes."
  (mapcar (lambda (entry)
            (cons (plist-get entry :note-id)
                  (emacs-anki--org-import-style-from-choice
                   (alist-get 'style (plist-get entry :spec) nil nil #'equal))))
          entries))

(defun emacs-anki--org-sync-partition-conflicted-entries (entries)
  "Split ENTRIES (already selected for update) by
`emacs-anki--org-sync-entry-anki-conflict-p'.  Returns (PUSHABLE
. CONFLICTED), where CONFLICTED is a list of (ENTRY . REASON) pairs --
REASON is whatever `emacs-anki--org-sync-entry-anki-conflict-reason'
returned for it (MAJOR-R9-2, round 9: callers building a refusal message
or reporting `:failure-reasons' need to know which of the three causes
applied, not just that one did).

Batches every entry's fresh-hash re-fetch into ONE round trip
(MAJOR-R7-3) via `emacs-anki--org-sync-batch-fetch-import-hashes',
requesting it only for entries that actually HAVE a stored
`ANKI_IMPORT_HASH' baseline to compare against -- the same entries
`emacs-anki--org-sync-entry-anki-conflict-p' would otherwise have made
its own round trip for, one at a time."
  (let* ((checkable
          (seq-filter (lambda (entry)
                        (let ((marker (plist-get entry :marker)))
                          (and marker (marker-buffer marker)
                               (emacs-anki--org-entry-import-hash marker))))
                      entries))
         (prefetched (emacs-anki--org-sync-batch-fetch-import-hashes
                      (emacs-anki--org-sync-entries-import-requests checkable)))
         pushable conflicted)
    (dolist (entry entries)
      (let ((reason (emacs-anki--org-sync-entry-anki-conflict-reason
                     entry prefetched)))
        (if reason
            (push (cons entry reason) conflicted)
          (push entry pushable))))
    (cons (nreverse pushable) (nreverse conflicted))))

(defun emacs-anki--org-sync-conflict-message (entry reason)
  "Refusal message for a note `emacs-anki--org-sync-entry-anki-conflict-
reason' flagged as REASON.

MAJOR-R9-2 (round 9): before this, every REASON shared one identical
message asserting Anki had changed and pointing at
`emacs-anki-org-accept-local-state'/`emacs-anki-org-force-import-note-
at-point' as if that were always confirmed.  For `unresolved' it never
was -- see `emacs-anki--org-sync-entry-anki-conflict-reason' for why
that recommendation is actively dangerous there (reviewer probe D)."
  (pcase reason
    ('unresolved
     (format "Note %s's Anki-side state could not be confirmed (the re-fetch failed, or the note no longer resolves in Anki -- it may have been deleted); sync left it alone rather than guess.  Try syncing again first: a transient re-fetch failure usually clears that way, but a genuinely deleted note will not.  Only run `emacs-anki-org-accept-local-state' on this heading if you have separately confirmed Anki's side did not also change, since it pushes the local text regardless; `emacs-anki-org-force-import-note-at-point' asks for confirmation before it overwrites anything"
             (plist-get entry :note-id)))
    ('untagged-legacy
     (format "Note %s carries a pre-migration ANKI_IMPORT_HASH baseline that cannot be compared to a fresh one, so sync cannot confirm Anki's side did not also change; sync left it alone to avoid a silent overwrite.  Run `emacs-anki-org-accept-local-state' on this heading to keep the local text and push it, or `emacs-anki-org-force-import-note-at-point' to overwrite it with Anki's current value"
             (plist-get entry :note-id)))
    (_
     (format "Note %s has changed in Anki since it was last synced; sync left it alone to avoid overwriting that edit with the local one.  Run `emacs-anki-org-accept-local-state' on this heading to keep the local text and push it, or `emacs-anki-org-force-import-note-at-point' to overwrite it with Anki's current value"
             (plist-get entry :note-id)))))

(defun emacs-anki--org-sync-update-entry-owns-marker-p (entry)
  "Return non-nil when ENTRY's marker still sits on the heading that owns
ENTRY's own :note-id.

A chunk boundary lets the user edit or delete a tracked note's subtree
between when ENTRY was collected and when this chunk's RPC result is
applied.  Deleting it collapses its stale marker onto whatever heading
follows -- often another tracked note -- and without this check its
content hash, import hash, and fingerprint were then silently stamped
onto that unrelated note under the wrong ANKI_NOTE_ID (CRITICAL-B,
reviewer MS2, the update path's own version of the marker-collision bug
`emacs-anki--org-import-existing-heading-owns-note-p' already guards on
the import side).  Read without inheritance: an inherited value would
also match a heading nested under some other note."
  (let ((marker (plist-get entry :marker))
        (note-id (plist-get entry :note-id)))
    (and (markerp marker)
         (marker-buffer marker)
         (numberp note-id)
         (with-current-buffer (marker-buffer marker)
           (save-excursion
             (save-restriction
               (widen)
               (goto-char marker)
               (and (ignore-errors (org-back-to-heading t) t)
                    (equal (emacs-anki--org-entry-note-id
                            (org-entry-get (point) "ANKI_NOTE_ID"))
                           note-id))))))))

(defun emacs-anki--org-sync-fetch-import-hash (note-id style)
  "Return the `ANKI_IMPORT_HASH' a fresh re-fetch of NOTE-ID computes, or
nil when STYLE is not one `emacs-anki--org-import-note-hash' supports, or
the fetch itself fails.

Re-fetches NOTE-ID with `browser_search'/`browser_card' -- the same RPCs
`emacs-anki-org-force-import-note-at-point' already uses -- and hashes the
result with `emacs-anki--org-import-note-hash', the exact function import
itself calls on a freshly fetched card.  `browser_card' always answers
with EVERY field the note's type defines, in that type's own field order
(`scripts/emacs_anki_bridge.py' builds it from `note.keys()'); predicting
this value instead from the org-authored spec's own `fields' alist
(`emacs-anki--org-spec-import-hash') assumes that alist already matches
what Anki will echo back in name, order, and count, which does not hold
whenever the note type has a field the org heading did not mention,
orders its fields differently than the heading wrote them, or
`ANKI_NOTE_TYPE' was omitted and the note was created under a different
note type than the spec assumed.  Any of those made import's later skip
check miss -- the stored `ANKI_IMPORT_HASH' never equalled a real fetch's
`note-hash' -- and import rewrote the note from Anki's own HTML-exported
echo, discarding org-only markup (tables, source blocks, comments) the
user's text held (CRITICAL-1).

CRITICAL-R10-1 (round 10): a backend that does not serve `browser_card'
at all -- the pure Emacs backend, `scripts/emacs_anki_bridge.py' having
no equivalent yet -- used to always answer nil here (a bare
`condition-case' swallowing the resulting `emacs-anki-unsupported'
signal), which every caller until now treated the same as \"nothing
needed re-fetching\".  When that backend DOES serve `notes_info'
instead, the same `browser_search'+`notes_info' round trip
`emacs-anki--org-sync-batch-fetch-import-hashes' already uses to
answer this exact question for a whole sync batch answers it here too
-- reused rather than duplicated -- so a single-note re-fetch has the
same escape hatch a batch one already had (reviewer probe-d.el,
scenario D1).  `emacs-anki-org-accept-local-state', this function's
only caller, is responsible for telling a genuine fetch failure (this
still returning nil) apart from never having needed to fetch at all."
  (when (and (numberp note-id) (> note-id 0)
             (memq style '(field-headings heading-body)))
    (if (emacs-anki-backend-supports-p "browser_card")
        (condition-case nil
            (let ((card-id (emacs-anki--org-import-card-id-for-note note-id)))
              (when card-id
                (let ((card (emacs-anki--rpc "browser_card"
                                             `((cardId . ,card-id)) 20)))
                  (emacs-anki--org-import-note-hash card style nil))))
          (error nil))
      (and (emacs-anki-backend-supports-p "notes_info")
           (gethash note-id
                    (emacs-anki--org-sync-batch-fetch-import-hashes
                     (list (cons note-id style))))))))

(defun emacs-anki--org-sync-entry-import-hash (entry note-id prefetched)
  "Return the `ANKI_IMPORT_HASH' sync should stamp for ENTRY after pushing
NOTE-ID.

Looks NOTE-ID up in PREFETCHED, a hash table
`emacs-anki--org-sync-batch-fetch-import-hashes' already built for every
entry being applied in this same batch (MAJOR-R7-3, round 7: this used
to make its own `browser_search'/card round trip per entry). Falls back
to ENTRY's own `:import-hash-computed' (the
`emacs-anki--org-spec-import-hash' prediction collected before the push
ran) only when PREFETCHED has no entry for NOTE-ID (the batch re-fetch
itself failed, or the note was not yet searchable) rather than leaving
`ANKI_IMPORT_HASH' unset, since an imperfect signal is still better than
none for the note's very next import."
  (or (gethash note-id prefetched)
      (plist-get entry :import-hash-computed)))

(defun emacs-anki--org-sync-apply-update-results (entries results)
  "Apply RESULTS (`notes_update_batch''s per-note results) onto ENTRIES.

Batches every entry's post-push `ANKI_IMPORT_HASH' re-fetch into ONE
round trip (MAJOR-R7-3) before applying any of RESULTS: ENTRIES already
know their own `:note-id' (they existed in Anki before this push), so
the whole batch can be requested up front, unlike the create path below."
  (let ((prefetched (emacs-anki--org-sync-batch-fetch-import-hashes
                      (emacs-anki--org-sync-entries-import-requests entries)))
        (fallback-index 0))
    (dolist (item results)
      (let* ((idx (alist-get 'index item nil nil #'equal))
             (entry-index (if (numberp idx)
                              idx
                            (prog1 fallback-index
                              (setq fallback-index (1+ fallback-index)))))
             (entry (nth entry-index entries))
             (content-hash (and entry (plist-get entry :content-hash-computed)))
             (fingerprint (and entry (plist-get entry :org-fingerprint-computed))))
        (when (and entry content-hash
                   ;; Refuses to write anything when the marker no longer
                   ;; owns this entry's note id (CRITICAL-B) -- the push
                   ;; already happened and cannot be undone, but stamping
                   ;; these properties on whatever heading a stale marker
                   ;; now sits on would corrupt that unrelated note.
                   (emacs-anki--org-sync-update-entry-owns-marker-p entry))
          (emacs-anki--org-set-content-hash-at-marker (plist-get entry :marker) content-hash)
          ;; A real re-fetch, not a prediction from the pushed spec's own
          ;; field set (CRITICAL-1) -- see
          ;; `emacs-anki--org-sync-entry-import-hash'.
          (let ((import-hash (emacs-anki--org-sync-entry-import-hash
                               entry (plist-get entry :note-id) prefetched)))
            (when import-hash
              (emacs-anki--org-set-import-hash-at-marker (plist-get entry :marker) import-hash)))
          ;; The fingerprint stamped is the one collected *before* the
          ;; push ran, not one recomputed from the buffer now: on a
          ;; chunked sync, the user can edit a later chunk's note while an
          ;; earlier chunk's result is still being applied, and
          ;; recomputing here would silently adopt that unpushed edit as
          ;; the new baseline instead of leaving it detectable as a
          ;; mismatch on the next check (CRITICAL-B, reviewer MS1).
          (when fingerprint
            (emacs-anki--org-set-raw-fingerprint-at-marker (plist-get entry :marker) fingerprint)))))))

(defun emacs-anki--org-sync-create-results-note-ids (entries results)
  "Resolve RESULTS (`notes_create_batch''s per-note results) against
ENTRIES the same way `emacs-anki--org-sync-apply-create-results' applies
them, without writing anything. Returns a list of (ENTRY NOTE-ID
STYLE-REQUEST) triples -- STYLE-REQUEST is (NOTE-ID . STYLE), the shape
`emacs-anki--org-sync-batch-fetch-import-hashes' takes -- for every
result whose entry-index resolves to a real ENTRY."
  (let ((fallback-index 0)
        resolved)
    (dolist (item results)
      (let* ((idx (alist-get 'index item nil nil #'equal))
             (entry-index (if (numberp idx)
                              idx
                            (prog1 fallback-index
                              (setq fallback-index (1+ fallback-index)))))
             (entry (nth entry-index entries))
             (payload (or (alist-get 'result item nil nil #'equal) item))
             (note-id (alist-get 'noteId payload nil nil #'equal)))
        (when entry
          (push (list entry note-id
                      (cons note-id
                            (emacs-anki--org-import-style-from-choice
                             (alist-get 'style (plist-get entry :spec) nil nil #'equal))))
                resolved))))
    (nreverse resolved)))

(defun emacs-anki--org-sync-apply-create-results (entries results)
  "Apply RESULTS (`notes_create_batch''s per-note results) onto ENTRIES.

Batches every newly-created note's `ANKI_IMPORT_HASH' re-fetch into ONE
round trip (MAJOR-R7-3): unlike the update path, the note ids here are
only known from RESULTS itself (a create RPC assigns them), so the
whole batch is resolved once up front, before either the writes below
or the single combined re-fetch."
  (let* ((resolved (emacs-anki--org-sync-create-results-note-ids entries results))
         (prefetched (emacs-anki--org-sync-batch-fetch-import-hashes
                      (mapcar (lambda (triple) (nth 2 triple)) resolved))))
    (dolist (triple resolved)
      (let* ((entry (nth 0 triple))
             (note-id (nth 1 triple))
             (content-hash (plist-get entry :content-hash-computed))
             (fingerprint (plist-get entry :org-fingerprint-computed)))
        (if (emacs-anki--org-sync-entry-still-there-p entry)
            (progn
              (emacs-anki--org-set-note-id-at-marker (plist-get entry :marker) note-id)
              (when content-hash
                (emacs-anki--org-set-content-hash-at-marker (plist-get entry :marker)
                                                            content-hash))
              ;; A real re-fetch, not a prediction from the pushed
              ;; spec's own field set (CRITICAL-1) -- see
              ;; `emacs-anki--org-sync-entry-import-hash'.
              (let ((import-hash (emacs-anki--org-sync-entry-import-hash entry note-id prefetched)))
                (when import-hash
                  (emacs-anki--org-set-import-hash-at-marker (plist-get entry :marker) import-hash)))
              ;; Stamped after the note id and content hash are in
              ;; place, for the same reason as the update path above.
              ;; `emacs-anki--org-sync-entry-still-there-p' already
              ;; confirmed the buffer's current fingerprint equals the
              ;; one collected, so stamping the collected value here
              ;; (rather than recomputing) gives the identical result
              ;; while sharing the same no-recompute primitive the
              ;; update path needs for CRITICAL-B.
              (when fingerprint
                (emacs-anki--org-set-raw-fingerprint-at-marker (plist-get entry :marker) fingerprint)))
          ;; The heading moved or went away while the sync ran, and its
          ;; marker now sits on another one.  Writing the id there would
          ;; replace that heading's own and cut it off from its note.
          (message "Created note %s, but its heading %S changed during the sync; \
ANKI_NOTE_ID was not written" note-id (plist-get entry :heading)))))))

(defun emacs-anki--org-sync-entry-still-there-p (entry)
  "Return non-nil when ENTRY's marker is still on the heading it was read from.
That heading had no note id of its own when it was collected; one that has
now, or a different title, means the marker fell onto another heading.

Title and position alone do not always tell two headings apart: a sibling
with the exact same title (the deleted heading's own marker then falls
exactly on it) passes both checks too (m2, reviewer S10).  ENTRY's org
fingerprint, already computed when it was collected, is compared against a
fresh one computed the same way at the marker now; reusing it here needs
no new state and catches a same-titled neighbor, since the two hold
different fields even when everything else about them reads identical.

This compares :org-fingerprint-computed (a raw-text hash), not
:content-hash-computed (an HTML-exported one): org-html export attaches a
fresh random id=\"org...\" to a headline or block's anchor on every call,
so re-deriving :content-hash-computed here reads even an untouched
subtree as changed whenever its export happens to need one -- a
`#+begin_example' body, in particular -- and the note's id was then never
written, so every later sync created it again as a duplicate
(CRITICAL-3)."
  (let ((marker (plist-get entry :marker)))
    (and (markerp marker)
         (marker-buffer marker)
         (with-current-buffer (marker-buffer marker)
           (save-excursion
             (save-restriction
               (widen)
               (goto-char marker)
               (and (ignore-errors (org-back-to-heading t) t)
                    (= (point) (marker-position marker))
                    (equal (org-get-heading t t t t) (plist-get entry :heading))
                    (null (org-entry-get (point) "ANKI_NOTE_ID"))
                    (equal (ignore-errors (emacs-anki--org-subtree-fingerprint))
                           (plist-get entry :org-fingerprint-computed)))))))))

(defun emacs-anki--org-sync-run-entries (entries)
  (let* ((partitioned (emacs-anki--org-sync-partition-entries entries))
         (create-entries (nth 0 partitioned))
         (update-candidates (nth 1 partitioned))
         (selected-entries (emacs-anki--org-sync-select-update-entries update-candidates))
         ;; M6: an entry selected for update because org changed, but
         ;; whose Anki side ALSO changed since the baseline sync last
         ;; agreed on, is refused rather than silently pushed -- the
         ;; decision table's missing "both sides edited" row, symmetric
         ;; with import's own refusal for the reverse case.
         (conflict-split (emacs-anki--org-sync-partition-conflicted-entries selected-entries))
         (update-entries (car conflict-split))
         (conflicted-entries (cdr conflict-split))
         (created 0)
         (updated 0)
         (skipped (max 0 (- (length update-candidates) (length selected-entries))))
         (failed (length conflicted-entries))
         (errors (mapcar (lambda (pair) (emacs-anki--org-sync-conflict-message
                                         (car pair) (cdr pair)))
                          conflicted-entries))
         ;; MAJOR-R9-2 (round 9): the reason symbol alongside each of the
         ;; conflict messages above, for a caller that wants to tell an
         ;; `unresolved' (self-healing) refusal apart from a confirmed
         ;; `anki-edited' one without parsing the message string.
         (failure-reasons (mapcar #'cdr conflicted-entries)))
    (when update-entries
      (let* ((response (emacs-anki--rpc "notes_update_batch"
                                        `((notes . ,(emacs-anki--org-sync-build-update-specs update-entries))
                                          (continueOnError . t))
                                        120))
             (results (or (alist-get 'results response nil nil #'equal) nil)))
        (setq updated (+ updated (or (alist-get 'count response nil nil #'equal) 0))
              failed (+ failed (or (alist-get 'failed response nil nil #'equal) 0))
              errors (append errors (or (alist-get 'errors response nil nil #'equal) nil)))
        (emacs-anki--org-sync-apply-update-results update-entries results)))
    (when create-entries
      (let* ((response (emacs-anki--rpc "notes_create_batch"
                                        `((notes . ,(emacs-anki--org-sync-build-create-specs create-entries))
                                          (continueOnError . t))
                                        120))
             (results (or (alist-get 'results response nil nil #'equal) nil)))
        (setq created (+ created (or (alist-get 'count response nil nil #'equal) 0))
              failed (+ failed (or (alist-get 'failed response nil nil #'equal) 0))
              errors (append errors (or (alist-get 'errors response nil nil #'equal) nil)))
        (emacs-anki--org-sync-apply-create-results create-entries results)))
    (list :created created :updated updated :skipped skipped :failed failed
          :errors errors :failure-reasons failure-reasons)))

(defun emacs-anki--org-sync-cancel-timer ()
  (when (timerp emacs-anki--org-sync-timer)
    (cancel-timer emacs-anki--org-sync-timer))
  (setq emacs-anki--org-sync-timer nil))

(defun emacs-anki--org-sync-schedule-next ()
  (emacs-anki--org-sync-cancel-timer)
  (setq emacs-anki--org-sync-timer
        (run-at-time 0 nil #'emacs-anki--org-sync-process-next)))

(defun emacs-anki--org-sync-finish ()
  (let* ((job emacs-anki--org-sync-job)
         (created (or (plist-get job :created) 0))
         (updated (or (plist-get job :updated) 0))
         (skipped (or (plist-get job :skipped) 0))
         (failed (or (plist-get job :failed) 0))
         (elapsed (if (plist-get job :started-at)
                      (- (float-time) (plist-get job :started-at))
                    0.0)))
    (emacs-anki--org-sync-cancel-timer)
    (setq emacs-anki--org-sync-job nil)
    (setq emacs-anki--org-media-cache nil)
    (when (> (+ created updated) 0)
      (emacs-anki--mark-dirty 'org-sync))
    (emacs-anki--org-sync-log
     "Finished: created=%d updated=%d skipped=%d failed=%d elapsed=%.2fs"
     created
     updated
     skipped
     failed
     elapsed)
    (with-current-buffer (emacs-anki--org-sync-buffer)
      (emacs-anki--finalize-special-buffer))
    (display-buffer (emacs-anki--org-sync-buffer))
    (message "Org sync finished: %d created, %d updated, %d skipped, %d failed"
             created updated skipped failed)))

(defun emacs-anki--org-sync-process-next ()
  (let* ((job emacs-anki--org-sync-job)
         (entries (plist-get job :entries)))
    (if (null entries)
        (emacs-anki--org-sync-finish)
      (let* ((split (emacs-anki--org-create-pop-chunk entries emacs-anki-org-create-chunk-size))
             (chunk (car split))
             (remaining (cdr split))
             (result (emacs-anki--org-sync-run-entries chunk)))
        (setq job (plist-put job :entries remaining))
        (setq job (plist-put job :created (+ (or (plist-get job :created) 0)
                                             (or (plist-get result :created) 0))))
        (setq job (plist-put job :updated (+ (or (plist-get job :updated) 0)
                                             (or (plist-get result :updated) 0))))
        (setq job (plist-put job :skipped (+ (or (plist-get job :skipped) 0)
                                             (or (plist-get result :skipped) 0))))
        (setq job (plist-put job :failed (+ (or (plist-get job :failed) 0)
                                             (or (plist-get result :failed) 0))))
        (setq job (plist-put job :errors (append (or (plist-get job :errors) nil)
                                                 (or (plist-get result :errors) nil))))
        (setq job (plist-put job :failure-reasons
                             (append (or (plist-get job :failure-reasons) nil)
                                     (or (plist-get result :failure-reasons) nil))))
        (setq emacs-anki--org-sync-job job)
        (emacs-anki--org-sync-log
         "[%s] chunk created=%d updated=%d skipped=%d failed=%d remaining=%d"
         (format-time-string "%T")
         (or (plist-get result :created) 0)
         (or (plist-get result :updated) 0)
         (or (plist-get result :skipped) 0)
         (or (plist-get result :failed) 0)
         (length remaining))
        (if remaining
            (emacs-anki--org-sync-schedule-next)
          (emacs-anki--org-sync-finish))))))

(defun emacs-anki--org-sync-start (entries)
  (when emacs-anki--org-sync-job
    (user-error "Org sync job already running"))
  (when emacs-anki--org-create-job
    (user-error "Org create job already running"))
  (unless (and (listp entries) entries)
    (user-error "No notes to sync"))
  (setq emacs-anki--org-sync-job
        (list :entries entries
              :created 0
              :updated 0
              :skipped 0
              :failed 0
              :errors nil
              :started-at (float-time)))
  (setq emacs-anki--org-media-cache (make-hash-table :test 'equal))
  (with-current-buffer (emacs-anki--org-sync-buffer)
    (read-only-mode -1)
    (erase-buffer)
    (insert (format "Started org->anki async sync at %s\n" (format-time-string "%F %T")))
    (insert (format "Total entries: %d\n" (length entries)))
    (insert (format "Chunk size   : %d\n\n" (max 1 emacs-anki-org-create-chunk-size))))
  (display-buffer (emacs-anki--org-sync-buffer))
  (emacs-anki--org-sync-schedule-next)
  (message "Started org sync async: %d entries" (length entries)))

(defun emacs-anki-org-sync-subtree (&optional async)
  "Sync current org subtree to Anki using ANKI_NOTE_ID upsert semantics.
When ASYNC is non-nil, process asynchronously in chunk worker." 
  (interactive "P")
  (let ((emacs-anki--org-media-cache (make-hash-table :test 'equal))
        (entries (emacs-anki--org-collect-entries 'subtree)))
    (unless entries
      (user-error "Current subtree is not an Anki note subtree"))
    (if async
        (emacs-anki--org-sync-start entries)
      (let* ((result (emacs-anki--org-sync-run-entries entries))
             (created (or (plist-get result :created) 0))
             (updated (or (plist-get result :updated) 0))
             (skipped (or (plist-get result :skipped) 0))
             (failed (or (plist-get result :failed) 0)))
        (when (> (+ created updated) 0)
          (emacs-anki--mark-dirty 'org-sync))
        (message "Org subtree sync: created %d, updated %d, skipped %d, failed %d"
                 created updated skipped failed)))))

(defun emacs-anki-org-sync-buffer (&optional async)
  "Sync all note-like org headings in current buffer to Anki.
Entries with `ANKI_NOTE_ID` are updated; others are created.
When ASYNC is non-nil, process in async chunk worker." 
  (interactive "P")
  (let ((emacs-anki--org-media-cache (make-hash-table :test 'equal))
        (entries (emacs-anki--org-collect-entries 'file)))
    (unless entries
      (user-error "No Anki note subtrees found in this buffer"))
    (if async
        (emacs-anki--org-sync-start entries)
      (let* ((result (emacs-anki--org-sync-run-entries entries))
             (created (or (plist-get result :created) 0))
             (updated (or (plist-get result :updated) 0))
             (skipped (or (plist-get result :skipped) 0))
             (failed (or (plist-get result :failed) 0)))
        (when (> (+ created updated) 0)
          (emacs-anki--mark-dirty 'org-sync))
        (message "Org buffer sync: created %d, updated %d, skipped %d, failed %d"
                 created updated skipped failed)))))

(defun emacs-anki-study-customize-style (&optional preset)
  "Interactively customize study session UI style and re-render immediately.
PRESET may be `anki-centered', `anki-wide', `compact-centered', `left-classic',
or `customize'."
  (interactive)
  (let* ((choices '(("Anki Centered (88 cols)" . anki-centered)
                    ("Anki Wide Centered (110 cols)" . anki-wide)
                    ("Compact Centered (68 cols)" . compact-centered)
                    ("Left-Aligned Classic" . left-classic)
                    ("Open Customize Group" . customize)))
         (chosen (or preset
                     (cdr (assoc (completing-read "Study UI style: "
                                                  (mapcar #'car choices) nil t)
                                 choices)))))
    (pcase chosen
      ('anki-centered
       (setq emacs-anki-study-content-centering 'always
             emacs-anki-study-center-chrome t
             emacs-anki-study-max-width 88
             emacs-anki-study-top-padding 1))
      ('anki-wide
       (setq emacs-anki-study-content-centering 'always
             emacs-anki-study-center-chrome t
             emacs-anki-study-max-width 110
             emacs-anki-study-top-padding 1))
      ('compact-centered
       (setq emacs-anki-study-content-centering 'always
             emacs-anki-study-center-chrome t
             emacs-anki-study-max-width 68
             emacs-anki-study-top-padding 0))
      ('left-classic
       (setq emacs-anki-study-content-centering 'never
             emacs-anki-study-center-chrome nil
             emacs-anki-study-top-padding 0))
      ('customize
       (customize-group 'emacs-anki)))
    (when (and (not (eq chosen 'customize))
               (get-buffer "*emacs-anki-study*"))
      (with-current-buffer "*emacs-anki-study*"
        (setq emacs-anki--study-last-window-size nil)
        (when emacs-anki--study-card
          (emacs-anki--study-render))))
    (message "Study UI style applied: %s" chosen)))

(defun emacs-anki-org-sync-buffer-async ()
  "Async convenience wrapper for `emacs-anki-org-sync-buffer'."
  (interactive)
  (emacs-anki-org-sync-buffer t))

(defun emacs-anki-org-sync-dir (directory &optional sync)
  "Sync all Anki Org headings under DIRECTORY to Anki.
Runs asynchronously in non-blocking batched chunks by default; with prefix
arg SYNC, runs synchronously."
  (interactive "DOrg directory to sync: \nP")
  (let* ((files (directory-files-recursively (expand-file-name directory) "\\.org\\'"))
         (entries nil)
         (emacs-anki--org-media-cache (make-hash-table :test 'equal)))
    (dolist (file files)
      (let* ((existing (find-buffer-visiting file))
             (buf (or existing (find-file-noselect file))))
        (unwind-protect
            (with-current-buffer buf
              (when (derived-mode-p 'org-mode)
                (setq entries (nconc entries (emacs-anki--org-collect-entries 'file)))))
          (unless existing
            (when (and (buffer-live-p buf) (not (buffer-modified-p buf)))
              (kill-buffer buf))))))
    (unless entries
      (user-error "No Anki note subtrees found under %s" directory))
    (if sync
        (let* ((result (emacs-anki--org-sync-run-entries entries))
               (created (or (plist-get result :created) 0))
               (updated (or (plist-get result :updated) 0))
               (skipped (or (plist-get result :skipped) 0))
               (failed (or (plist-get result :failed) 0)))
          (when (> (+ created updated) 0)
            (emacs-anki--mark-dirty 'org-sync))
          (message "Org dir sync (%d files): created %d, updated %d, skipped %d, failed %d"
                   (length files) created updated skipped failed)
          result)
      (emacs-anki--org-sync-start entries))))

(defun emacs-anki--read-tag-list (prompt)
  (or (emacs-anki--split-space-tags (read-string prompt))
      (user-error "At least one tag is required")))

(defun emacs-anki--import-package-path-p (path)
  (let ((ext (downcase (or (file-name-extension path t) ""))))
    (member ext '(".apkg" ".colpkg" ".zip"))))

(defun emacs-anki--import-detected-format (path)
  "Detect import format symbol from PATH extension.
Returns either `package' or `csv'."
  (if (emacs-anki--import-package-path-p path)
      'package
    'csv))

(defun emacs-anki--read-import-format (path)
  "Prompt for import format choice for PATH.
Returns one of `auto', `package', or `csv'."
  (let* ((detected (emacs-anki--import-detected-format path))
         (default-label
          (if (eq detected 'package)
              "Package (.apkg/.colpkg/.zip)"
            "CSV/Text (delimiter-aware)")))
    (or (alist-get
         (completing-read "Import format: "
                          (mapcar #'car emacs-anki--import-format-choice-alist)
                          nil t nil nil default-label)
         emacs-anki--import-format-choice-alist nil nil #'equal)
        'auto)))

(defun emacs-anki--resolve-import-format (path choice)
  "Resolve CHOICE for PATH to concrete format symbol.
CHOICE should be one of `auto', `package', or `csv'."
  (if (eq choice 'auto)
      (emacs-anki--import-detected-format path)
    choice))

(defun emacs-anki--import-default-args (path)
  `((path . ,path)))

(defun emacs-anki--import-advanced-args (path)
  (if (emacs-anki--import-package-path-p path)
      `((path . ,path)
        (mergeNotetypes . ,(emacs-anki--read-bool "Merge notetypes" t))
        (updateNotes . ,(completing-read "Update existing notes: "
                                         '("if_newer" "always" "never")
                                         nil t nil nil "if_newer"))
        (updateNotetypes . ,(completing-read "Update existing notetypes: "
                                             '("if_newer" "always" "never")
                                             nil t nil nil "if_newer"))
        (withScheduling . ,(emacs-anki--read-bool "Include scheduling" t))
        (withDeckConfigs . ,(emacs-anki--read-bool "Include deck configs" t)))
    (let* ((delimiter (completing-read "CSV delimiter (auto/TAB/PIPE/SEMICOLON/COLON/COMMA/SPACE): "
                                       '("auto" "TAB" "PIPE" "SEMICOLON" "COLON" "COMMA" "SPACE")
                                       nil t nil nil "auto"))
           (dupe (completing-read "Duplicate handling: "
                                  '("UPDATE" "PRESERVE" "DUPLICATE")
                                  nil t nil nil "UPDATE"))
           (is-html (emacs-anki--read-bool "Treat text as HTML" nil))
           (deck (string-trim (read-string "Import deck name (optional): ")))
           (tags (emacs-anki--split-space-tags
                  (read-string "Global tags (space-separated, optional): ")))
           (args `((path . ,path)
                   (dupeResolution . ,dupe)
                   (isHTML . ,is-html))))
      (unless (string= delimiter "auto")
        (setq args (append args `((delimiter . ,delimiter)))))
      (unless (string-empty-p deck)
        (setq args (append args `((deck . ,deck)))))
      (when tags
        (setq args (append args `((globalTags . ,tags)))))
      args)))

(defun emacs-anki--run-import (args)
  (let* ((result (emacs-anki--rpc "import_file" args 120))
         (count (or (alist-get 'count result nil nil #'equal) 0))
         (importer (or (alist-get 'importer result nil nil #'equal) "import")))
    (emacs-anki--mark-dirty)
    (message "Imported %s notes/cards via %s" count importer)
    (cond
     ((eq major-mode 'emacs-anki-sync-mode)
      (emacs-anki--sync-render-final-state))
     ((memq major-mode '(emacs-anki-decks-mode
                         emacs-anki-browser-mode
                         emacs-anki-mode
                         emacs-anki-study-mode
                         emacs-anki-stats-mode
                         emacs-anki-plugins-mode))
      (emacs-anki-refresh)))))

(defun emacs-anki-import-csv-preview (path &optional delimiter)
  "Preview CSV metadata for PATH using optional DELIMITER.
DELIMITER should be one of TAB, PIPE, SEMICOLON, COLON, COMMA, SPACE, or auto." 
  (interactive
   (let* ((path (read-file-name "CSV file for preview: " nil nil t))
          (delimiter (completing-read "Delimiter (auto/TAB/PIPE/SEMICOLON/COLON/COMMA/SPACE): "
                                      '("auto" "TAB" "PIPE" "SEMICOLON" "COLON" "COMMA" "SPACE")
                                      nil t nil nil "auto")))
     (list path delimiter)))
  (let* ((normalized-delimiter (downcase (or delimiter "")))
         (args `((path . ,path)))
         (_ (unless (or (string-empty-p normalized-delimiter)
                        (string= normalized-delimiter "auto"))
              (setq args (append args `((delimiter . ,delimiter))))))
         (result (emacs-anki--rpc "import_csv_metadata" args 60))
         (columns (alist-get 'columnLabels result nil nil #'equal))
         (preview (alist-get 'preview result nil nil #'equal))
         (buffer (get-buffer-create "*emacs-anki-import-preview*")))
    (with-current-buffer buffer
      (read-only-mode -1)
      (erase-buffer)
      (insert (format "CSV Preview: %s\n\n" (or (alist-get 'path result nil nil #'equal) path)))
      (insert (format "Delimiter enum: %s\n" (or (alist-get 'delimiter result nil nil #'equal) 0)))
      (insert (format "isHTML: %s\n" (if (alist-get 'isHTML result nil nil #'equal) "true" "false")))
      (insert (format "tagsColumn: %s\n\n" (or (alist-get 'tagsColumn result nil nil #'equal) 0)))
      (insert "Columns\n-------\n")
      (if (and (listp columns) columns)
          (dolist (col columns)
            (insert (format "- %s\n" col)))
        (insert "(none)\n"))
      (insert "\nPreview Rows\n------------\n")
      (if (and (listp preview) preview)
          (dolist (row preview)
            (insert (format "%s\n"
                            (if (listp row)
                                (mapconcat (lambda (item)
                                             (format "%s" item))
                                           row
                                           " | ")
                              (format "%s" row)))))
        (insert "(none)\n"))
      (emacs-anki--finalize-special-buffer))
    (pop-to-buffer buffer)))

(defun emacs-anki-import-file (path &optional format-choice)
  "Import PATH using selected format and bridge import API."
  (interactive
   (let* ((path (read-file-name "Import file: " nil nil t))
           (choice (emacs-anki--read-import-format path)))
     (list path choice)))
  (let* ((real-path (expand-file-name path))
         (format (emacs-anki--resolve-import-format real-path (or format-choice 'auto))))
    (when (and (eq format 'package)
               (not (emacs-anki--import-package-path-p real-path)))
      (user-error "Package import requires .apkg/.colpkg/.zip"))
    (when (and (eq format 'csv)
               (emacs-anki--import-package-path-p real-path))
      (user-error "CSV/text import cannot use package archive extension"))
    (when (and (eq format 'csv)
               (called-interactively-p 'interactive)
               (emacs-anki--read-bool "Preview CSV parse before import" nil))
      (emacs-anki-import-csv-preview real-path "auto"))
    (emacs-anki--run-import (emacs-anki--import-default-args real-path))))

(defun emacs-anki--read-export-format (&optional prompt)
  "Prompt for export format with descriptions."
  (or (alist-get
       (completing-read (or prompt "Export format: ")
                        (mapcar #'car emacs-anki--export-format-choice-alist)
                        nil t nil nil "apkg - Deck package")
       emacs-anki--export-format-choice-alist nil nil #'equal)
      "apkg"))

(defun emacs-anki-import-file-advanced (path)
  "Import PATH with explicit import options."
  (interactive (list (read-file-name "Import file (advanced): " nil nil t)))
  (emacs-anki--run-import (emacs-anki--import-advanced-args path)))

(defun emacs-anki--default-export-deck (format)
  (unless (equal format "colpkg")
    (or (and (derived-mode-p 'emacs-anki-decks-mode)
             (ignore-errors (emacs-anki--deck-name-at-point)))
        (and (derived-mode-p 'emacs-anki-study-mode)
             emacs-anki--study-deck)
        (read-string "Deck name for export: "))))

(defun emacs-anki--export-basic-args (format path)
  (let ((deck (emacs-anki--default-export-deck format)))
    (append `((format . ,format)
              (path . ,path))
            (when deck `((deck . ,deck))))))

(defun emacs-anki--export-advanced-args (format path)
  (let* ((deck (emacs-anki--default-export-deck format))
         (args (append `((format . ,format)
                         (path . ,path))
                       (when deck `((deck . ,deck))))))
    (pcase format
      ("apkg"
       (setq args (append args
                          `((includeMedia . ,(emacs-anki--read-bool "Include media" t))
                            (withScheduling . ,(emacs-anki--read-bool "Include scheduling" nil))
                            (withDeckConfigs . ,(emacs-anki--read-bool "Include deck configs" nil))
                            (legacy . ,(emacs-anki--read-bool "Use legacy package format" nil))))))
      ("colpkg"
       (setq args (append args
                          `((includeMedia . ,(emacs-anki--read-bool "Include media" t))
                            (legacy . ,(emacs-anki--read-bool "Use legacy package format" nil))))))
      ("notes_txt"
       (setq args (append args
                          `((includeHTML . ,(emacs-anki--read-bool "Include HTML" t))
                            (includeTags . ,(emacs-anki--read-bool "Include tags" t))
                            (includeDeck . ,(emacs-anki--read-bool "Include deck column" t))
                            (includeNotetype . ,(emacs-anki--read-bool "Include notetype column" t))
                            (includeGuid . ,(emacs-anki--read-bool "Include GUID column" nil))))))
      ("cards_txt"
       (setq args (append args
                          `((includeHTML . ,(emacs-anki--read-bool "Include HTML" t)))))))
    args))

(defun emacs-anki--run-export (args)
  (when emacs-anki--export-running
    (user-error "Export already running"))
  (let* ((response (emacs-anki--rpc "export_start" args 20))
         (job-id (alist-get 'jobId response nil nil #'equal))
         (already-running (alist-get 'alreadyRunning response nil nil #'equal)))
    (unless (and (stringp job-id) (not (string-empty-p job-id)))
      (user-error "Failed to start export job"))
    (setq emacs-anki--export-job-id job-id
          emacs-anki--export-running t)
    (emacs-anki--cancel-export-poll)
    (setq emacs-anki--export-poll-timer
          (run-at-time 0 emacs-anki-export-poll-interval #'emacs-anki--export-poll))
    (if already-running
        (message "Export already queued/running (job: %s)" job-id)
      (message "Started export job: %s" job-id))
    job-id))

(defun emacs-anki-export-file (format path)
  "Export collection or deck to PATH using FORMAT.
FORMAT is one of apkg, colpkg, notes_txt, cards_txt."
  (interactive
   (let* ((format (emacs-anki--read-export-format "Export format: "))
           (path (read-file-name "Export path: "
                                 nil nil nil
                                 (format "anki-export.%s"
                                         (emacs-anki--export-default-extension format)))))
     (list format path)))
  (emacs-anki--run-export (emacs-anki--export-basic-args format path)))

(defun emacs-anki-export-file-advanced (format path)
  "Export with explicit options for FORMAT and PATH."
  (interactive
   (let* ((format (emacs-anki--read-export-format "Export format (advanced): "))
           (path (read-file-name "Export path: "
                                 nil nil nil
                                 (format "anki-export.%s"
                                         (emacs-anki--export-default-extension format)))))
     (list format path)))
  (emacs-anki--run-export (emacs-anki--export-advanced-args format path)))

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
  (emacs-anki--ensure-backend-ready)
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
      (insert (format "Collection   : %s\n" (alist-get 'collectionPath config nil nil #'equal)))
      ;; Which backend answered.  Without it, a session where two backends are
      ;; both holding the collection looks exactly like one where they are not.
      (insert (format "Backend      : %s\n\n"
                      (pcase emacs-anki-backend
                        ('anki-native "Python bridge (anki package)")
                        ('emacs-anki "pure Emacs Lisp (schema 11, SQLite + FSRS)")
                        (other (format "%s" other)))))
      (insert "Flow\n")
      (insert "  d  Decks -> RET for deck detail -> RET to Study\n")
      (insert "  r  Study (current deck)\n")
      (insert "  b  Browser\n")
      (insert "  s  Stats\n")
      (insert "  y  Sync\n")
      (insert "  p  Plugins\n")
      (insert "  i  Import file\n")
      (insert "  I  Import file (advanced options)\n")
      (insert "  x  Export file\n")
      (insert "  X  Export file (advanced options)\n")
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

;; Style/model modules override dedicated style implementations.
(require 'emacs-anki-ovcloze)
(require 'emacs-anki-cloze-overlapper)
(require 'emacs-anki-lpcg)
(require 'emacs-anki-mchoice)
(require 'emacs-anki-image-occlusion)
(require 'emacs-anki-io-ocr)
(require 'emacs-anki-io-llm)

;; Incremental Reading
(require 'emacs-anki-ir)
(require 'emacs-anki-ir-dashboard)
(require 'emacs-anki-palace)
(require 'emacs-anki-connect)

;; Mindmap view (read-only Org-native outline over the collection)
(require 'emacs-anki-mindmap)

;; Learn-with-Texts reader and push path
(require 'emacs-anki-lwt)

;; Evil compatibility, context actions, and Org document sync check
(require 'emacs-anki-ux)
(emacs-anki-ux-install)

(provide 'emacs-anki)

;;; emacs-anki.el ends here
