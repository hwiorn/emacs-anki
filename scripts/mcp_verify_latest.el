;; SPDX-License-Identifier: AGPL-3.0-or-later
(require 'emacs-anki)

(setq emacs-anki-use-auth-source nil)
(defvar emacs-anki--mcp-verify-failures nil)

(emacs-anki--rpc "deck_create" '((name . "MCPParent")) 20)
(emacs-anki--rpc "deck_create" '((name . "MCPParent::Child")) 20)

(emacs-anki-decks)

(let (cursor-before cursor-after parent-child-ordered cloze-full detail-mode study-mode
      memcloze-total memcloze-typed memcloze-expected memcloze-answer-uses-back-content
      memcloze-answer-differs memcloze-answer-only-render cloze-answer-only-render
      regular-cloze-first-index regular-cloze-second-index regular-cloze-sequential
      lpcg-answer-only-render overlapper-cleaned overlapper-extra-kept modern-overlapper-cleaned
      ovcloze-fallback-ordered
      status-study-marked-on status-study-marked-off status-browser-leech-on
      status-browser-leech-off status-browser-tag-on status-browser-tag-off)
  (with-current-buffer "*emacs-anki-decks*"
    (goto-char (point-min))
    (while (and (not (eobp))
                (not (equal (tabulated-list-get-id) "MCPParent")))
      (forward-line 1))
    (setq cursor-before (tabulated-list-get-id))
    (emacs-anki-decks-toggle-subtree)
    (setq cursor-after (tabulated-list-get-id))
    (emacs-anki-decks-expand-all)

    (setq tabulated-list-sort-key '("Deck" . nil))
    (emacs-anki-decks-sort)
    (let ((parent-line nil)
          (child-line nil))
      (goto-char (point-min))
      (while (not (eobp))
        (let ((id (tabulated-list-get-id)))
          (when (and id (equal id "MCPParent") (null parent-line))
            (setq parent-line (line-number-at-pos)))
          (when (and id (equal id "MCPParent::Child") (null child-line))
            (setq child-line (line-number-at-pos))))
        (forward-line 1))
      (setq parent-child-ordered
            (and parent-line child-line (= child-line (1+ parent-line))))))

  (with-current-buffer "*emacs-anki-decks*"
    (goto-char (point-min))
    (while (and (not (eobp))
                (null (tabulated-list-get-id)))
      (forward-line 1))
    (emacs-anki-decks-open-detail))

  (with-current-buffer "*emacs-anki-deck*"
    (setq detail-mode major-mode)
    (emacs-anki-decks-start-study))

  (setq study-mode (with-current-buffer "*emacs-anki-study*" major-mode))

  (setq emacs-anki--study-card
        '((front . "<span class=\"cloze\">[...]</span>")
          (back . "before<hr id='answer'>after <span class=\"cloze\">x</span>")))
  (setq cloze-full
        (string-match-p
         "before"
         (emacs-anki--study-answer-panel-string
          (alist-get 'back emacs-anki--study-card nil nil #'equal)
          80)))

  (let* ((mem-search (emacs-anki--rpc "browser_search"
                                      '((query . "deck:\"MemCloze\"")
                                        (offset . 0)
                                        (limit . 1))
                                      20))
         (rows (alist-get 'rows mem-search nil nil #'equal))
         (cid (alist-get 'cardId (car rows) nil nil #'equal))
         (card (and cid (emacs-anki--rpc "browser_card" `((cardId . ,cid)) 20)))
         (front (or (alist-get 'front card nil nil #'equal) ""))
         (back (or (alist-get 'back card nil nil #'equal) ""))
         answer-html)
    (setq emacs-anki--study-card card)
    (setq answer-html (and card (emacs-anki--study-answer-html back)))
    (when card
      (setq emacs-anki--study-show-back t)
      (emacs-anki--study-render)
      (setq memcloze-answer-only-render
            (emacs-anki--study-answer-only-p emacs-anki--study-card)))
    (setq memcloze-total (or (alist-get 'total mem-search nil nil #'equal) 0)
          memcloze-typed (and card (emacs-anki--study-typed-required-p card))
          memcloze-expected (and card (emacs-anki--study-typed-expected card))
          memcloze-answer-uses-back-content
          (and answer-html (not (null (string-match-p "card-content back" answer-html))))
          memcloze-answer-differs
          (and answer-html
               (not (equal (emacs-anki--study-strip-html front)
                           (emacs-anki--study-strip-html answer-html))))))

  (setq emacs-anki--study-card
        '((cardType . "cloze")
          (front . "<div>question</div>")
          (back . "<div>answer</div>")
          (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m")))
                         )))
  (setq emacs-anki--study-show-back t)
  (emacs-anki--study-render)
  (setq cloze-answer-only-render
        (with-current-buffer "*emacs-anki-study*"
          (let ((text (buffer-substring-no-properties (point-min) (point-max))))
            (and (string-match-p "answer" text)
                 (not (string-match-p "question" text))))))

  (setq emacs-anki--study-card
        '((noteType . "LPCG 1.0")
          (cardType . "basic")
          (front . "<b>Q</b>")
          (back . "<b>A</b>")
          (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
          (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
  (setq emacs-anki--study-show-back t)
  (emacs-anki--study-render)
  (setq lpcg-answer-only-render
        (with-current-buffer "*emacs-anki-study*"
          (let ((text (buffer-substring-no-properties (point-min) (point-max))))
            (and (string-match-p "A" text)
                 (not (string-match-p "Q" text))))))

  (let* ((raw (concat
               "<div id='cloze-original' hidden=''>{{c1::A}} {{c2::B}}</div>"
               "<div id='cloze-overlapping-config' hidden=''>1,1,0 | n,n,n,n</div>"
               "<button id='btn-reveal'>Reveal</button>"
               "<div id='static_keys'>noise</div>"
               "<div class='card-content back'><div>KeepMe</div></div>"
               "<script>render()</script>"))
         (clean (emacs-anki--study-answer-html raw)))
    (setq overlapper-cleaned
          (and clean
               (not (string-match-p "cloze-original" clean))
               (not (string-match-p "cloze-overlapping-config" clean))
               (not (string-match-p "btn-reveal" clean))
               (not (string-match-p "static_keys" clean))
               (not (string-match-p "<script" clean))))
    (setq overlapper-extra-kept (and clean (string-match-p "KeepMe" clean))))

  (setq emacs-anki--study-card
        '((noteType . "Cloze (overlapping)")
          (cardType . "cloze")
          (clozeIndex . 2)
          (front . "<b>Q</b>")
          (back . "<b>A</b>")))

  (let* ((raw (concat
               "<cloze-generator></cloze-generator>"
               "<template id='anki-cloze'>{{cloze:Text}}</template>"
               "<template id='cloze-config'>1|0|false|false|false|false</template>"
               "<template id='default-cloze-config'>1|0|false|false|false|false</template>"
               "<template id='cloze-source'>{{c1::A}} {{c2::B::B?}} {{c3::C}}</template>"
               "<div id='rendered-cloze'></div>"
               "<button id='reveal-all-button' hidden>Reveal all</button>"
               "<div class='back-extra'>KeepModern</div>"
               "<script>render()</script>"))
         (clean (emacs-anki--study-answer-html raw)))
    (setq modern-overlapper-cleaned
          (and clean
               (string-match-p "KeepModern" clean)
               (string-match-p "<span class=\"cloze\">B</span>" clean)
               (not (string-match-p "cloze-source" clean))
               (not (string-match-p "cloze-config" clean))
               (not (string-match-p "rendered-cloze" clean))
               (not (string-match-p "reveal-all-button" clean))
               (not (string-match-p "cloze-generator" clean))
               (not (string-match-p "<script" clean)))))

  (setq ovcloze-fallback-ordered
        (equal (emacs-anki--org-import-ovcloze-items "{{c::bad}}\n{{cX::bad2}}\nthird")
               '("{{c::bad}}" "{{cX::bad2}}" "third")))

  (let* ((deck-name "ClozeOrder::c1c2-check")
         (token (format "mcp-seq-%d" (truncate (* 1000000 (float-time)))))
         (text (format "{{c1::alpha-%s}} {{c2::beta-%s}}" token token))
         (_deck (emacs-anki--rpc "deck_create" `((name . ,deck-name)) 20))
         (created (emacs-anki--rpc "note_create"
                                   `((deck . ,deck-name)
                                     (noteType . "Cloze")
                                     (fields . (("Text" . ,text)))
                                     (tags . (,token)))
                                   20))
         (note-id (alist-get 'noteId created nil nil #'equal))
         (rows (alist-get
                'rows
                (emacs-anki--rpc "browser_search"
                                 `((query . ,(format "nid:%s" note-id))
                                   (offset . 0)
                                   (limit . 10))
                                 20)
                nil nil #'equal))
         (indexed-cids '())
         (filtered-first (format "Filtered::MCP::%s:first" token))
         (filtered-second (format "Filtered::MCP::%s:second" token))
         first second c1-cid c2-cid)
    (when (>= (length rows) 2)
      (dolist (row rows)
        (let* ((cid (alist-get 'cardId row nil nil #'equal))
               (card (and cid (emacs-anki--rpc "browser_card" `((cardId . ,cid)) 20)))
               (idx (and card (alist-get 'clozeIndex card nil nil #'equal))))
          (when (and cid (numberp idx))
            (push (cons cid idx) indexed-cids))))
      (dolist (entry indexed-cids)
        (when (and (null c1-cid) (= (cdr entry) 1))
          (setq c1-cid (car entry)))
        (when (and (null c2-cid) (= (cdr entry) 2))
          (setq c2-cid (car entry))))
      (when (and c1-cid c2-cid)
        (emacs-anki--rpc "filtered_deck_create"
                         `((name . ,filtered-first)
                           (query . ,(format "cid:%s" c1-cid))
                           (limit . 1)
                           (order . "ADDED")
                           (reschedule . nil)
                           (rebuild . t))
                         20)
        (setq first (emacs-anki--rpc "study_next" `((deckName . ,filtered-first)) 20))
        (when first
          (let* ((options (alist-get 'answerOptions first nil nil #'equal))
                 (ease-options (delq nil (mapcar (lambda (opt)
                                                   (alist-get 'ease opt nil nil #'equal))
                                                 options)))
                 (ease (if ease-options (apply #'max ease-options) 4)))
            (emacs-anki--rpc "study_answer"
                             `((cardId . ,(alist-get 'cardId first nil nil #'equal))
                               (ease . ,ease))
                             20)))
        (emacs-anki--rpc "filtered_deck_create"
                         `((name . ,filtered-second)
                           (query . ,(format "cid:%s" c2-cid))
                           (limit . 1)
                           (order . "ADDED")
                           (reschedule . nil)
                           (rebuild . t))
                         20)
        (setq second (emacs-anki--rpc "study_next" `((deckName . ,filtered-second)) 20))
        (setq regular-cloze-first-index
              (and first (alist-get 'clozeIndex first nil nil #'equal))
              regular-cloze-second-index
              (and second (alist-get 'clozeIndex second nil nil #'equal))
              regular-cloze-sequential
              (and (numberp regular-cloze-first-index)
                   (numberp regular-cloze-second-index)
                   (= regular-cloze-first-index 1)
                   (= regular-cloze-second-index 2)))
        (ignore-errors
          (emacs-anki--rpc "filtered_deck_empty" `((deck . ,filtered-first)) 20))
        (ignore-errors
          (emacs-anki--rpc "filtered_deck_empty" `((deck . ,filtered-second)) 20)))))

  (let* ((status-search (emacs-anki--rpc "browser_search"
                                         '((query . "deck:\"MemCloze\"")
                                           (offset . 0)
                                           (limit . 1))
                                         20))
         (status-rows (alist-get 'rows status-search nil nil #'equal))
         (status-cid (alist-get 'cardId (car status-rows) nil nil #'equal)))
    (when status-cid
      (emacs-anki--rpc "note_tags_remove"
                       `((cardIds . (,status-cid))
                         (tags . ("marked" "leech" "status-check")))
                       20)
      (setq emacs-anki--study-card (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
      (setq emacs-anki--study-show-back nil)
      (emacs-anki-study-toggle-marked)
      (let* ((after-mark (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
             (tags (or (alist-get 'tags after-mark nil nil #'equal) '())))
        (setq status-study-marked-on (emacs-anki--tag-present-p tags "marked")))
      (setq emacs-anki--study-card (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
      (emacs-anki-study-toggle-marked)
      (let* ((after-unmark (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
             (tags (or (alist-get 'tags after-unmark nil nil #'equal) '())))
        (setq status-study-marked-off (not (emacs-anki--tag-present-p tags "marked"))))

      (emacs-anki-browser (format "cid:%s" status-cid))
      (with-current-buffer "*emacs-anki-browser*"
        (goto-char (point-min))
        (while (and (not (eobp)) (null (tabulated-list-get-id)))
          (forward-line 1))
        (emacs-anki-browser-toggle-leech)
        (let* ((after-leech (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
               (tags (or (alist-get 'tags after-leech nil nil #'equal) '())))
          (setq status-browser-leech-on (emacs-anki--tag-present-p tags "leech")))
        (emacs-anki-browser-toggle-leech)
        (let* ((after-unleech (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
               (tags (or (alist-get 'tags after-unleech nil nil #'equal) '())))
          (setq status-browser-leech-off (not (emacs-anki--tag-present-p tags "leech"))))
        (emacs-anki-browser-tags-add '("status-check"))
        (let* ((after-tag-add (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
               (tags (or (alist-get 'tags after-tag-add nil nil #'equal) '())))
          (setq status-browser-tag-on (emacs-anki--tag-present-p tags "status-check")))
        (emacs-anki-browser-tags-remove '("status-check"))
        (let* ((after-tag-remove (emacs-anki--rpc "browser_card" `((cardId . ,status-cid)) 20))
               (tags (or (alist-get 'tags after-tag-remove nil nil #'equal) '())))
          (setq status-browser-tag-off (not (emacs-anki--tag-present-p tags "status-check")))))))

  (setq emacs-anki--mcp-verify-result
        (list :cursor-before cursor-before
              :cursor-after cursor-after
              :parent-child-ordered parent-child-ordered
              :cloze-full cloze-full
              :detail-mode detail-mode
              :study-mode study-mode
              :memcloze-total memcloze-total
              :memcloze-typed memcloze-typed
              :memcloze-expected memcloze-expected
              :memcloze-answer-uses-back-content memcloze-answer-uses-back-content
              :memcloze-answer-differs memcloze-answer-differs
              :memcloze-answer-only-render memcloze-answer-only-render
              :cloze-answer-only-render cloze-answer-only-render
              :lpcg-answer-only-render lpcg-answer-only-render
              :overlapper-cleaned overlapper-cleaned
              :overlapper-extra-kept overlapper-extra-kept
              :modern-overlapper-cleaned modern-overlapper-cleaned
              :ovcloze-fallback-ordered ovcloze-fallback-ordered
              :regular-cloze-first-index regular-cloze-first-index
              :regular-cloze-second-index regular-cloze-second-index
              :regular-cloze-sequential regular-cloze-sequential
              :status-study-marked-on status-study-marked-on
              :status-study-marked-off status-study-marked-off
              :status-browser-leech-on status-browser-leech-on
              :status-browser-leech-off status-browser-leech-off
              :status-browser-tag-on status-browser-tag-on
              :status-browser-tag-off status-browser-tag-off))

  (let (failures)
    (unless (equal cursor-before cursor-after)
      (push "Deck cursor moved after collapse/expand" failures))
    (unless parent-child-ordered
      (push "Parent/child ordering not contiguous after deck sort" failures))
    (unless (eq detail-mode 'emacs-anki-deck-mode)
      (push "Deck detail mode did not open" failures))
    (unless (eq study-mode 'emacs-anki-study-mode)
      (push "Study mode did not open from deck detail" failures))
    (unless cloze-full
      (push "Cloze answer panel did not keep full answer HTML" failures))
    (unless (and (numberp memcloze-total) (> memcloze-total 0))
      (push "MemCloze deck/card not found in runtime collection" failures))
    (unless memcloze-typed
      (push "MemCloze typed-answer detection failed" failures))
    (unless (and (stringp memcloze-expected) (> (length memcloze-expected) 0))
      (push "MemCloze expected typed text missing" failures))
    (unless memcloze-answer-uses-back-content
      (push "MemCloze answer render did not use back content" failures))
    (unless memcloze-answer-differs
      (push "MemCloze answer render did not differ from question" failures))
    (unless memcloze-answer-only-render
      (push "MemCloze reveal was not answer-only" failures))
    (unless cloze-answer-only-render
      (push "Cloze reveal was not answer-only" failures))
    (unless lpcg-answer-only-render
      (push "LPCG reveal was not answer-only" failures))
    (unless overlapper-cleaned
      (push "Overlapper helper/noise cleanup failed" failures))
    (unless overlapper-extra-kept
      (push "Overlapper cleanup removed visible back content" failures))
    (unless modern-overlapper-cleaned
      (push "Modern overlapper fallback cleanup/render failed" failures))
    (unless ovcloze-fallback-ordered
      (push "OVCloze malformed-token fallback order check failed" failures))
    (unless (= (or regular-cloze-first-index 0) 1)
      (push "Regular Cloze first card index is not c1" failures))
    (when (numberp regular-cloze-second-index)
      (unless (= regular-cloze-second-index 2)
        (push "Regular Cloze second card index is not c2" failures)))
    (when (numberp regular-cloze-second-index)
      (unless regular-cloze-sequential
        (push "Regular Cloze c1->c2 sequence verification failed" failures)))
    (unless status-study-marked-on
      (push "Study marked toggle-on verification failed" failures))
    (unless status-study-marked-off
      (push "Study marked toggle-off verification failed" failures))
    (unless status-browser-leech-on
      (push "Browser leech toggle-on verification failed" failures))
    (unless status-browser-leech-off
      (push "Browser leech toggle-off verification failed" failures))
    (unless status-browser-tag-on
      (push "Browser tag add verification failed" failures))
    (unless status-browser-tag-off
      (push "Browser tag remove verification failed" failures))
    (setq emacs-anki--mcp-verify-failures (nreverse failures))
    (when failures
      (error "MCP verify failed: %s"
             (mapconcat #'identity emacs-anki--mcp-verify-failures "; ")))))
