;;; emacs-anki-ux-test.el --- Tests for pure-Elisp default, v11 sync, Evil, context actions, Org sync check -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'emacs-anki)
(require 'emacs-anki-backend)
(require 'emacs-anki-elisp)
(require 'emacs-anki-elisp-db)
(require 'emacs-anki-elisp-sync)
(require 'emacs-anki-ux)

(ert-deftest emacs-anki-ux-test-init-collection-and-session-apis ()
  "Zero-config init creates a working schema-11 DB supporting study/browser APIs."
  (let* ((dir (make-temp-file "emacs-anki-init-" t))
         (path (expand-file-name "collection.anki2" dir))
         (emacs-anki-collection-path path)
         (emacs-anki-elisp--db nil)
         (emacs-anki-elisp--undo-stack nil))
    (unwind-protect
        (progn
          (emacs-anki-elisp-db-init-collection path)
          (should (file-exists-p path))
          (should (file-directory-p (expand-file-name "collection.media" dir)))
          ;; Create hierarchical deck
          (let ((created (emacs-anki-elisp-dispatch "deck_create" '((name . "Lang::Korean")))))
            (should (integerp (alist-get 'deckId created)))
            (should (equal (alist-get 'name created) "Lang::Korean")))
          ;; Switch deck and create a note
          (should (eq (emacs-anki-elisp-dispatch "deck_set_current" '((deck . "Lang::Korean"))) t))
          (let* ((note-res (emacs-anki-elisp-dispatch
                            "note_create"
                            '((deck . "Lang::Korean")
                              (noteType . "Basic")
                              (fields . (("Front" . "안녕") ("Back" . "Hello")))
                              (tags . ("ko")))))
                 (cid (car (alist-get 'cardIds note-res))))
            (should (integerp cid))
            ;; Flag, bury, unbury, reschedule, forget
            (let ((f (emacs-anki-elisp-dispatch "cards_set_flag" `((cardIds . (,cid)) (flag . 3)))))
              (should (equal (alist-get 'flag f) 3)))
            (let ((b (emacs-anki-elisp-dispatch "cards_bury" `((cardIds . (,cid))))))
              (should (= (alist-get 'count b) 1)))
            (let ((u (emacs-anki-elisp-dispatch "cards_unbury" `((cardIds . (,cid))))))
              (should (= (alist-get 'count u) 1)))
            (let ((r (emacs-anki-elisp-dispatch "cards_reschedule" `((cardIds . (,cid)) (minDays . 5) (maxDays . 5)))))
              (should (equal (alist-get 'days r) "5!")))
            (let ((fg (emacs-anki-elisp-dispatch "cards_forget" `((cardIds . (,cid))))))
              (should (= (alist-get 'count fg) 1)))
            ;; Study answer + study_undo round-trip
            (emacs-anki-elisp-dispatch "study_answer" `((cardId . ,cid) (ease . 3)))
            (should (eq (emacs-anki-elisp-dispatch "study_undo") t))
            (should-not (emacs-anki-elisp-dispatch "study_undo"))))
      (emacs-anki-elisp-close)
      (delete-directory dir t))))

(ert-deftest emacs-anki-ux-test-db-json-cache-invalidates-on-raw-write ()
  "col JSON cache returns fresh copy and invalidates when raw SQLite row changes."
  (let* ((dir (make-temp-file "emacs-anki-cache-" t))
         (path (expand-file-name "collection.anki2" dir)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-db-init-collection path)
          (let ((db (emacs-anki-elisp-db-open path)))
            (unwind-protect
                (let ((d1 (emacs-anki-elisp-db-decks db))
                      (d2 (emacs-anki-elisp-db-decks db)))
                  (should (equal d1 d2))
                  ;; Mutate returned alist; cache must not be corrupted
                  (setcdr (car d1) 'corrupted)
                  (should (equal (alist-get 'name (cdr (car (emacs-anki-elisp-db-decks db))))
                                 "Default"))
                  ;; Raw SQLite update must invalidate cache immediately
                  (sqlite-execute (emacs-anki-elisp-db-handle db)
                                  "update col set decks = ?"
                                  (list "{\"1\":{\"id\":1,\"name\":\"Renamed\",\"collapsed\":false,\"dyn\":0,\"conf\":1}}"))
                  (should (equal (alist-get 'name (cdr (car (emacs-anki-elisp-db-decks db))))
                                 "Renamed")))
              (emacs-anki-elisp-db-close db))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-ux-test-sync-v11-header-and-zstd-roundtrip ()
  "Sync v11 sends anki-sync JSON header and round-trips zstd payloads."
  (skip-unless (executable-find "zstd"))
  (let* ((plain "{\"v\":11,\"cv\":\"emacs-anki\"}")
         (compressed (emacs-anki-elisp-sync--zstd-compress plain)))
    (should (emacs-anki-elisp-sync--zstd-magic-p compressed))
    (should (equal (emacs-anki-elisp-sync--zstd-decompress compressed) plain)))
  (let ((captured-headers nil)
        (captured-body nil)
        (emacs-anki-elisp-sync-protocol 'v11)
        (emacs-anki-elisp-sync-use-zstd t)
        (emacs-anki-elisp-sync-zstd-min-bytes 0)
        (emacs-anki-sync-endpoint "http://127.0.0.1:8080/"))
    (let ((emacs-anki-elisp-sync--transport
           (lambda (_url body)
             (setq captured-headers emacs-anki-elisp-sync--request-headers
                   captured-body body)
             (cons 200 (emacs-anki-elisp-sync--zstd-compress "{\"ok\":true}")))))
      (let ((reply (emacs-anki-elisp-sync--post-json
                    "meta" '(("k" . "HK1") ("s" . "SK1")) "{\"v\":11}")))
        (should (equal (alist-get 'ok reply) t))
        (should (equal (cdr (assoc "Content-Type" captured-headers))
                       "application/octet-stream"))
        (let ((hdr (json-parse-string (cdr (assoc "anki-sync" captured-headers))
                                      :object-type 'alist)))
          (should (= (alist-get 'v hdr) 11))
          (should (equal (alist-get 'k hdr) "HK1"))
          (should (equal (alist-get 's hdr) "SK1"))
          (should (= (alist-get 'c hdr) 1)))
        (should (emacs-anki-elisp-sync--zstd-magic-p captured-body))))))

(ert-deftest emacs-anki-ux-test-org-sync-check-classifies-entries ()
  "Org sync check classifies synced, unpushed, and missing-remote headings."
  (with-temp-buffer
    (org-mode)
    (insert "* Synced Card\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 101\n:END:\n"
            "* New Card\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n"
            "* Missing Card\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 999\n:END:\n")
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (should (equal api "notes_info"))
                 '(((noteId . 101) (modelName . "Basic")) nil))))
      (let ((rep (emacs-anki-org-sync-check-buffer (current-buffer))))
        (should (= (alist-get 'total rep) 3))
        (should (= (alist-get 'synced rep) 1))
        (should (= (alist-get 'unpushed rep) 1))
        (should (= (alist-get 'missing rep) 1))))))

(ert-deftest emacs-anki-ux-test-evil-and-context-menu ()
  "Evil setup mirrors all loaded maps cleanly and every context action is fboundp."
  (require 'emacs-anki-mindmap)
  (require 'emacs-anki-palace)
  (require 'emacs-anki-ir-dashboard)
  (require 'emacs-anki-ir)
  (require 'emacs-anki-lwt)
  (require 'emacs-anki-io-editor)
  (let ((states nil)
        (evil-defs nil)
        (normalized 0))
    (cl-letf (((symbol-function 'featurep) (lambda (f &rest _) (eq f 'evil)))
              ((symbol-function 'evil-set-initial-state)
               (lambda (mode state) (push (cons mode state) states)))
              ((symbol-function 'evil-define-key*)
               (lambda (_state map &rest bindings)
                 (push (cons map bindings) evil-defs)))
              ((symbol-function 'evil-normalize-keymaps)
               (lambda () (cl-incf normalized))))
      (emacs-anki-ux-setup-evil)
      ;; All 14 major modes must be configured
      (dolist (m '(emacs-anki-mode emacs-anki-decks-mode emacs-anki-deck-mode
                   emacs-anki-browser-mode emacs-anki-card-mode
                   emacs-anki-study-mode emacs-anki-stats-mode emacs-anki-sync-mode
                   emacs-anki-plugins-mode emacs-anki-mindmap-mode emacs-anki-palace-mode
                   emacs-anki-ir-dashboard-mode emacs-anki-lwt-lookup-mode
                   emacs-anki-io-editor-mode))
        (should (assq m states)))
      (should (> normalized 0))
      ;; Every Evil binding must point to a real fboundp command and never bind j/k
      (dolist (entry evil-defs)
        (let ((pairs (cdr entry)))
          (while pairs
            (let ((key (pop pairs))
                  (def (pop pairs)))
              (should (fboundp def))
              (should-not (member (key-description key) '("j" "k")))))))
      ;; Card, IO-Editor, and IR reading minor mode key bindings must be mirrored
      (let* ((card-pairs (cdr (assq emacs-anki-card-mode-map evil-defs)))
             (io-pairs (cdr (assq emacs-anki-io-editor-mode-map evil-defs)))
             (ir-pairs (cdr (assq emacs-anki-ir-reading-mode-map evil-defs)))
             (find-key (lambda (plist k)
                         (let ((cur plist) (found nil))
                           (while (and cur (not found))
                             (let ((key (pop cur))
                                   (def (pop cur)))
                               (when (equal (key-description key) k)
                                 (setq found def))))
                           found))))
        (should (eq (funcall find-key card-pairs "e") #'emacs-anki-card-edit))
        (should (eq (funcall find-key card-pairs "o") #'emacs-anki-open-org-note))
        (should (eq (funcall find-key io-pairs "r") #'emacs-anki-io-editor-tool-rect))
        (should (eq (funcall find-key io-pairs "g") #'emacs-anki-io-editor-group))
        (should (eq (funcall find-key io-pairs "0") #'emacs-anki-io-editor-zoom-reset))
        (should (eq (funcall find-key ir-pairs "`") #'emacs-anki-ir-menu))))
    ;; Special keyboard keys (<tab>, <backtab>, <return>) must not be skipped,
    ;; while mouse/menu/bar events must be skipped.
    (should-not (emacs-anki-ux--evil-skip-key-p "<tab>"))
    (should-not (emacs-anki-ux--evil-skip-key-p "<backtab>"))
    (should-not (emacs-anki-ux--evil-skip-key-p "<return>"))
    (should (emacs-anki-ux--evil-skip-key-p "<mouse-1>"))
    (should (emacs-anki-ux--evil-skip-key-p "<down-mouse-1>"))
    (should (emacs-anki-ux--evil-skip-key-p "<menu-bar>")))
  ;; Every single context action across ALL modes must be fboundp + commandp
  (dolist (mode '(emacs-anki-mode emacs-anki-decks-mode emacs-anki-browser-mode
                  emacs-anki-study-mode emacs-anki-mindmap-mode emacs-anki-palace-mode
                  org-mode))
    (with-temp-buffer
      (funcall mode)
      (let* ((specs (emacs-anki-ux-context-action-specs))
             (menu (make-sparse-keymap "Test")))
        (should (>= (length specs) 5))
        (dolist (spec specs)
          (should (fboundp (cdr spec)))
          (should (commandp (cdr spec))))
        (emacs-anki-ux-context-menu menu nil)
        (should (lookup-key menu [emacs-anki-submenu]))))))

(provide 'emacs-anki-ux-test)
;;; emacs-anki-ux-test.el ends here
